# Mochi coverage contract

`mochi test` records behavioral coverage for Ruby-authored GVM behavior tests.
Coverage reports which component mounts, directly bound handlers, declared
child-event emits, template branches, and row arms ran, and which
component-owned DOM targets the test asserted. It is a Mochi-specific report,
not Ruby line, statement, or branch coverage, and not a VM instruction trace.

## Command line

```text
mochi test -i PROJECT [--browsers=chromium,firefox,webkit|all]
           [--test-file=FILE] [--no-coverage]
```

| Option | Behavior |
| --- | --- |
| no coverage option | Behavioral coverage is enabled by default |
| `--no-coverage` | Disable coverage setup, the summary, and the artifact |
| `--test-file=FILE` | Run one `*_test.rb` file and mark the report as partial |
| `--browsers=LIST` | Run the selected engines; the default is all three |
| no `-i PROJECT` | Use the current directory as the project |

The project must contain `lib/` and `test/`. A missing project directory,
unsupported browser name, missing test directory, unavailable test dependency,
missing coverage inventory, browser launch failure, stale artifact removal
failure, or artifact write failure exits 2. A completed run exits 1 when any
test failed and 0 otherwise. A recorder failure, no `*_test.rb` files, a
non-matching `--test-file`, or a test-build compilation failure also exits 1
after removing the previous artifact; it is not reported as a passing run.

Coverage is built into the isolated test bundle only. Production builds from
`mochi -i` do not contain coverage inventory.

## Artifact

The canonical artifact path is `coverage/mochi-coverage.json`, relative to the
project root selected by `-i`. The generated project `.gitignore` contains
`coverage/`; the directory is disposable output, not source.

A covered run first removes the previous artifact, then writes the new one and
prints a summary. `--no-coverage` also removes a previous artifact and prints no
coverage summary, so a disabled or failed run cannot be mistaken for fresh
coverage. The summary names the same path:

```text
Coverage (behavioral)
  tests        1 passed, 0 failed (1 engine, 0.3s)
  exercised    2/3 units (67%)
  asserted     1/3 units (33%)
  chromium     2/3 / 1/3
  top gaps     MyCounter#handler:decrement
  report       coverage/mochi-coverage.json
```

A `--test-file` run changes the heading to `Partial coverage (behavioral)` so a
subset cannot look like a complete suite. When report warnings exist, a
`warnings` line lists the first three and the remaining count.

The artifact replaces the previous file atomically. It contains no timestamp,
`generated_at`, or `duration_ms`; identical suites produce byte-identical
artifacts. Durations remain in the terminal summary and in the in-memory report
only. There is no history, merge, or accumulation across runs. An artifact write
failure exits 2 and still prints the summary. The compiler passes this relative
path to the browser runner, so the Crystal CLI and the artifact writer cannot
drift to different production paths.

A run that fails before collection finishes leaves no artifact. The previous
file is removed before validation, recording, compilation, inventory, browser
launch, and server startup. A recorder failure, missing test files, a
non-matching `--test-file`, inventory failure, browser launch failure, or server
failure therefore cannot leave an earlier report looking current. The writer
also writes a temporary file and renames it into place, so a write failure never
leaves a truncated report. A browser-close error after tests and collection
finish still writes the report and exits 2; it does not discard collected
evidence.

## Unit kinds and IDs

A unit is one behavior the compiler can identify from a component descriptor.
A test-build descriptor carries `coverage: { "schema_version": 1, "units": [...] }`
as an additive field; the bundle descriptor `schema_version` itself stays at
its production value.
The IDs use this grammar:

```text
component:<ClassName>#mount
component:<ClassName>#handler:<method>
component:<ClassName>#emit:<event>
component:<ClassName>#template:branch:<ordinal>
component:<ClassName>#template:row:<ordinal>
component:<ClassName>#template:row:<rowOrdinal>:branch:<ordinal>
```

