# Mochi Ruby Compiler

This directory contains Mochi's Ruby compiler (compiled to a standalone native
binary via [Spinel](https://github.com/matz/spinel)). Ruby parsing uses
CRuby's built-in `prism` library (or `libprism` under Spinel) via
`Mochi::TreeSitter::PrismAdapter`.

Install the locked dependencies with `bundle install` (for CRuby tests and
Sorbet typechecking). Run the compiler on CRuby with `bin/mochi`, or build the
Spinel native binary (`compiler/mochi`) with `task build` from the repository
root. Sorbet annotations can be checked with `bin/srb tc`.

Build an application:

```sh
./mochi -i motestproj -o /tmp/mochi-build
```

The build path emits the GVM manifest, component descriptors, Ruby bytecode,
runtime resources, and project assets. Non-default VM capacity profiles are
built from an isolated GVM source copy.

## Spinel staging & gem-free dry run

Stage a Sorbet-stripped tree (leaving `src/` untouched for `bin/srb tc`):

```sh
/opt/homebrew/opt/ruby/bin/ruby compiler/scripts/build_spinel.rb \
  --stage-only --stage-dir /tmp/mochi-e1s3-stage
```

Verify the staged tree runs on CRuby 4 with `--disable-gems` and no Bundler or
`sorbet-runtime`:

```sh
BUNDLE_GEMFILE=/nonexistent /opt/homebrew/opt/ruby/bin/ruby --disable-gems \
  /tmp/mochi-e1s3-stage/spinel_main.rb --version

BUNDLE_GEMFILE=/nonexistent /opt/homebrew/opt/ruby/bin/ruby --disable-gems \
  /tmp/mochi-e1s3-stage/spinel_main.rb lint -i compiler/motestproj

BUNDLE_GEMFILE=/nonexistent \
  MRBC=/path/to/mrbc \
  MOCHI_GVM_DIR=/path/to/mochi-gvm \
  MOCHI_COMPILER=/path/to/compiler/mochi \
  /opt/homebrew/opt/ruby/bin/ruby --disable-gems \
  /tmp/mochi-e1s3-stage/spinel_main.rb -i compiler/motestproj -o /tmp/mochi-stripped-out

BUNDLE_GEMFILE=/nonexistent /opt/homebrew/opt/ruby/bin/ruby --disable-gems \
  -I/tmp/mochi-e1s3-stage/src/compat -I/tmp/mochi-e1s3-stage/src \
  -rmochi -e 'puts Mochi::VERSION'
```
