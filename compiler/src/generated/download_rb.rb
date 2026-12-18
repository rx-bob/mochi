# typed: strict

require "sorbet-runtime"

module Mochi
  module Generated
    class MochiDownloadRbFragment
      extend T::Sig
      sig { returns(String) }
      def self.get_ruby_code
<<'MOCHI_RUBY_SOURCE'
# A single bounded download. Parts may be binary Strings; no JSON wire encoding.
class MochiDownload
  def self.save(filename, content_type, content)
    Mochi.download(filename, content_type, content)
  end
end
MOCHI_RUBY_SOURCE
      end
    end
  end
end
