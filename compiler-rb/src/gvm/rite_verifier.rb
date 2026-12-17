# typed: true

require "sorbet-runtime"

module Mochi
  class RiteVerifier
    extend T::Sig
    OPCODE_LENGTHS = T.let({0=>1,1=>3,2=>3,3=>3,4=>3,5=>2,6=>2,7=>2,8=>2,9=>2,10=>2,11=>2,12=>2,13=>2,14=>4,15=>6,16=>3,17=>2,18=>2,19=>2,20=>2,25=>3,26=>3,29=>3,30=>3,31=>3,33=>4,34=>4,35=>2,36=>3,37=>2,38=>3,39=>4,40=>4,41=>4,42=>3,47=>4,48=>3,49=>4,50=>4,51=>3,52=>4,57=>4,61=>2,63=>1,64=>1,65=>1,66=>1,69=>2,70=>3,71=>2,72=>3,73=>4,74=>4,75=>2,76=>2,77=>2,78=>2,79=>2,80=>2,81=>2,82=>3,83=>4,84=>2,85=>3,87=>4,91=>3,92=>3,93=>2,94=>3,95=>3,96=>2,98=>3,99=>3,103=>3,104=>3,105=>3,106=>3,107=>4,108=>4,112=>2,118=>1}.freeze, T::Hash[Integer, Integer])
    OPCODE_NAMES = T.let({21 => "OP_GETGV",22 => "OP_SETGV",23 => "OP_GETSV",24 => "OP_SETSV",27 => "OP_GETCV",28 => "OP_SETCV",32 => "OP_SETMCNST",43 => "OP_EXCEPT",44 => "OP_RESCUE",45 => "OP_RAISEIF",46 => "OP_MATCHERR",53 => "OP_CALL",54 => "OP_BLKCALL",55 => "OP_SUPER",56 => "OP_ARGARY",58 => "OP_KEY_P",59 => "OP_KEYEND",60 => "OP_KARG",62 => "OP_RETURN_BLK",67 => "OP_BREAK",68 => "OP_BLKPUSH",86 => "OP_ARYSPLAT",88 => "OP_ASET",89 => "OP_APOST",90 => "OP_INTERN",97 => "OP_LAMBDA",100 => "OP_RANGE_INC",101 => "OP_RANGE_EXC",102 => "OP_OCLASS",109 => "OP_ALIAS",110 => "OP_UNDEF",111 => "OP_SCLASS",112 => "OP_TCLASS",113 => "OP_DEBUG",114 => "OP_ERR",115 => "OP_EXT1",116 => "OP_EXT2",117 => "OP_EXT3"}.freeze, T::Hash[Integer, String])

    class Unsupported < StandardError
      extend T::Sig
      extend T::Sig
      sig { returns(Integer) }; attr_reader :irep_index
      sig { returns(Integer) }; attr_reader :pc
      sig { returns(String) }; attr_reader :construct
      sig { params(construct: String, context_name: String, irep_index: Integer, pc: Integer).void }
      def initialize(construct, context_name, irep_index, pc)
        @irep_index, @pc, @construct = irep_index, pc, construct
        super("Unsupported GVM construct #{construct} in #{context_name} (IREP ##{irep_index} at pc=#{pc})")
      end
    end

    sig { params(bytecode: String, context_name: String).void }
    def self.verify!(bytecode, context_name)
      raise "Invalid RITE0400 header in #{context_name}" if bytecode.bytesize < 20 || bytecode.byteslice(0, 8) != "RITE0400"
      offset = 20
      while offset + 8 <= bytecode.bytesize
        section_id = bytecode.byteslice(offset, 4).to_s
        size = read_u32_be(bytecode, offset + 4)
        raise "Invalid RITE section in #{context_name}" if size < 8 || size > bytecode.bytesize - offset
        if section_id == "IREP"
          raise "Truncated IREP section in #{context_name}" if size < 12
          at, _next_index = verify_irep_record!(bytecode, offset + 12, offset + size, context_name, 0)
          raise "Invalid IREP section length in #{context_name}" unless at == offset + size
          return
        end
        offset += size
      end
      raise "Missing IREP section in #{context_name}"
    end

    sig { params(bytes: String, cursor: Integer, section_end: Integer, context: String, index: Integer).returns([Integer, Integer]) }
    def self.verify_irep_record!(bytes, cursor, section_end, context, index)
      raise "Truncated IREP header in #{context}" if cursor + 16 > section_end
      size = read_u32_be(bytes, cursor)
      children = read_u16_be(bytes, cursor + 8)
      catches = read_u16_be(bytes, cursor + 10)
      length = read_u32_be(bytes, cursor + 12)
      raise "Invalid IREP length in #{context}" if size < 16 || size > section_end - cursor || length > size - 16
      registers = read_u16_be(bytes, cursor + 6)
      if catches.positive?
        verify_iseq!(bytes.byteslice(cursor + 16, length).to_s, context, index, registers, children)
        raise Unsupported.new("rescue/ensure handlers", context, index, 0)
      end
      verify_iseq!(bytes.byteslice(cursor + 16, length).to_s, context, index, registers, children)
      at = cursor + size
      next_index = index + 1
      children.times do
        at, next_index = verify_irep_record!(bytes, at, section_end, context, next_index)
      end
      [at, next_index]
    end
    private_class_method :verify_irep_record!

    sig { params(iseq: String, context: String, index: Integer, registers: Integer, children: Integer).void }
    def self.verify_iseq!(iseq, context, index, registers, children)
      pc = 0
      while pc < iseq.bytesize
        op = T.must(iseq.getbyte(pc))
        if [115, 116, 117].include?(op)
          raise "Truncated extension opcode in #{context} (IREP ##{index} at pc=#{pc})" if pc + 1 >= iseq.bytesize
          extended_op = T.must(iseq.getbyte(pc + 1))
          unless [99, 106, 112].include?(extended_op)
            name = OPCODE_NAMES[extended_op] || "OP_UNKNOWN_#{extended_op}"
            raise Unsupported.new("extended #{name}", context, index, pc)
          end
          widths = {115 => [2, 1], 116 => [1, 2], 117 => [2, 2]}[op]
          operand_count = extended_op == 112 ? 1 : 2
          a_width = T.must(widths)[0]
          b_width = operand_count == 2 ? T.must(widths)[1] : 0
          operands_at = pc + 2
          raise "Truncated extension operands in #{context} (IREP ##{index} at pc=#{pc})" if operands_at + a_width + b_width > iseq.bytesize
          a = read_operand(iseq, operands_at, a_width)
          b = operand_count == 2 ? read_operand(iseq, operands_at + a_width, b_width) : 0
          validate_definition_operands!(extended_op, a, b, registers, children, context, index, pc)
          pc = operands_at + a_width + b_width
          next
        end
        length = OPCODE_LENGTHS[op]
        unless length
          name = OPCODE_NAMES[op] || "OP_UNKNOWN_#{op}"
          construct = case op
                      when 43, 44, 45 then "rescue/ensure (#{name})"
                      when 62 then "nonlocal block return (#{name})"
                      when 67 then "block break (#{name})"
                      when 100, 101 then "Range expressions (#{name}); use array[start, length] for array slicing"
                      else name
                      end
          raise Unsupported.new(construct, context, index, pc)
        end
        raise "Truncated instruction #{op} in #{context} (IREP ##{index} at pc=#{pc})" if pc + length > iseq.bytesize
        if [99, 106, 112].include?(op)
          a = T.must(iseq.getbyte(pc + 1))
          b = op == 112 ? 0 : T.must(iseq.getbyte(pc + 2))
          validate_definition_operands!(op, a, b, registers, children, context, index, pc)
        elsif op == 107
          a = T.must(iseq.getbyte(pc + 1))
          child = T.must(iseq.getbyte(pc + 3))
          validate_definition_operands!(107, a, child, registers, children, context, index, pc)
        end
        pc += length
      end
    end
    private_class_method :verify_iseq!

    sig { params(iseq: String, offset: Integer, width: Integer).returns(Integer) }
    def self.read_operand(iseq, offset, width)
      width == 1 ? T.must(iseq.getbyte(offset)) : (T.must(iseq.getbyte(offset)) << 8) | T.must(iseq.getbyte(offset + 1))
    end
    private_class_method :read_operand

    sig { params(op: Integer, a: Integer, b: Integer, registers: Integer, children: Integer, context: String, index: Integer, pc: Integer).void }
    def self.validate_definition_operands!(op, a, b, registers, children, context, index, pc)
      valid = if op == 99
                a.positive? && a < registers && b < children
              elsif op == 106
                a + 1 < registers
              elsif op == 112
                a < registers
              elsif op == 108
                a < registers && b < children
              elsif op == 107
                a <= registers && b < children
              else
                a < registers && b < children
              end
      unless valid
        raise "Invalid method-definition operand #{op}/#{a}/#{b} with #{registers} registers and #{children} children in #{context} (IREP ##{index} at pc=#{pc})"
      end
    end
    private_class_method :validate_definition_operands!

    sig { params(bytes: String, offset: Integer).returns(Integer) }
    def self.read_u16_be(bytes, offset)
      (T.must(bytes.getbyte(offset)) << 8) | T.must(bytes.getbyte(offset + 1))
    end
    private_class_method :read_u16_be

    sig { params(bytes: String, offset: Integer).returns(Integer) }
    def self.read_u32_be(bytes, offset)
      (T.must(bytes.getbyte(offset)) << 24) | (T.must(bytes.getbyte(offset + 1)) << 16) |
        (T.must(bytes.getbyte(offset + 2)) << 8) | T.must(bytes.getbyte(offset + 3))
    end
    private_class_method :read_u32_be
  end
end
