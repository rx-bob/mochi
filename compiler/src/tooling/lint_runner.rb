# typed: strict

require "json"
require "optparse"
require "set"
require "sorbet-runtime"
require_relative "../lint/config"
require_relative "../lint/file_discovery"
require_relative "../lint/diagnostic"
require_relative "../lint/project_index"
require_relative "../lint/template_source"
require_relative "../lint/rules/child_props"
require_relative "../lint/rules/event_payloads"
require_relative "../lint/rules/accessibility"
require_relative "../lint/rules/template_element_indent"
require_relative "../lint/rules/row_identity"
require_relative "../lint/rules/money_advice"
require_relative "../lint/rules/timer_advice"
require_relative "../lint/template_elements"
require_relative "../lint/suppressions"
require_relative "../tree-sitter/ruby_parser"
require_relative "../tree-sitter/class_extractor"
require_relative "../tree-sitter/string_extractor"
require_relative "../tree-sitter/property_extractor"
require_relative "../html/template_attributes"
require_relative "../html/template_expression"
require_relative "../html/event_argument"
require_relative "../html/event_argument_extractor"
require_relative "../html/each_processor"

module Mochi
  class LintRunner
    extend T::Sig
    class InvocationError < StandardError; end

    sig { void }
    def initialize
      @project_index = T.let(nil, T.nilable(Lint::ProjectIndex))
    end

    sig { params(args: T::Array[String], output: IO, error: IO, working_directory: String).returns(Integer) }
    def run(args, output: $stdout, error: $stderr, working_directory: Dir.pwd)
      options = parse_options(args)
      if options[:help]
        output.puts(options[:help_text])
        return 0
      end
      project_request = options[:project] || working_directory
      project_expanded = File.expand_path(options[:project] || ".", working_directory)
      unless Dir.exist?(project_expanded)
        raise InvocationError, "project directory not found: #{project_request}"
      end
      if File.symlink?(project_expanded)
        raise InvocationError, "project directory cannot be a symlink: #{project_request}"
      end
      project = File.realpath(project_expanded)
      config = Lint::Config.load(project, project_explicit: !options[:project].nil?,
        explicit_config: options[:config], working_directory: working_directory)
      files = Lint::FileDiscovery.discover(config.project_root, config)
      if files.empty?
        raise InvocationError, "no Ruby source files matched the lint configuration for #{config.project_root}"
      end
      @project_index = Lint::ProjectIndex.build(files, config)
      diagnostics = @project_index.diagnostics + files.flat_map { |file| analyze(file, config) }
      diagnostics.concat(Lint::Rules::ChildProps.diagnostics(files, config, @project_index))
      diagnostics.concat(Lint::Rules::EventPayloads.diagnostics(files, config, @project_index))
      diagnostics.concat(Lint::Rules::Accessibility.diagnostics(files, config, @project_index))
      diagnostics.concat(Lint::Rules::TemplateElementIndent.diagnostics(files, config, @project_index))
      diagnostics.concat(Lint::Rules::RowIdentity.diagnostics(files, config, @project_index))
      diagnostics.concat(Lint::Rules::MoneyAdvice.diagnostics(files, config, @project_index))
      diagnostics.concat(Lint::Rules::TimerAdvice.diagnostics(files, config, @project_index))
      diagnostics.concat(package_file_diagnostics(files, config))
      diagnostics = Lint::Suppressions.apply(files, config, diagnostics, @project_index)
      diagnostics = Lint::Diagnostics.sort(diagnostics)
      if options[:format] == "json"
        output.puts(JSON.generate({ "schema_version" => 1, "diagnostics" => diagnostics.map(&:to_h) }))
      else
        diagnostics.each { |item| output.puts(item.to_text) }
      end
      diagnostics.empty? ? 0 : 1
    rescue Lint::ConfigError => exception
      error.puts("mochi lint: #{exception.location}: #{exception.message}")
      2
    rescue InvocationError => exception
      error.puts("mochi lint: #{exception.message}")
      2
    rescue SystemCallError, IOError => exception
      error.puts("mochi lint: cannot read source: #{exception.message}")
      2
    rescue StandardError => exception
      error.puts("mochi lint: internal error: #{exception.message}")
      if ENV["MOCHI_LINT_DEBUG"] && (bt = exception.backtrace)
        bt.each { |frame| error.puts("  #{frame}") }
      end
      2
    ensure
      @project_index&.close
      @project_index = nil
    end

    private

    sig { params(args: T::Array[String]).returns(T::Hash[Symbol, T.untyped]) }
    def parse_options(args)
      result = T.let({ help: false, project: nil, config: nil, format: "text", format_seen: false }, T::Hash[Symbol, T.untyped])
      parser = OptionParser.new
      parser.banner = "Usage: mochi lint [options]"
      parser.on("-i PROJECT", "--input=PROJECT", "Project directory to lint (default: current directory)") { |value| result[:project] = select_once("project", result[:project], value) }
      parser.on("--config=PATH", "Path to a lint configuration file") { |value| result[:config] = select_once("config", result[:config], value) }
      parser.on("--format=FORMAT", "Output format: text (default) or json") do |value|
        result[:format] = select_once("format", result[:format_seen] ? result[:format] : nil, value)
        result[:format_seen] = true
      end
      parser.on("-h", "--help", "Show this help") { result[:help] = true }
      remaining = args.dup
      parser.parse!(remaining)
      raise InvocationError, "unsupported format '#{result[:format]}'; choose text or json" unless %w[text json].include?(result[:format])
      raise InvocationError, "unexpected argument '#{remaining.first}'" unless remaining.empty?
      result[:help_text] = parser.to_s
      result
    rescue OptionParser::InvalidOption => exception
      raise InvocationError, "unknown option: #{exception.args.first}"
    rescue OptionParser::MissingArgument => exception
      raise InvocationError, "missing argument for #{exception.args.first}"
    rescue OptionParser::ParseError => exception
      raise InvocationError, exception.message
    end

    sig { params(name: String, current: T.nilable(String), value: String).returns(String) }
    def select_once(name, current, value)
      raise InvocationError, "conflicting #{name} values '#{current}' and '#{value}'" if current && current != value
      value
    end

    sig { params(file: Lint::SourceFile, config: Lint::Config).returns(T::Array[Lint::Diagnostic]) }
    def analyze(file, config)
      source = File.read(file.absolute_path)
      parser = TreeSitter::RubyParser.new
      tree = parser.parse(source)
      root = tree.root_node
      syntax_error = first_syntax_error(root)
      if syntax_error
        return [diagnostic(file, source, syntax_error.start_byte, syntax_error.end_byte,
          Lint::SYNTAX_RULE, "Ruby syntax error#{syntax_error.missing? ? " (missing #{syntax_error.text})" : ""}", Lint::Severity.new(:error))]
      end
      metrics = []
      methods = []
      collect_nodes(root) { |node| methods << node if %w[method singleton_method].include?(node.type) }
      emit_template_analysis_limitations(metrics, file, source, TreeSitter::ClassExtractor.extract_class_decls(root))
      emit_method_metrics(metrics, file, source, methods, config)
      declarations = TreeSitter::ClassExtractor.extract_class_decls(root)
      emit_html_method_metrics(metrics, file, source, declarations, config)
      emit_css_declaration_metrics(metrics, file, source, declarations, config)
      emit_template_block_metrics(metrics, file, source, declarations, config)
      emit_template_nesting_metrics(metrics, file, source, declarations, config)
      emit_component_method_metrics(metrics, file, source, declarations, config)
      emit_class_variable_metrics(metrics, file, source, declarations, config)
      emit_prop_write_metrics(metrics, file, source, declarations, config)
      emit_nesting_metrics(metrics, file, source, methods, config)
      emit_component_method_missing(metrics, file, source, root, config)
      emit_unknown_handler_metrics(metrics, file, source, declarations, config)
      emit_timer_callback_metrics(metrics, file, source, declarations, config)
      metrics
    ensure
      tree&.close
      parser&.close
    end

    sig { params(node: TreeSitter::Node).returns(T.nilable(TreeSitter::Node)) }
    def first_syntax_error(node)
      return node if node.type == "ERROR" || node.missing?
      node.each_named_child do |child|
        if child.has_error?
          found = first_syntax_error(child)
          return found if found
        end
      end
      nil
    end

    sig { params(node: TreeSitter::Node, block: T.proc.params(node: TreeSitter::Node).void).void }
    def collect_nodes(node, &block)
      stack = T.let([node], T::Array[TreeSitter::Node])
      until stack.empty?
        current = T.must(stack.pop)
        yield current
        children = T.let([], T::Array[TreeSitter::Node])
        current.each_named_child { |child| children << child }
        children.reverse_each { |child| stack.push(child) }
      end
    end

    sig { params(out: T::Array[Lint::Diagnostic], file: Lint::SourceFile, source: String, methods: T::Array[TreeSitter::Node], config: Lint::Config).void }
    def emit_method_metrics(out, file, source, methods, config)
      length = config.settings_for("metrics/method-length")
      if (severity = length.severity)
        max = length["max"] || 60
        methods.each do |node|
          count = method_body_line_count(node)
          next unless count > max
          name = node.child_by_field_name("name")&.text || "method"
          out << diagnostic(file, source, node.start_byte, node.end_byte, "metrics/method-length",
            "method '#{name}' has #{count} body lines; maximum is #{max}", severity,
            "Extract helpers or move embedded data out of the method body.")
        end
      end
      line_length = config.settings_for("metrics/line-length")
      if (severity = line_length.severity)
        max = line_length["max"] || 120
        methods.each do |node|
          (node.start_point.row..node.end_point.row).each do |row|
            start = line_start(source, row)
            finish = line_finish(source, row)
            line = source.byteslice(start, [finish - start, 0].max).to_s
            width = line.length
            next unless width > max
            out << diagnostic(file, source, start, finish, "metrics/line-length",
              "line has #{width} characters; maximum is #{max}", severity,
              "Wrap this line or move embedded data outside the method.")
          end
        end
      end
    end

    sig { params(node: TreeSitter::Node).returns(Integer) }
    def method_body_line_count(node)
      body = node.child_by_field_name("body")
      return 0 unless body
      parameters = node.child_by_field_name("parameters")
      header_row = parameters ? parameters.end_point.row : node.start_point.row
      end_row = node.end_point.row
      node.each_child { |child| end_row = child.start_point.row - 1 if child.type == "end" }
      return 1 if body.start_point.row == node.start_point.row
      first = header_row + 1
      return 0 if end_row < first
      excluded = []
      collect_nodes(body) do |child|
        next unless %w[string chained_string string_array symbol_array bare_string bare_symbol regex subshell character heredoc_body delimited_symbol].include?(child.type)
        ((child.start_point.row + 1)..child.end_point.row).each { |row| excluded << row }
      end
      (first..end_row).count { |row| !excluded.include?(row) }
    end

    sig { params(out: T::Array[Lint::Diagnostic], file: Lint::SourceFile, source: String, declarations: T::Array[TreeSitter::ClassDecl]).void }
    def emit_template_analysis_limitations(out, file, source, declarations)
      declarations.each do |declaration|
        direct_methods(declaration.node).each do |method|
          next unless method.type == "method" && method.child_by_field_name("name")&.text == "html"
          info = TreeSitter::StringExtractor.template_content_info(method)
          unless info
            out << diagnostic(file, source, method.start_byte, method.end_byte, Lint::ANALYSIS_RULE,
              "html method must return one literal template string", Lint::Severity.new(:error))
            next
          end
          start = T.cast(info[0], Integer)
          finish = T.cast(info[1], Integer)
          raw_template = source.byteslice(start, [finish - start, 0].max).to_s
          decoded = Lint::TemplateSource.decode(raw_template, single_quoted: T.cast(info[2], T::Boolean))
          template = decoded.text
          parser = TemplateExpressionParser.new
          expressions = begin
            parser.scan(template, "template", validate: false)
          rescue TemplateExpressionError => exception
            out << diagnostic(file, source, start, finish, Lint::ANALYSIS_RULE, exception.message, Lint::Severity.new(:error))
            next
          end
          if (problem = structural_template_issue(expressions))
            out << diagnostic(file, source, start, finish, Lint::ANALYSIS_RULE, problem, Lint::Severity.new(:error))
          end
          begin
            EachProcessor.extract_each_blocks(template)
            TemplateAttributes.scan(template)
          rescue TemplateExpressionError, ArgumentError => exception
            out << diagnostic(file, source, start, finish, Lint::ANALYSIS_RULE, exception.message, Lint::Severity.new(:error))
          end
          expressions.each do |expression|
            next if structural_template_expression?(expression.source)
            expression_start = expression.template_start + 1
            expression_start += 1 while expression_start < expression.template_end - 1 && [9, 10, 13, 32].include?(template.getbyte(expression_start))
            expression_end = expression_start + expression.source.bytesize
            begin
              parser.validate!(TemplateExpression.new(source: expression.source, template_start: expression.template_start,
                template_end: expression.template_end, context: "template"))
            rescue TemplateExpressionError => exception
              out << diagnostic(file, source, start + decoded.source_offset(expression_start), start + decoded.source_offset(expression_end),
                Lint::ANALYSIS_RULE, exception.message, Lint::Severity.new(:error))
            end
          end
        end
      end
    end

    sig { params(expressions: T::Array[TemplateExpression]).returns(T.nilable(String)) }
    def structural_template_issue(expressions)
      depth = 0
      expressions.each do |expression|
        value = expression.source.strip
        if value == "end"
          return "unexpected {end} in template" if depth.zero?
          depth -= 1
        elsif value == "else" || value.start_with?("elsif ")
          return "unexpected {#{value.split(/\s/, 2).first}} in template" if depth.zero?
        elsif value == "with" || value.start_with?("with ")
          return "the {with} directive is not supported; move the lookup into a Ruby helper method and call that method in the template"
        elsif value.start_with?("each ", "if ", "unless ")
          depth += 1
        end
      end
      depth.positive? ? "unclosed template block (missing {end})" : nil
    end

    sig { params(source: String).returns(T::Boolean) }
    def structural_template_expression?(source)
      value = source.strip
      %w[else end].include?(value) || %w[each\  if\  elsif\  unless\  with\ ].any? { |prefix| value.start_with?(prefix) }
    end

    sig { params(out: T::Array[Lint::Diagnostic], file: Lint::SourceFile, source: String, root: TreeSitter::Node, config: Lint::Config).void }
    def emit_component_method_missing(out, file, source, root, config)
      settings = config.settings_for("correctness/method-missing")
      severity = settings.severity
      return unless severity
      TreeSitter::ClassExtractor.extract_class_decls(root).each do |declaration|
        next unless declaration.class?
        info = @project_index&.class_info(declaration.qualified_name)
        next unless info&.component?
        body = declaration.node.child_by_field_name("body")
        next unless body
        collect_nodes(body) do |node|
          next unless %w[method singleton_method].include?(node.type) && node.type == "method"
          name = node.child_by_field_name("name")&.text
          next unless %w[method_missing respond_to_missing?].include?(name)
          out << diagnostic(file, source, node.start_byte, node.end_byte, "correctness/method-missing",
            "component '#{info.tag_name}' defines '#{name}', which can bypass template method checks",
            severity, "Define each delegated method explicitly or call a named Ruby helper.")
        end
      end
    end

    sig { params(out: T::Array[Lint::Diagnostic], file: Lint::SourceFile, source: String, declarations: T::Array[TreeSitter::ClassDecl], config: Lint::Config).void }
    def emit_unknown_handler_metrics(out, file, source, declarations, config)
      severity = config.settings_for("correctness/unknown-handler").severity
      return unless severity
      declarations.each do |declaration|
        next unless declaration.class?
        project_index = @project_index
        project_class = project_index&.class_info(declaration.qualified_name)
        next unless project_index && project_class && project_class.component?
        template_method = direct_methods(declaration.node).find do |method|
          method.type == "method" && method.child_by_field_name("name")&.text == "html"
        end
        next unless template_method
        info = TreeSitter::StringExtractor.template_content_info(template_method)
        next unless info
        content_start = T.cast(info[0], Integer)
        raw_content = source.byteslice(content_start, [T.cast(info[1], Integer) - content_start, 0].max).to_s
        decoded = Lint::TemplateSource.decode(raw_content, single_quoted: T.cast(info[2], T::Boolean))
        content = decoded.text
        parser = TemplateExpressionParser.new
        attributes = begin
          TemplateAttributes.scan(content)
        rescue ArgumentError
          []
        end
        attributes.each do |attribute|
          attribute_name = attribute.name.downcase
          next unless EventArgumentExtractor::EVENT_NAME.match?(attribute_name)
          raw = attribute.value(content)
          value = raw.strip
          expressions = parser.scan(value, "event", validate: false)
          next unless expressions.length == 1
          expression = T.must(expressions.first)
          next unless expression.full_text(value) == value
          method_name, _arguments = parser.parse_call(expression.source)
          normalized_name = method_name
          handler_offset = 0
          if method_name.start_with?("self.")
            normalized_name = method_name.delete_prefix("self.")
            handler_offset = 5
          elsif !/\A[a-z_][a-zA-Z0-9_]*[!?=]?\z/.match?(method_name)
            next
          end
          next if %w[event $event element $element].include?(normalized_name)
          leading = raw[/\A\s*/].to_s.bytesize
          expression_source_start = attribute.value_start + leading + expression.template_start + 1
          inner = content.byteslice(expression_source_start, [content.bytesize - expression_source_start, 0].max).to_s
          inner_leading = inner[/\A\s*/].to_s.bytesize
          handler_start = expression_source_start + inner_leading + handler_offset
          next if template_scope_names(content, handler_start).include?(normalized_name)
          next unless project_index.method_status(project_class, normalized_name) == false
          start = content_start + decoded.source_offset(handler_start)
          finish = content_start + decoded.source_offset(handler_start + normalized_name.bytesize)
          out << diagnostic(file, source, start, finish, "correctness/unknown-handler",
            "template handler '#{normalized_name}' is not defined on '#{declaration.qualified_name}'", severity,
            "define '#{normalized_name}' on '#{declaration.qualified_name}' or correct the handler name")
        end
      end
    end

    sig { params(content: String, byte_offset: Integer).returns(T::Set[String]) }
    def template_scope_names(content, byte_offset)
      position = TemplateExpressionParser.byte_to_char(content, byte_offset)
      blocks = EachProcessor.extract_each_blocks(content)
      blocks.each_with_object(Set.new) do |block, names|
        content_end = block.content_start_pos + block.content.length
        next unless position >= block.content_start_pos && position < content_end
        names << block.loop_def.item_name
        names << (block.loop_def.index_name || "index")
      end
    rescue TemplateExpressionError
      Set.new
    end

    sig { params(out: T::Array[Lint::Diagnostic], file: Lint::SourceFile, source: String, declarations: T::Array[TreeSitter::ClassDecl], config: Lint::Config).void }
    def emit_timer_callback_metrics(out, file, source, declarations, config)
      severity = config.settings_for("correctness/timer-callback").severity
      return unless severity
      declarations.each do |declaration|
        next unless declaration.class?
        project_index = @project_index
        info = project_index&.class_info(declaration.qualified_name)
        next unless project_index && info && info.component?
        methods = direct_methods(declaration.node).reject { |method| method.type == "singleton_method" }
        methods.each do |method|
          body = method.child_by_field_name("body")
          next unless body
          collect_nodes(body) do |call|
            next unless call.type == "call" && call.child_by_field_name("receiver")&.text == "Mochi"
            timer_node = call.child_by_field_name("method")
            timer = timer_node&.text
            next unless timer && %w[after every].include?(timer)
            args_node = call.child_by_field_name("arguments")
            next unless args_node
            arguments = T.let([], T::Array[TreeSitter::Node])
            args_node.each_named_child { |argument| arguments << argument }
            next if arguments.length < 2
            delay = T.must(arguments[0])
            callback = T.must(arguments[1])
            issue = timer_issue_for_nodes(file, source, declaration, timer, delay, callback, info, severity)
            out << issue if issue
          end
        end
      end
    end

    sig { params(file: Lint::SourceFile, source: String, declaration: TreeSitter::ClassDecl, timer: String, delay: TreeSitter::Node, callback: TreeSitter::Node, info: Lint::ProjectClass, severity: Lint::Severity).returns(T.nilable(Lint::Diagnostic)) }
    def timer_issue_for_nodes(file, source, declaration, timer, delay, callback, info, severity)
      name = literal_callback(callback)
      project_index = @project_index
      status = name && project_index ? project_index.method_status(info, name) : nil
      if !name
        kind = non_name_literal_kind(callback)
        if kind
          return diagnostic(file, source, callback.start_byte, callback.end_byte, "correctness/timer-callback",
            "Mochi.#{timer} callback #{callback.text.inspect} must be a String or Symbol naming a component method, got #{kind}", severity,
            "pass a literal String or Symbol method name")
        end
      elsif name.empty?
        return diagnostic(file, source, callback.start_byte, callback.end_byte, "correctness/timer-callback",
          "Mochi.#{timer} callback must name a component method", severity, "pass a non-empty literal String or Symbol method name")
      elsif status == false
        return diagnostic(file, source, callback.start_byte, callback.end_byte, "correctness/timer-callback",
          "Mochi.#{timer} callback '#{name}' is not defined on '#{info.qualified_name}'", severity,
          "define '#{name}' on '#{info.qualified_name}' or pass a valid method name")
      elsif status == true
        target_method = project_index&.method_definition(info, name)
        required = target_method ? required_positional_arguments(target_method) : 0
        if required.positive?
          label = required == 1 ? "argument" : "arguments"
          return diagnostic(file, source, callback.start_byte, callback.end_byte, "correctness/timer-callback",
            "Mochi.#{timer} callback '#{name}' requires #{required} required #{label}; timer callbacks are invoked without arguments", severity,
            "define '#{name}' with no required arguments or make the input optional")
        end
      end
      problem = timer_delay_problem(timer, delay)
      return nil unless problem
      diagnostic(file, source, delay.start_byte, delay.end_byte, "correctness/timer-callback", problem[0], severity, problem[1])
    end

    sig { params(node: TreeSitter::Node).returns(T.nilable(String)) }
    def literal_callback(node)
      case node.type
      when "simple_symbol"
        node.text.delete_prefix(":")
      when "delimited_symbol"
        child = node.child_by_field_name("name")
        child&.text&.delete_prefix(":")
      when "string"
        range = TreeSitter::StringExtractor.string_content_range(node)
        range ? source_slice(node.source, T.must(range[0]), T.must(range[1])) : nil
      end
    end

    sig { params(source: String, start_byte: Integer, end_byte: Integer).returns(String) }
    def source_slice(source, start_byte, end_byte) = source.byteslice(start_byte, [end_byte - start_byte, 0].max).to_s

    sig { params(node: TreeSitter::Node).returns(T.nilable(String)) }
    def non_name_literal_kind(node)
      { "integer" => "Integer", "float" => "Float", "true" => "Boolean", "false" => "Boolean", "nil" => "nil", "array" => "Array", "hash" => "Hash" }[node.type]
    end

    sig { params(timer: String, node: TreeSitter::Node).returns(T.nilable([String, String])) }
    def timer_delay_problem(timer, node)
      value = literal_integer_value(node)
      return nil if value && value >= 0 && value <= 2_147_483_647
      if value
        return ["Mochi.#{timer} delay #{node.text.inspect} must be an Integer from 0 through 2_147_483_647", "pass a literal Integer delay from 0 through 2_147_483_647 milliseconds"]
      end
      kind = non_name_literal_kind(node)
      return nil unless kind || %w[string simple_symbol delimited_symbol].include?(node.type)
      suffix = kind ? ", got #{kind}" : ""
      ["Mochi.#{timer} delay #{node.text.inspect} must be an Integer from 0 through 2_147_483_647#{suffix}", "pass a literal Integer delay from 0 through 2_147_483_647 milliseconds"]
    end

    sig { params(node: TreeSitter::Node).returns(T.nilable(Integer)) }
    def literal_integer_value(node)
      text = node.text.delete("_")
      case node.type
      when "integer"
        Integer(text, 0) rescue nil
      when "unary"
        operand = node.child_by_field_name("operand")
        value = operand && literal_integer_value(operand)
        value && (node.text.start_with?("-") ? -value : value)
      end
    end

    sig { params(method: TreeSitter::Node).returns(Integer) }
    def required_positional_arguments(method)
      parameters = method.child_by_field_name("parameters")
      return 0 unless parameters
      count = 0
      parameters.named_child_count.times do |index|
        parameter = parameters.named_child(index)
        break unless %w[identifier destructured_parameter].include?(parameter.type)
        count += 1
      end
      count
    end

    sig { params(out: T::Array[Lint::Diagnostic], file: Lint::SourceFile, source: String, declarations: T::Array[TreeSitter::ClassDecl], config: Lint::Config).void }
    def emit_html_method_metrics(out, file, source, declarations, config)
      settings = config.settings_for("metrics/html-method-length")
      severity = settings.severity
      return unless severity
      max = settings["max"] || 50
      declarations.each do |declaration|
        next unless declaration.class?
        component = @project_index&.class_info(declaration.qualified_name)
        next unless component&.component?
        direct_methods(declaration.node).each do |method|
          next unless method.type == "method" && method.child_by_field_name("name")&.text == "html"
          count = method.end_point.row - method.start_point.row + 1
          next unless count > max
          out << diagnostic(file, source, method.start_byte, method.end_byte, "metrics/html-method-length",
            "component '#{component.tag_name}' html method has #{count} lines; maximum is #{max}", severity,
            "Split the markup into typed child components or Ruby helpers.")
        end
      end
    end

    sig { params(out: T::Array[Lint::Diagnostic], file: Lint::SourceFile, source: String, declarations: T::Array[TreeSitter::ClassDecl], config: Lint::Config).void }
    def emit_css_declaration_metrics(out, file, source, declarations, config)
      severity = config.settings_for("style/css-declaration-lines").severity
      return unless severity
      declarations.each do |declaration|
        next unless declaration.class?
        direct_methods(declaration.node).each do |method|
          next unless method.type == "method" && method.child_by_field_name("name")&.text == "css"
          info = TreeSitter::StringExtractor.template_content_info(method)
          next unless info
          content_start = T.cast(info[0], Integer)
          content = source.byteslice(content_start, [T.cast(info[1], Integer) - content_start, 0].max).to_s
          starts = css_content_line_starts(content)
          counts, braces, indentation = css_declaration_layout(content)
          starts.each_index do |line|
            count = T.must(counts[line])
            message = if count > 1
                        "line has #{count} CSS declarations; maximum is 1"
                      elsif count > 0 && braces[line]
                        "CSS declaration shares a line with a block brace"
                      end
            source_start = content_start + T.must(starts[line])
            source_finish = content_start + css_content_line_finish(content, starts, line)
            while source_finish > source_start && [10, 13].include?(source.getbyte(source_finish - 1))
              source_finish -= 1
            end
            if message
              out << diagnostic(file, source, source_start, source_finish, "style/css-declaration-lines", message, severity,
                "Put each CSS declaration and block brace on its own line.")
            end
            if indentation[line]
              out << diagnostic(file, source, source_start, source_finish, "style/css-declaration-lines",
                "closing brace indentation does not match its selector",
                severity, "Align the closing brace with the selector that opened the block.")
            end
          end
        end
      end
    end

    sig { params(content: String).returns(T::Array[Integer]) }
    def css_content_line_starts(content)
      starts = T.let([0], T::Array[Integer])
      index = 0
      while index < content.bytesize
        starts << index + 1 if content.getbyte(index) == 10
        index += 1
      end
      starts
    end

    sig { params(content: String, starts: T::Array[Integer], line: Integer).returns(Integer) }
    def css_content_line_finish(content, starts, line)
      line + 1 < starts.length ? T.must(starts[line + 1]) : content.bytesize
    end

    sig { params(content: String).returns([T::Array[Integer], T::Array[T::Boolean], T::Array[T::Boolean]]) }
    def css_declaration_layout(content)
      starts = css_content_line_starts(content)
      counts = T.let(Array.new(starts.length, 0), T::Array[Integer])
      braces = T.let(Array.new(starts.length, false), T::Array[T::Boolean])
      indentation = T.let(Array.new(starts.length, false), T::Array[T::Boolean])
      blocks = T.let([], T::Array[T.nilable(Integer)])
      block_indents = T.let([], T::Array[String])
      line = 0
      index = 0
      quote = T.let(nil, T.nilable(Integer))
      in_comment = T.let(false, T::Boolean)
      parens = 0
      brackets = 0

      while index < content.bytesize
        byte = T.must(content.getbyte(index))
        if in_comment
          if byte == 42 && index + 1 < content.bytesize && content.getbyte(index + 1) == 47
            in_comment = false
            index += 2
          else
            line += 1 if byte == 10 && line + 1 < counts.length
            index += 1
          end
          next
        end

        if quote
          if byte == 92
            if index + 1 < content.bytesize
              line += 1 if content.getbyte(index + 1) == 10 && line + 1 < counts.length
              index += 2
            else
              index += 1
            end
          elsif byte == quote
            quote = nil
            index += 1
          else
            line += 1 if byte == 10 && line + 1 < counts.length
            index += 1
          end
          next
        end

        if byte == 47 && index + 1 < content.bytesize && content.getbyte(index + 1) == 42
          in_comment = true
          index += 2
          next
        end

        if byte == 35 && index + 1 < content.bytesize && content.getbyte(index + 1) == 123
          css_mark_pending(blocks, line)
          index, line = css_skip_interpolation(content, index + 2, line, counts.length)
          next
        end

        case byte
        when 34, 39
          quote = byte
          index += 1
        when 40
          parens += 1
          css_mark_pending(blocks, line)
          index += 1
        when 41
          parens -= 1 if parens > 0
          css_mark_pending(blocks, line)
          index += 1
        when 91
          brackets += 1
          css_mark_pending(blocks, line)
          index += 1
        when 93
          brackets -= 1 if brackets > 0
          css_mark_pending(blocks, line)
          index += 1
        when 123
          if parens.zero? && brackets.zero?
            braces[line] = true if line < braces.length
            selector_line = blocks.last || line
            block_indents << css_line_indent(content, starts, selector_line)
            css_reset_pending(blocks)
            blocks << nil
          else
            css_mark_pending(blocks, line)
          end
          index += 1
        when 125
          if parens.zero? && brackets.zero?
            braces[line] = true if line < braces.length
            unless blocks.empty?
              expected = block_indents.last
              indentation[line] = true if line < indentation.length && expected && css_line_indent(content, starts, line) != expected
              start_line = blocks.last
              counts[start_line] = T.must(counts[start_line]) + 1 if start_line && start_line < counts.length
              blocks.pop
              block_indents.pop
              css_reset_pending(blocks)
            end
          else
            css_mark_pending(blocks, line)
          end
          index += 1
        when 59
          if parens.zero? && brackets.zero? && !blocks.empty?
            start_line = blocks.last
            if start_line
              counts[start_line] = T.must(counts[start_line]) + 1 if start_line < counts.length
              blocks[-1] = nil
            end
          end
          index += 1
        when 10
          line += 1 if line + 1 < counts.length
          index += 1
        when 9, 13, 32
          index += 1
        else
          css_mark_pending(blocks, line)
          index += 1
        end
      end
      [counts, braces, indentation]
    end

    sig { params(content: String, starts: T::Array[Integer], line: Integer).returns(String) }
    def css_line_indent(content, starts, line)
      start = T.must(starts[line])
      finish = css_content_line_finish(content, starts, line)
      index = start
      while index < finish && [9, 32].include?(content.getbyte(index))
        index += 1
      end
      content.byteslice(start, [index - start, 0].max).to_s
    end

    sig { params(blocks: T::Array[T.nilable(Integer)], line: Integer).void }
    def css_mark_pending(blocks, line)
      blocks[-1] = line if !blocks.empty? && blocks[-1].nil?
    end

    sig { params(blocks: T::Array[T.nilable(Integer)]).void }
    def css_reset_pending(blocks)
      blocks[-1] = nil unless blocks.empty?
    end

    sig { params(content: String, index: Integer, line: Integer, line_count: Integer).returns([Integer, Integer]) }
    def css_skip_interpolation(content, index, line, line_count)
      depth = 1
      quote = T.let(nil, T.nilable(Integer))
      while index < content.bytesize && depth > 0
        byte = T.must(content.getbyte(index))
        if quote
          if byte == 92
            if index + 1 < content.bytesize
              line += 1 if content.getbyte(index + 1) == 10 && line + 1 < line_count
              index += 2
            else
              index += 1
            end
          elsif byte == quote
            quote = nil
            index += 1
          else
            line += 1 if byte == 10 && line + 1 < line_count
            index += 1
          end
          next
        end
        case byte
        when 34, 39
          quote = byte
          index += 1
        when 35
          if index + 1 < content.bytesize && content.getbyte(index + 1) == 123
            depth += 1
            index += 2
          else
            index += 1
          end
        when 123
          depth += 1
          index += 1
        when 125
          depth -= 1
          index += 1
        when 10
          line += 1 if line + 1 < line_count
          index += 1
        else
          index += 1
        end
      end
      [index, line]
    end

    sig { params(out: T::Array[Lint::Diagnostic], file: Lint::SourceFile, source: String, declarations: T::Array[TreeSitter::ClassDecl], config: Lint::Config).void }
    def emit_template_block_metrics(out, file, source, declarations, config)
      severity = config.settings_for("style/template-block-lines").severity
      return unless severity
      declarations.each do |declaration|
        next unless declaration.class?
        component = @project_index&.class_info(declaration.qualified_name)
        next unless component&.component?
        direct_methods(declaration.node).each do |method|
          next unless method.type == "method" && method.child_by_field_name("name")&.text == "html"
          info = TreeSitter::StringExtractor.template_content_info(method)
          next unless info
          content_start = T.cast(info[0], Integer)
          raw_content = source.byteslice(content_start, [T.cast(info[1], Integer) - content_start, 0].max).to_s
          decoded = Lint::TemplateSource.decode(raw_content, single_quoted: T.cast(info[2], T::Boolean))
          lint_template_blocks(out, file, source, decoded, content_start, severity)
        end
      end
    end

    sig { params(out: T::Array[Lint::Diagnostic], file: Lint::SourceFile, source: String, decoded: Lint::DecodedTemplate, content_start: Integer, severity: Lint::Severity).void }
    def lint_template_blocks(out, file, source, decoded, content_start, severity)
      content = decoded.text
      attrs = begin
        TemplateAttributes.scan(content).map { |attribute| [attribute.value_start, attribute.value_end] }
      rescue ArgumentError
        return
      end
      stack = T.let([], T::Array[T::Hash[Symbol, T.untyped]])
      index = 0
      while index < content.bytesize
        if content.byteslice(index, 4) == "<!--"
          index = (content.b.index("-->", index + 4) || content.bytesize - 3) + 3
          next
        end
        unless content.getbyte(index) == 123
          index += 1
          next
        end
        if content.getbyte(index + 1) == 123
          index += 2
          next
        end
        finish = TemplateExpressionParser.matching_brace(content, index)
        unless finish
          index += 1
          next
        end
        block_start = index
        block_finish = finish + 1
        expression = content.byteslice(index + 1, [finish - (index + 1), 0].max).to_s.strip
        index = block_finish
        next if attrs.any? { |range| block_start >= range[0] && block_start < range[1] }
        kind = template_opener(expression)
        if kind
          line, column = source_position(content, block_start)
          block = T.let({ start: block_start, finish: block_finish, column: column, line: line, kind: kind, flagged: false }, T::Hash[Symbol, T.untyped])
          if %w[if unless each].include?(kind) && !template_alone_on_line?(content, block_start, block_finish)
            block[:flagged] = true
            out << template_block_diagnostic(file, source, decoded, content_start, block_start, block_finish, severity,
              "template block shares a line with block content", "Put the opening expression, block body, and closing {end} on separate lines.")
          end
          stack << block
        elsif expression == "else" || expression.start_with?("elsif ")
          block = stack.last
          next unless block && %w[if unless each].include?(block[:kind])
          if !template_alone_on_line?(content, block_start, block_finish)
            out << template_block_diagnostic(file, source, decoded, content_start, block_start, block_finish, severity,
              "template block shares a line with block content", "Put the opening expression, block body, and closing {end} on separate lines.")
          elsif source_position(content, block_start)[1] != block[:column]
            out << template_block_diagnostic(file, source, decoded, content_start, block_start, block_finish, severity,
              "template block marker indentation does not match its opening expression", "Align the block marker with the opening expression.")
          end
        elsif expression == "end"
          block = stack.pop
          next unless block && %w[if unless each].include?(block[:kind]) && !block[:flagged]
          if !template_alone_on_line?(content, block_start, block_finish)
            out << template_block_diagnostic(file, source, decoded, content_start, block_start, block_finish, severity,
              "template block shares a line with block content", "Put the opening expression, block body, and closing {end} on separate lines.")
          elsif source_position(content, block_start)[1] != block[:column]
            out << template_block_diagnostic(file, source, decoded, content_start, block_start, block_finish, severity,
              "template block marker indentation does not match its opening expression", "Align the block marker with the opening expression.")
          end
          issue = template_body_indent(content, block, block_start)
          if issue
            first, last = issue
            out << template_block_diagnostic(file, source, decoded, content_start, first, last, severity,
              "template block body is not indented relative to its marker", "Indent the block body one level deeper than the opening expression.")
          end
        end
      end
    end

    sig { params(expression: String).returns(T.nilable(String)) }
    def template_opener(expression)
      %w[if unless each with].find { |kind| expression.start_with?("#{kind} ") }
    end

    sig { params(content: String, offset: Integer).returns([Integer, Integer]) }
    def source_position(content, offset)
      prefix = content.byteslice(0, [offset, 0].max).to_s
      [prefix.count("\n") + 1, prefix.split("\n", -1).last.to_s.length + 1]
    end

    sig { params(content: String, start: Integer, finish: Integer).returns(T::Boolean) }
    def template_alone_on_line?(content, start, finish)
      line_start = content.b.rindex("\n", [start - 1, 0].max)
      line_start = line_start ? line_start + 1 : 0
      line_finish = content.b.index("\n", finish) || content.bytesize
      content.byteslice(line_start, [start - line_start, 0].max).to_s.strip.empty? && content.byteslice(finish, [line_finish - finish, 0].max).to_s.strip.empty?
    end

    sig { params(content: String, block: T::Hash[Symbol, T.untyped], end_start: Integer).returns(T.nilable([Integer, Integer])) }
    def template_body_indent(content, block, end_start)
      end_line = source_position(content, end_start)[0]
      minimum = block[:column] + 2
      line = block[:line]
      while line < end_line
        line_start = template_line_start(content, line)
        line_end = content.b.index("\n", line_start) || content.bytesize
        text = content.byteslice(line_start, [line_end - line_start, 0].max).to_s
        unless text.strip.empty? || %w[{end} {else}].any? { |marker| text.lstrip.start_with?(marker) } || text.lstrip.start_with?("{elsif ")
          indentation = text[/\A[ \t]*/].to_s.length
          return [line_start + indentation, line_end] if indentation + 1 < minimum
        end
        line += 1
      end
      nil
    end

    sig { params(content: String, line: Integer).returns(Integer) }
    def template_line_start(content, line)
      cursor = 0
      line.times { cursor = (content.b.index("\n", cursor) || content.bytesize) + 1 }
      cursor
    end

    sig { params(file: Lint::SourceFile, source: String, decoded: Lint::DecodedTemplate, content_start: Integer, start: Integer, finish: Integer, severity: Lint::Severity, message: String, suggestion: String).returns(Lint::Diagnostic) }
    def template_block_diagnostic(file, source, decoded, content_start, start, finish, severity, message, suggestion)
      diagnostic(file, source, content_start + decoded.source_offset(start), content_start + decoded.source_offset(finish), "style/template-block-lines", message, severity, suggestion)
    end

    sig { params(out: T::Array[Lint::Diagnostic], file: Lint::SourceFile, source: String, declarations: T::Array[TreeSitter::ClassDecl], config: Lint::Config).void }
    def emit_template_nesting_metrics(out, file, source, declarations, config)
      severity = config.settings_for("style/template-nesting-indent").severity
      return unless severity
      declarations.each do |declaration|
        next unless declaration.class?
        component = @project_index&.class_info(declaration.qualified_name)
        next unless component&.component?
        direct_methods(declaration.node).each do |method|
          next unless method.type == "method" && method.child_by_field_name("name")&.text == "html"
          info = TreeSitter::StringExtractor.template_content_info(method)
          next unless info
          content_start = T.cast(info[0], Integer)
          raw_content = source.byteslice(content_start, [T.cast(info[1], Integer) - content_start, 0].max).to_s
          decoded = Lint::TemplateSource.decode(raw_content, single_quoted: T.cast(info[2], T::Boolean))
          emit_nested_block_indentation(out, file, source, decoded, content_start, severity)
        end
      end
    end

    sig { params(out: T::Array[Lint::Diagnostic], file: Lint::SourceFile, source: String, decoded: Lint::DecodedTemplate, content_start: Integer, severity: Lint::Severity).void }
    def emit_nested_block_indentation(out, file, source, decoded, content_start, severity)
      content = decoded.text
      elements = Lint::TemplateElements.scan(content).elements
      attributes = begin
        TemplateAttributes.scan(content).map { |attribute| [attribute.value_start, attribute.value_end] }
      rescue ArgumentError
        return
      end
      blocks = T.let([], T::Array[T::Hash[Symbol, T.untyped]])
      stack = T.let([], T::Array[T::Hash[Symbol, T.untyped]])
      cursor = 0
      while cursor < content.bytesize
        if content.byteslice(cursor, 4) == "<!--"
          cursor = (content.b.index("-->", cursor + 4) || content.bytesize - 3) + 3
          next
        end
        unless content.getbyte(cursor) == 123
          cursor += 1
          next
        end
        if content.getbyte(cursor + 1) == 123
          cursor += 2
          next
        end
        close = TemplateExpressionParser.matching_brace(content, cursor)
        unless close
          cursor += 1
          next
        end
        start = cursor
        finish = close + 1
        expression = content.byteslice(cursor + 1, [close - (cursor + 1), 0].max).to_s.strip
        cursor = finish
        next if attributes.any? { |range| start >= range[0] && start < range[1] }
        kind = template_opener(expression)
        if kind
          block = T.let({ start: start, finish: finish, end_start: nil, kind: kind }, T::Hash[Symbol, T.untyped])
          blocks << block
          stack << block
        elsif expression == "end"
          if block = stack.pop
            block[:end_start] = start
          end
        end
      end
      blocks.each do |block|
        start = T.cast(block[:start], Integer)
        finish = T.cast(block[:finish], Integer)
        next unless template_line_leading?(content, start)
        ending = T.cast(block[:end_start], T.nilable(Integer))
        next unless ending
        parent = nearest_template_parent(content, start, blocks, elements)
        next unless parent
        parent_column = template_indent_column(content, parent[1])
        child_column = source_position(content, start)[1]
        next if child_column >= parent_column + 2
        out << diagnostic(file, source, content_start + decoded.source_offset(start), content_start + decoded.source_offset(finish),
          "style/template-nesting-indent", "template block marker is not indented relative to its parent",
          severity, "Indent the block marker one level deeper than its parent.")
      end

      elements.each do |element|
        next unless template_line_leading?(content, element.start)
        parent = element.parent
        next unless parent
        child_column = source_position(content, element.start)[1]
        parent_column = template_indent_column(content, parent.start)
        next if child_column >= parent_column + 2
        first = content_start + decoded.source_offset(element.start)
        last = content_start + decoded.source_offset(element.finish)
        out << diagnostic(file, source, first, last, "style/template-nesting-indent",
          "child element is not indented relative to its parent element", severity,
          "Indent <#{element.tag}> one level deeper than its parent.")
      end
    end

    sig { params(content: String, offset: Integer, blocks: T::Array[T::Hash[Symbol, T.untyped]], elements: T::Array[Lint::TemplateElements::Element]).returns(T.nilable([Integer, Integer])) }
    def nearest_template_parent(content, offset, blocks, elements)
      candidates = T.let([], T::Array[[Integer, Integer]])
      blocks.each do |candidate|
        parent_start = T.cast(candidate[:start], Integer)
        parent_finish = T.cast(candidate[:finish], Integer)
        parent_end = T.cast(candidate[:end_start], T.nilable(Integer))
        next unless parent_start < offset && parent_finish < offset && parent_end && offset < parent_end
        candidates << [parent_end - parent_finish, parent_start]
      end
      elements.each do |candidate|
        body_start = candidate.finish
        body_end = candidate.close_start || candidate.end_byte || content.bytesize
        next unless offset > body_start && offset < body_end
        candidates << [body_end - body_start, candidate.start]
      end
      candidates.min_by(&:first)
    end

    sig { params(content: String, offset: Integer).returns(Integer) }
    def template_indent_column(content, offset)
      line_start = content.b.rindex("\n", [offset - 1, 0].max)
      line_start = line_start ? line_start + 1 : 0
      prefix = content.byteslice(line_start, [offset - line_start, 0].max).to_s
      prefix[/\A[ \t]*/].to_s.length + 1
    end

    sig { params(content: String, offset: Integer).returns(T::Boolean) }
    def template_line_leading?(content, offset)
      line_start = content.b.rindex("\n", [offset - 1, 0].max)
      line_start = line_start ? line_start + 1 : 0
      content.byteslice(line_start, [offset - line_start, 0].max).to_s.each_char.all? { |char| char == " " || char == "\t" }
    end

    sig { params(out: T::Array[Lint::Diagnostic], file: Lint::SourceFile, source: String, declarations: T::Array[TreeSitter::ClassDecl], config: Lint::Config).void }
    def emit_component_method_metrics(out, file, source, declarations, config)
      settings = config.settings_for("metrics/component-methods")
      severity = settings.severity
      return unless severity
      max = settings["max"] || 40
      declarations.each do |declaration|
        next unless declaration.class?
        info = @project_index&.class_info(declaration.qualified_name)
        next unless info&.component?
        location = info.target_location
        next unless location && location[0].file.absolute_path == file.absolute_path && location[1].start_byte == declaration.start_byte
        count = info.method_names.length
        next unless count > max
        target = location[1]
        out << diagnostic(file, source, target.start_byte, target.end_byte,
          "metrics/component-methods", "component '#{info.tag_name}' has #{count} instance methods; maximum is #{max}",
          severity, "Separate responsibilities into typed children or Ruby helpers.")
      end
    end

    sig { params(out: T::Array[Lint::Diagnostic], file: Lint::SourceFile, source: String, declarations: T::Array[TreeSitter::ClassDecl], config: Lint::Config).void }
    def emit_class_variable_metrics(out, file, source, declarations, config)
      settings = config.settings_for("metrics/class-variables")
      severity = settings.severity
      return unless severity
      max = settings["max"] || 10
      declarations.each do |declaration|
        next unless declaration.class?
        info = @project_index&.class_info(declaration.qualified_name)
        next unless info&.component?
        location = info.target_location
        next unless location && location[0].file.absolute_path == file.absolute_path && location[1].start_byte == declaration.start_byte
        names = Set.new
        props = info.props.map(&:name).to_set
        info.declarations.each do |_unit, class_declaration|
          collect_state_variables(class_declaration.node.child_by_field_name("body"), names, props)
        end
        next unless names.length > max
        target = location[1]
        out << diagnostic(file, source, target.start_byte, target.end_byte,
          "metrics/class-variables", "component '#{info.tag_name}' declares #{names.length} class variables; maximum is #{max}",
          severity, "Group related state into a plain Ruby object or typed child components.")
      end
    end

    sig { params(node: T.nilable(TreeSitter::Node), names: T::Set[String], props: T::Set[String]).void }
    def collect_state_variables(node, names, props)
      return unless node
      if node.type == "method"
        method_name = node.child_by_field_name("name")&.text
        if %w[initialize mounted unmounted].include?(method_name)
          collect_lifecycle_assignments(node.child_by_field_name("body"), names, props)
        end
        return
      end
      return if %w[singleton_method singleton_class class module].include?(node.type)
      if node.type == "instance_variable"
        add_state_variable(node, names, props)
      end
      node.each_named_child { |child| collect_state_variables(child, names, props) }
    end

    sig { params(node: T.nilable(TreeSitter::Node), names: T::Set[String], props: T::Set[String]).void }
    def collect_lifecycle_assignments(node, names, props)
      return unless node
      return if %w[method singleton_method singleton_class class module].include?(node.type)
      if %w[assignment operator_assignment multiple_assignment].include?(node.type)
        left = node.child_by_field_name("left")
        collect_assignment_variables(left, names, props) if left
      end
      node.each_named_child { |child| collect_lifecycle_assignments(child, names, props) }
    end

    sig { params(node: TreeSitter::Node, names: T::Set[String], props: T::Set[String]).void }
    def collect_assignment_variables(node, names, props)
      if node.type == "instance_variable"
        add_state_variable(node, names, props)
      elsif %w[left_assignment_list destructured_left_assignment rest_assignment].include?(node.type)
        node.each_named_child { |child| collect_assignment_variables(child, names, props) }
      end
    end

    sig { params(node: TreeSitter::Node, names: T::Set[String], props: T::Set[String]).void }
    def add_state_variable(node, names, props)
      name = node.text.delete_prefix("@")
      names << name unless name == "tag_name" || props.include?(name)
    end

    sig { params(out: T::Array[Lint::Diagnostic], file: Lint::SourceFile, source: String, declarations: T::Array[TreeSitter::ClassDecl], config: Lint::Config).void }
    def emit_prop_write_metrics(out, file, source, declarations, config)
      severity = config.settings_for("components/prop-write").severity
      return unless severity
      mutators = %w[<< []= append capitalize! chomp! chop! clear collect! compact! compare_by_identity concat default= delete delete! delete_at delete_if downcase! encode! fill filter! flatten! force_encoding gsub! insert keep_if lstrip! map! merge! next! pop prepend push rehash reject! replace reverse! rotate! rstrip! scrub! select! shift shuffle! slice! sort! sort_by! squeeze! store strip! sub! succ! swapcase! transform_keys! transform_values! tr! tr_s! unicode_normalize! unshift upcase! update]
      declarations.each do |declaration|
        next unless declaration.class?
        info = @project_index&.class_info(declaration.qualified_name)
        next unless info&.component?
        props = info.props.map(&:name).to_set
        next if props.empty?
        direct_methods(declaration.node).each do |method|
          next unless method.type == "method"
          method_name = method.child_by_field_name("name")&.text || "method"
          body = method.child_by_field_name("body")
          collect_prop_writes(body, method_name, props, mutators) { |node, prop|
            suggestion = if method_name == "initialize"
                           "move derived state to a separate ivar; constructor assignments to '@#{prop}' are overwritten when the declared prop is installed"
                         else
                           "keep '@#{prop}' read-only and store edits in a separate ivar, or emit a child event so the parent changes the input"
                         end
            out << diagnostic(file, source, node.start_byte, node.end_byte, "components/prop-write",
              "declared prop '@#{prop}' is written in '#{method_name}'; declared props are read-only input snapshots",
              severity, suggestion)
          }
        end
        html_method = direct_methods(declaration.node).find { |method| method.type == "method" && method.child_by_field_name("name")&.text == "html" }
        next unless html_method
        info = TreeSitter::StringExtractor.template_content_info(html_method)
        next unless info
        content_start = T.cast(info[0], Integer)
        raw_content = source.byteslice(content_start, [T.cast(info[1], Integer) - content_start, 0].max).to_s
        decoded = Lint::TemplateSource.decode(raw_content, single_quoted: T.cast(info[2], T::Boolean))
        content = decoded.text
        attributes = begin
          TemplateAttributes.scan(content)
        rescue ArgumentError
          []
        end
        attributes.each do |attribute|
          name = attribute.name.downcase
          next unless %w[bind:value bind:checked].include?(name)
          value = attribute.value(content).strip
          match = /\A\{?@([a-zA-Z_][a-zA-Z0-9_]*)\}?\z/.match(value)
          prop = match && T.must(match[1])
          next unless prop && props.include?(prop)
          out << diagnostic(file, source, content_start + decoded.source_offset(attribute.start), content_start + decoded.source_offset(attribute.finish),
            "components/prop-write", "two-way binding '#{name}' writes declared prop '@#{prop}'; declared props are read-only input snapshots",
            severity, "bind a separate local state ivar instead of '@#{prop}', or emit a child event so the parent changes the input")
        end
      end
    end

    sig { params(node: T.nilable(TreeSitter::Node), method_name: String, props: T::Set[String], mutators: T::Array[String], block: T.proc.params(node: TreeSitter::Node, prop: String).void).void }
    def collect_prop_writes(node, method_name, props, mutators, &block)
      return unless node
      return if %w[method singleton_method singleton_class class module].include?(node.type)
      if %w[assignment operator_assignment multiple_assignment].include?(node.type)
        left = node.child_by_field_name("left")
        prop_write_targets(left, props).each { |target, prop| block.call(target, prop) } if left
      elsif node.type == "binary"
        left = node.child_by_field_name("left")
        operator = node.child(1)
        if left && operator.text == "<<" && (prop = prop_base_name(left, props))
          block.call(node, prop)
        end
      elsif node.type == "call"
        receiver = node.child_by_field_name("receiver")
        method = node.child_by_field_name("method")
        if receiver && method && receiver.type == "instance_variable" && props.include?(receiver.text.delete_prefix("@")) && mutators.include?(method.text)
          block.call(node, receiver.text.delete_prefix("@"))
        end
      end
      node.each_named_child { |child| collect_prop_writes(child, method_name, props, mutators, &block) }
    end

    sig { params(node: T.nilable(TreeSitter::Node), props: T::Set[String]).returns(T::Array[[TreeSitter::Node, String]]) }
    def prop_write_targets(node, props)
      return [] unless node
      if (prop = prop_base_name(node, props))
        [[node, prop]]
      elsif %w[left_assignment_list destructured_left_assignment rest_assignment].include?(node.type)
        node.named_child_count.times.flat_map { |index| prop_write_targets(node.named_child(index), props) }
      else
        []
      end
    end

    sig { params(node: TreeSitter::Node, props: T::Set[String]).returns(T.nilable(String)) }
    def prop_base_name(node, props)
      if node.type == "instance_variable"
        name = node.text.delete_prefix("@")
        props.include?(name) ? name : nil
      elsif node.type == "element_reference" && node.named_child_count.positive?
        prop_base_name(node.named_child(0), props)
      end
    end

    sig { params(files: T::Array[Lint::SourceFile], config: Lint::Config).returns(T::Array[Lint::Diagnostic]) }
    def package_file_diagnostics(files, config)
      settings = config.settings_for("structure/package-files")
      severity = settings.severity
      return [] unless severity
      max = settings["max"] || 10
      results = T.let([], T::Array[Lint::Diagnostic])
      files.group_by { |item| File.dirname(item.relative_path).tr("\\", "/") }.each do |package, package_files|
        next unless package_files.length > max
        ordered = package_files.sort_by(&:relative_path)
        selected = T.must(ordered.first)
        declarations = T.let([], T::Array[TreeSitter::ClassDecl])
        ordered.each do |item|
          source = File.read(item.absolute_path)
          parser = TreeSitter::RubyParser.new
          tree = parser.parse(source)
          declarations = TreeSitter::ClassExtractor.extract_class_decls(tree.root_node)
          if declarations.any?
            selected = item
            break
          end
        ensure
          tree&.close
          parser&.close
        end
        source = File.read(selected.absolute_path)
        parser = TreeSitter::RubyParser.new
        tree = parser.parse(source)
        declaration = TreeSitter::ClassExtractor.extract_class_decls(tree.root_node).first
        start = declaration ? declaration.start_byte : 0
        finish = declaration ? declaration.end_byte : (source.b.index("\n") || source.bytesize)
        results << diagnostic(selected, source, start, finish, "structure/package-files",
          "package '#{package}' has #{package_files.length} Ruby files; maximum is #{max}", severity,
          "Split the package into subdirectories with at most #{max} Ruby files each.")
      ensure
        tree&.close
        parser&.close
      end
      results
    end

    sig { params(out: T::Array[Lint::Diagnostic], file: Lint::SourceFile, source: String, methods: T::Array[TreeSitter::Node], config: Lint::Config).void }
    def emit_nesting_metrics(out, file, source, methods, config)
      settings = config.settings_for("metrics/nesting-depth")
      severity = settings.severity
      return unless severity
      max = settings["max"] || 4
      methods.each do |method|
        body = method.child_by_field_name("body")
        next unless body
        finding = first_depth_finding(body, 0, max)
        next unless finding
        node = finding.first
        depth = finding.last
        out << diagnostic(file, source, node.start_byte, node.end_byte, "metrics/nesting-depth",
          "nesting depth #{depth} exceeds maximum of #{max}", severity,
          "Extract a helper or use guard clauses to reduce nesting.")
      end
    end

    sig { params(node: TreeSitter::Node, depth: Integer, max: Integer).returns(T.nilable([TreeSitter::Node, Integer])) }
    def first_depth_finding(node, depth, max)
      literal_types = %w[string chained_string string_array symbol_array bare_string bare_symbol regex subshell character heredoc_body delimited_symbol]
      return nil if literal_types.include?(node.type)
      counted = %w[if unless case case_match while until for rescue rescue_modifier if_modifier unless_modifier while_modifier until_modifier conditional block do_block]
      next_depth = counted.include?(node.type) ? depth + 1 : depth
      return [node, next_depth] if next_depth > max
      node.each_named_child do |child|
        finding = first_depth_finding(child, next_depth, max)
        return finding if finding
      end
      nil
    end

    sig { params(node: TreeSitter::Node).returns(T::Array[TreeSitter::Node]) }
    def direct_methods(node)
      results = []
      body = node.child_by_field_name("body")
      return results unless body
      gather_direct_methods(body, results)
      results
    end

    sig { params(node: TreeSitter::Node, results: T::Array[TreeSitter::Node]).void }
    def gather_direct_methods(node, results)
      node.each_named_child do |child|
        next if %w[class module singleton_class].include?(child.type)
        if %w[method singleton_method].include?(child.type)
          results << child
        else
          gather_direct_methods(child, results)
        end
      end
    end

    sig { params(file: Lint::SourceFile, source: String, start_byte: Integer, end_byte: Integer, rule: String, message: String, severity: Lint::Severity, suggestion: T.nilable(String)).returns(Lint::Diagnostic) }
    def diagnostic(file, source, start_byte, end_byte, rule, message, severity, suggestion = nil)
      start_line, start_column = position(source, start_byte)
      end_line, end_column = position(source, end_byte)
      Lint::Diagnostic.new(path: file.relative_path, start_line: start_line, start_column: start_column,
        end_line: end_line, end_column: end_column, start_byte: start_byte, end_byte: end_byte,
        severity: severity, rule: rule, message: message, suggestion: suggestion)
    end

    sig { params(source: String, offset: Integer).returns([Integer, Integer]) }
    def position(source, offset)
      prefix = source.byteslice(0, [offset, 0].max).to_s
      [prefix.count("\n") + 1, prefix.split("\n", -1).last.to_s.length + 1]
    end

    sig { params(source: String, row: Integer).returns(Integer) }
    def line_start(source, row)
      return 0 if row.zero?
      position = 0
      (row).times do
        position = (source.b.index("\n", position) || source.bytesize - 1) + 1
      end
      position
    end

    sig { params(source: String, row: Integer).returns(Integer) }
    def line_finish(source, row)
      start = line_start(source, row)
      finish = source.b.index("\n", start) || source.bytesize
      finish -= 1 if finish > start && source.getbyte(finish - 1) == 13
      finish
    end
  end
end
