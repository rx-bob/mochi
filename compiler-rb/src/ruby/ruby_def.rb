# typed: strict

require "sorbet-runtime"

class RubyDef
  extend T::Sig

  sig { returns(String) }
  attr_reader :name, :file_name, :class_name
  sig { returns(T::Array[String]) }
  attr_reader :body, :parameters
  sig { returns(T.nilable(String)) }
  attr_reader :raw_string
  sig { returns(T.nilable(Integer)) }
  attr_reader :raw_string_start, :raw_string_end
  sig { returns(Integer) }
  attr_reader :start_line

  sig do
    params(name: String, file_name: String, class_name: String, body: T::Array[String],
      parameters: T::Array[String], raw_string: T.nilable(String),
      raw_string_start: T.nilable(Integer), raw_string_end: T.nilable(Integer), start_line: Integer).void
  end
  def initialize(name, file_name, class_name, body, parameters, raw_string = nil,
    raw_string_start = nil, raw_string_end = nil, start_line = 0)
    @name = T.let(name, String)
    @file_name = T.let(file_name, String)
    @class_name = T.let(class_name, String)
    @body = T.let(body, T::Array[String])
    @parameters = T.let(parameters, T::Array[String])
    @raw_string = T.let(raw_string, T.nilable(String))
    @raw_string_start = T.let(raw_string_start, T.nilable(Integer))
    @raw_string_end = T.let(raw_string_end, T.nilable(Integer))
    @start_line = T.let(start_line, Integer)
  end
end
