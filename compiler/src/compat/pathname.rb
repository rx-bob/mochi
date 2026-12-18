# typed: ignore

# Pure-Ruby Pathname shim targeting Spinel / gem-free CRuby execution.
class Pathname
  def initialize(path)
    raw = path.is_a?(Pathname) ? path.to_s : path.to_str
    raise ArgumentError, "pathname contains null byte" if raw.include?("\0")

    @path = raw.dup
  end

  def to_s
    @path.dup
  end
  alias to_path to_s

  def inspect
    "#<Pathname:#{@path}>"
  end

  def ==(other)
    other.is_a?(Pathname) && @path == other.to_s
  end
  alias eql? ==

  def hash
    @path.hash
  end

  def absolute?
    @path.start_with?("/")
  end

  def relative?
    !absolute?
  end

  def cleanpath
    abs = absolute?
    parts = []
    @path.split("/").each do |segment|
      next if segment.empty? || segment == "."

      if segment == ".."
        if !parts.empty? && parts.last != ".."
          parts.pop
        elsif !abs
          parts << ".."
        end
      else
        parts << segment
      end
    end

    cleaned = if abs
                parts.empty? ? "/" : "/#{parts.join("/")}"
              else
                parts.empty? ? "." : parts.join("/")
              end
    Pathname.new(cleaned)
  end

  def expand_path(default_dir = ".")
    base = default_dir.is_a?(Pathname) ? default_dir.to_s : default_dir.to_s
    Pathname.new(File.expand_path(@path, base))
  end

  def relative_path_from(base_directory)
    base = base_directory.is_a?(Pathname) ? base_directory : Pathname.new(base_directory.to_s)
    if absolute? != base.absolute?
      raise ArgumentError, "different prefix: #{absolute? ? '"/"' : '""'} and #{base.to_s.inspect}"
    end

    dest_str = cleanpath.to_s
    src_str = base.cleanpath.to_s

    dest_parts = (dest_str == "/" || dest_str == ".") ? [] : dest_str.delete_prefix("/").split("/")
    src_parts = (src_str == "/" || src_str == ".") ? [] : src_str.delete_prefix("/").split("/")

    while !dest_parts.empty? && !src_parts.empty? && dest_parts.first == src_parts.first
      dest_parts.shift
      src_parts.shift
    end

    if src_parts.include?("..")
      raise ArgumentError, "base_directory has ..: #{base}"
    end

    result_parts = Array.new(src_parts.length, "..") + dest_parts
    Pathname.new(result_parts.empty? ? "." : result_parts.join("/"))
  end

  def join(*args)
    current = @path
    args.each do |arg|
      part = arg.is_a?(Pathname) ? arg.to_s : arg.to_s
      if part.start_with?("/")
        current = part
      elsif current.empty?
        current = part
      else
        current = File.join(current, part)
      end
    end
    Pathname.new(current)
  end
  alias + join

  def dirname
    Pathname.new(File.dirname(@path))
  end

  def basename(*args)
    Pathname.new(File.basename(@path, *args))
  end

  def extname
    File.extname(@path)
  end

  def exist?
    File.exist?(@path)
  end

  def file?
    File.file?(@path)
  end

  def directory?
    File.directory?(@path)
  end

  def read(*args)
    File.read(@path, *args)
  end
end
