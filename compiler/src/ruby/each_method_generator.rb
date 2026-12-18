# typed: true

require "sorbet-runtime"
require_relative "../html/each_row_template"
require_relative "inject_utils"
require_relative "event_action_generator"
require_relative "attribute_method_generator"
require_relative "attribute_hash_generator"

module Mochi
  class EachMethodGenerator
    extend T::Sig

    sig { params(ruby_code: String, class_name: String, rows: T::Array[EachRowTemplate], arities: T::Hash[String, Integer]).returns(String) }
    def self.inject_methods_into_class(ruby_code, class_name, rows, arities = {})
      return ruby_code if rows.empty?
      insertion = InjectUtils.find_class_end_line_start(ruby_code, class_name)
      return ruby_code unless insertion
      InjectUtils.insert_code(ruby_code, insertion, generate_all_methods(rows, arities))
    end

    sig { params(rows: T::Array[EachRowTemplate], arities: T::Hash[String, Integer]).returns(String) }
    def self.generate_all_methods(rows, arities = {})
      sections = []
      rows.each do |row|
        sections << generate_rows_method(row)
        row.each_template do |fragment|
          fragment.attribute_conditionals.each do |conditional|
            sections << AttributeMethodGenerator.generate_method(conditional, "__mochi_each_#{fragment.block_id}_attr_cond_#{conditional.id}", fragment.scope)
          end
          fragment.attribute_hashes.each do |hash|
            sections << AttributeHashGenerator.generate_method(hash, "__mochi_each_#{fragment.block_id}_attr_hash_#{hash.id}", fragment.scope)
          end
        end
        row.all_events.each do |event|
          sections << generate_event_wrapper(event, arities) unless event.wrapper_sym == event.handler
        end
      end
      sections.join("\n")
    end

    sig { params(rows: T::Array[EachRowTemplate]).returns(T::Array[String]) }
    def self.generated_attribute_method_names(rows)
      names = []
      rows.each do |root|
        root.each_template do |fragment|
          fragment.attribute_conditionals.each { |conditional| names << "__mochi_each_#{fragment.block_id}_attr_cond_#{conditional.id}" }
          fragment.attribute_hashes.each { |hash| names << "__mochi_each_#{fragment.block_id}_attr_hash_#{hash.id}" }
        end
      end
      names
    end

    sig { params(row: EachRowTemplate).returns(String) }
    def self.generate_rows_method(row)
      "\n  # auto-generated list row values for block #{row.block_id}\n" \
        "  def __mochi_each_#{row.block_id}_rows\n#{render_row_statements(row, "    ")}\n" \
        "    __mochi_rows_#{row.block_id}\n  end\n"
    end

    sig { params(event: EachRowEventDescriptor, arities: T::Hash[String, Integer]).returns(String) }
    def self.generate_event_wrapper(event, arities = {})
      params = []
      assignments = []
      event.scope.each_with_index do |entry, depth|
        item_param = "__mochi_scope_#{depth}_item"
        index_param = "__mochi_scope_#{depth}_index"
        params.concat([item_param, index_param])
        assignments << "#{entry.item_name} = #{item_param}"
        assignments << "#{entry.index_name} = #{index_param}" unless entry.index_name == entry.item_name
        assignments << "index = #{index_param}" unless entry.index_name == "index" || entry.item_name == "index"
      end
      params << "__event"
      arguments = event.args.map { |argument| EventActionGenerator.ruby_argument(argument) }
      body = assignments.map { |line| "    #{line}\n" }.join
      if event.actions.empty?
        body << "    #{event.handler}(#{arguments.join(", ")})\n"
      else
        body << EventActionGenerator.statements(event.actions, arities, "    ") << "\n"
      end
      "\n  # auto-generated list row event for #{event.event}\n  def #{event.wrapper_sym}(#{params.join(", ")})\n#{body}  end\n"
    end

    sig { params(row: EachRowTemplate, indent: String).returns(String) }
    def self.render_row_statements(row, indent)
      item_param = "__mochi_item_#{row.block_id}"
      index_param = "__mochi_index_#{row.block_id}"
      result = "__mochi_rows_#{row.block_id}"
      lines = ["#{indent}#{result} = []"]
      locals = [row.item_name, row.index_name, "index"].uniq
      lines << "#{indent}(#{row.items_expression} || []).each_with_index do |#{item_param}, #{index_param}; #{locals.join(", ")}|"
      lines << "#{indent}  #{row.item_name} = #{item_param}"
      lines << "#{indent}  #{row.index_name} = #{index_param}" unless row.index_name == row.item_name
      declared = row.declared_index
      if declared && declared != row.index_name && declared != row.item_name
        lines << "#{indent}  #{declared} = #{index_param}"
      end
      lines << "#{indent}  index = #{index_param}" if row.index_name != "index" && row.item_name != "index"
      lines.concat(render_fragment_statements(row, "#{indent}  "))
      values = row.bindings.map(&:expression).join(", ")
      child_results = row.children.map { |child| "__mochi_rows_#{child.block_id}" }
      lines << "#{indent}  #{result}.push(["
      lines << "#{indent}    #{item_param},"
      lines << "#{indent}    [#{values}],"
      lines << "#{indent}    [#{child_results.join(", ")}]#{row.key_expression || !row.conditionals.empty? ? "," : ""}"
      if row.key_expression || !row.conditionals.empty?
        lines << "#{indent}    (#{row.key_expression || "nil"})#{row.conditionals.empty? ? "" : ","}"
        unless row.conditionals.empty?
          lines << "#{indent}    [#{row.conditionals.map { |conditional| "__mochi_cond_#{conditional.id}" }.join(", ")}]"
        end
      end
      lines << "#{indent}  ])"
      lines << "#{indent}end"
      lines.join("\n")
    end

    sig { params(fragment: EachRowFragment, indent: String).returns(T::Array[String]) }
    def self.render_fragment_statements(fragment, indent)
      lines = fragment.children.map { |child| render_row_statements(T.cast(child, EachRowTemplate), indent) }
      fragment.conditionals.each do |conditional|
        name = "__mochi_cond_#{conditional.id}"
        lines << "#{indent}#{name} = nil"
        conditional.branches.each_with_index do |branch, index|
          condition = conditional.conditions[index]
          keyword = index.zero? ? "if" : "elsif"
          lines << (condition ? "#{indent}#{keyword} (#{condition})" : "#{indent}else")
          lines.concat(render_fragment_statements(branch, "#{indent}  "))
          values = branch.bindings.map(&:expression).join(", ")
          children = branch.children.map { |child| "__mochi_rows_#{child.block_id}" }.join(", ")
          nested = branch.conditionals.map { |child| "__mochi_cond_#{child.id}" }.join(", ")
          lines << "#{indent}  #{name} = [#{index}, [[#{values}], [#{children}], [#{nested}]]]"
        end
        lines << "#{indent}end"
      end
      lines
    end
  end
end
