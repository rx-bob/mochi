# typed: strict

require "sorbet-runtime"
require_relative "../html/html_dom"
require_relative "../html/each_row_compiler"
require_relative "../html/template_attributes"
require_relative "../html/html_attributes"
require_relative "binding_manifest"

module Mochi
  class ComponentPropAttributes
    extend T::Sig
    sig { params(manifests: T::Array[ComponentManifest]).void }
    def self.apply(manifests)
      boolean_props = {}
      manifests.each do |manifest|
        manifest = T.unsafe(manifest)
        names = manifest.props.map { |prop| prop.name.gsub("_", "-") }.select { |name| HtmlAttributes.kind(name) == "boolean" }
        boolean_props[manifest.tag_name] = names unless names.empty?
      end
      return if boolean_props.empty?
      manifests.each do |manifest|
        manifest = T.unsafe(manifest)
        resolve(manifest.html_template, manifest.bindings, EachRowDomContext.new, boolean_props)
      end
    end

    sig { params(html: String, bindings: T::Array[BindingDescriptor], context: EachRowDomContext, props: T::Hash[String, T::Array[String]]).void }
    def self.resolve(html, bindings, context, props)
      root = EachRowCompiler.fragment_root(html, context)
      bindings.each do |binding|
        if binding.kind == "attr" && (name = binding.attr_name) && root
          node = binding.path.reduce(root) do |current, index|
            T.unsafe(current).children[index]
          end
          names = props[T.unsafe(node)&.name.to_s]
          binding.attr_kind = "text" if names&.include?(name)
        end
        binding.branches.each do |branch|
          resolve(branch.html_template, branch.bindings,
            EachRowDomContext.new(tag: branch.context_tag, namespace: branch.context_namespace), props)
        end
        next unless (rows = binding.each_rows)
        rows.each_template do |fragment|
          slots = []
          TemplateAttributes.scan(fragment.template).each do |attribute|
            names = props[attribute.tag.downcase]
            next unless names&.include?(attribute.name.downcase)
            attribute.value(fragment.template).scan(EachRowCompiler::SENTINEL_PATTERN).each do |slot|
              slots << T.must(T.cast(slot, T::Array[String]).first).to_i
            end
          end
          fragment.bindings.each do |row_binding|
            if slots.include?(row_binding.slot) && row_binding.kind == "attr"
              row_binding.attr_kind = "text"
            end
          end
        end
      end
    end
  end
end
