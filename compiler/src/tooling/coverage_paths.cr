# Canonical project-relative paths for behavioral coverage output. The Crystal
# test runner passes the artifact path to the Node runner so the browser side
# never has to invent a second production path.
module CoveragePaths
  ARTIFACT_DIRECTORY         = "coverage"
  ARTIFACT_FILENAME          = "mochi-coverage.json"
  ARTIFACT_RELATIVE_PATH     = "#{ARTIFACT_DIRECTORY}/#{ARTIFACT_FILENAME}"
end
