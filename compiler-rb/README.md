# Mochi Ruby compiler port

This project mirrors the Crystal compiler's `src/` layout and targets CRuby
4.0. Ruby parsing uses CRuby's built-in `prism` library via
`Mochi::TreeSitter::PrismAdapter`.

Install the locked dependencies with `bundle install`. Run the Ruby compiler
with `bin/mochi`; that launcher prefers Homebrew CRuby 4 and activates this
project's bundle. Sorbet annotations can be checked with `bin/srb tc`.

Build an application with the same input and output convention as the Crystal
compiler:

```sh
bin/mochi -i ../compiler/motestproj -o /tmp/mochi-rb-build
```

The Ruby build path emits the GVM manifest, component descriptors, Ruby
bytecode, runtime resources, and project assets. Non-default VM capacity
profiles are built from an isolated GVM source copy. The `lint`, `test`, and
`dev` commands follow the same CLI contracts as the Crystal compiler.

## Spinel staging & gem-free dry run

Stage a Sorbet-stripped tree (leaving `src/` untouched for `bin/srb tc`):

```sh
/opt/homebrew/opt/ruby/bin/ruby compiler-rb/scripts/build_spinel.rb \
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
