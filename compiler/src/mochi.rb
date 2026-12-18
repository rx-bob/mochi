# typed: strict

require "sorbet-runtime"
require "optparse"
require_relative "entrypoints/building/builder_man"
require_relative "entrypoints/building/build_main"
require_relative "entrypoints/building/transpiler"
require_relative "mochi_cmp"
require_relative "initializer"
require_relative "tooling/lint_runner"
require_relative "tooling/ruby_test_cli_options"
require_relative "tooling/ruby_test_runner"
require_relative "tooling/dev_server"
require_relative "entrypoints/typechecker"
require_relative "generated/json_rb"
require_relative "generated/time_rb"
require_relative "generated/collections_rb"
require_relative "generated/pointer_rb"
require_relative "generated/layout_rb"
require_relative "generated/shortcuts_rb"
require_relative "generated/drag_rb"
require_relative "generated/files_rb"
require_relative "generated/download_rb"
require_relative "generated/store_rb"
require_relative "generated/money_rb"
require_relative "generated/format_rb"
require_relative "generated/app_router_rb"
require_relative "generated/builtins/icon_rb"
require_relative "generated/builtins/feather_icon_rb"
require_relative "generated/builtins/router/mochi_router_rb"
require_relative "generated/builtins/router/route_rb"
require_relative "ruby/ruby_def"
require_relative "ruby/inject_utils"
require_relative "webcomponents/resource_manifest"
require_relative "webcomponents/style_composer"
require_relative "webcomponents/binding_manifest"
require_relative "webcomponents/ruby_binding_rewriter"
require_relative "webcomponents/web_component"
require_relative "webcomponents/component_generator"
require_relative "webcomponents/component_prop_attributes"
require_relative "sorbet/type_stripper"
require_relative "sorbet/project_typechecker"
require_relative "gvm/package_graph"
require_relative "gvm/source_preparer"
require_relative "gvm/capacity_config"
require_relative "gvm/manifest_serializer"
require_relative "gvm/mrbc_compiler"
require_relative "gvm/rite_verifier"
require_relative "gvm/rite_debug_info"
require_relative "tree-sitter/ruby_parser"
require_relative "tree-sitter/source_symbols"
require_relative "tree-sitter/imports_extractor"
require_relative "tree-sitter/property_extractor"
require_relative "tree-sitter/class_decl"
require_relative "tree-sitter/class_extractor"
require_relative "tree-sitter/instance_var_analyzer"
require_relative "tree-sitter/source_slicer"
require_relative "tree-sitter/string_extractor"
require_relative "tree-sitter/method_body_extractor"
require_relative "html/html_binding_extractor"
require_relative "html/html_attributes"
require_relative "html/dom_attributes"
require_relative "html/event_argument"
require_relative "html/event_action"
require_relative "html/event_argument_extractor"
require_relative "html/template_attributes"
require_relative "html/template_expression"
require_relative "html/each_processor"
require_relative "html/each_row_template"
require_relative "html/each_row_compiler"
require_relative "html/conditional_processor"
require_relative "ruby/event_action_generator"
require_relative "ruby/prop_method_generator"
require_relative "ruby/component_event_method_generator"
require_relative "ruby/conditional_method_generator"
require_relative "ruby/each_method_generator"
require_relative "ruby/attribute_method_generator"
require_relative "ruby/attribute_hash_generator"
require_relative "html/attribute_scope_mask"
require_relative "html/attribute_hash_extractor"
require_relative "html/attribute_conditional_extractor"
require_relative "tree-sitter/dependency_graph_generator"

