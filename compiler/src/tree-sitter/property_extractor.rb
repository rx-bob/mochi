# typed: strict

require "sorbet-runtime"
require "set"
require_relative "ruby_parser"

module Mochi
  module TreeSitter
    class Property
      extend T::Sig
      sig { returns(String) }
      attr_reader :name, :value, :raw_value
      sig { params(name: String, value: String, raw_value: String).void }
      def initialize(name, value, raw_value)
        @name = T.let(name, String)
        @value = T.let(value, String)
        @raw_value = T.let(raw_value, String)
      end
    end

    class PropDeclaration
      extend T::Sig
      sig { returns(String) }
      attr_reader :name, :type, :type_name
      sig { returns(T::Boolean) }
      attr_reader :required
      sig { returns(T.nilable(String)) }
      attr_reader :default_code
      sig { returns(Integer) }
      attr_reader :line, :column

      sig do
        params(name: String, type: String, type_name: String, required: T::Boolean,
          default_code: T.nilable(String), line: Integer, column: Integer).void
      end
      def initialize(name, type, type_name, required, default_code, line, column)
        @name = T.let(name, String)
        @type = T.let(type, String)
        @type_name = T.let(type_name, String)
        @required = T.let(required, T::Boolean)
        @default_code = T.let(default_code, T.nilable(String))
        @line = T.let(line, Integer)
        @column = T.let(column, Integer)
      end

      sig { returns(T::Boolean) }
      def has_default?
        !@default_code.nil?
      end
    end

    class EventPayloadField
      extend T::Sig
      sig { returns(String) }
      attr_reader :name, :type, :type_name
      sig { params(name: String, type: String, type_name: String).void }
      def initialize(name, type, type_name)
        @name = T.let(name, String)
        @type = T.let(type, String)
        @type_name = T.let(type_name, String)
      end
    end

    class EventDeclaration
      extend T::Sig
      sig { returns(String) }
      attr_reader :name
      sig { returns(T::Array[EventPayloadField]) }
      attr_reader :payload
      sig { returns(Integer) }
      attr_reader :line, :column
      sig { params(name: String, payload: T::Array[EventPayloadField], line: Integer, column: Integer).void }
      def initialize(name, payload, line, column)
        @name = T.let(name, String)
        @payload = T.let(payload, T::Array[EventPayloadField])
        @line = T.let(line, Integer)
        @column = T.let(column, Integer)
      end
    end

    class PropertyDeclarationError < StandardError
      extend T::Sig
      sig { returns(Integer) }
      attr_reader :line
      sig { params(message: String, line: Integer).void }
      def initialize(message, line)
        @line = T.let(line, Integer)
        super(message)
      end
    end

    class PropDeclarationError < PropertyDeclarationError; end
    class EventDeclarationError < PropertyDeclarationError; end

    class PropertyExtractor
      extend T::Sig

      Property = Mochi::TreeSitter::Property
      PropDeclaration = Mochi::TreeSitter::PropDeclaration
      EventDeclaration = Mochi::TreeSitter::EventDeclaration
      EventPayloadField = Mochi::TreeSitter::EventPayloadField
      PropDeclarationError = Mochi::TreeSitter::PropDeclarationError
      EventDeclarationError = Mochi::TreeSitter::EventDeclarationError

      PROP_TYPES = T.let({
        "String" => "string", "Integer" => "integer", "Float" => "float",
        "Boolean" => "boolean", "Array" => "array", "Hash" => "hash"
      }.freeze, T::Hash[String, String])

      sig { params(source: String, file: String).returns(T::Array[PropDeclaration]) }
      def self.extract_props(source, file = "")
        with_tree(source) do |root|
          declarations = T.let([], T::Array[PropDeclaration])
          visit_classes(root) { |node| declarations.concat(extract_props_from_class(node, file)) }
          declarations
        end
      end

      sig { params(class_node: Node, file: String).returns(T::Array[PropDeclaration]) }
      def self.extract_props_from_class(class_node, file = "")
        body = class_node.child_by_field_name("body")
        return [] unless body
        declarations = T.let([], T::Array[PropDeclaration])
        body.each_named_child do |child|
          value = prop_declaration(child, file)
          declarations << value if value
        end
        validate_unique(declarations, PropDeclarationError, "prop")
        declarations
      end

      sig { params(source: String, file: String).returns(T::Array[EventDeclaration]) }
      def self.extract_events(source, file = "")
        with_tree(source) do |root|
          declarations = T.let([], T::Array[EventDeclaration])
          visit_classes(root) { |node| declarations.concat(extract_events_from_class(node, file)) }
          declarations
        end
      end

      sig { params(class_node: Node, file: String).returns(T::Array[EventDeclaration]) }
      def self.extract_events_from_class(class_node, file = "")
        body = class_node.child_by_field_name("body")
        return [] unless body
        declarations = T.let([], T::Array[EventDeclaration])
        body.each_named_child do |child|
          value = event_declaration(child, file)
          declarations << value if value
        end
        validate_unique(declarations, EventDeclarationError, "event")
        declarations
      end

      sig { params(source_or_root: T.any(String, Node)).returns(T::Array[Property]) }
      def self.extract_properties(source_or_root)
        if source_or_root.is_a?(String)
          with_tree(source_or_root) { |root| properties_from_node(root, false) }
        else
          properties_from_node(source_or_root, false)
        end
      end

      sig { params(body: Node, property_name: String).returns(T.nilable(String)) }
      def self.extract_property_from_body(body, property_name)
        properties_from_node(body, true).find { |property| property.name == property_name }&.value
      end

      sig { params(source_or_root: T.any(String, Node), property_name: String).returns(T.nilable(String)) }
      def self.extract_property(source_or_root, property_name)
        extract_properties(source_or_root).find { |property| property.name == property_name }&.value
      end

      sig { params(source: String).returns(T::Array[String]) }
      def self.extract_property_names(source)
        extract_properties(source).map(&:name)
      end

      sig { params(source: String).returns(T::Hash[String, String]) }
      def self.extract_properties_hash(source)
        extract_properties(source).each_with_object({}) { |property, hash| hash[property.name] = property.value }
      end

      sig { params(source_or_root: T.any(String, Node)).returns(T.nilable(Property)) }
      def self.first_property(source_or_root)
        extract_properties(source_or_root).first
      end

      sig { params(source: String, block: T.proc.params(root: Node).returns(T.untyped)).returns(T.untyped) }
      def self.with_tree(source, &block)
        parser = RubyParser.new
        tree = parser.parse(source)
        block.call(tree.root_node)
      ensure
        tree&.close
        parser&.close
      end
      private_class_method :with_tree

      sig { params(node: Node, block: T.proc.params(class_node: Node).void).void }
      def self.visit_classes(node, &block)
        if node.type == "class"
          block.call(node)
          return
        end
        node.each_named_child { |child| visit_classes(child, &block) }
      end
      private_class_method :visit_classes

      sig { params(node: Node, file: String).returns(T.nilable(PropDeclaration)) }
      def self.prop_declaration(node, file)
        return unless %w[call command].include?(node.type)
        return if node.child_by_field_name("receiver")
        return unless node.child_by_field_name("method")&.text == "prop"
        args = node.child_by_field_name("arguments")
        return unless args
        values = T.let([], T::Array[Node])
        args.each_named_child { |child| values << child }
        return if values.empty?

        line, column, location = source_location(node, file)
        name_node = T.must(values[0])
        unless %w[simple_symbol delimited_symbol].include?(name_node.type)
          raise PropDeclarationError.new("prop name must be a symbol, got #{name_node.text}", line)
        end
        name = symbol_name(name_node)
        unless name.match?(/\A[a-z_][a-z0-9_]*\z/)
          raise PropDeclarationError.new("invalid prop name #{name_node.text} at #{location}; use lower_snake_case", line)
        end
        raise PropDeclarationError.new("prop :#{name} at #{location} is missing a type", line) if values.size < 2
        type_node = T.must(values[1])
        unless type_node.type == "constant"
          raise PropDeclarationError.new("prop :#{name} at #{location} must declare String, Integer, Boolean, Array, or Hash", line)
        end
        type_name = type_node.text
        type = PROP_TYPES[type_name]
        raise PropDeclarationError.new("prop :#{name} at #{location} uses unsupported type #{type_name}", line) unless type

        required = T.let(false, T::Boolean)
        default_code = T.let(nil, T.nilable(String))
        default_seen = T.let(false, T::Boolean)
        values.drop(2).each do |option|
          unless option.type == "pair"
            raise PropDeclarationError.new("prop :#{name} at #{location} has an unexpected argument #{option.text}", line)
          end
          key_node = option.child_by_field_name("key")
          value_node = option.child_by_field_name("value")
          raise PropDeclarationError.new("prop :#{name} at #{location} has an invalid option", line) unless key_node && value_node
          key = key_node.text.delete_suffix(":")
          case key
          when "required"
            unless %w[true false].include?(value_node.type)
              raise PropDeclarationError.new("prop :#{name} at #{location} required: must be true or false", line)
            end
            raise PropDeclarationError.new("prop :#{name} at #{location} declares required: more than once", line) if required
            required = value_node.type == "true"
          when "default"
            raise PropDeclarationError.new("prop :#{name} at #{location} declares default: more than once", line) if default_seen
            default_seen = true
            default_code = value_node.text
            validate_default(name, type, value_node, location, line)
          else
            raise PropDeclarationError.new("prop :#{name} at #{location} has unknown option #{key}:", line)
          end
        end
        if required && default_seen
          raise PropDeclarationError.new("prop :#{name} at #{location} cannot be required and declare a default", line)
        end
        PropDeclaration.new(name, type, type_name, required, default_code, line, column)
      end
      private_class_method :prop_declaration

      sig { params(node: Node, file: String).returns(T.nilable(EventDeclaration)) }
      def self.event_declaration(node, file)
        return unless %w[call command].include?(node.type)
        return if node.child_by_field_name("receiver")
        return unless node.child_by_field_name("method")&.text == "event"
        args = node.child_by_field_name("arguments")
        return unless args
        values = T.let([], T::Array[Node])
        args.each_named_child { |child| values << child }
        return if values.empty?

        line, column, location = source_location(node, file)
        name_node = T.must(values[0])
        unless %w[simple_symbol delimited_symbol].include?(name_node.type)
          raise EventDeclarationError.new("event name must be a symbol, got #{name_node.text}", line)
        end
        name = symbol_name(name_node)
        unless name.match?(/\A[a-z_][a-z0-9_]*\z/)
          raise EventDeclarationError.new("invalid event name #{name_node.text} at #{location}; use lower_snake_case", line)
        end
        fields = T.let([], T::Array[EventPayloadField])
        seen = T.let({}, T::Hash[String, Integer])
        values.drop(1).each do |option|
          raise EventDeclarationError.new("event :#{name} at #{location} payload fields must use name: Type", line) unless option.type == "pair"
          key = option.child_by_field_name("key")
          value = option.child_by_field_name("value")
          raise EventDeclarationError.new("event :#{name} at #{location} has an invalid payload field", line) unless key && value
          field_name = key.text.delete_suffix(":").delete_prefix(":").delete_prefix("\"").delete_suffix("\"")
          unless field_name.match?(/\A[a-z_][a-z0-9_]*\z/)
            raise EventDeclarationError.new("invalid payload field #{key.text} on event :#{name} at #{location}; use lower_snake_case", line)
          end
          if seen.key?(field_name)
            raise EventDeclarationError.new("event :#{name} at #{location} declares payload field :#{field_name} twice (first at line #{seen[field_name]})", line)
          end
          seen[field_name] = line
          unless value.type == "constant"
            raise EventDeclarationError.new("event :#{name} at #{location} payload field :#{field_name} must declare String, Integer, Float, Boolean, Array, or Hash", line)
          end
          type_name = value.text
          type = PROP_TYPES[type_name]
          raise EventDeclarationError.new("event :#{name} at #{location} payload field :#{field_name} uses unsupported type #{type_name}", line) unless type
          fields << EventPayloadField.new(field_name, type, type_name)
        end
        EventDeclaration.new(name, fields, line, column)
      end
      private_class_method :event_declaration

      sig { params(declarations: T::Array[T.any(PropDeclaration, EventDeclaration)], error_class: T.class_of(PropertyDeclarationError), kind: String).void }
      def self.validate_unique(declarations, error_class, kind)
        seen = T.let({}, T::Hash[String, Integer])
        declarations.each do |declaration|
          if seen.key?(declaration.name)
            raise error_class.new("#{kind} :#{declaration.name} is declared twice (first at line #{seen[declaration.name]})", declaration.line)
          end
          seen[declaration.name] = declaration.line
        end
      end
      private_class_method :validate_unique

      sig { params(name: String, type: String, node: Node, location: String, line: Integer).void }
      def self.validate_default(name, type, node, location, line)
        return if %w[nil constant].include?(node.type)
        allowed = case type
                  when "string" then node.type == "string"
                  when "integer" then node.type == "integer" || (node.type == "unary" && node.text.match?(/\A-\d+\z/))
                  when "float" then node.type == "float" || (node.type == "unary" && node.text.match?(/\A-\d+\.\d+\z/))
                  when "boolean" then %w[true false].include?(node.type)
                  when "array" then node.type == "array"
                  when "hash" then node.type == "hash"
                  else false
                  end
        return if allowed
        raise PropDeclarationError.new("prop :#{name} at #{location} default #{node.text} does not match #{type}", line)
      end
      private_class_method :validate_default

      sig { params(node: Node, file: String).returns(T.untyped) }
      def self.source_location(node, file)
        point = node.start_point
        line = point.row + 1
        column = point.column + 1
        [line, column, file.empty? ? "line #{line}" : "#{file}:#{line}"]
      end
      private_class_method :source_location

      sig { params(node: Node).returns(String) }
      def self.symbol_name(node)
        node.text.delete_prefix(":").delete_prefix("\"").delete_suffix("\"")
      end
      private_class_method :symbol_name

      sig { params(source_or_root: T.any(String, Node), skip_nested: T::Boolean).returns(T::Array[Property]) }
      def self.properties_from_node(source_or_root, skip_nested)
        if source_or_root.is_a?(String)
          with_tree(source_or_root) { |root| collect_properties(root, skip_nested) }
        else
          collect_properties(source_or_root, skip_nested)
        end
      end
      private_class_method :properties_from_node

      sig { params(node: Node, skip_nested: T::Boolean).returns(T::Array[Property]) }
      def self.collect_properties(node, skip_nested)
        return [] if skip_nested && %w[class module method singleton_method block do_block call command hash array string interpolated_string].include?(node.type)
        results = T.let([], T::Array[Property])
        if node.type == "assignment"
          left = node.child_by_field_name("left")
          right = node.child_by_field_name("right")
          if left && right && left.type == "instance_variable"
            results << Property.new(left.text, extract_value(right), right.text.strip)
          end
        end
        node.each_named_child { |child| results.concat(collect_properties(child, skip_nested)) }
        results
      end
      private_class_method :collect_properties

      sig { params(node: Node).returns(String) }
      def self.extract_value(node)
        if node.type == "string"
          content = T.let(nil, T.nilable(String))
          node.each_named_child { |child| content = child.text if child.type == "string_content" }
          return content if content
          text = node.text
          return text[1...-1] || "" if text.start_with?("\"") && text.end_with?("\"")
          return text[1...-1] || "" if text.start_with?("'") && text.end_with?("'")
        end
        node.text
      end
      private_class_method :extract_value
    end
  end
end
