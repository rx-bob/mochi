# typed: true

require "sorbet-runtime"
require_relative "template_expression"
require_relative "event_argument"
require_relative "event_action"

module Mochi
  class EachRowBindingDescriptor
    extend T::Sig
    attr_reader :slot, :kind, :attr_name, :expression, :span, :trusted_markup
    attr_accessor :attr_kind
    sig { params(slot: Integer, kind: String, attr_name: T.nilable(String), expression: String, span: T.untyped, trusted_markup: T::Boolean, attr_kind: T.nilable(String)).void }
    def initialize(slot:, kind:, attr_name:, expression:, span: nil, trusted_markup: false, attr_kind: nil)
      @slot, @kind, @attr_name, @expression = slot, kind, attr_name, expression
      @span, @trusted_markup, @attr_kind = span, trusted_markup, attr_kind
    end
  end

  class EachRowScope
    extend T::Sig
    attr_reader :item_name, :index_name, :declared_index
    sig { params(item_name: String, index_name: String, declared_index: T.nilable(String)).void }
    def initialize(item_name:, index_name:, declared_index: nil)
      @item_name, @index_name, @declared_index = item_name, index_name, declared_index
    end
  end

  class EachRowDomContext
    extend T::Sig
    attr_reader :tag, :namespace
    sig { params(tag: String, namespace: String).void }
    def initialize(tag: "body", namespace: "html"); @tag, @namespace = tag, namespace; end
  end

  class EachRowEventDescriptor
    extend T::Sig
    attr_reader :event, :handler, :wrapper_sym, :args, :scope, :span, :component, :modifiers, :actions
    sig { params(event: String, handler: String, wrapper_sym: String, args: T::Array[EventArgumentDescriptor], scope: T::Array[EachRowScope], span: T.untyped, component: T::Boolean, modifiers: T::Array[String], actions: T::Array[T.untyped]).void }
    def initialize(event:, handler:, wrapper_sym:, args: [], scope: [], span: nil, component: false, modifiers: [], actions: [])
      @event, @handler, @wrapper_sym, @args = event, handler, wrapper_sym, args
      @scope, @span, @component, @modifiers, @actions = scope, span, component, modifiers, actions
    end
  end

  class EachRowConditional
    extend T::Sig
    attr_reader :id, :conditions, :branches, :span
    sig { params(id: Integer, conditions: T::Array[T.nilable(String)], branches: T::Array[T.untyped], span: T.untyped).void }
    def initialize(id:, conditions:, branches:, span: nil); @id, @conditions, @branches, @span = id, conditions, branches, span; end
  end

  class EachRowFragment
    extend T::Sig
    attr_reader :block_id, :template, :bindings, :events, :children, :scope, :span,
      :attribute_conditionals, :attribute_hashes, :context_tag, :context_namespace, :conditionals

    sig { params(block_id: Integer, template: String, bindings: T::Array[EachRowBindingDescriptor], events: T::Array[EachRowEventDescriptor], children: T::Array[T.untyped], scope: T::Array[EachRowScope], span: T.untyped, attribute_conditionals: T::Array[T.untyped], attribute_hashes: T::Array[T.untyped], context_tag: String, context_namespace: String, conditionals: T::Array[EachRowConditional]).void }
    def initialize(block_id:, template:, bindings:, events:, children:, scope:, span: nil, attribute_conditionals: [], attribute_hashes: [], context_tag: "body", context_namespace: "html", conditionals: [])
      @block_id, @template, @bindings, @events = block_id, template, bindings, events
      @children, @scope, @span = children, scope, span
      @attribute_conditionals, @attribute_hashes = attribute_conditionals, attribute_hashes
      @context_tag, @context_namespace, @conditionals = context_tag, context_namespace, conditionals
    end

    sig { returns(T::Array[String]) }
    def scope_names
      names = T.let([], T::Array[String])
      @scope.each do |entry|
        names << entry.item_name unless names.include?(entry.item_name)
        names << entry.index_name unless names.include?(entry.index_name)
        names << "index" unless names.include?("index")
      end
      names
    end

    sig { params(block: T.proc.params(fragment: EachRowFragment).void).void }
    def each_template(&block)
      stack = T.let([self], T::Array[EachRowFragment])
      until stack.empty?
        current = T.must(stack.pop)
        yield current
        current.conditionals.reverse_each do |conditional|
          conditional.branches.reverse_each { |branch| stack.push(T.cast(branch, EachRowFragment)) }
        end
        current.children.reverse_each { |child| stack.push(T.cast(child, EachRowFragment)) }
      end
    end

    sig { returns(T::Array[EachRowEventDescriptor]) }
    def all_events
      result = T.let([], T::Array[EachRowEventDescriptor])
      each_template { |fragment| result.concat(fragment.events) }
      result
    end
  end

  class EachRowTemplate < EachRowFragment
    extend T::Sig
    attr_reader :items_expression, :item_name, :index_name, :declared_index, :key_expression
    sig { params(block_id: Integer, items_expression: String, item_name: String, index_name: String, declared_index: T.nilable(String), template: String, bindings: T::Array[EachRowBindingDescriptor], events: T::Array[EachRowEventDescriptor], children: T::Array[T.untyped], scope: T::Array[EachRowScope], key_expression: T.nilable(String), span: T.untyped, attribute_conditionals: T::Array[T.untyped], attribute_hashes: T::Array[T.untyped], context_tag: String, context_namespace: String, conditionals: T::Array[EachRowConditional]).void }
    def initialize(block_id:, items_expression:, item_name:, index_name:, declared_index:, template:, bindings:, events:, children:, scope:, key_expression: nil, span: nil, attribute_conditionals: [], attribute_hashes: [], context_tag: "body", context_namespace: "html", conditionals: [])
      @items_expression, @item_name, @index_name = items_expression, item_name, index_name
      @declared_index, @key_expression = declared_index, key_expression
      super(block_id: block_id, template: template, bindings: bindings, events: events, children: children, scope: scope, span: span, attribute_conditionals: attribute_conditionals, attribute_hashes: attribute_hashes, context_tag: context_tag, context_namespace: context_namespace, conditionals: conditionals)
    end
  end

  class EachRowIds
    extend T::Sig
    sig { returns(Integer) }
    attr_accessor :next_id
    sig { params(next_id: Integer).void }
    def initialize(next_id); @next_id = next_id; end
    sig { returns(Integer) }
    def take
      id = @next_id
      @next_id += 1
      id
    end
  end
end
