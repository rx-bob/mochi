# typed: true

module Mochi
  class BindingDescriptor
    extend T::Sig
    attr_accessor :id, :path, :kind, :attr_name, :attr_kind, :template_text, :getter_sym,
      :getter_expr, :branches, :setter_sym, :template_start, :template_end, :scope,
      :span, :each_rows, :trusted_markup

    sig { params(id: Integer, path: T::Array[Integer], kind: String, getter_sym: String, attr_name: T.nilable(String), attr_kind: T.nilable(String), template_text: T.nilable(String), getter_expr: T.nilable(String), branches: T::Array[T.untyped], setter_sym: T.nilable(String), template_start: T.nilable(Integer), template_end: T.nilable(Integer), scope: T::Array[String], span: T.untyped, each_rows: T.untyped, trusted_markup: T::Boolean).void }
    def initialize(id:, path:, kind:, getter_sym:, attr_name: nil, attr_kind: nil, template_text: nil, getter_expr: nil, branches: [], setter_sym: nil, template_start: nil, template_end: nil, scope: [], span: nil, each_rows: nil, trusted_markup: false)
      @id, @path, @kind, @getter_sym = id, path, kind, getter_sym
      @attr_name, @attr_kind, @template_text, @getter_expr = attr_name, attr_kind, template_text, getter_expr
      @branches, @setter_sym = branches, setter_sym
      @template_start, @template_end, @scope = template_start, template_end, scope
      @span, @each_rows, @trusted_markup = span, each_rows, trusted_markup
    end
  end

  class ConditionalBranchDescriptor
    extend T::Sig
    attr_accessor :html_template, :bindings, :events, :context_tag, :context_namespace, :span, :condition
    sig { params(html_template: String, bindings: T::Array[BindingDescriptor], events: T::Array[T.untyped], context_tag: String, context_namespace: String, span: T.untyped, condition: T.nilable(String)).void }
    def initialize(html_template:, bindings: [], events: [], context_tag: "body", context_namespace: "html", span: nil, condition: nil)
      @html_template, @bindings, @events = html_template, bindings, events
      @context_tag, @context_namespace, @span = context_tag, context_namespace, span
      @condition = condition
    end
  end

  class EventDescriptor
    extend T::Sig
    attr_accessor :path, :event, :method_sym, :args, :component, :modifiers, :actions, :span
    sig { params(path: T::Array[Integer], event: String, method_sym: String, args: T::Array[T.untyped], component: T::Boolean, modifiers: T::Array[String], actions: T::Array[T.untyped], span: T.untyped).void }
    def initialize(path:, event:, method_sym:, args: [], component: false, modifiers: [], actions: [], span: nil)
      @path, @event, @method_sym, @args = path, event, method_sym, args
      @component, @modifiers, @actions, @span = component, modifiers, actions, span
    end
    sig { returns(String) }
    def method_name = @method_sym
  end

  class EventPayloadDescriptor
    extend T::Sig
    attr_accessor :name, :type
    sig { params(name: String, type: String).void }
    def initialize(name:, type:); @name, @type = name, type; end
  end

  class ComponentEventDescriptor
    extend T::Sig
    attr_accessor :name, :payload, :source_file, :source_line
    sig { params(name: String, payload: T::Array[EventPayloadDescriptor], source_file: T.nilable(String), source_line: Integer).void }
    def initialize(name:, payload: [], source_file: nil, source_line: 0); @name, @payload, @source_file, @source_line = name, payload, source_file, source_line; end
  end

  class PropDescriptor
    extend T::Sig
    attr_accessor :name, :type, :required, :default, :default_code, :source_file, :source_line
    sig { params(name: String, type: String, required: T::Boolean, default: T::Boolean, default_code: T.nilable(String), source_file: T.nilable(String), source_line: Integer).void }
    def initialize(name:, type:, required: false, default: false, default_code: nil, source_file: nil, source_line: 0)
      @name, @type, @required, @default = name, type, required, default
      @default_code, @source_file, @source_line = default_code, source_file, source_line
    end
  end

  class ComponentManifest
    extend T::Sig
    ATTRIBUTES = %i[tag_name class_name chi_file html_template css bindings events helper_chi source_file source_line method_lines props emits style_resources capabilities package_id dependencies formatting attribute_conditionals attribute_hashes].freeze
    attr_accessor :tag_name, :class_name, :chi_file, :html_template, :css, :bindings, :events,
                  :helper_chi, :source_file, :source_line, :method_lines, :props, :emits,
                  :style_resources, :capabilities, :package_id, :dependencies, :formatting,
                  :attribute_conditionals, :attribute_hashes
    sig { params(tag_name: String, class_name: String, chi_file: String, html_template: String, css: String, bindings: T::Array[BindingDescriptor], events: T::Array[EventDescriptor], helper_chi: T.nilable(String), source_file: T.nilable(String), source_line: Integer, method_lines: T.nilable(T::Hash[String, Integer]), props: T::Array[PropDescriptor], emits: T::Array[ComponentEventDescriptor], style_resources: T::Array[PackageResource], capabilities: T::Array[String], package_id: T.nilable(String), dependencies: T::Array[String], formatting: T::Boolean, attribute_conditionals: T::Array[T.untyped], attribute_hashes: T::Array[T.untyped]).void }
    def initialize(tag_name:, class_name:, chi_file:, html_template:, css:, bindings:, events: [], helper_chi: nil, source_file: nil, source_line: 0, method_lines: nil, props: [], emits: [], style_resources: [], capabilities: [], package_id: nil, dependencies: [], formatting: false, attribute_conditionals: [], attribute_hashes: [])
      @tag_name, @class_name, @chi_file, @html_template, @css, @bindings = tag_name, class_name, chi_file, html_template, css, bindings
      @events, @helper_chi, @source_file, @source_line = events, helper_chi, source_file, source_line
      @method_lines = T.let(method_lines || {}, T::Hash[String, Integer])
      @props, @emits, @style_resources = props, emits, style_resources
      @capabilities, @package_id, @dependencies, @formatting = capabilities, package_id, dependencies, formatting
      @attribute_conditionals, @attribute_hashes = attribute_conditionals, attribute_hashes
    end
    sig { returns(T::Array[String]) }
    def style_resource_ids = @style_resources.map(&:id)
    sig { returns(T::Array[Integer]) }
    def binding_ids = @bindings.map(&:id)
    sig { returns(T::Array[String]) }
    def event_names = @events.map(&:event).uniq
    sig { returns(T::Array[BindingDescriptor]) }
    def all_bindings
      result = []
      visit = T.let(nil, T.nilable(T.proc.params(b: BindingDescriptor).void))
      visit = lambda { |b| result << b; b.branches.each { |branch| branch.bindings.each { |child| visit&.call(child) } } }
      @bindings.each { |binding| visit.call(binding) }
      T.cast(result, T::Array[BindingDescriptor])
    end
    sig { returns(T::Array[EventDescriptor]) }
    def all_events = @events + all_bindings.flat_map { |binding| binding.branches.flat_map(&:events) }
  end
end
