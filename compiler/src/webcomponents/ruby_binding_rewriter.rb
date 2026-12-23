# typed: strict

require "sorbet-runtime"
require_relative "../tree-sitter/class_extractor"
require_relative "../tree-sitter/method_body_extractor"
require_relative "../ruby/inject_utils"
require_relative "../ruby/event_action_generator"
require_relative "../ruby/conditional_method_generator"
require_relative "../ruby/each_method_generator"
require_relative "../ruby/attribute_method_generator"
require_relative "../ruby/attribute_hash_generator"
require_relative "../ruby/prop_method_generator"
require_relative "../ruby/component_event_method_generator"

module Mochi
  class RubyBindingRewriter
    extend T::Sig

    sig { params(ruby_code: String, class_name: String, manifest: T.untyped, methods: T::Hash[String, RubyDef], remove_templates: T::Boolean).returns(String) }
    def self.rewrite(ruby_code, class_name, manifest, methods = {}, remove_templates = true)
      rewritten = if remove_templates
                    names = %w[html css].filter_map { |name| methods[name]&.name }
                    TreeSitter::MethodBodyExtractor.remove_methods(ruby_code, class_name, names)
                  else
                    ruby_code
                  end
      flattened = flatten_bindings(manifest.bindings)
      conditionals = conditional_bindings_postorder(manifest.bindings).select { |binding| binding.kind == "cond" }
      rows = flattened.filter_map { |binding| binding.each_rows if binding.each_rows.is_a?(EachRowTemplate) }
      arities = (rows.empty? && manifest.all_events.empty?) ? {} : EventActionGenerator.required_arguments(methods)
      actions = manifest.all_events.select { |event| !event.actions.empty? && !event.method_sym.start_with?("__mochi_each_") }

      additions = +""
      additions << manifest.attribute_hashes.map { |hash| AttributeHashGenerator.generate_method(hash) }.join("\n") unless manifest.attribute_hashes.empty?
      additions << manifest.attribute_conditionals.map { |conditional| AttributeMethodGenerator.generate_method(conditional) }.join("\n") unless manifest.attribute_conditionals.empty?
      additions << conditionals.map { |binding| ConditionalMethodGenerator.generate_method(binding) }.join("\n") unless conditionals.empty?
      additions << EachMethodGenerator.generate_all_methods(rows, arities) unless rows.empty?
      additions << PropMethodGenerator.generate_method(manifest.props) unless manifest.props.empty?
      additions << ComponentEventMethodGenerator.generate_method unless manifest.emits.empty?
      additions << build_getters(flattened) unless flattened.empty?
      unless actions.empty?
        additions << actions.map do |event|
          "\n  def #{event.method_sym}(__event)\n#{EventActionGenerator.statements(event.actions, arities, "    ")}\n  end\n"
        end.join
      end
      return rewritten if additions.empty?
      insertion = InjectUtils.find_class_end_line_start(rewritten, class_name)
      insertion ? InjectUtils.insert_code(rewritten, insertion, additions) : rewritten
    end

    sig { params(all: T::Array[BindingDescriptor]).returns(String) }
    def self.build_getters(all)
      additions = []
      setters = Set.new
      all.each do |binding|
        next if binding.kind == "each" && binding.getter_sym.start_with?("__mochi_each_")
        expression = expression_for(binding)
        additions << "\n  def #{binding.getter_sym}; #{expression}; end\n"
        setter = binding.setter_sym
        next unless setter && !setters.include?(setter)
        setters.add(setter)
        key = binding.attr_name == "checked" ? "checked" : "value"
        additions << "\n  def #{setter}(event); #{expression} = event[:#{key}]; end\n"
      end
      additions.join
    end

    sig { params(ruby_code: String, class_name: String, bindings: T::Array[BindingDescriptor]).returns(String) }
    def self.inject_getters(ruby_code, class_name, bindings)
      all = flatten_bindings(bindings)
      return ruby_code if all.empty?
      insertion = InjectUtils.find_class_end_line_start(ruby_code, class_name)
      return ruby_code unless insertion
      InjectUtils.insert_code(ruby_code, insertion, build_getters(all))
    end

    sig { params(binding: BindingDescriptor).returns(String) }
    def self.expression_for(binding)
      return binding.getter_expr if binding.getter_expr
      template = binding.template_text || ""
      (template[/\{([^}]+)\}/, 1] || template).strip
    end

    sig { params(bindings: T::Array[BindingDescriptor]).returns(T::Array[BindingDescriptor]) }
    def self.flatten_bindings(bindings)
      bindings.flat_map do |binding|
        [binding] + flatten_bindings(binding.branches.flat_map(&:bindings))
      end
    end
    private_class_method :flatten_bindings

    sig { params(bindings: T::Array[BindingDescriptor]).returns(T::Array[BindingDescriptor]) }
    def self.conditional_bindings_postorder(bindings)
      result = T.let([], T::Array[BindingDescriptor])
      bindings.each do |binding|
        binding.branches.each do |branch|
          result.concat(conditional_bindings_postorder(branch.bindings))
        end
        result << binding if binding.kind == "cond"
      end
      result
    end
    private_class_method :conditional_bindings_postorder
  end
end