| Kind | ID suffix | Recorded when |
| --- | --- | --- |
| `mount` | `#mount` | The component mounts successfully |
| `handler` | `#handler:<method>` | A directly bound handler runs |
| `emit` | `#emit:<event>` | A declared child event is emitted |
| `branch` | `#template:branch:<ordinal>` | A template conditional arm mounts |
| `row` | `#template:row:<ordinal>` | An `each` block applies its rows |
| `row_branch` | `#template:row:<row>:branch:<ordinal>` | A conditional arm inside a row mounts |

Every descriptor unit also carries `id`, `kind`, and a `source` object with
`file`, `line`, `column`, `end_line`, `end_column`, and `length`. Kind-specific
fields are `method` for a handler, `event` for an emit, `binding_id` and
`branch_index` for a branch, `block_id` for a row, and `block_id`,
`conditional_id`, and `branch_index` for a row branch. These inventory details
live in the test bundle descriptors; the artifact reports counts and exercised
IDs, not source spans.

Handler units are one per distinct handler method named by a template event
binding. Emit units are declared child events, not calls to global
`Mochi.emit`. Attribute conditionals such as `class="{if ...}"` are not branch
units. A large `each` block records one row unit, not one unit per item.

Ordinals are report handles within one build. They are assigned
deterministically from source spans and binding identities, but are not stable
across template edits. Runtime events join by kind, component, and the
kind-specific fields, not by the printable ID.

Duplicate IDs are a build failure. An inventory with duplicate IDs or duplicate
join identities is also an error. Inventory includes every component descriptor
in the test bundle, including components no test mounts.

## Recording exercised units

Coverage is initialized before navigation. Each test gets a fresh page and one
drain after the test settles, before the page closes.

- A `mount` unit is recorded only after the mount succeeds. A failed mount
  records no mount unit.
- A `handler` unit is recorded before Ruby work runs, so a handler that raises
  still counts.
- An `emit` unit is recorded for a declared child event routed by the loader.
  Global `Mochi.emit` is not an emit unit.
- A `branch` or `row_branch` unit is recorded only when that arm actually
  mounts. A branch that renders no content still counts when it mounts.
- A `row` unit is recorded when the block applies rows, even when the rows
  contain nested conditionals.

Events are deduplicated within one test. The loader caps recording at 20,000
events per test and sets `truncated: true` in that test's engine record when the
cap is reached. A page crash or drain failure marks the test failed, keeps any
partial events the drain returned, and attaches an explicit warning instead of
silently reporting zero units.

`direct_mounts` and `indirect_mounts` are sorted component class names. A mount
is direct only when an explicit `mount "<tag>"` step selected that component.
Child, conditional, and row mounts are indirect unless the test mounts them
explicitly. A component can appear in both lists.

## Assertion attribution

These steps count as assertions:

- `assert_focused`
- `assert_text`
- `assert_state`
- `assert_attribute`
- `assert_no_attribute`
- `assert_value`

Attribution goes to the component that owns the asserted target element. The
runner walks ancestors and shadow hosts to find that owner, then credits the
owner's mount unit. Attribution is not the Ruby test call site and not the
handler that last ran.

Assertions are recorded before the assertion verdict, so a failing assertion
still contributes asserted evidence and the test remains `failed`.
`assert_download` and `expect_error` are suite-only and credit no component. A
target with no component owner is counted as unattributed and credits no
component. An unknown component or a component without a mount unit produces a
warning instead of crediting a unit.

## Per-engine union and tests

`engines` contains one aggregate per selected engine, sorted by engine name.
Each aggregate has per-engine test counts, exercised and asserted tallies,
direct mounts, and indirect mounts.

Aggregation is linear in tests plus tests times covered units: each record
contributes its exercised and asserted IDs once to the union and its engine.
A large-artifact test exercises 200 tests against 250 units under a five-second
budget, so an accidental quadratic join fails the gate.

`union` is the set union of exercised and asserted unit IDs across engines.
The same unit found in Chromium, Firefox, and WebKit counts once. Tests that
pass in one engine and fail in another are failed tests; `union.tests` counts
distinct tests by aggregate status, while each engine's `tests` counts that
engine's records. Every engine and the union use `inventory.units` as their
denominator, so overlapping engines do not inflate percentages.

