# typed: strict

require "sorbet-runtime"
require_relative "../../tree-sitter/ruby_parser"
require_relative "../../tree-sitter/class_extractor"
require_relative "../../tree-sitter/property_extractor"
require_relative "../../tree-sitter/string_extractor"
require_relative "../../html/template_attributes"
require_relative "../diagnostic"
require_relative "../project_index"
require_relative "../template_source"

module Mochi
  module Lint
    module Rules
      module EventPayloads
        extend T::Sig
        RULE = T.let("correctness/event-payload", String)

        class Component
          extend T::Sig
          sig { returns(String) }; attr_reader :tag, :name, :path
          sig { returns(T::Array[TreeSitter::EventDeclaration]) }; attr_reader :events
          sig { params(tag: String, name: String, path: String, events: T::Array[TreeSitter::EventDeclaration]).void }
          def initialize(tag, name, path, events)
            @tag = T.let(tag, String)
            @name = T.let(name, String)
            @path = T.let(path, String)
            @events = T.let(events, T::Array[TreeSitter::EventDeclaration])
          end
        end

        class PayloadField
          extend T::Sig
          sig { returns(TreeSitter::Node) }; attr_reader :key, :value
          sig { params(key: TreeSitter::Node, value: TreeSitter::Node).void }
          def initialize(key, value)
            @key = T.let(key, TreeSitter::Node)
            @value = T.let(value, TreeSitter::Node)
          end
        end

        sig { params(files: T::Array[SourceFile], config: Config, project_index: T.nilable(ProjectIndex)).returns(T::Array[Diagnostic]) }
        def self.diagnostics(files, config, project_index = nil)
          severity = config.settings_for(RULE).severity
          return [] unless severity
          components = T.let({}, T::Hash[String, Component])
          sources = T.let({}, T::Hash[String, String])
          files.each { |file| sources[file.absolute_path] = File.read(file.absolute_path) }
          if project_index
            project_index.classes.each_value do |info|
              next unless info.component? && !info.events.empty?
              tag = T.must(info.tag_name)
              components[tag] ||= Component.new(tag, info.qualified_name, info.path, info.events)
            end
          else
            files.each do |file|
              source = T.must(sources[file.absolute_path])
              parser = TreeSitter::RubyParser.new
              tree = parser.parse(source)
              TreeSitter::ClassExtractor.extract_class_decls(tree.root_node).each do |decl|
                next unless decl.class? && decl.component? && decl.tag_name
                events = TreeSitter::PropertyExtractor.extract_events_from_class(decl.node, file.relative_path)
                next if events.empty?
                components[T.must(decl.tag_name)] ||= Component.new(T.must(decl.tag_name), decl.qualified_name, file.relative_path, events)
              end
            ensure
              tree&.close
              parser&.close
            end
          end

          output = T.let([], T::Array[Diagnostic])
          files.each do |file|
            source = T.must(sources[file.absolute_path])
            parser = TreeSitter::RubyParser.new
            tree = parser.parse(source)
            TreeSitter::ClassExtractor.extract_class_decls(tree.root_node).each do |decl|
              next unless decl.class? && decl.component?
              project_class = project_index&.class_info(decl.qualified_name)
              events = project_class ? project_class.events : TreeSitter::PropertyExtractor.extract_events_from_class(decl.node, file.relative_path)
              unless events.empty?
                event_map = events.to_h { |event| [event.name, event] }
                direct_methods(decl.node).each do |method|
                  next if method.type == "singleton_method"
                  body = method.child_by_field_name("body")
                  walk_emits(body, decl.qualified_name, file.relative_path, event_map, file, source, severity, output) if body
                end
              end

              html = direct_html(decl.node)
              next unless html
              info = TreeSitter::StringExtractor.template_content_info(html)
              next unless info
              template_start = T.cast(info[0], Integer)
              raw_template = source.byteslice(template_start, [T.cast(info[1], Integer) - template_start, 0].max).to_s
              decoded = TemplateSource.decode(raw_template, single_quoted: T.cast(info[2], T::Boolean))
              template = decoded.text
              attributes = begin
                TemplateAttributes.scan(template)
              rescue ArgumentError
                []
              end
              attributes.each do |attribute|
                name = attribute.name.downcase
                next unless name.start_with?("on:")
                event_name = name[3..].to_s.split(".", 2).first.to_s
                next if event_name.empty?
                child = components[attribute.tag.downcase]
                next unless child && !child.events.empty? && child.events.none? { |event| event.name == event_name }
                declared = child.events.map(&:name).join(", ")
                output << diagnostic(file, source, template_start + decoded.source_offset(attribute.start), template_start + decoded.source_offset(attribute.start + attribute.name.bytesize), severity,
                  "child event '#{event_name}' is not declared on <#{attribute.tag.downcase}>; declared events: #{declared} (#{child.path.empty? ? "component declaration" : child.path})",
                  "declare event :#{event_name} on '#{child.name}' or bind one of the declared events")
              end
            end
          ensure
            tree&.close
            parser&.close
          end
          Diagnostics.sort(output)
        end

        sig { params(node: T.nilable(TreeSitter::Node), owner: String, path: String, events: T::Hash[String, TreeSitter::EventDeclaration], file: SourceFile, source: String, severity: Severity, output: T::Array[Diagnostic]).void }
        def self.walk_emits(node, owner, path, events, file, source, severity, output)
          return unless node
          return if %w[method singleton_method singleton_class class module].include?(node.type)
          if %w[call command].include?(node.type)
            receiver = node.child_by_field_name("receiver")
            method_node = node.child_by_field_name(node.type == "command" ? "name" : "method")
            if method_node&.text == "emit" && (!receiver || receiver.text == "self")
              check_emit(node, owner, path, events, file, source, severity, output)
            end
          end
          node.each_named_child { |child| walk_emits(child, owner, path, events, file, source, severity, output) }
        end

        sig { params(call: TreeSitter::Node, owner: String, path: String, events: T::Hash[String, TreeSitter::EventDeclaration], file: SourceFile, source: String, severity: Severity, output: T::Array[Diagnostic]).void }
        def self.check_emit(call, owner, path, events, file, source, severity, output)
          arguments = children(call.child_by_field_name("arguments"))
          return if arguments.empty?
          event_node = T.must(arguments.first)
          event_name = literal_name(event_node, source)
          return unless event_name
          event = events[event_name]
          unless event
            declared = events.keys.join(", ")
            output << diagnostic(file, source, event_node.start_byte, event_node.end_byte, severity,
              "event '#{event_name}' is not declared by '#{owner}' (declared events: #{declared})",
              "declare event :#{event_name} on '#{owner}' or correct the emitted event name")
            return
          end
          payload = payload_entries(arguments.drop(1), source)
          return unless payload
          entries, dynamic = payload
          unless dynamic
            event.payload.each do |field|
              next if entries.key?(field.name)
              output << diagnostic(file, source, event_node.start_byte, event_node.end_byte, severity,
                "event '#{event_name}' payload is missing field '#{field.name}' (#{field.type_name}, declared at #{declaration_location(path, event)})",
                "pass #{field.name}: <#{field.type_name}> to emit :#{event_name} or correct the event declaration")
            end
          end
          field_map = event.payload.to_h { |field| [field.name, field] }
          entries.each do |name, entry|
            field = field_map[name]
            unless field
              output << diagnostic(file, source, entry.key.start_byte, entry.key.end_byte, severity,
                "event '#{event_name}' payload field '#{name}' is not declared (declared at #{declaration_location(path, event)})",
                "remove payload field '#{name}' or declare it on event :#{event_name}")
              next
            end
            next if dynamic
            check_value(file, source, severity, output, event_name, path, event, field, entry)
          end
        end

        sig { params(arguments: T::Array[TreeSitter::Node], source: String).returns(T.nilable([T::Hash[String, PayloadField], T::Boolean])) }
        def self.payload_entries(arguments, source)
          entries = T.let({}, T::Hash[String, PayloadField])
          return [entries, false] if arguments.empty?
          if arguments.length == 1
            node = unwrap(T.must(arguments.first))
            return [entries, collect_hash(node, entries, source)] if node.type == "hash"
          end
          return nil unless arguments.all? { |argument| %w[pair hash_splat_argument].include?(argument.type) }
          dynamic = T.let(false, T::Boolean)
          arguments.each do |argument|
            if argument.type == "pair"
              dynamic = true unless add_pair(argument, entries, source)
            else
              dynamic = true
            end
          end
          [entries, dynamic]
        end

        sig { params(node: TreeSitter::Node, entries: T::Hash[String, PayloadField], source: String).returns(T::Boolean) }
        def self.collect_hash(node, entries, source)
          dynamic = T.let(false, T::Boolean)
          node.each_named_child do |child|
            if child.type == "pair"
              dynamic = true unless add_pair(child, entries, source)
            else
              dynamic = true
            end
          end
          dynamic
        end

        sig { params(node: TreeSitter::Node, entries: T::Hash[String, PayloadField], source: String).returns(T::Boolean) }
        def self.add_pair(node, entries, source)
          key = node.child_by_field_name("key") || (node.named_child_count.positive? ? node.named_child(0) : nil)
          value = node.child_by_field_name("value") || (node.named_child_count > 1 ? node.named_child(1) : nil)
          return false unless key && value
          name = literal_name(key, source)
          return false unless name
          entries[name] = PayloadField.new(key, value)
          true
        end

        sig { params(node: TreeSitter::Node, source: String).returns(T.nilable(String)) }
        def self.literal_name(node, source)
          case node.type
          when "simple_symbol" then node.text.delete_prefix(":")
          when "hash_key_symbol" then node.text
          when "delimited_symbol", "string"
            return nil if interpolated?(node)
            range = TreeSitter::StringExtractor.string_content_range(node)
            return nil unless range
            start_b = T.must(range[0])
            end_b = T.must(range[1])
            value = source.byteslice(start_b, [end_b - start_b, 0].max).to_s
            value.include?("\\") ? nil : value
          end
        end

        sig { params(file: SourceFile, source: String, severity: Severity, output: T::Array[Diagnostic], event_name: String, path: String, event: TreeSitter::EventDeclaration, field: TreeSitter::EventPayloadField, entry: PayloadField).void }
        def self.check_value(file, source, severity, output, event_name, path, event, field, entry)
          kind = literal_kind(entry.value, source)
          return unless kind
          return if field.type == "string" && kind == "Symbol"
          matches = case field.type
                    when "string" then kind == "String"
                    when "integer" then kind == "Integer"
                    when "float" then %w[Float Integer].include?(kind)
                    when "boolean" then kind == "Boolean"
                    when "array" then kind == "Array"
                    when "hash" then kind == "Hash"
                    else false
                    end
          unless matches
            output << diagnostic(file, source, entry.value.start_byte, entry.value.end_byte, severity,
              "event '#{event_name}' payload field '#{field.name}' expects #{field.type_name}, got #{kind} literal #{entry.value.text.inspect} (declared at #{declaration_location(path, event)})",
              "pass a #{field.type_name} value for '#{field.name}'")
            return
          end
          return unless field.type == "integer"
          value = integer_value(entry.value)
          return unless value
          return if value >= T.cast(-(2**63), Integer) && value <= T.cast(2**63 - 1, Integer)
          output << diagnostic(file, source, entry.value.start_byte, entry.value.end_byte, severity,
            "event '#{event_name}' payload field '#{field.name}' Integer is outside the signed 64-bit range (declared at #{declaration_location(path, event)})",
            "use an Integer value between -9223372036854775808 and 9223372036854775807")
        end

        sig { params(node: TreeSitter::Node, source: String).returns(T.nilable(String)) }
        def self.literal_kind(node, source)
          node = unwrap(node)
          case node.type
          when "string" then "String"
          when "integer" then "Integer"
          when "float" then "Float"
          when "true", "false" then "Boolean"
          when "array" then "Array"
          when "hash" then "Hash"
          when "nil" then "nil"
          when "simple_symbol", "delimited_symbol", "symbol" then "Symbol"
          when "regex" then "Regexp"
          when "unary"
            operand = node.child_by_field_name("operand")
            kind = operand && literal_kind(operand, source)
            op = source.byteslice(node.start_byte, [T.must(operand).start_byte - node.start_byte, 0].max).to_s.strip
            kind if %w[Integer Float].include?(kind) && %w[+ -].include?(op)
          end
        end

        sig { params(node: TreeSitter::Node).returns(T.nilable(Integer)) }
        def self.integer_value(node)
          node = unwrap(node)
          case node.type
          when "integer"
            text = node.text.delete("_")
            Integer(text, 0) rescue nil
          when "unary"
            operand = node.child_by_field_name("operand")
            return nil unless operand
            value = integer_value(operand)
            return nil unless value
            source_prefix = node.text.byteslice(0, [operand.start_byte - node.start_byte, 0].max).to_s.strip
            source_prefix == "-" ? -value : source_prefix == "+" ? value : nil
          end
        end

        sig { params(node: TreeSitter::Node).returns(TreeSitter::Node) }
        def self.unwrap(node)
          while node.type == "parenthesized_statements" && node.named_child_count == 1
            node = node.named_child(0)
          end
          node
        end

        sig { params(node: TreeSitter::Node).returns(T::Boolean) }
        def self.interpolated?(node)
          found = T.let(false, T::Boolean)
          node.each_named_child { |child| found = true if child.type == "interpolation" }
          found
        end

        sig { params(node: T.nilable(TreeSitter::Node)).returns(T::Array[TreeSitter::Node]) }
        def self.children(node)
          result = T.let([], T::Array[TreeSitter::Node])
          node&.each_named_child { |child| result << child }
          result
        end

        sig { params(node: TreeSitter::Node).returns(T::Array[TreeSitter::Node]) }
        def self.direct_methods(node)
          body = node.child_by_field_name("body")
          return [] unless body
          result = T.let([], T::Array[TreeSitter::Node])
          gather_methods(body, result)
          result
        end

        sig { params(node: TreeSitter::Node, result: T::Array[TreeSitter::Node]).void }
        def self.gather_methods(node, result)
          node.each_named_child do |child|
            next if %w[class module singleton_class].include?(child.type)
            if %w[method singleton_method].include?(child.type)
              result << child
            else
              gather_methods(child, result)
            end
          end
        end

        sig { params(node: TreeSitter::Node).returns(T.nilable(TreeSitter::Node)) }
        def self.direct_html(node)
          direct_methods(node).find { |method| method.type == "method" && method.child_by_field_name("name")&.text == "html" }
        end

        sig { params(path: String, event: TreeSitter::EventDeclaration).returns(String) }
        def self.declaration_location(path, event) = path.empty? ? "line #{event.line}" : "#{path}:#{event.line}"

        sig { params(file: SourceFile, source: String, first: Integer, last: Integer, severity: Severity, message: String, suggestion: String).returns(Diagnostic) }
        def self.diagnostic(file, source, first, last, severity, message, suggestion)
          start_line, start_column = position(source, first)
          end_line, end_column = position(source, last)
          Diagnostic.new(path: file.relative_path, start_line: start_line, start_column: start_column, end_line: end_line, end_column: end_column, start_byte: first, end_byte: last, severity: severity, rule: RULE, message: message, suggestion: suggestion)
        end

        sig { params(source: String, offset: Integer).returns([Integer, Integer]) }
        def self.position(source, offset)
          prefix = source.byteslice(0, [offset, 0].max).to_s
          [prefix.count("\n") + 1, prefix.split("\n", -1).last.to_s.length + 1]
        end
      end
    end
  end
end
