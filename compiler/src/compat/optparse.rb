# typed: ignore

# Pure-Ruby OptionParser shim targeting Spinel / gem-free CRuby execution.
class OptionParser
  class ParseError < StandardError
    attr_reader :args

    def initialize(*args)
      if args.length == 2 && args[0].is_a?(Array)
        @args = args[0]
        super(args[1])
      elsif args.length == 1 && args[0].is_a?(Array)
        @args = args[0]
        super(@args.join(" "))
      else
        @args = args.map(&:to_s)
        super(args.first.to_s)
      end
    end

    def set_option(opt, _eq = nil)
      @args = [opt] if @args.empty?
      self
    end
  end

  class InvalidOption < ParseError; end
  class MissingArgument < ParseError; end
  class NeedlessArgument < ParseError; end
  class AmbiguousOption < ParseError; end

  class Switch
    attr_reader :short, :short_arg, :long, :long_arg, :arg_mode, :description, :block

    def initialize(short:, short_arg:, long:, long_arg:, arg_mode:, description:, block:)
      @short = short
      @short_arg = short_arg
      @long = long
      @long_arg = long_arg
      @arg_mode = arg_mode
      @description = description
      @block = block
    end

    def summarize(indent, width)
      short_part = if @short
                     if @long
                       @short_arg && @long_arg ? @short : (@short_arg ? "#{@short} #{@short_arg}" : @short)
                     else
                       @short_arg ? "#{@short} #{@short_arg}" : @short
                     end
                   end

      long_part = if @long
                    @long_arg ? "#{@long}=#{@long_arg}" : @long
                  end

      left = if short_part && long_part
               "#{short_part}, #{long_part}"
             elsif short_part
               short_part
             elsif long_part
               "    #{long_part}"
             else
               ""
             end

      if @description.empty?
        "#{indent}#{left}"
      elsif left.length > width
        "#{indent}#{left}\n#{indent}#{" " * (width + 1)}#{@description}"
      else
        "#{indent}#{left.ljust(width + 1)}#{@description}"
      end
    end
  end

  attr_accessor :banner, :summary_width, :summary_indent

  def initialize(banner = nil, width = 32, indent = "    ")
    @banner = banner
    @summary_width = width
    @summary_indent = indent
    @switches = []
    @short_map = {}
    @long_map = {}
    yield self if block_given?
  end

  def on(*opts, &block)
    short = nil
    short_arg = nil
    long = nil
    long_arg = nil
    descriptions = []

    opts.each do |opt|
      next unless opt.is_a?(String)

      if opt.start_with?("--")
        long, long_arg = parse_long_spec(opt)
      elsif opt.start_with?("-") && opt.length >= 2
        short, short_arg = parse_short_spec(opt)
      else
        descriptions << opt
      end
    end

    arg_mode = if long_arg || short_arg
                 optional_arg_name?(long_arg || short_arg) ? :optional : :required
               else
                 :none
               end

    switch = Switch.new(
      short: short,
      short_arg: short_arg,
      long: long,
      long_arg: long_arg,
      arg_mode: arg_mode,
      description: descriptions.join(" "),
      block: block
    )
    @switches << switch
    @short_map[short] = switch if short
    @long_map[long] = switch if long
    self
  end
  alias define on

  def to_s
    lines = []
    lines << @banner.to_s if @banner
    @switches.each do |switch|
      lines << switch.summarize(@summary_indent, @summary_width)
    end
    lines.empty? ? "" : "#{lines.join("\n")}\n"
  end
  alias help to_s

  def parse!(argv = ARGV)
    remaining = []
    queue = argv.dup
    while !queue.empty?
      arg = queue.shift
      if arg == "--"
        remaining.concat(queue)
        break
      elsif arg.start_with?("--")
        handle_long_option(arg, queue)
      elsif arg.start_with?("-") && arg.length > 1
        handle_short_option(arg, queue)
      else
        remaining << arg
      end
    end
    argv.replace(remaining)
    argv
  end
  alias order! parse!
  alias permute! parse!

  def parse(argv = ARGV)
    copy = argv.dup
    parse!(copy)
  end

  private

  def parse_long_spec(spec)
    eq = spec.index("=")
    if eq
      [spec[0, eq], spec[(eq + 1)..]]
    else
      space = spec.index(" ")
      if space
        [spec[0, space], spec[(space + 1)..].lstrip]
      else
        [spec, nil]
      end
    end
  end

  def parse_short_spec(spec)
    space = spec.index(" ")
    if space
      [spec[0, space], spec[(space + 1)..].lstrip]
    elsif spec.length > 2
      [spec[0, 2], spec[2..]]
    else
      [spec, nil]
    end
  end

  def optional_arg_name?(name)
    !name.nil? && name.start_with?("[") && name.end_with?("]")
  end

  def handle_long_option(arg, queue)
    eq = arg.index("=")
    name = eq ? arg[0, eq] : arg
    has_eq = !eq.nil?
    val = has_eq ? arg[(eq + 1)..] : nil

    switch = @long_map[name]
    unless switch
      raise InvalidOption.new([arg], "invalid option: #{arg}")
    end

    case switch.arg_mode
    when :none
      if has_eq
        raise NeedlessArgument.new([arg], "needless argument: #{arg}")
      end
      invoke_switch(switch, !name.start_with?("--no-"))
    when :required
      if has_eq
        invoke_switch(switch, val)
      elsif !queue.empty?
        invoke_switch(switch, queue.shift)
      else
        raise MissingArgument.new([name], "missing argument: #{name}")
      end
    when :optional
      if has_eq
        invoke_switch(switch, val)
      else
        invoke_switch(switch, nil)
      end
    end
  end

  def handle_short_option(arg, queue)
    flag = arg[0, 2]
    rest = arg.length > 2 ? arg[2..] : nil
    switch = @short_map[flag]
    unless switch
      raise InvalidOption.new([arg], "invalid option: #{arg}")
    end

    case switch.arg_mode
    when :none
      invoke_switch(switch, true)
      if rest && !rest.empty?
        handle_short_option("-#{rest}", queue)
      end
    when :required
      if rest && !rest.empty?
        invoke_switch(switch, rest)
      elsif !queue.empty?
        invoke_switch(switch, queue.shift)
      else
        raise MissingArgument.new([flag], "missing argument: #{flag}")
      end
    when :optional
      invoke_switch(switch, rest && !rest.empty? ? rest : nil)
    end
  end

  def invoke_switch(switch, value)
    return unless switch.block

    switch.block.call(value)
  end
end
