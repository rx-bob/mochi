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
