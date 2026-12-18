# typed: ignore

module FileUtils
  COPY_CHUNK_SIZE = 65_536

  def self.mkdir_p(list, mode: nil)
    paths = list.is_a?(Array) ? list : [list]
    paths.each do |raw|
      path = raw.to_s
      next if path.empty?
      ensure_dir(path, mode)
    end
    list
  end

  def self.cp(src, dest, preserve: false)
    if src.is_a?(Array)
      dest_str = dest.to_s
      raise Errno::ENOTDIR, dest_str unless File.directory?(dest_str)
      src.each do |entry|
        s = entry.to_s
        copy_file(s, File.join(dest_str, File.basename(s)), preserve)
      end
    else
      s = src.to_s
      d = dest.to_s
      target = File.directory?(d) ? File.join(d, File.basename(s)) : d
      copy_file(s, target, preserve)
    end
    nil
  end

  def self.cp_r(src, dest, preserve: false, remove_destination: false)
    dest_str = dest.to_s
    if src.is_a?(Array)
      raise Errno::ENOTDIR, dest_str unless File.directory?(dest_str)
      src.each do |entry|
        s = entry.to_s
        copy_entry(s, File.join(dest_str, File.basename(s)), preserve, remove_destination)
      end
    elsif File.directory?(dest_str)
      s = src.to_s
      copy_entry(s, File.join(dest_str, File.basename(s)), preserve, remove_destination)
    else
      copy_entry(src.to_s, dest_str, preserve, remove_destination)
    end
    nil
  end

  def self.mv(src, dest)
    dest_str = dest.to_s
    if src.is_a?(Array)
      raise Errno::ENOTDIR, dest_str unless File.directory?(dest_str)
      src.each do |entry|
        s = entry.to_s
        move_entry(s, File.join(dest_str, File.basename(s)))
      end
    else
      s = src.to_s
      target = File.directory?(dest_str) ? File.join(dest_str, File.basename(s)) : dest_str
      move_entry(s, target)
    end
    nil
  end

  def self.rm_rf(list)
    paths = list.is_a?(Array) ? list : [list]
    paths.each do |entry|
      remove_entry(entry.to_s)
    end
    nil
  end

  class << self
    private

    def ensure_dir(path, mode)
      clean = path.length > 1 ? path.sub(%r{/+\z}, "") : path
      return if clean.empty? || File.directory?(clean)

      if File.exist?(clean) || File.symlink?(clean)
        raise Errno::EEXIST, clean
      end

      parent = File.dirname(clean)
      ensure_dir(parent, mode) unless parent == clean || parent == "."

      begin
        mode ? Dir.mkdir(clean, mode) : Dir.mkdir(clean)
      rescue Errno::EEXIST
        raise unless File.directory?(clean)
      end
    end

    def copy_file(src, dst, preserve)
      if (File.exist?(dst) || File.symlink?(dst)) && File.expand_path(src) == File.expand_path(dst)
        raise ArgumentError, "same file: #{src} and #{dst}"
      end

      stat = File.stat(src)
      existed = File.exist?(dst)
      File.open(src, "rb") do |input|
        File.open(dst, "wb", stat.mode & 0o777) do |output|
          chunk = "".b
          while input.read(COPY_CHUNK_SIZE, chunk)
            output.write(chunk)
          end
        end
      end
      File.chmod(stat.mode & 0o777, dst) if existed || preserve
      File.utime(stat.atime, stat.mtime, dst) if preserve
    end

    def copy_entry(src, dst, preserve, remove_destination)
      stat = File.lstat(src)
      if remove_destination && (File.exist?(dst) || File.symlink?(dst))
        remove_entry(dst)
      end

      if stat.symlink?
        File.unlink(dst) if File.exist?(dst) || File.symlink?(dst)
        File.symlink(File.readlink(src), dst)
      elsif stat.directory?
        Dir.mkdir(dst) unless File.directory?(dst)
        Dir.children(src).each do |child|
          copy_entry(File.join(src, child), File.join(dst, child), preserve, remove_destination)
        end
        File.chmod(stat.mode & 0o777, dst) if preserve
        File.utime(stat.atime, stat.mtime, dst) if preserve
      else
        copy_file(src, dst, preserve)
      end
    end

    def move_entry(src, target)
      if (File.exist?(target) || File.symlink?(target)) && File.expand_path(src) == File.expand_path(target)
        raise ArgumentError, "same file: #{src} and #{target}"
      end

      begin
        File.rename(src, target)
      rescue Errno::EXDEV
        copy_entry(src, target, true, true)
        remove_entry(src)
      end
    end

    def remove_entry(path)
      return if path.empty?

      stat = File.lstat(path)
      if stat.symlink? || !stat.directory?
        File.unlink(path)
      else
        Dir.children(path).each do |child|
          remove_entry(File.join(path, child))
        end
        Dir.rmdir(path)
      end
    rescue Errno::ENOENT
      nil
    end
  end
end
