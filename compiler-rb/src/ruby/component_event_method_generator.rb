# typed: strict

require "sorbet-runtime"
require_relative "../webcomponents/binding_manifest"
require_relative "inject_utils"

module Mochi
  class ComponentEventMethodGenerator
    extend T::Sig
    METHOD_NAME = T.let("emit", String)

    sig { params(ruby_code: String, class_name: String, events: T::Array[ComponentEventDescriptor]).returns(String) }
    def self.inject_methods_into_class(ruby_code, class_name, events)
      return ruby_code if events.empty?
      insertion = InjectUtils.find_class_end_line_start(ruby_code, class_name)
      insertion ? InjectUtils.insert_code(ruby_code, insertion, generate_method) : ruby_code
    end

    sig { returns(String) }
    def self.generate_method
      "\n  # auto-generated child event emitter\n  def #{METHOD_NAME}(__mochi_event, __mochi_payload = {})\n    Mochi.emit_child(__mochi_event.to_s, __mochi_payload)\n  end\n"
    end
  end
end
