# typed: strict

require "sorbet-runtime"

module Mochi
  module Generated
    class FetcherRbFragment
      extend T::Sig
      sig { returns(String) }
      def self.get_ruby_code
<<'MOCHI_RUBY_SOURCE'
class Fetcher

  def self.create
    return Fetcher.new
  end

  def fetch(url, config)
    js_config = config.to_js
    promise = `fetch(#{url}, #{js_config})`
    resp = promise.__await__
    return HttpResponse.new(resp)
  end
end
MOCHI_RUBY_SOURCE
      end
    end
  end
end
