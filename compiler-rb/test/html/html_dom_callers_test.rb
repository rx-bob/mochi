# frozen_string_literal: true

require "minitest/autorun"

$LOAD_PATH.unshift(File.expand_path("../../src", __dir__))
require "html/dom_attributes"
require "html/html_binding_extractor"
require "html/template_expression"
require "html/each_row_compiler"
require "webcomponents/resource_manifest"
require "webcomponents/component_prop_attributes"

class HtmlDomCallersTest < Minitest::Test
  def test_nokolexbor_is_not_loaded_and_absent_from_src
    refute defined?(Nokolexbor), "Expected Nokolexbor constant not to be defined"
    src_root = File.expand_path("../../src", __dir__)
    Dir.glob(File.join(src_root, "**", "*.rb")).each do |path|
      content = File.read(path, encoding: Encoding::UTF_8)
      refute_match(/nokolexbor/i, content, "Found nokolexbor reference in #{path}")
    end
  end

  def test_dom_attributes_reads_svg_camel_case_and_ignores_non_elements
    doc = Mochi::HtmlDom.parse('<svg viewBox="0 0 10 10"><marker markerWidth="4"><!--c-->hi</marker></svg>')
    svg = doc.css("svg").first
    marker = doc.css("marker").first

    assert_equal({ "viewBox" => "0 0 10 10" }, Mochi::DomAttributes.read(svg))
    assert_equal({ "markerWidth" => "4" }, Mochi::DomAttributes.read(marker))
    assert_equal({}, Mochi::DomAttributes.read(marker.children[0]))
    assert_equal({}, Mochi::DomAttributes.read(marker.children[1]))
    assert_equal({}, Mochi::DomAttributes.read(doc))
  end

  def test_html_binding_extractor_uses_html_dom_and_preserves_svg_attributes
    html = '<svg viewBox="0 0 10 10"><circle r="{@radius}" cx="5"></circle></svg><p>{@label}</p>'
    result = Mochi::TreeSitter::HTMLBindingExtractor.extract(html)

    assert_equal '<svg viewBox="0 0 10 10"><circle cx="5"></circle></svg><p> </p>', result.html
    assert_equal 2, result.bindings.length

    circle_attr = result.bindings[0]
    assert_equal [0, 0], circle_attr.path
    assert_equal "attribute", circle_attr.type
    assert_equal "r", circle_attr.attr_name
    assert_equal "{@radius}", circle_attr.expression

    text_binding = result.bindings[1]
    assert_equal [1, 0], text_binding.path
    assert_equal "text", text_binding.type
    assert_nil text_binding.attr_name
    assert_equal "{@label}", text_binding.expression
  end

  def test_each_row_compiler_contexts_classification_and_deferred_svg_attributes
    s0 = Mochi::EachRowCompiler.sentinel(0)
    s1 = Mochi::EachRowCompiler.sentinel(1)

    tr_ctx = Mochi::EachRowDomContext.new(tag: "tr", namespace: "html")
    tr_slots = Mochi::EachRowCompiler.classify_slots("<td data-k=\"#{s0}\">#{s1}</td>", tr_ctx)
    assert_equal({ 0 => %w[attr data-k], 1 => ["text", nil] }, tr_slots)

    svg_ctx = Mochi::EachRowDomContext.new(tag: "g", namespace: "svg")
    deferred = Mochi::EachRowCompiler.inert_svg_attributes("<circle r=\"#{s0}\" cx=\"10\"></circle>", svg_ctx)
    expected_json = Mochi::HtmlDom.escape_attribute(JSON.generate({ "name" => "r", "template" => s0 }))
    assert_equal "<circle cx=\"10\" data-mochi-row-attr-0=\"#{expected_json}\"></circle>", deferred

    nested_ctx = Mochi::EachRowCompiler.context_for_marker(
      "<svg viewBox=\"0 0 10 10\"><foreignObject><div><!--if-anchor-0--></div></foreignObject></svg>",
      "if-anchor-0",
      Mochi::EachRowDomContext.new
    )
    assert_equal "div", nested_ctx.tag
    assert_equal "html", nested_ctx.namespace

    svg_nested_ctx = Mochi::EachRowCompiler.context_for_marker(
      "<svg viewBox=\"0 0 10 10\"><g><!--each-anchor-2--></g></svg>",
      "each-anchor-2",
      Mochi::EachRowDomContext.new
    )
    assert_equal "g", svg_nested_ctx.tag
    assert_equal "svg", svg_nested_ctx.namespace
  end

  def test_component_prop_attributes_resolves_boolean_named_prop_on_custom_element
    child = Mochi::ComponentManifest.new(
      tag_name: "toggle-chip",
      class_name: "ToggleChip",
      chi_file: "toggle-chip.chi",
      html_template: "",
      css: "",
      bindings: [],
      props: [Mochi::PropDescriptor.new(name: "open", type: "Boolean")]
    )
    binding = Mochi::BindingDescriptor.new(
      id: 0,
      path: [0],
      kind: "attr",
      getter_sym: "__mochi_bind_0",
      attr_name: "open",
      attr_kind: "boolean",
      template_text: "{@open}",
      getter_expr: "@open"
    )
    parent = Mochi::ComponentManifest.new(
      tag_name: "parent-view",
      class_name: "ParentView",
      chi_file: "parent-view.chi",
      html_template: "<toggle-chip></toggle-chip>",
      css: "",
      bindings: [binding]
    )

    Mochi::ComponentPropAttributes.apply([child, parent])
    assert_equal "text", binding.attr_kind
  end
end
