# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "prism"

$LOAD_PATH.unshift(File.expand_path("../../src", __dir__))
require "html/html_dom"
require "sorbet/type_stripper"

class HtmlDomTest < Minitest::Test
  def test_round_trip_nested_divs_void_elements_comments_and_attributes
    html = '<div id="main" class=\'hero box\' data-flag=plain disabled>' \
           '<!-- comment > with -- arrows -->' \
           '<br><input type="text" value="hi" required>' \
           '<img src="a&amp;b.png" alt="A &quot;B&quot;">' \
           '<span>Hello &lt;world&gt; &amp; &apos;friends&apos;</span>' \
           '</div>'
    doc = Mochi::HtmlDom.parse(html)
    div = doc.children.first
    assert_equal "div", div.name
    assert_equal "main", div["id"]
    assert_equal "hero box", div["class"]
    assert_equal "plain", div["data-flag"]
    assert_equal "", div["disabled"]
    assert div.attributes["disabled"].boolean?
    refute div.attributes["id"].boolean?

    comment = div.children[0]
    assert_equal "#comment", comment.name
    refute comment.text?
    assert_equal " comment > with -- arrows ", comment.text
    assert_equal "<!-- comment > with -- arrows -->", comment.to_html

    br = div.children[1]
    input = div.children[2]
    img = div.children[3]
    span = div.children[4]
    assert_equal %w[br input img span], [br.name, input.name, img.name, span.name]
    assert_equal "a&b.png", img["src"]
    assert_equal 'A "B"', img["alt"]
    assert_equal "Hello <world> & 'friends'", span.text

    expected = '<div id="main" class="hero box" data-flag="plain" disabled>' \
               '<!-- comment > with -- arrows -->' \
               '<br><input type="text" value="hi" required>' \
               '<img src="a&amp;b.png" alt="A &quot;B&quot;">' \
               '<span>Hello &lt;world&gt; &amp; \'friends\'</span>' \
               '</div>'
    assert_equal expected, doc.inner_html
    assert_equal expected, doc.to_html
  end

  def test_all_fourteen_html_void_elements_do_not_swallow_siblings
    voids = %w[area base br col embed hr img input link meta param source track wbr]
    html = voids.map { |t| "<#{t} data-k=\"#{t}\">" }.join + "<span>after</span>"
    doc = Mochi::HtmlDom.parse("<body>#{html}</body>")
    body = doc.css("body").first
    assert_equal voids + ["span"], body.children.map(&:name)
    assert_equal "after", body.children.last.text

    html_slash = voids.map { |t| "<#{t} />" }.join + "<b>tail</b>"
    doc2 = Mochi::HtmlDom.parse(html_slash)
    assert_equal voids + ["b"], doc2.children.map(&:name)
  end

  def test_svg_attribute_casing_and_self_closing_tags
    html = '<svg viewBox="0 0 10 10" preserveAspectRatio="xMidYMid meet">' \
           '<defs><marker id="arrow" markerWidth="4" markerHeight="6" refX="2" refY="3"><path d="M0 0"/></marker></defs>' \
           '<circle cx="5" cy="5" r="3"/><text>hi</text></svg>'
    doc = Mochi::HtmlDom.parse(html)
    svg = doc.css("svg").first
    assert_equal "svg", svg.name
    assert_equal({ "viewBox" => "0 0 10 10", "preserveAspectRatio" => "xMidYMid meet" },
      svg.attributes.transform_values(&:value))

    marker = doc.css("marker").first
    assert_equal({ "id" => "arrow", "markerWidth" => "4", "markerHeight" => "6", "refX" => "2", "refY" => "3" },
      marker.attributes.transform_values(&:value))
    assert_equal ["path"], marker.children.map(&:name)

    assert_equal %w[defs circle text], svg.children.map(&:name)
    assert_equal '<svg viewBox="0 0 10 10" preserveAspectRatio="xMidYMid meet">' \
                 '<defs><marker id="arrow" markerWidth="4" markerHeight="6" refX="2" refY="3"><path d="M0 0"></path></marker></defs>' \
                 '<circle cx="5" cy="5" r="3"></circle><text>hi</text></svg>',
      doc.inner_html
  end

  def test_foreign_object_restores_html_namespace_and_nested_svg_switches_back
    html = '<svg viewBox="0 0 100 100">' \
           '<foreignObject requiredExtensions="http://example.com" width="50">' \
           '<DIV DATA-Test="1"><INPUT type="text" disabled><span>ok</span>' \
           '<SVG viewBox="0 0 4 4"><rect width="2"/></SVG>' \
           '</DIV>' \
           '</foreignObject>' \
           '<rect x="1" y="1"/>' \
           '</svg>'
    doc = Mochi::HtmlDom.parse(html)
    fo = doc.css("foreignobject").first
    assert_equal "foreignObject", fo.name
    assert_equal "http://example.com", fo["requiredExtensions"]
    assert_equal [fo], doc.css("foreignObject")

    div = fo.children.first
    assert_equal "div", div.name
    assert_equal({ "data-test" => "1" }, div.attributes.transform_values(&:value))
    assert_equal %w[input span svg], div.children.map(&:name)
    assert_equal "ok", div.children[1].text

    nested_svg = div.children[2]
    assert_equal "0 0 4 4", nested_svg["viewBox"]
    assert_equal ["rect"], nested_svg.children.map(&:name)

    svg = doc.css("svg").first
    assert_equal %w[foreignObject rect], svg.children.map(&:name)
  end

  def test_mutations_remove_attribute_set_attribute_and_content_setter
    doc = Mochi::HtmlDom.parse('<body><svg><circle r="&#xE002;0&#xE003;" cx="10"></circle></svg><p>{@name}</p></body>')
    body = doc.css("body").first
    circle = body.css("circle").first
    val = circle["r"]
    assert_equal "\uE0020\uE003", val
    circle.remove_attribute("r")
    assert_nil circle["r"]
    json = JSON.generate({ "name" => "r", "template" => val })
    circle["data-mochi-row-attr-0"] = json

    p_text = body.css("p").first.children.first
    assert p_text.text?
    assert_equal "{@name}", p_text.text
    p_text.content = " "

    assert_equal "<svg><circle cx=\"10\" data-mochi-row-attr-0=\"#{Mochi::HtmlDom.escape_attribute(json)}\"></circle></svg><p> </p>",
      body.inner_html

    p_el = body.css("p").first
    p_el.content = "a < b"
    assert_equal "a < b", p_el.text
    assert_equal "<p>a &lt; b</p>", p_el.to_html
  end

  def test_script_and_style_raw_text_elements
    html = '<script type="text/javascript">if (a < b && c > 0) { const s = "</div></scripture>"; }</script>' \
           '<style>.a > .b { content: "x & y"; }</STYLE>' \
           '<div data-ok="1">after</div>'
    doc = Mochi::HtmlDom.parse(html)
    assert_equal %w[script style div], doc.children.map(&:name)

    script = doc.children[0]
    assert_equal 'if (a < b && c > 0) { const s = "</div></scripture>"; }', script.text
    assert_equal '<script type="text/javascript">if (a < b && c > 0) { const s = "</div></scripture>"; }</script>',
      script.to_html

    style = doc.children[1]
    assert_equal '.a > .b { content: "x & y"; }', style.text
    assert_equal '<style>.a > .b { content: "x & y"; }</style>', style.to_html

    unclosed = Mochi::HtmlDom.parse("<script>x < y")
    assert_equal "x < y", unclosed.children.first.text
  end

  def test_context_wrapping_and_anchor_comments_for_each_row_compiler
    contexts = [
      ["body", "html", "<!--if-anchor-0--><div>ok</div>", "<body><!--if-anchor-0--><div>ok</div></body>"],
      ["table", "html", "<tbody><tr><td>x</td></tr></tbody>", "<table><tbody><tr><td>x</td></tr></tbody></table>"],
      ["tbody", "html", "<!--mochi-cond-1--><tr><td>x</td></tr>", "<table><tbody><!--mochi-cond-1--><tr><td>x</td></tr></tbody></table>"],
      ["tr", "html", "<td>a</td><th>b</th>", "<table><tbody><tr><td>a</td><th>b</th></tr></tbody></table>"],
      ["select", "html", "<option value=\"1\" selected>One</option>", "<select><option value=\"1\" selected>One</option></select>"],
      ["g", "svg", "<path d=\"M0 0\"></path><circle r=\"5\"/>", "<svg><g><path d=\"M0 0\"></path><circle r=\"5\"/></g></svg>"]
    ]

    contexts.each do |tag, _ns, inner, wrapped|
      doc = Mochi::HtmlDom.parse(wrapped)
      body = doc.css("body").first
      refute_nil body
      root = tag == "body" ? body : body.css(tag).first
      refute_nil root, "Expected root for #{tag}"
      assert_equal tag, root.name
      if inner.include?("<!--")
        assert_equal "#comment", root.children.first.name
      end
    end
  end

  def test_entities_utf8_and_recovery_edge_cases
    html = '<!DOCTYPE html><div title="&#123;@x&#125; &#x7B;y&#X7D; &nbsp; &unknown; & a & b">' \
           'café 🎉 a < b &amp; c << d' \
           '</div><!-- unclosed'
    doc = Mochi::HtmlDom.parse(html)
    div = doc.css("div").first
    assert_equal "{@x} {y} \u00A0 &unknown; & a & b", div["title"]
    assert_equal "café 🎉 a < b & c << d", div.text
    assert_equal Encoding::UTF_8, div.text.encoding
    assert_equal "#comment", doc.children.last.name
    assert_equal " unclosed", doc.children.last.text

    empty = Mochi::HtmlDom.parse("")
    assert_equal "", empty.inner_html
    assert_equal [], empty.children

    stray = Mochi::HtmlDom.parse("</span><div>hi</div></div>")
    assert_equal ["div"], stray.children.map(&:name)
    assert_equal "hi", stray.children.first.text

    dup = Mochi::HtmlDom.parse('<div data-a="first" data-a="second"></div>')
    assert_equal "first", dup.css("div").first["data-a"]

    el = Mochi::HtmlDom.parse("<div></div>").css("div").first
    el["data-x"] = 'a & b < c > d "e"'
    assert_equal '<div data-x="a &amp; b &lt; c &gt; d &quot;e&quot;"></div>', el.to_html
  end

  def test_sorbet_stripped_html_dom_parses_with_prism_and_runs_without_sorbet
    src_path = File.expand_path("../../src/html/html_dom.rb", __dir__)
    source = File.read(src_path, encoding: Encoding::UTF_8)
    stripped = SorbetTypeStripper.strip(source)
    refute_includes stripped, "T::Sig"
    refute_includes stripped, "T.let"
    refute_includes stripped, "T.must"
    assert_equal source.count("\n"), stripped.count("\n")

    prism_result = Prism.parse(stripped)
    assert_empty prism_result.errors
  end
end
