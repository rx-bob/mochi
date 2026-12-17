# typed: strict

require "json"
require "sorbet-runtime"

module Mochi
  module Lint
    SYNTAX_RULE = T.let("ruby/syntax", String)
    ANALYSIS_RULE = T.let("analysis/limitation", String)
    SUPPRESSION_RULE = T.let("lint/suppression", String)

    class Severity
      extend T::Sig
      ERROR = T.let(:error, Symbol)
      WARNING = T.let(:warning, Symbol)
      sig { params(value: Symbol).void }
      def initialize(value); @value = T.let(value, Symbol); end
      sig { returns(String) }; def label = @value.to_s
    end

    class Diagnostic
      extend T::Sig
      FIELDS = T.let(%i[path start_line start_column end_line end_column start_byte end_byte severity rule message suggestion].freeze, T::Array[Symbol])
      sig { returns(String) }; attr_reader :path
      sig { returns(Integer) }; attr_reader :start_line, :start_column, :end_line, :end_column, :start_byte, :end_byte
      sig { returns(Severity) }; attr_reader :severity
      sig { returns(String) }; attr_reader :rule, :message
      sig { returns(T.nilable(String)) }; attr_reader :suggestion
      sig { params(path: String, start_line: Integer, start_column: Integer, end_line: Integer, end_column: Integer, start_byte: Integer, end_byte: Integer, severity: Severity, rule: String, message: String, suggestion: T.nilable(String)).void }
      def initialize(path:, start_line:, start_column:, end_line:, end_column:, start_byte:, end_byte:, severity:, rule:, message:, suggestion: nil)
        @path = T.let(path, String)
        @start_line = T.let(start_line, Integer)
        @start_column = T.let(start_column, Integer)
        @end_line = T.let(end_line, Integer)
        @end_column = T.let(end_column, Integer)
        @start_byte = T.let(start_byte, Integer)
        @end_byte = T.let(end_byte, Integer)
        @severity = T.let(severity, Severity)
        @rule = T.let(rule, String)
        @message = T.let(message, String)
        @suggestion = T.let(suggestion, T.nilable(String))
      end
      sig { returns(String) }
      def to_text = "#{@path}:#{@start_line}:#{@start_column}: #{@severity.label} #{@rule}: #{@message}"
      sig { returns(T::Hash[String, T.untyped]) }
      def to_h
        value = { "path" => @path, "line" => @start_line, "column" => @start_column,
          "end_line" => @end_line, "end_column" => @end_column, "start_byte" => @start_byte,
          "end_byte" => @end_byte, "severity" => @severity.label, "rule" => @rule, "message" => @message }
        value["suggestion"] = @suggestion if @suggestion
        value
      end
    end

    module Diagnostics
      extend T::Sig
      sig { params(diagnostics: T::Array[Diagnostic]).returns(T::Array[Diagnostic]) }
      def self.sort(diagnostics)
        diagnostics.each_with_index.sort_by do |diagnostic, index|
          [diagnostic.path, diagnostic.start_byte, diagnostic.rule, diagnostic.message,
           diagnostic.end_byte, diagnostic.severity.label, diagnostic.suggestion || "", index]
        end.map(&:first)
      end
    end
  end
end
