# typed: strict

require "set"
require "sorbet-runtime"
require_relative "../tree-sitter/ruby_parser"
require_relative "../tree-sitter/class_extractor"
require_relative "../tree-sitter/string_extractor"
require_relative "../html/template_expression"
require_relative "template_elements"
require_relative "diagnostic"
require_relative "rule_registry"
require_relative "project_index"
require_relative "template_source"

module Mochi
  module Lint
    module Suppressions
      extend T::Sig
      PREFIX = T.let("mochi-lint:", String)
      UNSUPPRESSIBLE = T.let(Set.new([SYNTAX_RULE, ANALYSIS_RULE, SUPPRESSION_RULE]).freeze, T::Set[String])
      RUBY_CONSTRUCTS = T.let(Set.new(%w[alias array assignment begin binary block break call case case_match chained_string character class command constant do_block element_reference elsif ensure false float for hash heredoc_beginning heredoc_body if if_modifier instance_variable integer lambda method module next nil operator_assignment range regex rescue rescue_modifier return scope_resolution simple_symbol singleton_method string string_array super symbol_array true unary undef unless unless_modifier until until_modifier when while while_modifier yield]).freeze, T::Set[String])

      class Comment
        extend T::Sig
        sig { returns(Integer) }; attr_reader :start_byte, :end_byte
        sig { returns(String) }; attr_reader :content
        sig { params(start_byte: Integer, end_byte: Integer, content: String).void }
        def initialize(start_byte, end_byte, content)
          @start_byte = T.let(start_byte, Integer)
          @end_byte = T.let(end_byte, Integer)
          @content = T.let(content, String)
        end
      end

      class Target
        extend T::Sig
        sig { returns(Integer) }; attr_reader :start, :finish
        sig { params(start: Integer, finish: Integer).void }
        def initialize(start, finish)
          @start = T.let(start, Integer)
          @finish = T.let(finish, Integer)
        end
      end

      class Directive
        extend T::Sig
        sig { returns(String) }; attr_reader :rule, :path
        sig { returns(Integer) }; attr_reader :start_byte, :end_byte, :scope_start, :scope_end
        sig { returns(T.nilable(String)) }; attr_accessor :invalid
        sig { returns(T::Boolean) }; attr_accessor :used
        sig { params(rule: String, path: String, start_byte: Integer, end_byte: Integer, scope_start: Integer, scope_end: Integer).void }
        def initialize(rule, path, start_byte, end_byte, scope_start, scope_end)
          @rule = T.let(rule, String)
          @path = T.let(path, String)
          @start_byte = T.let(start_byte, Integer)
          @end_byte = T.let(end_byte, Integer)
          @scope_start = T.let(scope_start, Integer)
          @scope_end = T.let(scope_end, Integer)
          @invalid = T.let(nil, T.nilable(String))
          @used = T.let(false, T::Boolean)
        end
      end

      sig { params(files: T::Array[SourceFile], config: Config, diagnostics: T::Array[Diagnostic], project_index: T.nilable(ProjectIndex)).returns(T::Array[Diagnostic]) }
      def self.apply(files, config, diagnostics, project_index = nil)
        directives = T.let([], T::Array[Directive])
        issues = T.let([], T::Array[Diagnostic])
        files.each do |file|
          source = File.read(file.absolute_path)
          parser = TreeSitter::RubyParser.new
          tree = parser.parse(source)
          comments = T.let([], T::Array[Comment])
          constructs = T.let([], T::Array[TreeSitter::Node])
          collect_ruby(tree.root_node, comments, constructs)
          comments.sort_by!(&:start_byte)
          constructs.sort_by! { |node| [node.start_byte, -node.end_byte] }
          comments.each { |comment| parse_ruby_comment(file, source, comment, constructs, directives, issues) }
          TreeSitter::ClassExtractor.extract_class_decls(tree.root_node).each do |decl|
            next unless decl.class?
            component = project_index&.class_info(decl.qualified_name)
            next unless component ? component.component? : decl.component?
            method = direct_html(decl.node)
            next unless method
            info = TreeSitter::StringExtractor.template_content_info(method)
            next unless info
            start = T.cast(info[0], Integer)
            raw_template = source.byteslice(start, [T.cast(info[1], Integer) - start, 0].max).to_s
            decoded = TemplateSource.decode(raw_template, single_quoted: T.cast(info[2], T::Boolean))
            parse_template_comments(file, source, decoded, start, directives, issues)
          end
        ensure
          tree&.close
          parser&.close
        end

        mark_overlaps(directives)
        unsuppressible, active = diagnostics.partition { |diagnostic| UNSUPPRESSIBLE.include?(diagnostic.rule) }
        directives.each do |directive|
          next if directive.invalid
          active, removed = active.partition do |diagnostic|
            !(diagnostic.path == directive.path && diagnostic.rule == directive.rule &&
              diagnostic.start_byte >= directive.scope_start && diagnostic.end_byte <= directive.scope_end)
          end
          directive.used = true unless removed.empty?
        end
        directives.each do |directive|
          if (message = directive.invalid)
            issues << issue(files, directive, message)
          elsif !directive.used
            message = if config.settings_for(directive.rule).enabled?
                        "suppression for '#{directive.rule}' does not suppress an enabled diagnostic"
                      else
                        "suppression for '#{directive.rule}' is unused because the rule is off"
                      end
            issues << issue(files, directive, message)
          end
        end
        Diagnostics.sort(unsuppressible + active + issues)
      end

      private

      sig { params(root: TreeSitter::Node, comments: T::Array[Comment], constructs: T::Array[TreeSitter::Node]).void }
      def self.collect_ruby(root, comments, constructs)
        if root.type == "comment"
          comments << Comment.new(root.start_byte, root.end_byte, root.text.delete_prefix("#").strip)
          return
        end
        constructs << root if RUBY_CONSTRUCTS.include?(root.type)
        root.each_named_child { |child| collect_ruby(child, comments, constructs) }
      end

      sig { params(file: SourceFile, source: String, comment: Comment, constructs: T::Array[TreeSitter::Node], directives: T::Array[Directive], issues: T::Array[Diagnostic]).void }
      def self.parse_ruby_comment(file, source, comment, constructs, directives, issues)
        parsed = parse_directive(comment.content)
        return if parsed[:status] == :ignore
        unless parsed[:status] == :ok
          issues << comment_diagnostic(file, source, comment, parsed[:message])
          return
        end
        rule = parsed[:rule]
        if (error = rule_error(rule))
          issues << comment_diagnostic(file, source, comment, error)
          return
        end
        enclosing = constructs.select { |node| node.start_byte < comment.start_byte && comment.end_byte <= node.end_byte }.min_by { |node| node.end_byte - node.start_byte }
        limit = enclosing ? enclosing.end_byte : Float::INFINITY
        target = constructs.find { |node| node.start_byte >= comment.end_byte && node.start_byte < limit }
        unless target
          issues << comment_diagnostic(file, source, comment, "suppression for '#{rule}' has no following Ruby construct")
          return
        end
        directives << Directive.new(rule, file.relative_path, comment.start_byte, comment.end_byte, target.start_byte, target.end_byte)
      end

      sig { params(file: SourceFile, source: String, decoded: DecodedTemplate, template_start: Integer, directives: T::Array[Directive], issues: T::Array[Diagnostic]).void }
      def self.parse_template_comments(file, source, decoded, template_start, directives, issues)
        template = decoded.text
        comments = template_comments(template)
        targets = TemplateElements.scan(template).elements.map { |element| Target.new(element.start, element.end_byte || element.finish) }
        targets.concat(structural_blocks(template))
        targets.sort_by! { |target| [target.start, target.finish] }
        comments.each do |comment|
          parsed = parse_directive(comment.content)
          next if parsed[:status] == :ignore
          unless parsed[:status] == :ok
            issues << comment_diagnostic(file, source, Comment.new(template_start + decoded.source_offset(comment.start_byte), template_start + decoded.source_offset(comment.end_byte), comment.content), parsed[:message])
            next
          end
          rule = parsed[:rule]
          if (error = rule_error(rule))
            issues << comment_diagnostic(file, source, Comment.new(template_start + decoded.source_offset(comment.start_byte), template_start + decoded.source_offset(comment.end_byte), comment.content), error)
            next
          end
          enclosing = targets.select { |item| item.start < comment.start_byte && comment.end_byte <= item.finish }.min_by { |item| item.finish - item.start }
          limit = enclosing ? enclosing.finish : template.bytesize
          target = targets.find { |item| item.start >= comment.end_byte && item.start < limit }
          unless target
            issues << comment_diagnostic(file, source, Comment.new(template_start + decoded.source_offset(comment.start_byte), template_start + decoded.source_offset(comment.end_byte), comment.content), "suppression for '#{rule}' has no following template element or block")
            next
          end
          directives << Directive.new(rule, file.relative_path, template_start + decoded.source_offset(comment.start_byte),
            template_start + decoded.source_offset(comment.end_byte), template_start + decoded.source_offset(target.start), template_start + decoded.source_offset(target.finish))
        end
      end

      sig { params(text: String).returns(T::Array[Comment]) }
      def self.template_comments(text)
        found = T.let([], T::Array[Comment])
        index = 0
        while index < text.bytesize
          if text.byteslice(index, 4) == "<!--"
            ending = text.b.index("-->", index + 4)
            if ending
              found << Comment.new(index, ending + 3, text.byteslice(index + 4, [ending - (index + 4), 0].max).to_s)
              index = ending + 3
            else
              index += 1
            end
          elsif text.getbyte(index) == 123 && text.getbyte(index + 1) != 123
            ending = TemplateExpressionParser.matching_brace(text, index)
            index = ending ? ending + 1 : index + 1
          else
            index += 1
          end
        end
        found
      end

      sig { params(text: String).returns(T::Array[Target]) }
      def self.structural_blocks(text)
        ranges = T.let([], T::Array[Target])
        stack = T.let([], T::Array[Integer])
        index = 0
        while index < text.bytesize
          if text.byteslice(index, 4) == "<!--"
            ending = text.b.index("-->", index + 4)
            index = ending ? ending + 3 : text.bytesize
          elsif text.getbyte(index) == 123 && text.getbyte(index + 1) != 123
            ending = TemplateExpressionParser.matching_brace(text, index)
            unless ending
              index += 1
              next
            end
            expression = text.byteslice(index + 1, [ending - (index + 1), 0].max).to_s.strip
            if expression.match?(/\A(?:each|if|unless|with)\b/)
              stack << index
            elsif expression == "end" && !stack.empty?
              ranges << Target.new(T.must(stack.pop), ending + 1)
            end
            index = ending + 1
          else
            index += 1
          end
        end
        stack.each { |start| ranges << Target.new(start, text.bytesize) }
        ranges
      end

      sig { params(content: String).returns(T::Hash[Symbol, T.untyped]) }
      def self.parse_directive(content)
        trimmed = content.strip
        return { status: :ignore } unless trimmed.start_with?("mochi-lint")
        return { status: :error, message: "malformed suppression; use disable-next RULE -- reason" } unless trimmed.start_with?(PREFIX)
        rest = trimmed.delete_prefix(PREFIX).strip
        if rest == "disable-next"
          { status: :error, message: "suppression requires one rule id; use disable-next RULE -- reason" }
        elsif rest.start_with?("disable-next ")
          arguments = rest.delete_prefix("disable-next ").strip
          return { status: :error, message: "suppression requires one rule id; use disable-next RULE -- reason" } if arguments.empty?
          separator = arguments.index("--")
          return { status: :error, message: "suppression for '#{arguments}' requires a nonempty reason after '--'" } unless separator
          rule = arguments[0...separator].to_s.strip
          reason = arguments[(separator + 2)..].to_s.strip
          return { status: :error, message: "suppression requires one rule id; use disable-next RULE -- reason" } if rule.empty?
          return { status: :error, message: "suppression must name one rule; wildcard and all-rule directives are not allowed" } if %w[* all all-rules].include?(rule) || rule.include?("*") || rule.include?(",") || rule.match?(/\s/)
          return { status: :error, message: "suppression for '#{rule}' requires a nonempty reason after '--'" } if reason.empty?
          { status: :ok, rule: rule, reason: reason }
        elsif rest.start_with?("disable")
          { status: :error, message: "file-wide suppression is not allowed; use disable-next RULE -- reason" }
        else
          { status: :error, message: "malformed suppression; use disable-next RULE -- reason" }
        end
      end

      sig { params(rule: String).returns(T.nilable(String)) }
      def self.rule_error(rule)
        return "unknown lint rule '#{rule}' in suppression directive" unless RuleRegistry.definition(rule)
        return "rule '#{rule}' cannot be suppressed" if UNSUPPRESSIBLE.include?(rule)
        nil
      end

      sig { params(directives: T::Array[Directive]).void }
      def self.mark_overlaps(directives)
        directives.reject(&:invalid).group_by { |item| [item.path, item.rule] }.each_value do |group|
          group.each_with_index do |left, i|
            group.each_with_index do |right, j|
              next unless j > i && left.scope_start < right.scope_end && right.scope_start < left.scope_end
              message = left.scope_start == right.scope_start && left.scope_end == right.scope_end ? "duplicate suppression for '#{left.rule}' on the same target" : "overlapping suppression for '#{left.rule}' targets nested scopes"
              left.invalid ||= message
              right.invalid ||= message
            end
          end
        end
      end

      sig { params(files: T::Array[SourceFile], directive: Directive, message: String).returns(Diagnostic) }
      def self.issue(files, directive, message)
        file = T.must(files.find { |item| item.relative_path == directive.path })
        source = File.read(file.absolute_path)
        diagnostic(file, source, directive.start_byte, directive.end_byte, message)
      end

      sig { params(file: SourceFile, source: String, comment: Comment, message: String).returns(Diagnostic) }
      def self.comment_diagnostic(file, source, comment, message)
        diagnostic(file, source, comment.start_byte, comment.end_byte, message)
      end

      sig { params(file: SourceFile, source: String, first: Integer, last: Integer, message: String).returns(Diagnostic) }
      def self.diagnostic(file, source, first, last, message)
        start_line, start_column = position(source, first)
        end_line, end_column = position(source, last)
        Diagnostic.new(path: file.relative_path, start_line: start_line, start_column: start_column, end_line: end_line, end_column: end_column, start_byte: first, end_byte: last, severity: Severity.new(:error), rule: SUPPRESSION_RULE, message: message)
      end

      sig { params(source: String, offset: Integer).returns([Integer, Integer]) }
      def self.position(source, offset)
        prefix = source.byteslice(0, [offset, 0].max).to_s
        [prefix.count("\n") + 1, prefix.split("\n", -1).last.to_s.length + 1]
      end

      sig { params(node: TreeSitter::Node).returns(T.nilable(TreeSitter::Node)) }
      def self.direct_html(node)
        body = node.child_by_field_name("body")
        return nil unless body
        body.each_named_child do |child|
          next if %w[class module singleton_class].include?(child.type)
          return child if child.type == "method" && child.child_by_field_name("name")&.text == "html"
        end
        nil
      end
    end
  end
end
