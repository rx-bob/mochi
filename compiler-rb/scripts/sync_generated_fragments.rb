# typed: strict

# Generated Ruby packages are checked in so normal CRuby builds have no
# Crystal dependency. This maintenance script ports their literal Ruby
# payloads from the shared Crystal source files.
require "fileutils"

repo_root = File.expand_path("../..", __dir__)
source_root = File.join(repo_root, "compiler", "src", "generated")
target_root = File.join(repo_root, "compiler-rb", "src", "generated")

Dir.glob(File.join(source_root, "**", "*_rb.cr")).sort.each do |source_path|
  source = File.read(source_path)
  class_name = source[/\Aclass ([A-Za-z0-9_:]+)\s*\n/, 1]
  body = source.match(/<<-'RUBY'\s*\n(.*?)\nRUBY\s*\nend\s*\nend\s*\z/m)&.[](1)
  raise "Unable to read Ruby fragment from #{source_path}" unless class_name && body

  relative_path = source_path.delete_prefix(source_root + "/").sub(/\.cr\z/, ".rb")
  destination = File.join(target_root, relative_path)
  FileUtils.mkdir_p(File.dirname(destination))
  File.write(destination, <<~RUBY)
    # typed: strict

    require "sorbet-runtime"

    module Mochi
      module Generated
        class #{class_name}
          extend T::Sig
          sig { returns(String) }
          def self.get_ruby_code
    <<'MOCHI_RUBY_SOURCE'
    #{body}
    MOCHI_RUBY_SOURCE
          end
        end
      end
    end
  RUBY
end
