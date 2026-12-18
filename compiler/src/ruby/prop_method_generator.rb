# typed: strict

require "sorbet-runtime"
require "json"
require_relative "../webcomponents/binding_manifest"
require_relative "inject_utils"

module Mochi
  class PropMethodGenerator
    extend T::Sig
    METHOD_NAME = T.let("__mochi_apply_props", String)

    sig { params(ruby_code: String, class_name: String, props: T::Array[PropDescriptor]).returns(String) }
    def self.inject_methods_into_class(ruby_code, class_name, props)
      return ruby_code if props.empty?
      insertion = InjectUtils.find_class_end_line_start(ruby_code, class_name)
      insertion ? InjectUtils.insert_code(ruby_code, insertion, generate_method(props)) : ruby_code
    end

    sig { params(props: T::Array[PropDescriptor]).returns(String) }
    def self.generate_method(props)
      generated = +"\n  # auto-generated declared prop installation\n  def #{METHOD_NAME}(__mochi_props, __mochi_initial)\n"
      props.each do |prop|
        generated << "    if __mochi_props.key?(#{prop.name.to_json})\n"
        generated << "      @#{prop.name} = __mochi_props[#{prop.name.to_json}]\n"
        generated << "    elsif __mochi_initial\n"
        generated << "      @#{prop.name} = #{prop.default_code || "nil"}\n"
        generated << "    end\n"
      end
      generated << "    nil\n  end\n"
    end
  end
end