`tests` contains one record per test, sorted by file, line, and name. Test
identity is file, line, and name together, so duplicate test names in different
files or on different lines remain distinct. Each record has a test-level
`status` and an `engines` array sorted by engine. A test status is `failed` when
any engine failed. A test record without coverage data produces a warning
instead of silently inventing zeroes.

## Partial runs and failed tests

`partial_run` is true exactly when `--test-file` selected one test file. A
partial run still uses the full inventory denominator, so its percentages are
not comparable with a full run; they are expected to be lower.

Failed tests remain in the artifact. Their exercised and asserted evidence
counts in the engine and union tallies, their statuses are `failed`, and their
warnings remain attached to the engine record. Coverage does not discard a
test's evidence because a later step failed.

## Battery activity

The loader records each reachable non-component package it loads. A package
activity has `id` and `kind`; `kind` is `ruby` for Ruby batteries and
`capability` for optional host adapters. The report-level `packages` array is
the sorted union of loaded packages. The terminal summary names them on the
`batteries` line.

Package activity proves that a package loaded. It does not prove which method
or feature used it, and it does not add package methods to the unit inventory.

## JSON schema

The artifact has `schema_version: 1`. This example is one Chromium run of the
generated counter project:

```json
{
  "schema_version": 1,
  "partial_run": false,
  "engines": [
    {
      "engine": "chromium",
      "tests": {
        "passed": 1,
        "failed": 0
      },
      "exercised": {
        "units": 2,
        "total": 3,
        "percent": 67,
        "ids": [
          "component:MyCounter#handler:increment",
          "component:MyCounter#mount"
        ]
      },
      "asserted": {
        "units": 1,
        "total": 3,
        "percent": 33,
        "ids": [
          "component:MyCounter#mount"
        ]
      },
      "direct_mounts": [
        "MyCounter"
      ],
      "indirect_mounts": []
    }
  ],
  "union": {
    "tests": {
      "passed": 1,
      "failed": 0
    },
    "exercised": {
      "units": 2,
      "total": 3,
      "percent": 67,
      "ids": [
        "component:MyCounter#handler:increment",
        "component:MyCounter#mount"
      ]
    },
    "asserted": {
      "units": 1,
      "total": 3,
      "percent": 33,
      "ids": [
        "component:MyCounter#mount"
      ]
    },
    "direct_mounts": [
      "MyCounter"
    ],
    "indirect_mounts": [],
    "unattributed_assertions": 0,
    "suite_only_assertions": 0
  },
  "inventory": {
    "units": 3,
    "counts": {
      "mount": 1,
      "handler": 2,
      "emit": 0,
      "branch": 0,
      "row": 0,
      "row_branch": 0,
      "total": 3
    },
    "components": [
      {
        "component": "MyCounter",
        "tag": "my-counter",
        "units": 3,
        "counts": {
          "mount": 1,
          "handler": 2,
          "emit": 0,
          "branch": 0,
          "row": 0,
          "row_branch": 0,
          "total": 3
        },
        "exercised": 2,
        "asserted": 1
      }
    ]
  },
  "tests": [
    {
      "name": "counter increments",
      "file": "test/counter_test.rb",
      "line": 1,
      "engines": [
        {
          "engine": "chromium",
          "status": "passed",
          "exercised": {
            "units": 2,
            "total": 3,
            "percent": 67,
            "ids": [
              "component:MyCounter#handler:increment",
              "component:MyCounter#mount"
            ]
          },
          "asserted": {
            "units": 1,
            "total": 3,
            "percent": 33,
            "ids": [
              "component:MyCounter#mount"
            ]
          },
          "direct_mounts": [
            "MyCounter"
          ],
          "indirect_mounts": [],
          "packages": [],
          "truncated": false,
          "warnings": [],
          "warnings_omitted": 0,
          "unknown": {
            "coverage": [],
            "assertions": []
          },
          "unknown_omitted": {
            "coverage": 0,
            "assertions": 0
          }
        }
      ],
      "status": "passed"
    }
  ],
  "packages": [],
  "warnings": [],
  "warnings_omitted": 0
}
```

