module Nokolexbor
  def self.parse(html); end

  class Node
    def css(selector); end
    def children; end
    def text?; end
    def text; end
    def content=(_content); end
    def attributes; end
    def remove_attribute(_name); end
    def to_html; end
  end

  class Attribute
    def value; end
  end
end
