# typed: ignore

# Pure-Ruby Set shim targeting Spinel / gem-free CRuby execution.
class Set
  include Enumerable

  def self.[](*elements)
    new(elements)
  end

  def initialize(enum = nil, &block)
    @hash = {}
    return if enum.nil?

    if block
      enum.each { |item| add(block.call(item)) }
    else
      merge(enum)
    end
  end

  def initialize_copy(orig)
    super
    @hash = @hash.dup
  end

  def freeze
    @hash.freeze
    super
  end

  def size
    @hash.size
  end
  alias length size

  def empty?
    @hash.empty?
  end

  def clear
    @hash.clear
    self
  end

  def include?(element)
    @hash.key?(element)
  end
  alias member? include?
  alias === include?

  def add(element)
    @hash[element] = true
    self
  end
  alias << add

  def add?(element)
    return nil if include?(element)

    add(element)
  end

  def delete(element)
    @hash.delete(element)
    self
  end

  def delete?(element)
    return nil unless include?(element)

    @hash.delete(element)
    self
  end

  def each(&block)
    return enum_for(:each) unless block

    @hash.each_key(&block)
    self
  end

  def to_a
    @hash.keys
  end

  def merge(enum)
    enum.each { |item| @hash[item] = true }
    self
  end

  def subtract(enum)
    enum.each { |item| @hash.delete(item) }
    self
  end

  def |(other)
    dup.merge(other)
  end
  alias union |
  alias + |

  def &(other)
    result = self.class.new
    if other.is_a?(Set)
      if size < other.size
        @hash.each_key { |item| result.add(item) if other.include?(item) }
      else
        other.each { |item| result.add(item) if include?(item) }
      end
    else
      other.each { |item| result.add(item) if include?(item) }
    end
    result
  end
  alias intersection &

  def -(other)
    dup.subtract(other)
  end
  alias difference -

  def ^(other)
    other_set = other.is_a?(Set) ? other : other.to_set
    (self | other_set) - (self & other_set)
  end

  def subset?(other)
    raise ArgumentError, "value must be a set" unless other.is_a?(Set)
    return false if size > other.size

    @hash.each_key { |item| return false unless other.include?(item) }
    true
  end

  def superset?(other)
    raise ArgumentError, "value must be a set" unless other.is_a?(Set)

    other.subset?(self)
  end

  def proper_subset?(other)
    raise ArgumentError, "value must be a set" unless other.is_a?(Set)

    size < other.size && subset?(other)
  end

  def proper_superset?(other)
    raise ArgumentError, "value must be a set" unless other.is_a?(Set)

    size > other.size && superset?(other)
  end

  def intersect?(other)
    raise ArgumentError, "value must be a set" unless other.is_a?(Set)

    if size < other.size
      @hash.each_key { |item| return true if other.include?(item) }
    else
      other.each { |item| return true if include?(item) }
    end
    false
  end

  def disjoint?(other)
    !intersect?(other)
  end

  def ==(other)
    return true if equal?(other)
    return false unless other.is_a?(Set)
    return false unless size == other.size

    @hash.each_key { |item| return false unless other.include?(item) }
    true
  end

  def eql?(other)
    return true if equal?(other)
    return false unless other.instance_of?(self.class)
    return false unless size == other.size

    @hash.each_key { |item| return false unless other.include?(item) }
    true
  end

  def hash
    @hash.hash
  end

  def to_set(klass = Set, *args, &block)
    return self if instance_of?(Set) && klass == Set && args.empty? && !block

    klass.new(self, *args, &block)
  end

  def inspect
    "#<#{self.class}: {#{to_a.map(&:inspect).join(", ")}}>"
  end
  alias to_s inspect
end

module Enumerable
  def to_set(klass = Set, *args, &block)
    klass.new(self, *args, &block)
  end
end
