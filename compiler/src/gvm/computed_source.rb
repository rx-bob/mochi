# typed: true

require "set"
require "sorbet-runtime"
require_relative "../tree-sitter/ruby_parser"

module Mochi
  class ComputedSource
    extend T::Sig
    Declaration = Struct.new(:node, :name, :dependencies)

    sig { params(source: String, path: String, offset: Integer, erase: T::Boolean).returns(String) }
    def self.prepare(source, path, offset = 1, erase: false)
      return source unless source.include?("computed")
      parser = TreeSitter::RubyParser.new
      tree = parser.parse(source)
      edits = T.let([], T::Array[[Integer, Integer, String]])
      visit(tree.root_node, path, offset, erase, edits)
      edits.sort_by(&:first).reverse_each do |start_byte, end_byte, replacement|
        source = source.byteslice(0, [start_byte, 0].max).to_s + replacement + source.byteslice(end_byte, [source.bytesize - end_byte, 0].max).to_s
      end
      source
    ensure
      tree&.close
      parser&.close
    end

    private

    sig { params(node: TreeSitter::Node, path: String, offset: Integer, message: String).returns(T.noreturn) }
    def self.fail_at(node, path, offset, message)
      raise "#{path}:#{node.start_point.row + offset}: computed #{message}"
    end

    sig { params(node: TreeSitter::Node).returns(T::Array[TreeSitter::Node]) }
    def self.children(node)
      result = []
      node.each_named_child { |child| result << child }
      T.cast(result, T::Array[TreeSitter::Node])
    end

    sig { params(node: TreeSitter::Node, path: String, offset: Integer, erase: T::Boolean, edits: T::Array[[Integer, Integer, String]]).void }
    def self.visit(node, path, offset, erase, edits)
      if node.type == "class" && (body = node.child_by_field_name("body"))
        declarations = T.let({}, T::Hash[String, Declaration])
        methods = T.let({}, T::Hash[String, TreeSitter::Node])
        roots = Set.new
        collect_roots(body, roots)
        children(body).each do |child|
          if child.type == "method"
            name_node = child.child_by_field_name("name")
            methods[T.must(name_node).text] = child if name_node
          end
          next unless %w[call command].include?(child.type) && !child.child_by_field_name("receiver")
          next unless child.child_by_field_name("method")&.text == "computed"
          args_node = child.child_by_field_name("arguments")
          args = args_node ? children(T.must(args_node)) : []
          unless args.length == 2 && T.must(args[0]).type == "simple_symbol" && T.must(args[1]).type == "pair" && T.must(args[1]).child_by_field_name("key")&.text == "depends_on"
            fail_at(child, path, offset, "expects :method, depends_on: [:@root, :other_computed]")
          end
          dependency_node = T.must(T.must(args[1]).child_by_field_name("value"))
          unless dependency_node.type == "array" && children(dependency_node).all? { |dependency| dependency.type == "simple_symbol" }
            fail_at(dependency_node, path, offset, "dependencies must be literal symbols")
          end
          name = T.must(args[0]).text.delete_prefix(":")
          fail_at(child, path, offset, "cannot declare initialize") if name == "initialize"
          fail_at(child, path, offset, "duplicate declaration #{name}") if declarations.key?(name)
          dependencies = children(dependency_node).map { |dependency| dependency.text.delete_prefix(":") }.uniq
          declarations[name] = Declaration.new(child, name, dependencies)
        end
        flattened = T.let({}, T::Hash[String, T::Array[String]])
        declarations.each do |name, declaration|
          method = methods[name]
          fail_at(declaration.node, path, offset, "unknown method #{name}") unless method
          if (parameters = T.must(method).child_by_field_name("parameters")) && !children(parameters).empty?
            fail_at(parameters, path, offset, "method #{name} must take no arguments")
          end
          resolved = flatten(name, declarations, roots, flattened, Set.new, path, offset)
          fail_at(declaration.node, path, offset, "#{name} exceeds 256 root dependencies") if resolved.length > 256
        end
        declarations.each do |name, declaration|
          validate_body(T.must(methods[name]), name, methods, declarations, T.must(flattened[name]).to_set,
            declaration.dependencies.to_set, Set.new, path, offset)
          original = declaration.node.text
          replacement = if erase
                          original.gsub(/[^\n]/, " ")
                        else
                          "__mochi_computed(:#{name}, [#{T.must(flattened[name]).map { |dependency| ":#{dependency}" }.join(", ")}])" + ("\n" * original.count("\n"))
                        end
          edits << [declaration.node.start_byte, declaration.node.end_byte, replacement]
        end
      end
      node.each_named_child { |child| visit(child, path, offset, erase, edits) }
    end

    sig { params(node: TreeSitter::Node, roots: T::Set[String]).void }
    def self.collect_roots(node, roots)
      roots.add(node.text) if node.type == "instance_variable" && node.text != "@tag_name"
      if node.type == "call" && node.child_by_field_name("method")&.text == "prop"
        arguments = node.child_by_field_name("arguments")
        first = arguments && children(arguments).first
        roots.add("@#{T.must(first).text.delete_prefix(":")}") if first && T.must(first).type == "simple_symbol"
      end
      node.each_named_child { |child| collect_roots(child, roots) }
    end

    sig { params(name: String, declarations: T::Hash[String, Declaration], roots: T::Set[String], flattened: T::Hash[String, T::Array[String]], visiting: T::Set[String], path: String, offset: Integer).returns(T::Array[String]) }
    def self.flatten(name, declarations, roots, flattened, visiting, path, offset)
      return T.must(flattened[name]) if flattened.key?(name)
      declaration = T.must(declarations[name])
      fail_at(declaration.node, path, offset, "dependency cycle at #{name}") if visiting.include?(name)
      visiting.add(name)
      result = []
      declaration.dependencies.each do |dependency|
        if dependency.start_with?("@") && roots.include?(dependency)
          result << dependency
        elsif declarations.key?(dependency)
          result.concat(flatten(dependency, declarations, roots, flattened, visiting, path, offset))
        else
          fail_at(declaration.node, path, offset, "unknown dependency #{dependency} for #{name}")
        end
      end
      visiting.delete(name)
      flattened[name] = result.uniq
    end

    sig { params(node: TreeSitter::Node, locals: T::Set[String]).void }
    def self.collect_local_targets(node, locals)
      if node.type == "identifier"
        locals.add(node.text)
      elsif %w[method_parameters block_parameters left_assignment_list destructured_left_assignment rest_assignment].include?(node.type)
        node.each_named_child { |child| collect_local_targets(child, locals) }
      elsif (name = node.child_by_field_name("name")) && name.type == "identifier"
        locals.add(name.text)
      end
    end

    sig { params(node: TreeSitter::Node).returns(T::Boolean) }
    def self.state_target?(node)
      return true if %w[instance_variable class_variable global_variable constant].include?(node.type)
      return true if node.type == "element_reference" && node.text.start_with?("@")
      return children(node).any? { |child| state_target?(child) } if %w[left_assignment_list destructured_left_assignment rest_assignment].include?(node.type)
      false
    end

    sig { params(node: TreeSitter::Node, owner: String, methods: T::Hash[String, TreeSitter::Node], declarations: T::Hash[String, Declaration], roots: T::Set[String], dependencies: T::Set[String], visited: T::Set[String], path: String, offset: Integer, locals: T::Set[String]).void }
    def self.validate_body(node, owner, methods, declarations, roots, dependencies, visited, path, offset, locals = Set.new)
      if node.type == "method"
        locals = Set.new
        if (parameters = node.child_by_field_name("parameters"))
          collect_local_targets(parameters, locals)
          validate_body(parameters, owner, methods, declarations, roots, dependencies, visited, path, offset, locals)
        end
        body = node.child_by_field_name("body")
        validate_body(body, owner, methods, declarations, roots, dependencies, visited, path, offset, locals) if body
        return
      end
      if %w[block do_block].include?(node.type)
        locals = locals.dup
        parameters = node.child_by_field_name("parameters")
        collect_local_targets(parameters, locals) if parameters
      end
      if node.type == "instance_variable" && !roots.include?(node.text)
        fail_at(node, path, offset, "undeclared dependency #{node.text} in #{owner}")
      end
      if %w[assignment operator_assignment multiple_assignment].include?(node.type)
        left = node.child_by_field_name("left")
        collect_local_targets(left, locals) if left
        fail_at(node, path, offset, "#{owner} must not write state") if left && state_target?(left)
      end
      if %w[call command identifier].include?(node.type)
        receiver = node.child_by_field_name("receiver")
        method_node = node.type == "identifier" ? nil : node.child_by_field_name("method")
        name = node.type == "identifier" ? node.text : method_node&.text.to_s
        local = node.type == "identifier" && locals.include?(name)
        if (!local && name == "emit") || receiver&.text == "Mochi" || (receiver&.type == "instance_variable" && %w[<< push pop clear delete []= concat].include?(name))
          fail_at(node, path, offset, "#{owner} must not emit effects or mutate state")
        end
        if (!receiver || receiver.text == "self") && !local
          if declarations.key?(name)
            fail_at(node, path, offset, "undeclared dependency #{name} in #{owner}") unless dependencies.include?(name)
          elsif methods.key?(name) && !visited.include?(name)
            visited.add(name)
            validate_body(T.must(methods[name]), owner, methods, declarations, roots, dependencies, visited, path, offset)
          end
        end
      end
      node.each_named_child do |child|
        next if %w[call command].include?(node.type) && node.child_by_field_name("method")&.start_byte == child.start_byte
        validate_body(child, owner, methods, declarations, roots, dependencies, visited, path, offset, locals)
      end
    end
  end
end