Top-level fields are:

| Field | Meaning |
| --- | --- |
| `schema_version` | Artifact schema, currently `1` |
| `partial_run` | True only for a `--test-file` run |
| `engines` | Per-engine aggregates, sorted by engine |
| `union` | Deduplicated set across all engines |
| `inventory` | Unit totals, counts, and component rows |
| `tests` | Per-test records with per-engine evidence |
| `packages` | Loaded non-component packages, sorted by ID |
| `warnings` | Report warnings, capped at 100 |
| `warnings_omitted` | Report warnings omitted by the cap |

An exercised or asserted tally is
`{ "units": number, "total": number, "percent": number, "ids": string[] }`.
`percent` is rounded to the nearest integer. `union` also carries
`unattributed_assertions` and `suite_only_assertions` for assertion attempts
that credited no component. `inventory.counts` and each component's `counts`
contain `mount`, `handler`, `emit`, `branch`, `row`, `row_branch`, and `total`.

The in-memory report also carries `duration_ms` on aggregates and test-engine
records. The artifact removes every `duration_ms` key recursively, so the
durable schema above does not include it. All test file paths are
project-relative POSIX paths when the test file is inside the project root.

Each test engine record has `engine`, `status`, `exercised`, `asserted`,
`direct_mounts`, `indirect_mounts`, `packages`, `truncated`, `warnings`,
`warnings_omitted`, `unknown`, and `unknown_omitted`. `unknown` has
`coverage` and `assertions` arrays; `unknown_omitted` has the matching counts.
Coverage unknown entries describe an invalid or unrecognized event and include
at least `kind`, `component`, `identity`, and `reason`, plus the kind-specific
identity fields available from the event. Assertion unknown entries include
`component` and `reason`.

Caps are part of the schema:

- 20,000 recorded events per test; `truncated` reports the cap.
- 25 warnings per test.
- 50 coverage unknowns and 50 assertion unknowns per test.
- 100 report warnings.

Omitted counts are explicit. The report never silently drops a capped list.

## Loader coverage surface

The test runner enables collection by setting `window.__MOCHI_COVERAGE__ = true`
before the loader boots. Without that opt-in the sink is disabled.

The loader exposes the following surface on `window.MochiLoader`:

| Member | Meaning |
| --- | --- |
| `coverageEnabled` | True only when the page opted in and the sink is active |
| `takeCoverage()` | Drain and return `{ enabled, events, packages, truncated }` |
| `__recordCoverage(kind, component, ...)` | Node-only test seam, absent in browsers |

The sink is read-only with respect to application state. Enabling it does not
add a DOM attribute, create a `MutationObserver` beyond the loader's normal
observers, schedule a timer beyond normal patch work, or issue a request.
`takeCoverage()` clears the event list and seen set so a later drain starts
fresh; `packages` is cumulative and `truncated` stays true once the event cap
is reached.

The artifact shape is published as
[JSON Schema](mochi-coverage.schema.json). The browser runner validates the
in-memory report before writing, so a malformed report is an explicit artifact
failure rather than a silently invalid file.

## v1 limits

Coverage in v1 has these limits:

- It records only handlers invoked through a directly bound template event.
  Calls made from one Ruby method to another are not separate units.
- It does not measure Ruby lines, statements, branches, methods, or classes.
- It does not trace VM instructions or source maps.
- It does not merge runs, keep history, or compare with a baseline.
- It counts a mount for the component, not for each child instance or each
  rendered element.
- It records a row unit per `each` block, not per item.
- It does not model attribute conditionals as branch units.
- It does not attribute an assertion to a Ruby call site or to a specific
  handler. Assertions credit the component that owns the asserted DOM target.
- It reports package loading, not package method usage.
- It is not LCOV, Cobertura, or a standard line-coverage interchange format.

## Related documents

- [Lint contract](LINT_CONTRACT.md)
- [Compile-time contract](COMPILE_TIME_CONTRACT.md)
- [Ruby behavior test coverage](../AGENTS.md#ruby-behavior-test-coverage)
- [Testing quickstart](../README.md#testing)
