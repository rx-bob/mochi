# typed: strict

require "json"
require_relative "package_graph"
require_relative "../webcomponents/binding_manifest"
require_relative "../html/each_row_template"
require_relative "coverage_model"

module Mochi
  # Serializes the lazy-loading bundle contract shared by the Crystal compiler
  # and mochi-loader.js.
  class ManifestSerializer
    extend T::Sig
    COMPONENTS_DIR = T.let("components", String)

    sig do
      params(components: T::Array[MochiComponent], graph: Packaging::PackageGraph,
        resources: T::Array[PackageResource], capacity_profile: String,
        capacity_values: T::Hash[String, Integer],
        prelude_file: T.nilable(String), format_host: T.nilable(String),
        inspector_host: T.nilable(String), wasm_file: T.nilable(String),
        js_file: T.nilable(String), loader_file: T.nilable(String)).returns(String)
    end
    def self.entry_manifest(components:, graph:, resources:, capacity_profile:, capacity_values:, prelude_file: nil,
      format_host: nil, inspector_host: nil, wasm_file: nil, js_file: nil, loader_file: nil)
      document = T.let({
        "schema_version" => Packaging::SCHEMA_VERSION,
        "capacity_profile" => JSON.parse(capacity_profile)
      }, T::Hash[String, T.untyped])
      document["prelude"] = prelude_file if prelude_file
      document["format_host"] = format_host if format_host
      document["inspector_host"] = inspector_host if inspector_host
      unless graph.capabilities.empty?
        document["capabilities"] = graph.capabilities.keys.sort.to_h do |name|
          capability = graph.capabilities.fetch(name)
          row = T.let({ "version" => capability.version }, T::Hash[String, T.untyped])
          row["host"] = capability.host if capability.host
          row["operations"] = capability.operations.sort_by(&:name).to_h { |op| [op.name, op.mode] }
          row["packages"] = capability.packages.sort
          unless capability.host.nil?
            row["limits"] = capability.limit_keys.sort_by(&:first).to_h do |limit_name, capacity_key|
              [limit_name, capacity_values.fetch(capacity_key)]
            end
          end
          [name, row]
        end
      end
      document["entry_packages"] = graph.entry_packages
      document["packages"] = graph.order.to_h do |id|
        package = graph.packages.fetch(id)
        value = T.let({
          "kind" => package.kind,
          "file" => File.join(COMPONENTS_DIR, package.file)
        }, T::Hash[String, T.untyped])
        if component = package.component
          value["tag_name"] = component.manifest.tag_name
          value["class_name"] = component.manifest.class_name
        end
        value["source"] = { "file" => package.source_path, "line" => package.source_line }
        value["dependencies"] = package.dependencies.sort unless package.dependencies.empty?
        value["resources"] = package.resources.sort unless package.resources.empty?
        value["capabilities"] = package.capabilities.sort unless package.capabilities.empty?
        value["exports"] = package.exports.sort unless package.exports.empty?
        [id, value]
      end
      unless resources.empty?
        document["resources"] = resources.to_h do |resource|
          value = T.let({ "kind" => resource.kind }, T::Hash[String, T.untyped])
          value["file"] = resource.output_file if resource.output_file
          value["text"] = resource.text if resource.output_file.nil? && resource.text
          [resource.id, value]
        end
      end
      document["components"] = components.map { |component| component_index(component.manifest) }
      document["wasm_file"] = wasm_file
      document["js_file"] = js_file
      document["loader_file"] = loader_file
      JSON.generate(document)
    end

    sig { params(manifest: ComponentManifest).returns(T::Hash[String, T.untyped]) }
    def self.component_index(manifest)
      component = T.unsafe(manifest)
      value = { "tag_name" => component.tag_name, "class_name" => component.class_name,
                "descriptor" => File.join(COMPONENTS_DIR, "#{component.tag_name}.json") }
      value["package"] = component.package_id if component.package_id
      value
    end

    sig { params(manifest: ComponentManifest, coverage: T::Boolean).returns(String) }
    def self.component_descriptor(manifest, coverage: false)
      JSON.generate({ "schema_version" => Packaging::SCHEMA_VERSION }.merge(component_fields(manifest, coverage: coverage)))
    end

    sig { params(manifest: ComponentManifest, coverage: T::Boolean).returns(T::Hash[String, T.untyped]) }
    def self.component_fields(manifest, coverage: false)
      component = T.unsafe(manifest)
      fields = T.let({
        "tag_name" => component.tag_name, "class_name" => component.class_name,
        "chi_file" => component.chi_file
      }, T::Hash[String, T.untyped])
      fields["package"] = component.package_id if component.package_id
      fields["helper_chi"] = component.helper_chi if component.helper_chi
      fields["dependencies"] = component.dependencies.sort unless component.dependencies.empty?
      fields["capabilities"] = component.capabilities.sort unless component.capabilities.empty?
      fields["formatting"] = true if component.formatting
      fields["html_template"] = component.html_template
      fields["style_resources"] = component.style_resource_ids unless component.style_resources.empty?
      fields["css"] = component.css
      if component.source_file
        fields["source"] = { "file" => component.source_file, "line" => component.source_line }
        unless component.method_lines.empty?
          fields["methods"] = component.method_lines.sort.to_h
        end
      end
      fields["props"] = component.props.map { |prop| prop_hash(prop, component.source_file) } unless component.props.empty?
      fields["emits"] = component.emits.map { |event| emit_hash(event, component.source_file) } unless component.emits.empty?
      fields["bindings"] = component.bindings.map { |binding| binding_hash(binding) }
      fields["events"] = events_hash(component.events)
      if coverage
        fields["coverage"] = {
          "schema_version" => MochiCoverage::SCHEMA_VERSION,
          "units" => MochiCoverage.build(manifest).map(&:to_h)
        }
      end
      fields
    end

    sig { params(binding: BindingDescriptor).returns(T::Hash[String, T.untyped]) }
    def self.binding_hash(binding)
      value = T.let({
        "id" => binding.id, "path" => binding.path, "kind" => binding.kind
      }, T::Hash[String, T.untyped])
      value["trusted_markup"] = true if binding.trusted_markup
      value["attr_name"] = binding.attr_name
      value["attr_kind"] = binding.attr_kind if binding.attr_kind
      value["template_text"] = binding.template_text
      value["getter_sym"] = binding.getter_sym
      value["setter_sym"] = binding.setter_sym
      value["getter_expr"] = binding.getter_expr if binding.kind == "expr"
      value["template_start"] = binding.template_start if binding.template_start
      value["template_end"] = binding.template_end if binding.template_end
      value["scope"] = binding.scope unless binding.scope.empty?
      value["source"] = span_hash(binding.span) if binding.span
      value["each_rows"] = each_rows_hash(T.cast(binding.each_rows, EachRowFragment)) if binding.each_rows
      unless binding.branches.empty?
        value["branches"] = binding.branches.map do |branch|
          branch_hash(T.cast(branch, ConditionalBranchDescriptor))
        end
      end
      value
    end

    sig { params(branch: ConditionalBranchDescriptor).returns(T::Hash[String, T.untyped]) }
    def self.branch_hash(branch)
      value = T.let({
        "html_template" => branch.html_template, "context_tag" => branch.context_tag,
        "context_namespace" => branch.context_namespace
      }, T::Hash[String, T.untyped])
      value["source"] = span_hash(branch.span) if branch.span
      value["bindings"] = branch.bindings.map { |binding| binding_hash(binding) }
      value["events"] = events_hash(T.cast(branch.events, T::Array[EventDescriptor]))
      value
    end

    sig { params(rows: EachRowFragment).returns(T::Hash[String, T.untyped]) }
    def self.each_rows_hash(rows)
      value = T.let({
        "id" => rows.block_id
      }, T::Hash[String, T.untyped])
      value["keyed"] = true if rows.is_a?(EachRowTemplate) && rows.key_expression
      value["context_tag"] = rows.context_tag
      value["context_namespace"] = rows.context_namespace
      value["source"] = span_hash(rows.span) if rows.span
      value["template"] = rows.template
      value["bindings"] = rows.bindings.map do |binding|
        item = T.let({ "slot" => binding.slot, "kind" => binding.kind }, T::Hash[String, T.untyped])
        item["trusted_markup"] = true if binding.trusted_markup
        item["attr_name"] = binding.attr_name
        item["attr_kind"] = binding.attr_kind if binding.attr_kind
        item["source"] = span_hash(binding.span) if binding.span
        item
      end
      value["children"] = rows.children.map { |child| each_rows_hash(T.cast(child, EachRowFragment)) }
      unless rows.conditionals.empty?
        value["conditionals"] = rows.conditionals.map do |conditional|
          entry = T.let({ "id" => conditional.id }, T::Hash[String, T.untyped])
          entry["source"] = span_hash(conditional.span) if conditional.span
          entry["branches"] = conditional.branches.map { |branch| each_rows_hash(T.cast(branch, EachRowFragment)) }
          entry
        end
      end
      value
    end

    sig { params(events: T::Array[EventDescriptor]).returns(T::Array[T::Hash[String, T.untyped]]) }
    def self.events_hash(events)
      events.map do |event|
        value = T.let({ "path" => event.path, "event" => event.event,
                        "method_sym" => event.method_sym }, T::Hash[String, T.untyped])
        value["component"] = true if event.component
        value["modifiers"] = event.modifiers unless event.modifiers.empty?
        value["args"] = event.args.map { |arg| argument_hash(arg) }
        value
      end
    end

    sig { params(argument: T.untyped).returns(T::Hash[String, T.untyped]) }
    def self.argument_hash(argument)
      { "kind" => argument.kind, "literal_type" => argument.literal_type, "value" => argument.value }
    end

    sig { params(span: T.untyped).returns(T::Hash[String, T.untyped]) }
    def self.span_hash(span)
      { "file" => span.file, "line" => span.line, "column" => span.column,
        "end_line" => span.end_line, "end_column" => span.end_column,
        "length" => span.length }
    end

    sig { params(prop: PropDescriptor, fallback_file: T.nilable(String)).returns(T::Hash[String, T.untyped]) }
    def self.prop_hash(prop, fallback_file)
      value = { "name" => prop.name, "type" => prop.type }
      value["required"] = true if prop.required
      value["default"] = true if prop.default
      if prop.source_file || fallback_file
        value["source"] = { "file" => prop.source_file || fallback_file, "line" => prop.source_line }
      end
      value
    end

    sig { params(event: ComponentEventDescriptor, fallback_file: T.nilable(String)).returns(T::Hash[String, T.untyped]) }
    def self.emit_hash(event, fallback_file)
      value = { "name" => event.name,
                "payload" => event.payload.map { |field| { "name" => field.name, "type" => field.type } } }
      if event.source_file || fallback_file
        value["source"] = { "file" => event.source_file || fallback_file, "line" => event.source_line }
      end
      value
    end
  end
end
