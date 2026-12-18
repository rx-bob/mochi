# typed: strict

require "sorbet-runtime"
require_relative "../html/each_row_template"
require_relative "../html/template_expression"
require_relative "../webcomponents/binding_manifest"

module Mochi
  class CoverageUnit
    extend T::Sig
    sig { returns(String) }; attr_reader :id
    sig { returns(String) }; attr_reader :kind
    sig { returns(TemplateSourceSpan) }; attr_reader :source
    sig { returns(T.nilable(String)) }; attr_reader :method_name
    sig { returns(T.nilable(String)) }; attr_reader :event_name
    sig { returns(T.nilable(Integer)) }; attr_reader :binding_id
    sig { returns(T.nilable(Integer)) }; attr_reader :branch_index
    sig { returns(T.nilable(Integer)) }; attr_reader :block_id
    sig { returns(T.nilable(Integer)) }; attr_reader :conditional_id

    sig { params(id: String, kind: String, source: TemplateSourceSpan, method_name: T.nilable(String), event_name: T.nilable(String), binding_id: T.nilable(Integer), branch_index: T.nilable(Integer), block_id: T.nilable(Integer), conditional_id: T.nilable(Integer)).void }
    def initialize(id:, kind:, source:, method_name: nil, event_name: nil, binding_id: nil, branch_index: nil, block_id: nil, conditional_id: nil)
      @id = T.let(id, String)
      @kind = T.let(kind, String)
      @source = T.let(source, TemplateSourceSpan)
      @method_name = T.let(method_name, T.nilable(String))
      @event_name = T.let(event_name, T.nilable(String))
      @binding_id = T.let(binding_id, T.nilable(Integer))
      @branch_index = T.let(branch_index, T.nilable(Integer))
      @block_id = T.let(block_id, T.nilable(Integer))
      @conditional_id = T.let(conditional_id, T.nilable(Integer))
    end

    sig { returns(T::Hash[String, T.untyped]) }
    def to_h
      value = T.let({ "id" => @id, "kind" => @kind }, T::Hash[String, T.untyped])
      value["method"] = @method_name if @method_name
      value["event"] = @event_name if @event_name
      value["binding_id"] = @binding_id if @binding_id
      value["branch_index"] = @branch_index if @branch_index
      value["block_id"] = @block_id if @block_id
      value["conditional_id"] = @conditional_id if @conditional_id
      value["source"] = {
        "file" => @source.file, "line" => @source.line, "column" => @source.column,
        "end_line" => @source.end_line, "end_column" => @source.end_column,
        "length" => @source.length
      }
      value
    end
  end

  class DuplicateCoverageUnitError < StandardError
    extend T::Sig
    sig { params(component: String, id: String, source: TemplateSourceSpan, first: TemplateSourceSpan).void }
    def initialize(component, id, source, first)
      super("duplicate coverage unit '#{id}' in component #{component} at #{source} (first at #{first})")
    end
  end

  module MochiCoverage
    extend T::Sig
    MOUNT = T.let("mount", String)
    HANDLER = T.let("handler", String)
    EMIT = T.let("emit", String)
    BRANCH = T.let("branch", String)
    ROW = T.let("row", String)
    ROW_BRANCH = T.let("row_branch", String)
    SCHEMA_VERSION = T.let(1, Integer)

    sig { params(manifest: ComponentManifest).returns(T::Array[CoverageUnit]) }
    def self.build(manifest)
      manifest = T.unsafe(manifest)
      component_span = component_source_span(manifest)
      units = T.let([CoverageUnit.new(
        id: "component:#{manifest.class_name}#mount", kind: MOUNT,
        source: mount_source_span(manifest, component_span)
      )], T::Array[CoverageUnit])
      units.concat(handler_units(manifest, component_span))
      units.concat(emit_units(manifest, component_span))
      units.concat(branch_units(manifest, component_span))

      rows = row_templates(manifest)
      row_ordinals = assign_row_ordinals(rows, component_span)
      row_ordinals.each do |row, ordinal|
        units << CoverageUnit.new(id: "component:#{manifest.class_name}#template:row:#{ordinal}",
          kind: ROW, source: row.span || component_span, block_id: row.block_id)
      end
      row_ordinals.each do |row, ordinal|
        units.concat(row_branch_units(manifest, row, ordinal, component_span))
      end
      validate_unique!(manifest, units)
      units
    end

    sig { params(manifest: ComponentManifest, fallback: TemplateSourceSpan).returns(T::Array[CoverageUnit]) }
    def self.handler_units(manifest, fallback)
      component_name = component_name(manifest)
      sources = T.let({}, T::Hash[String, TemplateSourceSpan])
      manifest.all_events.each do |event|
        method = event.method_sym
        next if method.empty?
        span = T.cast(event.span || method_source_span(manifest, method, fallback), TemplateSourceSpan)
        previous = sources[method]
        sources[method] = span if previous.nil? || (span_key(span) <=> span_key(previous)) == -1
      end
      sources.to_a.sort_by { |method, span| [span_key(span), method] }.map do |method, span|
        CoverageUnit.new(id: "component:#{component_name}#handler:#{method}", kind: HANDLER,
          source: span, method_name: method)
      end
    end

    sig { params(manifest: ComponentManifest, fallback: TemplateSourceSpan).returns(T::Array[CoverageUnit]) }
    def self.emit_units(manifest, fallback)
      component = T.unsafe(manifest)
      component.emits.map { |event| [event, emit_source_span(manifest, event, fallback)] }
        .sort_by { |event, span| [span_key(span), event.name] }
        .map do |event, span|
          CoverageUnit.new(id: "component:#{component.class_name}#emit:#{event.name}",
            kind: EMIT, source: span, event_name: event.name)
        end
    end

    sig { params(manifest: ComponentManifest, fallback: TemplateSourceSpan).returns(T::Array[CoverageUnit]) }
    def self.branch_units(manifest, fallback)
      component_name = component_name(manifest)
      branches = T.let([], T::Array[[TemplateSourceSpan, Integer, Integer]])
      manifest.all_bindings.each do |binding|
        binding.branches.each_with_index do |branch, index|
          branches << [T.cast(branch.span || fallback, TemplateSourceSpan), binding.id, index]
        end
      end
      branches.sort_by! { |span, binding_id, index| span_key(span) + [binding_id, index] }
      branches.each_with_index.map do |(span, binding_id, branch_index), ordinal|
        CoverageUnit.new(id: "component:#{component_name}#template:branch:#{ordinal}",
          kind: BRANCH, source: span, binding_id: binding_id, branch_index: branch_index)
      end
    end

    sig { params(manifest: ComponentManifest).returns(T::Array[EachRowTemplate]) }
    def self.row_templates(manifest)
      rows = T.let([], T::Array[EachRowTemplate])
      seen = T.let([], T::Array[Integer])
      manifest.all_bindings.each do |binding|
        root = binding.each_rows
        collect_rows(root, rows, seen) if root.is_a?(EachRowFragment)
      end
      rows
    end

    sig { params(fragment: EachRowFragment, rows: T::Array[EachRowTemplate], seen: T::Array[Integer]).void }
    def self.collect_rows(fragment, rows, seen)
      if fragment.is_a?(EachRowTemplate) && !seen.include?(fragment.block_id)
        seen << fragment.block_id
        rows << fragment
      end
      fragment.children.each { |child| collect_rows(T.cast(child, EachRowFragment), rows, seen) }
      fragment.conditionals.each do |conditional|
        conditional.branches.each { |branch| collect_rows(T.cast(branch, EachRowFragment), rows, seen) }
      end
    end
    private_class_method :collect_rows

    sig { params(rows: T::Array[EachRowTemplate], fallback: TemplateSourceSpan).returns(T::Array[[EachRowTemplate, Integer]]) }
    def self.assign_row_ordinals(rows, fallback)
      rows.sort_by { |row| span_key(T.cast(row.span || fallback, TemplateSourceSpan)) + [row.block_id] }
        .each_with_index.map { |row, ordinal| [row, ordinal] }
    end

    sig { params(manifest: ComponentManifest, row: EachRowTemplate, row_ordinal: Integer, fallback: TemplateSourceSpan).returns(T::Array[CoverageUnit]) }
    def self.row_branch_units(manifest, row, row_ordinal, fallback)
      component_name = component_name(manifest)
      branches = T.let([], T::Array[[TemplateSourceSpan, EachRowConditional, Integer]])
      collect_row_branches(row, branches, T.cast(row.span || fallback, TemplateSourceSpan))
      branches.sort_by! { |span, conditional, index| span_key(span) + [conditional.id, index] }
      branches.each_with_index.map do |(span, conditional, branch_index), ordinal|
        CoverageUnit.new(id: "component:#{component_name}#template:row:#{row_ordinal}:branch:#{ordinal}",
          kind: ROW_BRANCH, source: span, block_id: row.block_id,
          conditional_id: conditional.id, branch_index: branch_index)
      end
    end

    sig { params(fragment: EachRowFragment, branches: T::Array[[TemplateSourceSpan, EachRowConditional, Integer]], fallback: TemplateSourceSpan).void }
    def self.collect_row_branches(fragment, branches, fallback)
      fragment.conditionals.each do |conditional|
        conditional.branches.each_with_index do |branch, index|
          branches << [T.cast(branch.span || fallback, TemplateSourceSpan), conditional, index]
          collect_row_branches(T.cast(branch, EachRowFragment), branches, fallback)
        end
      end
    end
    private_class_method :collect_row_branches

    sig { params(manifest: ComponentManifest, units: T::Array[CoverageUnit]).void }
    def self.validate_unique!(manifest, units)
      component_name = component_name(manifest)
      seen = T.let({}, T::Hash[String, CoverageUnit])
      units.each do |unit|
        if (previous = seen[unit.id])
          raise DuplicateCoverageUnitError.new(component_name, unit.id, unit.source, previous.source)
        end
        seen[unit.id] = unit
      end
    end
    private_class_method :validate_unique!

    sig { params(manifest: ComponentManifest).returns(String) }
    def self.component_name(manifest)
      T.unsafe(manifest).class_name
    end
    private_class_method :component_name

    sig { params(manifest: ComponentManifest).returns(TemplateSourceSpan) }
    def self.component_source_span(manifest)
      manifest = T.unsafe(manifest)
      line = manifest.source_line
      TemplateSourceSpan.new(file: manifest.source_file || "", line: line, column: 1,
        end_line: line, end_column: 1, length: 0)
    end
    private_class_method :component_source_span

    sig { params(manifest: ComponentManifest, fallback: TemplateSourceSpan).returns(TemplateSourceSpan) }
    def self.mount_source_span(manifest, fallback)
      manifest = T.unsafe(manifest)
      line = manifest.method_lines["initialize"]
      line ? TemplateSourceSpan.new(file: manifest.source_file || fallback.file, line: line,
        column: 1, end_line: line, end_column: 1, length: 0) : fallback
    end
    private_class_method :mount_source_span

    sig { params(manifest: ComponentManifest, method: String, fallback: TemplateSourceSpan).returns(TemplateSourceSpan) }
    def self.method_source_span(manifest, method, fallback)
      manifest = T.unsafe(manifest)
      line = manifest.method_lines[method]
      line ? TemplateSourceSpan.new(file: manifest.source_file || fallback.file, line: line,
        column: 1, end_line: line, end_column: 1, length: 0) : fallback
    end
    private_class_method :method_source_span

    sig { params(manifest: ComponentManifest, event: ComponentEventDescriptor, fallback: TemplateSourceSpan).returns(TemplateSourceSpan) }
    def self.emit_source_span(manifest, event, fallback)
      manifest = T.unsafe(manifest)
      event = T.unsafe(event)
      return fallback if event.source_line <= 0
      TemplateSourceSpan.new(file: event.source_file || manifest.source_file || fallback.file,
        line: event.source_line, column: 1, end_line: event.source_line, end_column: 1, length: 0)
    end
    private_class_method :emit_source_span

    sig { params(span: TemplateSourceSpan).returns(T::Array[Integer]) }
    def self.span_key(span)
      [span.line, span.column, span.end_line, span.end_column, span.length]
    end
    private_class_method :span_key
  end
end
