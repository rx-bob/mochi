# typed: strict

require "sorbet-runtime"

module Mochi
  module Generated
    class ChartSeriesRbFragment
      extend T::Sig
      sig { returns(String) }
      def self.get_ruby_code
<<'MOCHI_RUBY_SOURCE'
class ChartSeries
  def initialize(name, type, data)
    @name = name
    @type = type
    @data = data
  end
end
MOCHI_RUBY_SOURCE
      end
    end
  end
end
