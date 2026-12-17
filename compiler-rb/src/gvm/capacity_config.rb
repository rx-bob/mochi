# typed: strict

require "json"
require "digest"

module Mochi
  # Fixed limits compiled into one Mochi GVM artifact. This is a build input,
  # not runtime tuning.
  class CapacityConfig
    extend T::Sig

    SCHEMA_VERSION = T.let(1, Integer)
    MIN_METADATA_BYTES = T.let(4_194_304, Integer)
    INITIAL_HEAP_BYTES = T.let(4_194_304, Integer)
    DEFAULTS = T.let({
      "scratch_bytes" => 131_072, "scratch_objects" => 2_048,
      "scratch_ivars" => 2_048, "scratch_slots" => 4_096,
      "state_classes" => 512, "state_objects" => 32_768,
      "state_ivars" => 65_536, "state_slots" => 131_072,
      "state_bytes" => 8_388_608, "state_components" => 1_024,
      "promotion_depth" => 32, "bindings" => 2_048,
      "abi_call_args" => 8, "abi_bytecode_bytes" => 4_194_304,
      "ivars_per_object" => 256, "host_patch_bytes" => 65_536,
      "host_fetch_envelope_bytes" => 65_536, "host_emit_envelope_bytes" => 16_384,
      "host_event_args_bytes" => 8_192, "host_command_bytes" => 8_192,
      "host_network_pending_requests" => 256, "host_network_response_bytes" => 5_000,
      "host_network_buffer_bytes" => 4_194_304, "host_format_cache_entries" => 32,
      "host_event_queue_entries" => 256, "host_event_queue_bytes" => 2_097_152,
      "host_drag_payload_bytes" => 1_024, "host_file_handles" => 128,
      "host_file_readers" => 4, "host_file_chunk_bytes" => 8_192,
      "host_file_whole_read_bytes" => 48_000, "host_file_buffer_bytes" => 262_144,
      "goose_stack_bytes" => 65_536, "goose_stack_regions" => 40,
      "goose_guard_bytes" => 1_048_576, "wasm_stack_bytes" => 1_048_576,
      "memory_bytes" => 100_663_296
    }.freeze, T::Hash[String, Integer])

    sig { returns(T::Hash[String, Integer]) }
    attr_reader :values
    sig { returns(String) }
    attr_reader :fingerprint

    sig { params(values: T::Hash[String, Integer]).void }
    def initialize(values)
      @values = T.let(values.dup, T::Hash[String, Integer])
      validate!
      @fingerprint = T.let(Digest::SHA256.hexdigest(canonical_json), String)
    end

    sig { returns(CapacityConfig) }
    def self.default = new(DEFAULTS)

    sig { params(path: String).returns(CapacityConfig) }
    def self.read(path)
      parsed = JSON.parse(File.read(path))
      raise "capacity config must be an object" unless parsed.is_a?(Hash)
      unknown = parsed.keys - %w[schema_version capacities]
      raise "unknown capacity config field '#{unknown.first}'" unless unknown.empty?
      unless parsed["schema_version"] == SCHEMA_VERSION
        raise "capacity config schema_version must be #{SCHEMA_VERSION}"
      end
      raw = parsed["capacities"]
      raise "capacity config must contain a capacities object" unless raw.is_a?(Hash)
      values = DEFAULTS.dup
      raw.each do |key, value|
        raise "unknown capacity '#{key}'" unless DEFAULTS.key?(key)
        raise "capacity '#{key}' must be an integer" unless value.is_a?(Integer)
        values[key] = value
      end
      new(values)
    rescue JSON::ParserError => error
      raise "invalid capacity config: #{error.message}"
    end

    sig { returns(String) }
    def canonical_json
      JSON.generate({ "schema_version" => SCHEMA_VERSION,
                      "capacities" => DEFAULTS.keys.sort.to_h { |key| [key, @values.fetch(key)] } })
    end

    sig { returns(String) }
    def profile_json
      JSON.generate({ "schema_version" => SCHEMA_VERSION, "fingerprint" => @fingerprint,
                      "memory_bytes" => @values.fetch("memory_bytes"),
                      "capacities" => DEFAULTS.keys.sort.to_h { |key| [key, @values.fetch(key)] } })
    end

    sig { params(name: String).returns(Integer) }
    def [](name) = @values.fetch(name)

    sig { void }
    def validate!
      @values.each do |name, value|
        if name == "goose_guard_bytes"
          raise "capacity '#{name}' must not be negative" if value.negative?
        else
          raise "capacity '#{name}' must be positive" unless value.positive?
        end
        raise "capacity '#{name}' exceeds the supported 32-bit limit" if value > 2_147_483_647
      end
      %w[scratch_objects scratch_ivars scratch_slots scratch_bytes].each do |name|
        raise "capacity '#{name}' must be at least 4" if @values.fetch(name) < 4
      end
      { "state_objects" => 4_096, "state_ivars" => 4_096,
        "state_slots" => 8_192, "state_bytes" => 262_144 }.each do |name, reserve|
        raise "capacity '#{name}' must exceed the GC reserve #{reserve}" if @values.fetch(name) <= reserve
      end
      raise "capacity 'state_objects' exceeds the 15-bit arena handle limit of 32768" if @values.fetch("state_objects") > 32_768
      raise "capacity 'state_components' must not exceed 1024" if @values.fetch("state_components") > 1_024
      raise "capacity 'promotion_depth' must not exceed 256" if @values.fetch("promotion_depth") > 256
      raise "capacity 'abi_call_args' is fixed at 8 by the runtime ABI" unless @values.fetch("abi_call_args") == 8
      raise "capacity 'ivars_per_object' is fixed at 256 by the runtime ivar mask" unless @values.fetch("ivars_per_object") == 256
      raise "capacity 'goose_stack_regions' must be at least 40" if @values.fetch("goose_stack_regions") < 40
      raise "capacity 'goose_stack_bytes' must be at least 65536" if @values.fetch("goose_stack_bytes") < 65_536
      raise "capacity 'memory_bytes' must be a multiple of 65536" unless (@values.fetch("memory_bytes") % 65_536).zero?
      %w[goose_stack_bytes wasm_stack_bytes].each do |name|
        raise "capacity '#{name}' must be a multiple of 65536" unless (@values.fetch(name) % 65_536).zero?
      end
      minimum = minimum_memory_bytes
      if @values.fetch("memory_bytes") < minimum
        raise "capacity 'memory_bytes' (#{@values.fetch("memory_bytes")}) is below the fixed reservations plus the 4 MiB metadata minimum (#{minimum})"
      end
      validate_host_capacities!
    end

    sig { returns(Integer) }
    def metadata_max_bytes = @values.fetch("memory_bytes") - fixed_reservations_bytes

    sig { returns(Integer) }
    def minimum_memory_bytes = round_up_to_page(fixed_reservations_bytes + MIN_METADATA_BYTES)

    private

    sig { void }
    def validate_host_capacities!
      { "host_patch_bytes" => 1_024, "host_fetch_envelope_bytes" => 1_024,
        "host_emit_envelope_bytes" => 1_024, "host_event_args_bytes" => 512,
        "host_command_bytes" => 512, "host_network_response_bytes" => 1,
        "host_network_buffer_bytes" => 1, "host_event_queue_bytes" => 1,
        "host_drag_payload_bytes" => 1, "host_file_chunk_bytes" => 1,
        "host_file_readers" => 1, "host_file_whole_read_bytes" => 1,
        "host_file_buffer_bytes" => 1 }.each do |name, minimum|
        raise "capacity '#{name}' must be at least #{minimum}" if @values.fetch(name) < minimum
      end
      {
        "host_network_pending_requests" => "capacity 'host_network_pending_requests' exceeds the 16-bit request table limit",
        "host_format_cache_entries" => "capacity 'host_format_cache_entries' exceeds the 16-bit cache limit",
        "host_event_queue_entries" => "capacity 'host_event_queue_entries' exceeds the 16-bit queue limit",
        "host_file_handles" => "capacity 'host_file_handles' exceeds the 16-bit handle limit",
        "host_file_readers" => "capacity 'host_file_readers' exceeds the 16-bit reader limit"
      }.each do |name, message|
        raise message if @values.fetch(name) > 65_535
      end
      fetch = @values.fetch("host_fetch_envelope_bytes")
      response_wire = @values.fetch("host_network_response_bytes") * 12 + 256
      raise "network response capacity exceeds the fetch envelope after JSON envelope expansion" if response_wire > fetch
      chunk_wire = ((@values.fetch("host_file_chunk_bytes") + 2) / 3) * 4 + 256
      raise "file chunk capacity exceeds the fetch envelope after base64 expansion" if chunk_wire > fetch
      raise "file chunk and decoded binary value exceed scratch_bytes" if @values.fetch("host_file_chunk_bytes") + chunk_wire > @values.fetch("scratch_bytes")
      whole_wire = ((@values.fetch("host_file_whole_read_bytes") + 2) / 3) * 4 + 256
      raise "whole-file capacity exceeds the fetch envelope after base64 expansion" if whole_wire > fetch
      reader_count = @values.fetch("host_file_readers")
      chunk = @values.fetch("host_file_chunk_bytes")
      file_reservation = reader_count * (chunk + chunk_wire)
      raise "concurrent file chunks and envelopes exceed host_file_buffer_bytes" if file_reservation > @values.fetch("host_file_buffer_bytes")
      whole_reservation = @values.fetch("host_file_whole_read_bytes") + chunk + whole_wire + (reader_count - 1) * (chunk + chunk_wire)
      raise "whole-file read and concurrent chunks exceed host_file_buffer_bytes" if whole_reservation > @values.fetch("host_file_buffer_bytes")
      drag_wire = @values.fetch("host_drag_payload_bytes") * 6 + 256
      raise "drag payload capacity exceeds host_event_args_bytes after JSON escaping" if drag_wire > @values.fetch("host_event_args_bytes")
      queue_bytes = @values.fetch("host_event_queue_entries") * (@values.fetch("host_drag_payload_bytes") * 6 + 64)
      raise "event queue capacity exceeds host_event_queue_bytes" if queue_bytes > @values.fetch("host_event_queue_bytes")
      network_bytes = @values.fetch("host_network_pending_requests") * @values.fetch("host_network_response_bytes")
      raise "concurrent network responses exceed host_network_buffer_bytes" if network_bytes > @values.fetch("host_network_buffer_bytes")
    end

    sig { returns(Integer) }
    def fixed_reservations_bytes
      scratch_reservation_bytes + state_reservation_bytes + stack_reservation_bytes +
        abi_reservation_bytes + bridge_reservation_bytes + computed_reservation_bytes + INITIAL_HEAP_BYTES
    end

    sig { returns(Integer) }
    def scratch_reservation_bytes
      @values.fetch("scratch_bytes") + @values.fetch("scratch_objects") * 128 +
        @values.fetch("scratch_ivars") * 32 + @values.fetch("scratch_slots") * 40
    end

    sig { returns(Integer) }
    def state_reservation_bytes
      @values.fetch("state_bytes") + @values.fetch("state_objects") * (128 + 8 + 16 + 4 + 8) +
        @values.fetch("state_ivars") * (32 + 8) + @values.fetch("state_slots") * (40 + 8) + 16
    end

    sig { returns(Integer) }
    def stack_reservation_bytes = @values.fetch("goose_stack_regions") * @values.fetch("goose_stack_bytes") + @values.fetch("wasm_stack_bytes")

    sig { returns(Integer) }
    def abi_reservation_bytes = @values.fetch("abi_bytecode_bytes")

    sig { returns(Integer) }
    def bridge_reservation_bytes
      @values.fetch("host_patch_bytes") + @values.fetch("host_fetch_envelope_bytes") * 3 +
        @values.fetch("host_emit_envelope_bytes") + @values.fetch("host_event_args_bytes") +
        @values.fetch("host_command_bytes") * 2 + 262_144
    end

    sig { returns(Integer) }
    def computed_reservation_bytes = @values.fetch("bindings") * 64 + 4_096 * (24 + 256 * 4)

    sig { params(bytes: Integer).returns(Integer) }
    def round_up_to_page(bytes) = ((bytes + 65_535) / 65_536) * 65_536
  end
end
