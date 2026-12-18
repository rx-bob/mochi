# typed: ignore

require_relative "tmpdir"
require_relative "securerandom"

class Tempfile
  def self.create(basename = "", tmpdir = nil, mode: 0, binmode: false)
    prefix, suffix = case basename
                     when Array
                       [basename[0].to_s, basename[1].to_s]
                     else
                       [basename.to_s, ""]
                     end
    dir = tmpdir ? tmpdir.to_s : Dir.tmpdir

    file = nil
    path = nil
    flags = File::RDWR | File::CREAT | File::EXCL
    100.times do
      candidate = File.join(dir, "#{prefix}#{Process.pid}-#{SecureRandom.hex(6)}#{suffix}")
      begin
        file = File.open(candidate, flags | mode, 0o600)
        file.binmode if binmode
        path = candidate
        break
      rescue Errno::EEXIST
        next
      end
    end
    raise "Unable to create temporary file in #{dir}" unless file && path

    if block_given?
      begin
        yield file
      ensure
        file.close unless file.closed?
        begin
          File.unlink(path)
        rescue Errno::ENOENT
          nil
        end
      end
    else
      file
    end
  end
end
