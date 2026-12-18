# typed: strict

module Mochi
  module CoveragePaths
    ARTIFACT_DIRECTORY = T.let("coverage", String)
    ARTIFACT_FILENAME = T.let("mochi-coverage.json", String)
    ARTIFACT_RELATIVE_PATH = T.let("#{ARTIFACT_DIRECTORY}/#{ARTIFACT_FILENAME}", String)
  end
end
