# typed: strict

require "fileutils"
require "sorbet-runtime"
require_relative "../generated/mochi_rb"
require_relative "../generated/app_router_rb"
require_relative "../generated/store_rb"
require_relative "../generated/browser_id_rb"
require_relative "../generated/logger_rb"
require_relative "../generated/charts/charts_rb"
require_relative "../generated/charts/chart_series_rb"
require_relative "../generated/charts/chart_config_rb"
require_relative "../generated/charts/chart_config_builder_rb"
require_relative "../generated/charts/chart_series_builder_rb"
require_relative "../generated/fetcher/http_response_rb"
require_relative "../generated/fetcher/fetch_config_builder_rb"
require_relative "../generated/fetcher/fetch_config_rb"
require_relative "../generated/fetcher/fetcher_rb"

module Mochi
  class CoreBattery
    extend T::Sig

    sig { params(ruby_src_dir: String).void }
    def self.generate(ruby_src_dir)
      output_dir = File.join(ruby_src_dir, "lib")
      FileUtils.mkdir_p(output_dir)
      File.write(File.join(output_dir, "mochi.rb"), generate_core_utils)
    end

    sig { returns(String) }
    def self.generate_core_utils
      header = <<~RUBY
        # await: true
        require 'json'
        require "await"
      RUBY
      fragments = [
        Generated::MochiRbFragment,
        Generated::AppRouterRbFragment,
        Generated::MochiStoreRbFragment,
        Generated::BrowserIdRbFragment,
        Generated::LoggerRbFragment,
        Generated::ChartsRbFragment,
        Generated::ChartSeriesRbFragment,
        Generated::ChartConfigBuilderRbFragment,
        Generated::ChartConfigRbFragment,
        Generated::ChartSeriesBuilderRbFragment,
        Generated::HttpResponseRbFragment,
        Generated::FetchConfigBuilderRbFragment,
        Generated::FetchConfigRbFragment,
        Generated::FetcherRbFragment
      ].map(&:get_ruby_code).join("\n")
      "#{header}\n#{fragments}"
    end
  end
end
