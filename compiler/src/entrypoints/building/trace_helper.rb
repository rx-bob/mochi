# typed: strict

require "sorbet-runtime"

module Mochi
  # Writes the Perfetto trace packet subset used by the Crystal build tracer.
  # The format is protobuf wire data, so it does not need a native extension.
  class BuildTrace
    extend T::Sig
    SLICE_BEGIN = T.let(1, Integer)
    SLICE_END = T.let(2, Integer)

    sig { params(path: String).void }
    def initialize(path)
      @file = T.let(File.open(path, "wb"), File)
    end

    sig { params(timestamp: Integer).void }
    def write_clock_snapshot(timestamp)
      clock = field(1, 2, field(1, 0, varint(6)) + field(2, 0, varint(timestamp)))
      write_packet(field(6, 2, clock))
    end

    sig { params(pid: Integer, name: String, uuid: Integer).void }
    def write_process_descriptor(pid:, name:, uuid:)
      process = field(1, 0, varint(pid)) + field(6, 2, name.b)
      descriptor = field(1, 0, varint(uuid)) + field(3, 2, process)
      write_packet(field(60, 2, descriptor))
    end

    sig { params(pid: Integer, tid: Integer, name: String, uuid: Integer, parent_uuid: Integer).void }
    def write_thread_descriptor(pid:, tid:, name:, uuid:, parent_uuid:)
      thread = field(1, 0, varint(pid)) + field(2, 0, varint(tid)) + field(5, 2, name.b)
      descriptor = field(1, 0, varint(uuid)) + field(5, 0, varint(parent_uuid)) + field(4, 2, thread)
      write_packet(field(60, 2, descriptor))
    end

    sig { params(name: String, type: Integer, track_uuid: Integer, timestamp: Integer, sequence_id: Integer, category: T.nilable(String)).void }
    def write_event(name:, type:, track_uuid:, timestamp:, sequence_id:, category: nil)
      event = field(9, 0, varint(type)) + field(23, 2, name.b) + field(11, 0, varint(track_uuid))
      event += field(22, 2, category.b) if category
      packet = field(8, 0, varint(timestamp)) + field(10, 0, varint(sequence_id)) + field(11, 2, event)
      write_packet(packet)
    end

    sig { void }
    def close
      @file.close unless @file.closed?
    end

    private

    sig { params(field_number: Integer, wire_type: Integer, value: String).returns(String) }
    def field(field_number, wire_type, value)
      varint((field_number << 3) | wire_type) + (wire_type == 2 ? varint(value.bytesize) : "".b) + value
    end

    sig { params(value: Integer).returns(String) }
    def varint(value)
      number = value & 0xffff_ffff_ffff_ffff
      bytes = T.let([], T::Array[Integer])
      while number >= 0x80
        bytes << ((number & 0x7f) | 0x80)
        number >>= 7
      end
      bytes << number
      bytes.pack("C*")
    end

    sig { params(payload: String).void }
    def write_packet(payload)
      @file.write(field(1, 2, payload))
    end
  end

  module TraceHelper
    extend T::Sig

    sig { params(trace: T.nilable(BuildTrace), name: String, sequence_id: Integer, category: String, blk: T.proc.returns(T.untyped)).returns(T.untyped) }
    def trace_slice(trace, name, sequence_id, category = "transpile", &blk)
      trace&.write_event(name: name, type: BuildTrace::SLICE_BEGIN, track_uuid: 101,
        timestamp: Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond).to_i, sequence_id: sequence_id, category: category)
      result = blk.call
      trace&.write_event(name: name, type: BuildTrace::SLICE_END, track_uuid: 101,
        timestamp: Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond).to_i, sequence_id: sequence_id)
      result
    end
  end
end
