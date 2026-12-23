# typed: strict

require "pathname"
require "set"
require "sorbet-runtime"
require_relative "file_discovery"
require_relative "../tree-sitter/ruby_parser"
require_relative "../tree-sitter/class_extractor"
require_relative "../tree-sitter/property_extractor"
require_relative "../tree-sitter/string_extractor"

module Mochi
  module Lint
    class ProjectUnit
      extend T::Sig
      sig { returns(SourceFile) }; attr_reader :file
      sig { returns(String) }; attr_reader :source
      sig { returns(TreeSitter::Tree) }; attr_reader :tree
      sig { returns(TreeSitter::Node) }; attr_reader :root
      sig { returns(T::Boolean) }; attr_reader :target
      sig { returns(T::Array[TreeSitter::ClassDecl]) }; attr_reader :declarations

      sig { params(file: SourceFile, source: String, tree: TreeSitter::Tree, target: T::Boolean).void }
      def initialize(file, source, tree, target)
        @file = T.let(file, SourceFile)
        @source = T.let(source, String)
        @tree = T.let(tree, TreeSitter::Tree)
        @root = T.let(tree.root_node, TreeSitter::Node)
        @target = T.let(target, T::Boolean)
        @declarations = T.let([], T::Array[TreeSitter::ClassDecl])
        @declarations = TreeSitter::ClassExtractor.extract_class_decls(@root) unless @root.has_error?
      end
    end

    class ProjectClass
      extend T::Sig
      sig { returns(String) }; attr_reader :qualified_name
      sig { returns(T::Array[[ProjectUnit, TreeSitter::ClassDecl]]) }; attr_reader :declarations
      sig { returns(T::Hash[String, [ProjectUnit, TreeSitter::Node]]) }; attr_reader :method_nodes
      sig { returns(T::Set[String]) }; attr_reader :readers, :method_names
      sig { returns(T::Array[TreeSitter::PropDeclaration]) }; attr_reader :props
      sig { returns(T::Array[TreeSitter::EventDeclaration]) }; attr_reader :events
      sig { returns(T::Array[String]) }; attr_reader :mixins
      sig { returns(T::Array[String]) }; attr_reader :extensions
      sig { returns(T.nilable(String)) }; attr_reader :tag_name, :superclass_name
      sig { returns(String) }; attr_reader :path
      sig { returns(T::Boolean) }; attr_reader :open

      sig { params(qualified_name: String).void }
      def initialize(qualified_name)
        @qualified_name = T.let(qualified_name, String)
        @declarations = T.let([], T::Array[[ProjectUnit, TreeSitter::ClassDecl]])
        @method_nodes = T.let({}, T::Hash[String, [ProjectUnit, TreeSitter::Node]])
        @readers = T.let(Set.new, T::Set[String])
        @method_names = T.let(Set.new, T::Set[String])
        @props = T.let([], T::Array[TreeSitter::PropDeclaration])
        @events = T.let([], T::Array[TreeSitter::EventDeclaration])
        @mixins = T.let([], T::Array[String])
        @extensions = T.let([], T::Array[String])
        @tag_name = T.let(nil, T.nilable(String))
        @superclass_name = T.let(nil, T.nilable(String))
        @open = T.let(false, T::Boolean)
        @path = T.let("", String)
      end

      sig { params(unit: ProjectUnit, declaration: TreeSitter::ClassDecl).void }
      def add(unit, declaration)
        @declarations << [unit, declaration]
        @path = unit.file.relative_path if @path.empty? || unit.file.relative_path < @path
        @tag_name ||= declaration.tag_name
        @readers.merge(declaration.attribute_readers)
        body = declaration.node.child_by_field_name("body")
        return unless body
        superclass = declaration.node.child_by_field_name("superclass")
        if superclass
          name = TreeSitter::ClassExtractor.constant_name(superclass)
          @superclass_name ||= name
          @open = true unless name
        end
        body.each_named_child do |child|
          if %w[method singleton_method].include?(child.type)
            next if child.type == "singleton_method"
            name_node = child.child_by_field_name("name")
            next unless name_node
            @method_nodes[name_node.text] = [unit, child]
            @method_names << name_node.text
          elsif %w[call command].include?(child.type)
            add_mixin(child)
            add_readers(child)
          end
        end
        begin
          TreeSitter::PropertyExtractor.extract_props_from_class(declaration.node, unit.file.relative_path).each do |prop|
            @props.reject! { |existing| existing.name == prop.name }
            @props << prop
            @readers << prop.name
          end
        rescue StandardError
          # The regular lint analysis reports malformed declarations at their source.
        end
        begin
          TreeSitter::PropertyExtractor.extract_events_from_class(declaration.node, unit.file.relative_path).each do |event|
            @events.reject! { |existing| existing.name == event.name }
            @events << event
          end
        rescue StandardError
          # The regular lint analysis reports malformed declarations at their source.
        end
      end

      sig { returns(T::Boolean) }
      def component? = !@tag_name.nil?

      sig { returns(T.nilable([ProjectUnit, TreeSitter::ClassDecl])) }
      def target_location
        candidates = @declarations.select { |unit, declaration| unit.target && declaration.class? }
        candidates.min_by { |unit, declaration| [declaration.tag_name ? 0 : 1, unit.file.relative_path, declaration.start_byte] }
      end

      sig { returns(T::Boolean) }
      def open? = @open

      sig { void }
      def mark_open = @open = true

      private

      sig { params(node: TreeSitter::Node).void }
      def add_mixin(node)
        method_node = node.child_by_field_name(node.type == "call" ? "method" : "name")
        return unless method_node && %w[include prepend extend].include?(method_node.text)
        extends = method_node.text == "extend"
        arguments = node.child_by_field_name("arguments")
        return unless arguments
        arguments.each_named_child do |argument|
          name = TreeSitter::ClassExtractor.constant_name(argument)
          if name
            target = extends ? @extensions : @mixins
            target << name unless target.include?(name)
          else
            @open = true
          end
        end
      end

      sig { params(node: TreeSitter::Node).void }
      def add_readers(node)
        method_node = node.child_by_field_name(node.type == "call" ? "method" : "name")
        return unless method_node && %w[attr_reader attr_accessor].include?(method_node.text)
        arguments = node.child_by_field_name("arguments")
        return unless arguments
        arguments.each_named_child do |argument|
          @readers << argument.text.delete_prefix(":") if argument.type == "simple_symbol"
        end
      end
    end

    class ProjectIndex
      extend T::Sig
      sig { returns(Config) }; attr_reader :config
      sig { returns(T::Hash[String, ProjectUnit]) }; attr_reader :units
      sig { returns(T::Hash[String, ProjectClass]) }; attr_reader :classes
      sig { returns(T::Hash[String, ProjectClass]) }; attr_reader :tags
      sig { returns(T::Array[Diagnostic]) }; attr_reader :diagnostics

      sig { params(config: Config, parser: T.nilable(TreeSitter::RubyParser)).void }
      def initialize(config, parser = nil)
        @config = T.let(config, Config)
        @parser = T.let(parser || TreeSitter::RubyParser.new, TreeSitter::RubyParser)
        @owns_parser = T.let(parser.nil?, T::Boolean)
        @units = T.let({}, T::Hash[String, ProjectUnit])
        @classes = T.let({}, T::Hash[String, ProjectClass])
        @tags = T.let({}, T::Hash[String, ProjectClass])
        @diagnostics = T.let([], T::Array[Diagnostic])
        @selected = T.let(Set.new, T::Set[String])
        @closed = T.let(false, T::Boolean)
      end

      sig { params(files: T::Array[SourceFile], config: Config).returns(ProjectIndex) }
      def self.build(files, config)
        index = new(config)
        index.build(files)
      rescue StandardError
        index&.close
        raise
      end

      sig { params(files: T::Array[SourceFile]).returns(ProjectIndex) }
      def build(files)
        files.each { |file| @selected << file.relative_path }
        queue = files.dup
        cursor = 0
        while cursor < queue.length
          file = T.must(queue[cursor])
          cursor += 1
          next if @units.key?(file.relative_path)
          source = File.read(file.absolute_path)
          unit = ProjectUnit.new(file, source, @parser.parse(source), @selected.include?(file.relative_path))
          @units[file.relative_path] = unit
          next if unit.root.has_error?
          require_paths(unit).each do |required|
            queue << required unless @units.key?(required.relative_path)
          end
        end
        build_classes
        self
      end

      sig { params(name: String).returns(T.nilable(ProjectClass)) }
      def class_info(name) = @classes[name]

      sig { params(info: ProjectClass, name: String).returns(T.nilable(T::Boolean)) }
      def method_status(info, name)
        return true if info.method_names.include?(name) || info.readers.include?(name)
        return nil if info.open?
        ancestors(info).each do |ancestor|
          return true if ancestor.method_names.include?(name) || ancestor.readers.include?(name)
          return nil if ancestor.open?
        end
        false
      end

      sig { params(info: ProjectClass, name: String).returns(T.nilable(TreeSitter::Node)) }
      def method_definition(info, name)
        return info.method_nodes[name]&.last if info.method_nodes.key?(name)
        ancestors(info).each do |ancestor|
          return ancestor.method_nodes[name]&.last if ancestor.method_nodes.key?(name)
        end
        nil
      end

      sig { void }
      def close
        return if @closed
        @closed = true
        @units.each_value { |unit| unit.tree.close }
        @parser.close if @owns_parser
      end

      private

      sig { void }
      def build_classes
        @units.keys.sort.each do |relative_path|
          unit = T.must(@units[relative_path])
          unit.declarations.each do |declaration|
            info = @classes[declaration.qualified_name] ||= ProjectClass.new(declaration.qualified_name)
            info.add(unit, declaration)
            tag = info.tag_name
            if (declared_tag = declaration.tag_name)
              tag_node = tag_assignment(declaration) || declaration.node
              if tag && tag != declared_tag
                add_diagnostic(unit, tag_node, "component '#{info.qualified_name}' declares more than one tag")
              elsif (existing = @tags[declared_tag]) && existing.qualified_name != info.qualified_name
                add_diagnostic(unit, tag_node, "duplicate component tag '#{declared_tag}' also declared by '#{existing.qualified_name}'")
              else
                @tags[declared_tag] ||= info
              end
            end
          end
        end
        @classes.each_value do |info|
          if (name = info.superclass_name) && !resolve_class(name, info.qualified_name)
            info.mark_open
          end
          if info.mixins.any? { |name| !resolve_class(name, info.qualified_name) }
            info.mark_open
          end
          if info.extensions.any? { |name| !resolve_class(name, info.qualified_name) }
            info.mark_open
          end
        end
      end

      sig { params(declaration: TreeSitter::ClassDecl).returns(T.nilable(TreeSitter::Node)) }
      def tag_assignment(declaration)
        body = declaration.node.child_by_field_name("body")
        return nil unless body
        body.each_named_child do |child|
          next unless child.type == "assignment"
          left = child.child_by_field_name("left")
          return child if left&.text == "@tag_name"
        end
        nil
      end

      sig { params(unit: ProjectUnit, node: TreeSitter::Node, message: String).void }
      def add_diagnostic(unit, node, message)
        return unless unit.target
        start_line, start_column = position(unit.source, node.start_byte)
        end_line, end_column = position(unit.source, node.end_byte)
        @diagnostics << Diagnostic.new(path: unit.file.relative_path, start_line: start_line, start_column: start_column,
          end_line: end_line, end_column: end_column, start_byte: node.start_byte, end_byte: node.end_byte,
          severity: Severity.new(:error), rule: ANALYSIS_RULE, message: message)
      end

      sig { params(source: String, offset: Integer).returns([Integer, Integer]) }
      def position(source, offset)
        prefix = source.byteslice(0, [offset, 0].max).to_s
        [prefix.count("\n") + 1, prefix.split("\n", -1).last.to_s.length + 1]
      end

      sig { params(info: ProjectClass).returns(T::Array[ProjectClass]) }
      def ancestors(info)
        output = T.let([], T::Array[ProjectClass])
        seen = T.let(Set.new([info.qualified_name]), T::Set[String])
        visit_ancestors(info, output, seen)
        output
      end

      sig { params(info: ProjectClass, output: T::Array[ProjectClass], seen: T::Set[String]).void }
      def visit_ancestors(info, output, seen)
        names = [info.superclass_name].compact + info.mixins
        names.each do |name|
          ancestor = resolve_class(name, info.qualified_name)
          next unless ancestor && seen.add?(ancestor.qualified_name)
          output << ancestor
          visit_ancestors(ancestor, output, seen)
        end
      end

      sig { params(name: String, context: String).returns(T.nilable(ProjectClass)) }
      def resolve_class(name, context)
        normalized = name.delete_prefix("::")
        return @classes[normalized] if name.start_with?("::")
        parts = context.split("::")
        loop do
          found = @classes[(parts + [normalized]).join("::")]
          return found if found
          break if parts.empty?
          parts.pop
        end
        @classes[normalized]
      end

      sig { params(unit: ProjectUnit).returns(T::Array[SourceFile]) }
      def require_paths(unit)
        paths = T.let([], T::Array[SourceFile])
        visit_require_nodes(unit.root) do |node|
          method_node = node.child_by_field_name(node.type == "call" ? "method" : "name")
          next unless method_node && %w[require require_relative].include?(method_node.text)
          arguments = node.child_by_field_name("arguments")
          next unless arguments && arguments.named_child_count == 1
          argument = arguments.named_child(0)
          next unless argument.type == "string"
          interpolated = T.let(false, T::Boolean)
          argument.each_named_child { |child| interpolated = true if child.type == "interpolation" }
          next if interpolated
          range = TreeSitter::StringExtractor.string_content_range(argument)
          next unless range
          start_b = T.must(range[0])
          end_b = T.must(range[1])
          literal = unit.source.byteslice(start_b, [end_b - start_b, 0].max).to_s
          candidate = resolve_require(unit.file, method_node.text, literal)
          paths << candidate if candidate
        end
        paths.uniq(&:relative_path)
      end

      sig { params(node: TreeSitter::Node, block: T.proc.params(node: TreeSitter::Node).void).void }
      def visit_require_nodes(node, &block)
        stack = T.let([node], T::Array[TreeSitter::Node])
        until stack.empty?
          current = T.must(stack.pop)
          yield current if %w[call command].include?(current.type)
          children = T.let([], T::Array[TreeSitter::Node])
          current.each_named_child { |child| children << child }
          children.reverse_each { |child| stack.push(child) }
        end
      end

      sig { params(file: SourceFile, method: String, literal: String).returns(T.nilable(SourceFile)) }
      def resolve_require(file, method, literal)
        base = method == "require_relative" ? File.dirname(file.absolute_path) : @config.project_root
        candidates = []
        candidates << File.expand_path("#{literal}.rb", base) unless literal.end_with?(".rb")
        candidates << File.expand_path(literal, base)
        if method == "require"
          candidates << File.expand_path(File.join("lib", "#{literal}.rb"), @config.project_root) unless literal.end_with?(".rb")
          candidates << File.expand_path(File.join("lib", literal), @config.project_root)
        end
        candidates.uniq.each do |candidate|
          next unless File.file?(candidate) && !File.symlink?(candidate)
          absolute = File.realpath(candidate)
          next unless inside?(absolute, @config.project_root)
          relative = Pathname.new(absolute).relative_path_from(Pathname.new(@config.project_root)).to_s
          return SourceFile.new(absolute_path: absolute, relative_path: relative)
        end
        nil
      rescue ArgumentError
        nil
      end

      sig { params(path: String, root: String).returns(T::Boolean) }
      def inside?(path, root)
        relative = Pathname.new(path).relative_path_from(Pathname.new(root)).to_s
        relative == "." || (!Pathname.new(relative).absolute? && relative != ".." && !relative.start_with?("../"))
      rescue ArgumentError
        false
      end
    end
  end
end