module Mochi
  VERSION = T.let("0.3", String)

  class CLI
    extend T::Sig

    USAGE = T.let("Usage: mochi [options]", String)
    ROOT_HELP = T.let(<<~HELP.chomp, String)
      Usage: mochi [options]
          -init PROJ_NAME, --initialize=PROJ_NAME
                                           Initialize a new mochi project
          -i IN_DIR, --input_dir=IN_DIR    Input directory to read from
          -o OUT_DIR, --output_dir=OUT_DIR Ouput directory to write into
              --typecheck                  Run typechecks with Sorbet
          typecheck                        typecheck the current directory
          test                             Run Ruby-authored component behavior tests in GVM
          lint                             Lint Ruby sources (run 'mochi lint --help' for lint options)
              --browsers=BROWSERS          Browsers for mochi test: chromium,firefox,webkit or all
              --test-file=PATH             Run one Ruby *_test.rb file relative to the project's test/ directory
              --no-coverage                Disable behavioral coverage (on by default; writes coverage/mochi-coverage.json)
              --keep_granular_build_artifacts
                                           Preserves all granular build artifacts (meant for developers working on Mochi)
              --capacity-config=PATH       Build with fixed VM capacities from a versioned JSON file
              --inspector                  Emit the opt-in component label inspector for development builds
              --experimental-new-engine    Use the new experimental rendering engine
          -h, --help                       Show this help
          -v, --version                    Show the Mochi version
          version                          Show the Mochi version
              --dev                        Launch dev server
          dev                              Launch dev server
              --root=ROOT_DIR              Root directory for the dev server
              --config=DEV_CONFIG          Path to dev server config file
    HELP
    COMMAND_HELP = T.let(<<~HELP.chomp, String)
      Usage: mochi [options]
          -init PROJ_NAME, --initialize=PROJ_NAME
                                           Initialize a new mochi project
          -i IN_DIR, --input_dir=IN_DIR    Input directory to read from
          -o OUT_DIR, --output_dir=OUT_DIR Ouput directory to write into
              --typecheck                  Run typechecks with Sorbet
              --browsers=BROWSERS          Browsers for mochi test: chromium,firefox,webkit or all
              --test-file=PATH             Run one Ruby *_test.rb file relative to the project's test/ directory
              --no-coverage                Disable behavioral coverage (on by default; writes coverage/mochi-coverage.json)
              --keep_granular_build_artifacts
                                           Preserves all granular build artifacts (meant for developers working on Mochi)
              --capacity-config=PATH       Build with fixed VM capacities from a versioned JSON file
              --inspector                  Emit the opt-in component label inspector for development builds
              --experimental-new-engine    Use the new experimental rendering engine
          -h, --help                       Show this help
          -v, --version                    Show the Mochi version
              --dev                        Launch dev server
              --root=ROOT_DIR              Root directory for the dev server
              --config=DEV_CONFIG          Path to dev server config file
    HELP

    sig { params(arguments: T::Array[String], output: IO, error: IO).returns(Integer) }
    def self.run(arguments, output: $stdout, error: $stderr)
      if arguments.first == "lint"
        return LintRunner.new.run(arguments.drop(1), output: output, error: error)
      end
      is_ruby_test = T.let(false, T::Boolean)
      is_dev_server = T.let(false, T::Boolean)
      is_standalone_typecheck = T.let(false, T::Boolean)
      parser_arguments = T.let([], T::Array[String])
      value_options = T.let(%w[--initialize -i --input_dir -o --output_dir --capacity-config --root --config --browsers --test-file], T::Array[String])
      skip_next = T.let(false, T::Boolean)
      arguments.each do |argument|
        if skip_next
          parser_arguments << argument
          skip_next = false
        elsif value_options.include?(argument)
          parser_arguments << argument
          skip_next = true
        elsif argument == "test"
          is_ruby_test = true
        elsif argument == "dev"
          is_dev_server = true
        elsif argument == "typecheck"
          is_standalone_typecheck = true
        elsif argument == "version"
          parser_arguments << "--version"
        elsif argument == "lint"
          error.puts("ERROR: 'lint' must be the first argument: mochi lint [options]")
          return 2
        else
          parser_arguments << argument
        end
      end
      arguments = parser_arguments
      help_message = T.let(help_text(is_ruby_test || is_dev_server || is_standalone_typecheck), String)

      project_name = T.let(nil, T.nilable(String))
      input_dir = T.let(nil, T.nilable(String))
      output_dir = T.let(nil, T.nilable(String))
      with_typecheck = T.let(false, T::Boolean)
      with_inspector = T.let(false, T::Boolean)
      capacity_config_path = T.let(nil, T.nilable(String))
      keep_artifacts = T.let(false, T::Boolean)
      dev_root = T.let("", String)
      dev_config = T.let("", String)
      test_options = RubyTestCliOptions.new
      parser = OptionParser.new
      parser.banner = USAGE
          parser.on("--initialize=PROJ_NAME", "Initialize a new mochi project") { |name| project_name = name }
      parser.on("-i IN_DIR", "--input_dir=IN_DIR", "Input directory to read from") { |path| input_dir = path }
      parser.on("-o OUT_DIR", "--output_dir=OUT_DIR", "Ouput directory to write into") { |path| output_dir = path }
      parser.on("--typecheck", "Run typechecks with Sorbet") { with_typecheck = true }
      test_options.register(parser)
      parser.on("--keep_granular_build_artifacts", "Preserves all granular build artifacts (meant for developers working on Mochi)") { keep_artifacts = true }
      parser.on("--capacity-config=PATH", "Build with fixed VM capacities from a versioned JSON file") { |path| capacity_config_path = path }
      parser.on("--inspector", "Emit the opt-in component label inspector for development builds") { with_inspector = true }
      parser.on("--experimental-new-engine", "Use the new experimental rendering engine") {}
      parser.on("-h", "--help", "Show this help") do
        output.puts(help_message)
        return 0
      end
      parser.on("-v", "--version", "Show the Mochi version") { return print_version(output) }
      parser.on("--dev", "Launch dev server") { is_dev_server = true }
      parser.on("--root=ROOT_DIR", "Root directory for the dev server") { |path| dev_root = path }
      parser.on("--config=DEV_CONFIG", "Path to dev server config file") { |path| dev_config = path }

      parser.parse!(arguments)
      if is_ruby_test
        return RubyTestRunner.new.run(input_dir || ".", browsers: test_options.browsers,
          test_file: test_options.test_file, coverage: test_options.coverage, output: output, error: error)
      end
      if is_dev_server
        if dev_config.empty? || dev_root.empty?
          output.puts("No arguments provided, intended usage:")
          output.puts("  mochi dev --config=</path/to/dev_server_config.json> --root=</path/to/ruby/src>")
          return 1
        end
        DevServer.new.start(File.expand_path(dev_root), File.expand_path(dev_config))
        return 0
      end
      if is_standalone_typecheck
        if arguments.empty?
          output.puts("No arguments provided, intended usage:")
          output.puts("  mochi typecheck <path_to_ruby_code>")
          return 1
        end
        return Typechecker.new.typecheck(T.must(arguments.first), output: output, error: error)
      end

      output.puts("Mochi v#{VERSION}")
      if project_name && !project_name.empty?
        Initializer.new(project_name)
        return 0
      end
      BuildMain.new.build(input_dir || "", output_dir || "", with_typecheck, keep_artifacts,
        capacity_config_path: capacity_config_path, inspector: with_inspector)
      0
    rescue OptionParser::ParseError => exception
      if exception.is_a?(OptionParser::InvalidOption)
        error.puts("ERROR: Unknown option: #{exception.args.first}")
      elsif exception.is_a?(OptionParser::MissingArgument)
        error.puts("ERROR: Missing argument for #{exception.args.first}")
      else
        error.puts("ERROR: #{exception.message}")
      end
      error.puts(help_message)
      1
    rescue StandardError => exception
      error.puts("ERROR: #{exception.message}")
      1
    end

    sig { params(command_mode: T::Boolean).returns(String) }
    def self.help_text(command_mode)
      command_mode ? COMMAND_HELP : ROOT_HELP
    end
    private_class_method :help_text

    sig { params(output: IO).returns(Integer) }
    def self.print_version(output)
      output.puts("Mochi v#{VERSION}")
      0
    end
    private_class_method :print_version

  end
end
