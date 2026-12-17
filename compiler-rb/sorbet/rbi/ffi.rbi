module FFI
  module Library
    def ffi_lib(library); end
    def attach_function(ruby_name, native_name_or_arguments, arguments_or_result = nil, result_type = nil); end
    def typedef(native_type, alias_name); end
  end

  class Struct
    def self.layout(*fields); end
    def self.by_value; end
    def self.size; end
    def initialize(*args); end
    def [](name); end
    def []=(name, value); end
    def to_ptr; end
  end

  class Pointer
    NULL = T.let(T.unsafe(nil), Pointer)
    def self.new(address); end
    def address; end
    def null?; end
    def read_bytes(length); end
    def read_string_length(length); end
    def read(type); end
    def read_int32; end
    def read_int64; end
    def read_double; end
    def put_bytes(offset, bytes); end
  end

  class MemoryPointer < Pointer
    def self.new(type, count = 1); end
    def self.from_string(string); end
  end
end
