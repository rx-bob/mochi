# typed: ignore

require_relative "fileutils"
require_relative "securerandom"

class Dir
  def self.tmpdir
    [ENV["TMPDIR"], ENV["TMP"], ENV["TEMP"], "/tmp"].each do |candidate|
      next if candidate.nil? || candidate.empty?

      clean = candidate.length > 1 ? candidate.sub(%r{/+\z}, "") : candidate
      return clean if File.directory?(clean) && File.writable?(clean)
    end
    "/tmp"
  end

  def self.mktmpdir(prefix_suffix = nil, *rest)
    base_dir = rest.empty? || rest[0].nil? ? Dir.tmpdir : rest[0].to_s
    prefix, suffix = case prefix_suffix
                     when nil
                       ["d", ""]
                     when String
                       [prefix_suffix, ""]
                     when Array
                       [prefix_suffix[0].to_s, prefix_suffix[1].to_s]
                     else
                       raise ArgumentError, "unexpected prefix_suffix: #{prefix_suffix.inspect}"
                     end

    path = nil
    100.times do
      candidate = File.join(base_dir, "#{prefix}#{Process.pid}-#{SecureRandom.hex(6)}#{suffix}")
      begin
        Dir.mkdir(candidate, 0o700)
        path = candidate
        break
      rescue Errno::EEXIST
        next
      end
    end
    raise "Unable to create temporary directory in #{base_dir}" unless path

    if block_given?
      begin
        yield path
      ensure
        FileUtils.rm_rf(path)
      end
    else
      path
    end
  end
end
