# frozen_string_literal: true

require "minitest/autorun"

$LOAD_PATH.unshift(File.expand_path("../../src", __dir__))
require "tree-sitter/ruby_parser"
require "tree-sitter/string_extractor"
require "tree-sitter/property_extractor"
require "tree-sitter/imports_extractor"
require "tree-sitter/method_body_extractor"
require "tree-sitter/class_extractor"
require "tree-sitter/instance_var_analyzer"
require "tree-sitter/source_symbols"
require "tree-sitter/dependency_graph_generator"
require "lint/suppressions"

class PrismAdapterTest < Minitest::Test
  def parse_source(source)
    parser = Mochi::TreeSitter::RubyParser.new
    tree = parser.parse(source)
    yield tree.root_node, tree
  ensure
    tree&.close
    parser&.close
  end

  def child_types(node)
    types = []
    node.each_named_child { |child| types << child.type }
    types
  end

  def test_escape_sequences_and_string_content_parity
    source = <<~'RUBY'
      class EscProbe
        def initialize
          @double = "alpha\n\nbeta\x20\u1234\u{1f600}\123"
          @single = 'alpha\n\nbeta'
          @pct_q = %q{a\nb}
          @pct_Q = %Q{a\nb}
          @regex = %r{\d+\z}
          @sym = :"a\nb"
        end
      end
    RUBY

    parse_source(source) do |root|
      props = Mochi::TreeSitter::PropertyExtractor.extract_properties(root).to_h { |p| [p.name, p.value] }
      assert_equal "beta", props["@double"]
      assert_equal "alpha\\n\\nbeta", props["@single"]
      assert_equal "a\\nb", props["@pct_q"]

      # Double-quoted string splits on escape sequences
      cls = root.named_child(0)
      body = cls.child_by_field_name("body")
      init_m = body.named_child(0)
      init_body = init_m.child_by_field_name("body")

      double_str = init_body.named_child(0).child_by_field_name("right")
      assert_equal %w[
        string_content escape_sequence escape_sequence string_content
        escape_sequence escape_sequence escape_sequence escape_sequence
      ], child_types(double_str)

      single_str = init_body.named_child(1).child_by_field_name("right")
      assert_equal %w[string_content], child_types(single_str)

      pct_q_str = init_body.named_child(2).child_by_field_name("right")
      assert_equal %w[string_content], child_types(pct_q_str)

      pct_Q_str = init_body.named_child(3).child_by_field_name("right")
      assert_equal %w[string_content escape_sequence string_content], child_types(pct_Q_str)

      regex_node = init_body.named_child(4).child_by_field_name("right")
      assert_equal %w[escape_sequence string_content escape_sequence], child_types(regex_node)

      sym_node = init_body.named_child(5).child_by_field_name("right")
      assert_equal "delimited_symbol", sym_node.type
      assert_equal %w[string_content escape_sequence string_content], child_types(sym_node)
    end
  end

  def test_heredoc_body_spans_merge_multiline_content_and_respect_quotes
    source = <<~'RUBY'
      class HeredocComp
        def html
          <<~HTML
            <div>line1</div>
            <span>line2</span>
          HTML
        end

        def raw_text
          <<~'TXT'
            a\nb
            c
          TXT
        end
      end
    RUBY

    parse_source(source) do |root|
      methods = Mochi::TreeSitter::MethodBodyExtractor.extract_method_bodies(root, "HeredocComp", source)
      html_def = methods.fetch("html")
      assert_includes html_def.raw_string, "<div>line1</div>"
      assert_includes html_def.raw_string, "<span>line2</span>"

      cls = root.named_child(0)
      body = cls.child_by_field_name("body")
      html_method = body.named_child(0)
      range = Mochi::TreeSitter::StringExtractor.template_content_range(html_method)
      refute_nil range
      slice = source.byteslice(range[0]...range[1])
      assert_includes slice, "<div>line1</div>"
      assert_includes slice, "<span>line2</span>"

      raw_method = body.named_child(1)
      raw_info = Mochi::TreeSitter::StringExtractor.template_content_info(raw_method)
      assert_equal true, raw_info[2]
      heredoc_body = raw_method.child_by_field_name("body").named_child(1)
      assert_equal %w[heredoc_content heredoc_end], child_types(heredoc_body)
    end
  end

  def test_endless_methods_and_do_block_rescue_and_operator_setter_names
    source = <<~RUBY
      class OpsProbe
        def value = @value
        def value=(v); @value = v; end
        def ==(other); false; end
        def self.[](idx); idx; end
        alias << push

        def run(a:, b: 1)
          items.each do |x|
            x + 1
          rescue StandardError => err
            err
          end
        end
      end
    RUBY

    parse_source(source) do |root|
      cls = root.named_child(0)
      body = cls.child_by_field_name("body")

      endless = body.named_child(0)
      assert_equal "method", endless.type
      assert_equal "instance_variable", endless.child_by_field_name("body").type

      setter_m = body.named_child(1)
      assert_equal "setter", setter_m.child_by_field_name("name").type
      assert_equal "value=", setter_m.child_by_field_name("name").text

      op_m = body.named_child(2)
      assert_equal "operator", op_m.child_by_field_name("name").type
      assert_equal "==", op_m.child_by_field_name("name").text

      s_op = body.named_child(3)
      assert_equal "singleton_method", s_op.type
      assert_equal "operator", s_op.child_by_field_name("name").type

      al = body.named_child(4)
      assert_equal "alias", al.type
      assert_equal "operator", al.child_by_field_name("name").type
      assert_equal "identifier", al.child_by_field_name("alias").type

      run_m = body.named_child(5)
      params = run_m.child_by_field_name("parameters")
      assert_equal "a", params.named_child(0).child_by_field_name("name").text
      assert_equal "b", params.named_child(1).child_by_field_name("name").text

      do_blk = run_m.child_by_field_name("body").named_child(0).child_by_field_name("block")
      blk_body = do_blk.child_by_field_name("body")
      assert_equal "body_statement", blk_body.type
      rescue_n = blk_body.named_child(1)
      assert_equal "rescue", rescue_n.type
      assert_equal "exceptions", rescue_n.child_by_field_name("exceptions").type
      assert_equal "exception_variable", rescue_n.child_by_field_name("variable").type
    end
  end

  def test_unary_numbers_scope_resolution_operator_assignment_and_comments
    source = <<~RUBY
      # top comment
      class A::B < C::D
        prop :count, Integer, default: -1
        # inner comment
        def step(x)
          @count += 1
          obj.val ||= -2.5
          arr[0] += 1
          return x
        end
      end
    RUBY

    parse_source(source) do |root|
      assert_equal %w[comment class], child_types(root)
      cls = root.named_child(1)
      assert_equal "scope_resolution", cls.child_by_field_name("name").type
      assert_equal "superclass", cls.child_by_field_name("superclass").type
      assert_equal "scope_resolution", cls.child_by_field_name("superclass").named_child(0).type

      props = Mochi::TreeSitter::PropertyExtractor.extract_props(source, "test.rb")
      assert_equal 1, props.length
      assert_equal "-1", props[0].default_code

      body = cls.child_by_field_name("body")
      prop_call = body.named_child(0)
      pair = prop_call.child_by_field_name("arguments").named_child(2)
      assert_equal "unary", pair.child_by_field_name("value").type

      # Comment between prop and def stays inside body_statement, not duplicated at program
      assert_equal "comment", body.named_child(1).type

      step_m = body.named_child(2)
      step_body = step_m.child_by_field_name("body")
      assert_equal "operator_assignment", step_body.named_child(0).type
      assert_equal "operator_assignment", step_body.named_child(1).type
      assert_equal "unary", step_body.named_child(1).child_by_field_name("right").type
      assert_equal "operator_assignment", step_body.named_child(2).type
      ret = step_body.named_child(3)
      assert_equal "return", ret.type
      assert_nil ret.child_by_field_name("arguments")
      assert_equal "argument_list", ret.named_child(0).type
    end
  end
end
