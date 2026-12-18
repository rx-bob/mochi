Boolean = T.type_alias { T::Boolean }

class Class
  def prop(name, type, required: false, default: nil); end
  def event(name, **payload); end
end

class MochiIcons
  def self.icon(name); end
end
