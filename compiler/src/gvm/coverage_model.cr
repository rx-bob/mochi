require "../html/each_row_template"
require "../html/template_expression"
require "../webcomponents/binding_manifest"

# One behavioral unit the test bundle can exercise. IDs are semantic and are
# the join key between compiler inventory and runtime events. Source spans are
# display data only and never participate in the ID.
struct CoverageUnit
  getter id : String
  getter kind : String
  getter source : TemplateSourceSpan
  getter method_name : String?
  getter event_name : String?
  getter binding_id : Int32?
  getter branch_index : Int32?
  getter block_id : Int32?
  getter conditional_id : Int32?

  def initialize(
    @id : String,
    @kind : String,
    @source : TemplateSourceSpan,
    @method_name : String? = nil,
    @event_name : String? = nil,
    @binding_id : Int32? = nil,
    @branch_index : Int32? = nil,
    @block_id : Int32? = nil,
    @conditional_id : Int32? = nil,
  )
  end
end

class DuplicateCoverageUnitError < Exception
  def initialize(component : String, id : String, source : TemplateSourceSpan, first : TemplateSourceSpan)
    super("duplicate coverage unit '#{id}' in component #{component} at #{source} (first at #{first})")
  end
end

# Builds the compiler-side coverage inventory from the descriptor model. The
# loader records runtime identities; the runner joins those to these units.
module MochiCoverage
  MOUNT      = "mount"
  HANDLER    = "handler"
  EMIT       = "emit"
  BRANCH     = "branch"
  ROW        = "row"
  ROW_BRANCH = "row_branch"

  # Returns every unit for one component in a deterministic order. Duplicate
  # IDs are a compiler bug, so they fail the build with the component and the
  # source location instead of producing an ambiguous report.
  def self.build(manifest : ComponentManifest) : Array(CoverageUnit)
    units = [] of CoverageUnit
    component_span = component_source_span(manifest)

    units << CoverageUnit.new(
      id: "component:#{manifest.class_name}#mount",
      kind: MOUNT,
      source: mount_source_span(manifest, component_span)
    )

    handler_units(manifest, component_span).each { |unit| units << unit }
    emit_units(manifest, component_span).each { |unit| units << unit }
    branch_units(manifest, component_span).each { |unit| units << unit }

    rows = row_templates(manifest)
    row_ordinals = assign_row_ordinals(rows, component_span)
    row_ordinals.each do |row, ordinal|
      units << CoverageUnit.new(
        id: "component:#{manifest.class_name}#template:row:#{ordinal}",
        kind: ROW,
        source: row.span || component_span,
        block_id: row.block_id
      )
    end
    row_ordinals.each do |row, ordinal|
      row_branch_units(manifest, row, ordinal, component_span).each { |unit| units << unit }
    end

    validate_unique!(manifest, units)
    units
  end

  # Build-path guard for duplicate IDs. Descriptor emission serializes the
  # same units when coverage mode is on.
  def self.validate!(manifest : ComponentManifest) : Nil
    build(manifest)
    nil
  end

  private def self.handler_units(manifest : ComponentManifest, component_span : TemplateSourceSpan) : Array(CoverageUnit)
    sources = {} of String => TemplateSourceSpan
    manifest.all_events.each do |event|
      method = event.method_sym
      next if method.empty?

      span = event.span || method_source_span(manifest, method, component_span)
      previous = sources[method]?
      sources[method] = span if previous.nil? || span_key(span) < span_key(previous)
    end

    sources.to_a.sort_by { |method, span| {span_key(span), method} }.map do |method, span|
      CoverageUnit.new(
        id: "component:#{manifest.class_name}#handler:#{method}",
        kind: HANDLER,
        source: span,
        method_name: method
      )
    end
  end

  private def self.emit_units(manifest : ComponentManifest, component_span : TemplateSourceSpan) : Array(CoverageUnit)
    manifest.emits.sort_by do |event|
      span = emit_source_span(manifest, event, component_span)
      {span_key(span), event.name}
    end.map do |event|
      CoverageUnit.new(
        id: "component:#{manifest.class_name}#emit:#{event.name}",
        kind: EMIT,
        source: emit_source_span(manifest, event, component_span),
        event_name: event.name
      )
    end
  end

  private def self.branch_units(manifest : ComponentManifest, component_span : TemplateSourceSpan) : Array(CoverageUnit)
    # Attribute conditionals (`class="{if ...}"`) are generated as Ruby
    # methods and never modeled as branch templates, so v1 has no branch units
    # for those arms; the coverage contract records that exclusion.
    branches = [] of Tuple(TemplateSourceSpan, Int32, Int32)
    manifest.all_bindings.each do |binding|
      binding.branches.each_with_index do |branch, index|
        branches << {branch.span || component_span, binding.id, index}
      end
    end

    branches.sort_by! { |span, binding_id, index| span_key(span) + [binding_id, index] }
    branches.map_with_index do |entry, ordinal|
      span, binding_id, branch_index = entry
      CoverageUnit.new(
        id: "component:#{manifest.class_name}#template:branch:#{ordinal}",
        kind: BRANCH,
        source: span,
        binding_id: binding_id,
        branch_index: branch_index
      )
    end
  end

  private def self.row_templates(manifest : ComponentManifest) : Array(EachRowTemplate)
    rows = [] of EachRowTemplate
    seen = [] of Int32
    manifest.all_bindings.each do |binding|
      root = binding.each_rows
      next if root.nil?
      collect_rows(root, rows, seen)
    end
    rows
  end

  private def self.collect_rows(fragment : EachRowFragment, rows : Array(EachRowTemplate), seen : Array(Int32)) : Nil
    if fragment.is_a?(EachRowTemplate) && !seen.includes?(fragment.block_id)
      seen << fragment.block_id
      rows << fragment
    end
    fragment.children.each { |child| collect_rows(child, rows, seen) }
    fragment.conditionals.each do |conditional|
      conditional.branches.each { |branch| collect_rows(branch, rows, seen) }
    end
  end

  private def self.assign_row_ordinals(rows : Array(EachRowTemplate), component_span : TemplateSourceSpan) : Array(Tuple(EachRowTemplate, Int32))
    sorted = rows.sort_by { |row| span_key(row.span || component_span) + [row.block_id] }
    sorted.map_with_index { |row, ordinal| {row, ordinal} }
  end

  private def self.row_branch_units(
    manifest : ComponentManifest,
    row : EachRowTemplate,
    row_ordinal : Int32,
    component_span : TemplateSourceSpan,
  ) : Array(CoverageUnit)
    branches = [] of Tuple(TemplateSourceSpan, EachRowConditional, Int32)
    collect_row_branches(row, branches, row.span || component_span)
    branches.sort_by! do |span, conditional, branch_index|
      span_key(span) + [conditional.id, branch_index]
    end
    branches.each_with_index.map do |entry, ordinal|
      span, conditional, branch_index = entry
      CoverageUnit.new(
        id: "component:#{manifest.class_name}#template:row:#{row_ordinal}:branch:#{ordinal}",
        kind: ROW_BRANCH,
        source: span,
        block_id: row.block_id,
        conditional_id: conditional.id,
        branch_index: branch_index
      )
    end.to_a
  end

  # Only walk this row's own conditional fragments. Nested rows own their
  # branch units and are visited by their own row entry.
  private def self.collect_row_branches(
    fragment : EachRowFragment,
    branches : Array(Tuple(TemplateSourceSpan, EachRowConditional, Int32)),
    fallback_span : TemplateSourceSpan,
  ) : Nil
    fragment.conditionals.each do |conditional|
      conditional.branches.each_with_index do |branch, index|
        branches << {branch.span || fallback_span, conditional, index}
        collect_row_branches(branch, branches, fallback_span)
      end
    end
  end

  private def self.validate_unique!(manifest : ComponentManifest, units : Array(CoverageUnit)) : Nil
    seen = {} of String => CoverageUnit
    units.each do |unit|
      if previous = seen[unit.id]?
        raise DuplicateCoverageUnitError.new(
          manifest.class_name,
          unit.id,
          unit.source,
          previous.source
        )
      end
      seen[unit.id] = unit
    end
  end

  private def self.component_source_span(manifest : ComponentManifest) : TemplateSourceSpan
    line = manifest.source_line
    TemplateSourceSpan.new(manifest.source_file || "", line, 1, line, 1, 0)
  end

  private def self.mount_source_span(manifest : ComponentManifest, fallback : TemplateSourceSpan) : TemplateSourceSpan
    line = manifest.method_lines["initialize"]?
    return fallback unless line
    TemplateSourceSpan.new(manifest.source_file || fallback.file, line, 1, line, 1, 0)
  end

  private def self.method_source_span(manifest : ComponentManifest, method : String, fallback : TemplateSourceSpan) : TemplateSourceSpan
    line = manifest.method_lines[method]?
    return fallback unless line
    TemplateSourceSpan.new(manifest.source_file || fallback.file, line, 1, line, 1, 0)
  end

  private def self.emit_source_span(manifest : ComponentManifest, event : ComponentEventDescriptor, fallback : TemplateSourceSpan) : TemplateSourceSpan
    file = event.source_file || manifest.source_file || fallback.file
    line = event.source_line
    return fallback if line <= 0
    TemplateSourceSpan.new(file, line, 1, line, 1, 0)
  end

  private def self.span_key(span : TemplateSourceSpan) : Array(Int32)
    [span.line, span.column, span.end_line, span.end_column, span.length]
  end
end
