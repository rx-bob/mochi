const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");

const {
  buildInventory,
  markMountDirectness,
  resolveCoverage,
  resolveAssertions,
  buildCoverageReport,
  validateCoverageReport,
  formatCoverageSummary,
  serializeCoverageReport,
  writeCoverageArtifact,
  removeCoverageArtifact,
  joinKey,
  CoverageInventoryError,
  CoverageArtifactError,
  REPORT_SCHEMA_VERSION,
  REPORT_WARNINGS_LIMIT,
  REPORT_UNKNOWN_LIMIT,
  TEST_WARNINGS_LIMIT,
  COVERAGE_ARTIFACT_RELATIVE_PATH,
} = require("../../e2e/mochi_coverage.cjs");

function emptyCoverageReport() {
  const counts = { mount: 0, handler: 0, emit: 0, branch: 0, row: 0, row_branch: 0, total: 0 };
  const tally = { units: 0, total: 0, percent: 0, ids: [] };
  return {
    schema_version: REPORT_SCHEMA_VERSION,
    partial_run: false,
    engines: [],
    union: {
      tests: { passed: 0, failed: 0 },
      exercised: { ...tally, ids: [] },
      asserted: { ...tally, ids: [] },
      direct_mounts: [],
      indirect_mounts: [],
      unattributed_assertions: 0,
      suite_only_assertions: 0,
    },
    inventory: { units: 0, counts, components: [] },
    tests: [],
    packages: [],
    warnings: [],
    warnings_omitted: 0,
  };
}

test("inventory includes every descriptor, including a component no test mounts", () => {
  const inspectorUnits = [
    unit("component:InspectorRoot#mount", "mount"),
    unit("component:InspectorRoot#handler:next", "handler", { method: "next" }, 4),
    unit("component:InspectorRoot#emit:select", "emit", { event: "select" }, 6),
    unit("component:InspectorRoot#template:branch:2", "branch", {
      binding_id: 7,
      branch_index: 0,
    }, 8),
    unit("component:InspectorRoot#template:row:1", "row", { block_id: 0 }, 10),
    unit("component:InspectorRoot#template:row:1:branch:0", "row_branch", {
      block_id: 0,
      conditional_id: 2,
      branch_index: 0,
    }, 12),
  ];
  const neverMountedUnits = [unit("component:NeverMounted#mount", "mount")];

  withBundle(
    [
      {
        tag: "inspector-root",
        className: "InspectorRoot",
        package: "component:inspector-root",
        units: inspectorUnits,
      },
      {
        tag: "never-mounted",
        className: "NeverMounted",
        package: "component:never-mounted",
        units: neverMountedUnits,
      },
    ],
    { "ruby:lib/mochi_battery.rb": { kind: "ruby" } },
    (root) => {
      const inventory = buildInventory(root);

      assert.deepEqual(inventory.components.map((component) => component.className), [
        "InspectorRoot",
        "NeverMounted",
      ]);
      assert.equal(inventory.byComponent.NeverMounted.total, 1);
      assert.equal(inventory.byComponent.NeverMounted.counts.mount, 1);
      assert.equal(inventory.byId["component:NeverMounted#mount"].component, "NeverMounted");

      const inspector = inventory.byComponent.InspectorRoot;
      assert.equal(inspector.units.length, inspectorUnits.length);
      assert.deepEqual(inspector.counts, {
        mount: 1,
        handler: 1,
        emit: 1,
        branch: 1,
        row: 1,
        row_branch: 1,
        total: 6,
      });
      assert.equal(inventory.totals.units, 7);
      assert.deepEqual(inventory.totals.counts, {
        mount: 2,
        handler: 1,
        emit: 1,
        branch: 1,
        row: 1,
        row_branch: 1,
        total: 7,
      });

      assert.equal(
        inventory.byJoin[joinKey({ kind: "mount", component: "NeverMounted" })].id,
        "component:NeverMounted#mount",
      );
      assert.equal(
        inventory.byJoin[joinKey({ kind: "handler", component: "InspectorRoot", method: "next" })].id,
        "component:InspectorRoot#handler:next",
      );
      assert.equal(
        inventory.byJoin[joinKey({ kind: "emit", component: "InspectorRoot", event: "select" })].id,
        "component:InspectorRoot#emit:select",
      );
      assert.equal(
        inventory.byJoin[joinKey({
          kind: "branch",
          component: "InspectorRoot",
          binding_id: 7,
          branch_index: 0,
        })].id,
        "component:InspectorRoot#template:branch:2",
      );
      assert.equal(
        inventory.byJoin[joinKey({ kind: "row", component: "InspectorRoot", block_id: 0 })].id,
        "component:InspectorRoot#template:row:1",
      );
      assert.equal(
        inventory.byJoin[joinKey({
          kind: "row_branch",
          component: "InspectorRoot",
          block_id: 0,
          conditional_id: 2,
          branch_index: 0,
        })].id,
        "component:InspectorRoot#template:row:1:branch:0",
      );

      assert.deepEqual(inventory.packages, [
        { id: "ruby:lib/mochi_battery.rb", kind: "ruby" },
      ]);
      assert.equal(inventory.byId["ruby:lib/mochi_battery.rb"], undefined);
    },
  );
});

test("malformed coverage data fails with the component and descriptor path", () => {
  withBundle(
    [
      {
        tag: "broken",
        className: "Broken",
        coverage: { schema_version: 1, units: "not-an-array" },
      },
    ],
    {},
    (root) => {
      assert.throws(() => buildInventory(root), (error) => {
        assert.ok(error instanceof CoverageInventoryError);
        assert.equal(error.exitCode, 2);
        assert.match(error.message, /Broken/);
        assert.match(error.message, /components\/broken\.json/);
        assert.match(error.message, /units must be an array/);
        return true;
      });
    },
  );
});

test("malformed unit IDs fail instead of accepting an unknown suffix", () => {
  withBundle(
    [{
      tag: "broken",
      className: "Broken",
      units: [unit("component:Broken#template:row_branch:1", "row_branch", {
        block_id: 0,
        conditional_id: 1,
        branch_index: 0,
      })],
    }],
    {},
    (root) => {
      assert.throws(() => buildInventory(root), (error) => {
        assert.ok(error instanceof CoverageInventoryError);
        assert.equal(error.exitCode, 2);
        assert.match(error.message, /Broken/);
        assert.match(error.message, /does not match kind 'row_branch'/);
        return true;
      });
    },
  );
});

test("missing coverage data fails instead of reporting zero units", () => {
  withBundle(
    [{ tag: "uninstrumented", className: "Uninstrumented", coverage: undefined }],
    {},
    (root) => {
      assert.throws(() => buildInventory(root), (error) => {
        assert.ok(error instanceof CoverageInventoryError);
        assert.equal(error.exitCode, 2);
        assert.match(error.message, /Uninstrumented/);
        assert.match(error.message, /components\/uninstrumented\.json/);
        assert.match(error.message, /missing coverage data/);
        return true;
      });
    },
  );
});

test("resolver joins every unit kind and dedupes repeated events", () => {
  const units = [
    unit("component:InspectorRoot#mount", "mount"),
    unit("component:InspectorRoot#handler:next", "handler", { method: "next" }, 4),
    unit("component:InspectorRoot#emit:select", "emit", { event: "select" }, 6),
    unit("component:InspectorRoot#template:branch:2", "branch", {
      binding_id: 7,
      branch_index: 0,
    }, 8),
    unit("component:InspectorRoot#template:row:1", "row", { block_id: 0 }, 10),
    unit("component:InspectorRoot#template:row:1:branch:0", "row_branch", {
      block_id: 0,
      conditional_id: 2,
      branch_index: 0,
    }, 12),
  ];
  withBundle(
    [{
      tag: "inspector-root",
      className: "InspectorRoot",
      package: "component:inspector-root",
      units,
    }],
    {},
    (root) => {
      const inventory = buildInventory(root);
      const result = resolveCoverage(inventory, [
        { kind: "mount", component: "InspectorRoot", tag: "inspector-root" },
        { kind: "mount", component: "InspectorRoot", tag: "inspector-root" },
        { kind: "handler", component: "InspectorRoot", method: "next" },
        { kind: "emit", component: "InspectorRoot", event: "select" },
        { kind: "branch", component: "InspectorRoot", binding_id: 7, branch_index: 0 },
        { kind: "row", component: "InspectorRoot", block_id: 0 },
        {
          kind: "row_branch",
          component: "InspectorRoot",
          block_id: 0,
          conditional_id: 2,
          branch_index: 0,
        },
      ]);

      assert.deepEqual(JSON.parse(JSON.stringify(result.exercised)), {
        InspectorRoot: [
          "component:InspectorRoot#emit:select",
          "component:InspectorRoot#handler:next",
          "component:InspectorRoot#mount",
          "component:InspectorRoot#template:branch:2",
          "component:InspectorRoot#template:row:1",
          "component:InspectorRoot#template:row:1:branch:0",
        ],
      });
      assert.deepEqual(result.unknown, []);
      assert.deepEqual(result.warnings, []);
    },
  );
});

test("mount directness marks explicit tags and leaves other events unchanged", () => {
  const handler = { kind: "handler", component: "ParentRoot", method: "next" };
  const events = [
    { kind: "mount", component: "ParentRoot", tag: "parent-root" },
    { kind: "mount", component: "ChildBadge", tag: "child-badge" },
    handler,
  ];

  const marked = markMountDirectness(events, new Set(["parent-root"]));

  assert.notEqual(marked, events);
  assert.deepEqual(marked, [
    { kind: "mount", component: "ParentRoot", tag: "parent-root", direct: true },
    { kind: "mount", component: "ChildBadge", tag: "child-badge", direct: false },
    handler,
  ]);
  assert.deepEqual(events[0], { kind: "mount", component: "ParentRoot", tag: "parent-root" });
});

test("resolver separates direct and indirect mounts", () => {
  withBundle(
    [
      {
        tag: "parent-root",
        className: "ParentRoot",
        package: "component:parent-root",
        units: [unit("component:ParentRoot#mount", "mount")],
      },
      {
        tag: "child-badge",
        className: "ChildBadge",
        package: "component:child-badge",
        units: [unit("component:ChildBadge#mount", "mount")],
      },
    ],
    {},
    (root) => {
      const inventory = buildInventory(root);
      const result = resolveCoverage(inventory, [
        { kind: "mount", component: "ParentRoot", tag: "parent-root", direct: true },
        { kind: "mount", component: "ChildBadge", tag: "child-badge", direct: false },
        { kind: "mount", component: "ChildBadge", tag: "child-badge", direct: true },
      ]);

      assert.deepEqual(Object.keys(result.exercised), ["ChildBadge", "ParentRoot"]);
      assert.deepEqual(result.direct_mounts, ["ParentRoot"]);
      assert.deepEqual(result.indirect_mounts, ["ChildBadge"]);
    },
  );
});

test("resolver treats an unmarked mount as indirect", () => {
  withBundle(
    [{
      tag: "parent-root",
      className: "ParentRoot",
      package: "component:parent-root",
      units: [unit("component:ParentRoot#mount", "mount")],
    }],
    {},
    (root) => {
      const inventory = buildInventory(root);
      const result = resolveCoverage(inventory, [
        { kind: "mount", component: "ParentRoot", tag: "parent-root" },
      ]);

      assert.deepEqual(result.direct_mounts, []);
      assert.deepEqual(result.indirect_mounts, ["ParentRoot"]);
    },
  );
});

test("resolver reports unknown components and methods in warnings", () => {
  withBundle(
    [{
      tag: "my-counter",
      className: "MyCounter",
      package: "component:my-counter",
      units: [
        unit("component:MyCounter#mount", "mount"),
        unit("component:MyCounter#handler:increment", "handler", { method: "increment" }, 4),
      ],
    }],
    {},
    (root) => {
      const inventory = buildInventory(root);
      const result = resolveCoverage(inventory, [
        { kind: "mount", component: "Ghost" },
        { kind: "handler", component: "MyCounter", method: "missing" },
        { kind: "handler", component: "MyCounter", method: "missing" },
        { kind: "mount", component: "MyCounter", tag: "my-counter" },
      ]);

      assert.deepEqual(JSON.parse(JSON.stringify(result.exercised)), {
        MyCounter: ["component:MyCounter#mount"],
      });
      assert.equal(result.unknown.length, 2);
      assert.deepEqual(result.unknown[0], {
        kind: "handler",
        component: "MyCounter",
        identity: "handler MyCounter#missing",
        reason: "unknown method 'missing'",
        method: "missing",
      });
      assert.deepEqual(result.unknown[1], {
        kind: "mount",
        component: "Ghost",
        identity: "mount Ghost",
        reason: "unknown component",
      });
      assert.deepEqual(result.warnings, [
        "coverage: unknown handler MyCounter#missing (unknown method 'missing')",
        "coverage: unknown mount Ghost (unknown component)",
      ]);
    },
  );
});

test("resolver orders exercised components and IDs deterministically", () => {
  withBundle(
    [
      {
        tag: "alpha",
        className: "Alpha",
        package: "component:alpha",
        units: [unit("component:Alpha#mount", "mount")],
      },
      {
        tag: "beta",
        className: "Beta",
        package: "component:beta",
        units: [unit("component:Beta#mount", "mount")],
      },
    ],
    {},
    (root) => {
      const inventory = buildInventory(root);
      const alpha = { kind: "mount", component: "Alpha" };
      const beta = { kind: "mount", component: "Beta" };
      const forward = resolveCoverage(inventory, [alpha, beta]);
      const reverse = resolveCoverage(inventory, [beta, alpha]);

      assert.deepEqual(Object.keys(forward.exercised), ["Alpha", "Beta"]);
      assert.deepEqual(Object.keys(reverse.exercised), ["Alpha", "Beta"]);
      assert.equal(
        JSON.stringify(forward.exercised),
        JSON.stringify(reverse.exercised),
      );
    },
  );
});

test("resolver keeps distinct malformed events as warnings", () => {
  withBundle(
    [{
      tag: "my-counter",
      className: "MyCounter",
      package: "component:my-counter",
      units: [unit("component:MyCounter#mount", "mount")],
    }],
    {},
    (root) => {
      const inventory = buildInventory(root);
      const result = resolveCoverage(inventory, [
        null,
        5,
        { kind: "bogus", component: "MyCounter" },
      ]);

      assert.deepEqual(JSON.parse(JSON.stringify(result.exercised)), {});
      assert.equal(result.unknown.length, 3);
      assert.equal(result.warnings.length, 3);
      assert.equal(
        result.unknown.filter((entry) => entry.reason === "invalid coverage event").length,
        2,
      );
      assert.equal(
        result.unknown.filter((entry) => /unknown kind 'bogus'/.test(entry.reason)).length,
        1,
      );
    },
  );
});

test("resolver reports a non-array event payload without throwing", () => {
  withBundle(
    [{
      tag: "my-counter",
      className: "MyCounter",
      package: "component:my-counter",
      units: [unit("component:MyCounter#mount", "mount")],
    }],
    {},
    (root) => {
      const inventory = buildInventory(root);
      const result = resolveCoverage(inventory, "not-an-array");
      assert.deepEqual(JSON.parse(JSON.stringify(result.exercised)), {});
      assert.deepEqual(result.unknown, []);
      assert.deepEqual(result.warnings, ["coverage: events payload was not an array"]);
    },
  );
});

test("resolver rejects a missing or empty coverage inventory", () => {
  for (const inventory of [
    null,
    [],
    { byJoin: Object.create(null), byComponent: Object.create(null) },
    { byJoin: [], byComponent: { MyCounter: {} } },
    { byJoin: Object.create(null), byComponent: [] },
  ]) {
    assert.throws(() => resolveCoverage(inventory, []), (error) => {
      assert.ok(error instanceof CoverageInventoryError);
      assert.equal(error.exitCode, 2);
      assert.match(error.message, /coverage inventory is missing/);
      assert.match(error.message, /coverage enabled/);
      return true;
    });
  }
});

test("assertion resolver credits mount units and preserves suite counts", () => {
  withBundle(
    [
      {
        tag: "parent-root",
        className: "ParentRoot",
        package: "component:parent-root",
        units: [unit("component:ParentRoot#mount", "mount")],
      },
      {
        tag: "child-badge",
        className: "ChildBadge",
        package: "component:child-badge",
        units: [unit("component:ChildBadge#mount", "mount")],
      },
    ],
    {},
    (root) => {
      const inventory = buildInventory(root);
      const result = resolveAssertions(inventory, {
        components: ["ParentRoot", "ChildBadge", "ParentRoot"],
        unattributed: 2,
        suite_only: 1,
      });

      assert.deepEqual(Object.keys(result.asserted), ["ChildBadge", "ParentRoot"]);
      assert.deepEqual(JSON.parse(JSON.stringify(result.asserted)), {
        ChildBadge: ["component:ChildBadge#mount"],
        ParentRoot: ["component:ParentRoot#mount"],
      });
      assert.equal(result.unattributed_assertions, 2);
      assert.equal(result.suite_only_assertions, 1);
      assert.deepEqual(result.unknown, []);
      assert.deepEqual(result.warnings, []);
    },
  );
});

test("assertion resolver dedupes unknown components and missing owners", () => {
  withBundle(
    [{
      tag: "my-counter",
      className: "MyCounter",
      package: "component:my-counter",
      units: [unit("component:MyCounter#mount", "mount")],
    }],
    {},
    (root) => {
      const inventory = buildInventory(root);
      const result = resolveAssertions(inventory, {
        components: ["Ghost", "Ghost", "", ""],
        unattributed: 0,
        suite_only: 0,
      });

      assert.deepEqual(JSON.parse(JSON.stringify(result.asserted)), {});
      assert.deepEqual(result.unknown, [{
        component: "",
        reason: "assertion has no component owner",
      }, {
        component: "Ghost",
        reason: "unknown assertion component",
      }]);
      assert.deepEqual(result.warnings, [
        "coverage: assertion has no component owner",
        "coverage: unknown assertion component 'Ghost'",
      ]);
    },
  );
});

test("report aggregates overlapping engines against the inventory denominator", () => {
  withBundle(
    [
      {
        tag: "parent-root",
        className: "ParentRoot",
        package: "component:parent-root",
        units: [
          unit("component:ParentRoot#mount", "mount"),
          unit("component:ParentRoot#handler:next", "handler", { method: "next" }, 4),
        ],
      },
      {
        tag: "child-badge",
        className: "ChildBadge",
        package: "component:child-badge",
        units: [unit("component:ChildBadge#mount", "mount")],
      },
      {
        tag: "never-mounted",
        className: "NeverMounted",
        package: "component:never-mounted",
        units: [unit("component:NeverMounted#mount", "mount")],
      },
    ],
    {},
    (root) => {
      const inventory = buildInventory(root);
      const report = buildCoverageReport(inventory, {
        records: [{
          engine: "chromium",
          test: { name: "shared", file: "suite_test.rb", line: 10 },
          status: "passed",
          duration_ms: 20,
          coverage: {
            events: [
              { kind: "mount", component: "ParentRoot", tag: "parent-root", direct: true },
              { kind: "handler", component: "ParentRoot", method: "next" },
            ],
            assertions: { components: ["ChildBadge"], unattributed: 1, suite_only: 1 },
            packages: [{ id: "ruby:lib/mochi_format.rb", kind: "ruby" }],
            truncated: false,
          },
        }, {
          engine: "chromium",
          test: { name: "failing", file: "suite_test.rb", line: 30 },
          status: "failed",
          duration_ms: 5,
          coverage: {
            events: [
              { kind: "mount", component: "ParentRoot", tag: "parent-root", direct: true },
            ],
            assertions: null,
            packages: [],
            truncated: false,
          },
        }, {
          engine: "firefox",
          test: { name: "shared", file: "suite_test.rb", line: 10 },
          status: "passed",
          duration_ms: 25,
          coverage: {
            events: [
              { kind: "mount", component: "ParentRoot", tag: "parent-root", direct: true },
              { kind: "mount", component: "ChildBadge", tag: "child-badge", direct: false },
            ],
            assertions: { components: ["ChildBadge"], unattributed: 0, suite_only: 0 },
            packages: ["ruby:lib/mochi_store.rb"],
            truncated: false,
          },
        }],
      });

      assert.deepEqual(report.union.tests, { passed: 1, failed: 1 });
      assert.equal(report.union.duration_ms, 50);
      assert.deepEqual(report.union.exercised, {
        units: 3,
        total: 4,
        percent: 75,
        ids: [
          "component:ChildBadge#mount",
          "component:ParentRoot#handler:next",
          "component:ParentRoot#mount",
        ],
      });
      assert.deepEqual(report.union.asserted, {
        units: 1,
        total: 4,
        percent: 25,
        ids: ["component:ChildBadge#mount"],
      });
      assert.deepEqual(report.union.direct_mounts, ["ParentRoot"]);
      assert.deepEqual(report.union.indirect_mounts, ["ChildBadge"]);
      assert.equal(report.union.unattributed_assertions, 1);
      assert.equal(report.union.suite_only_assertions, 1);

      assert.deepEqual(report.engines.map((engine) => engine.engine), ["chromium", "firefox"]);
      const chromium = report.engines[0];
      assert.deepEqual(chromium.tests, { passed: 1, failed: 1 });
      assert.equal(chromium.duration_ms, 25);
      assert.deepEqual(chromium.exercised, {
        units: 2,
        total: 4,
        percent: 50,
        ids: ["component:ParentRoot#handler:next", "component:ParentRoot#mount"],
      });
      assert.deepEqual(chromium.asserted.ids, ["component:ChildBadge#mount"]);
      const firefox = report.engines[1];
      assert.deepEqual(firefox.tests, { passed: 1, failed: 0 });
      assert.equal(firefox.exercised.units, 2);
      assert.deepEqual(firefox.asserted.ids, ["component:ChildBadge#mount"]);

      assert.deepEqual(report.tests.map((test) => [test.name, test.status]), [
        ["shared", "passed"],
        ["failing", "failed"],
      ]);
      assert.deepEqual(report.inventory.components, [
        {
          component: "ChildBadge",
          tag: "child-badge",
          units: 1,
          counts: {
            mount: 1, handler: 0, emit: 0, branch: 0, row: 0, row_branch: 0, total: 1,
          },
          exercised: 1,
          asserted: 1,
        },
        {
          component: "NeverMounted",
          tag: "never-mounted",
          units: 1,
          counts: {
            mount: 1, handler: 0, emit: 0, branch: 0, row: 0, row_branch: 0, total: 1,
          },
          exercised: 0,
          asserted: 0,
        },
        {
          component: "ParentRoot",
          tag: "parent-root",
          units: 2,
          counts: {
            mount: 1, handler: 1, emit: 0, branch: 0, row: 0, row_branch: 0, total: 2,
          },
          exercised: 2,
          asserted: 0,
        },
      ]);
      assert.deepEqual(report.packages, [
        { id: "ruby:lib/mochi_format.rb", kind: "ruby" },
        { id: "ruby:lib/mochi_store.rb", kind: "ruby" },
      ]);
      assert.equal(report.partial_run, false);
    },
  );
});

test("report keys duplicate test names by file and line", () => {
  withBundle(
    [{
      tag: "parent-root",
      className: "ParentRoot",
      package: "component:parent-root",
      units: [unit("component:ParentRoot#mount", "mount")],
    }],
    {},
    (root) => {
      const inventory = buildInventory(root);
      const coverage = {
        events: [],
        assertions: { components: [], unattributed: 0, suite_only: 0 },
        packages: [],
        truncated: false,
      };
      const records = [
        {
          engine: "chromium",
          test: { name: "same name", file: "test/a_test.rb", line: 10 },
          status: "passed",
          coverage,
        },
        {
          engine: "chromium",
          test: { name: "same name", file: "test/a_test.rb", line: 20 },
          status: "passed",
          coverage,
        },
        {
          engine: "chromium",
          test: { name: "same name", file: "test/b_test.rb", line: 10 },
          status: "passed",
          coverage,
        },
      ];

      const report = buildCoverageReport(inventory, { records });

      assert.deepEqual(report.tests.map((record) => [record.file, record.line, record.name]), [
        ["test/a_test.rb", 10, "same name"],
        ["test/a_test.rb", 20, "same name"],
        ["test/b_test.rb", 10, "same name"],
      ]);
      assert.equal(new Set(report.tests.map((record) => `${record.file}\0${record.line}\0${record.name}`)).size, 3);
      for (const record of report.tests) assert.equal(record.engines.length, 1);
      assert.deepEqual(report.union.tests, { passed: 3, failed: 0 });
    },
  );
});

test("report preserves partial runs and failed tests through serialization", () => {
  withBundle(
    [{
      tag: "parent-root",
      className: "ParentRoot",
      package: "component:parent-root",
      units: [unit("component:ParentRoot#mount", "mount")],
    }],
    {},
    (root) => {
      const inventory = buildInventory(root);
      const report = buildCoverageReport(inventory, {
        partial_run: true,
        records: [{
          engine: "webkit",
          test: { name: "broken", file: "focused_test.rb", line: 7 },
          status: "failed",
          duration_ms: 9,
          coverage: {
            events: [{ kind: "mount", component: "ParentRoot", tag: "parent-root", direct: true }],
            assertions: { components: [], unattributed: 0, suite_only: 0 },
            packages: [],
            truncated: false,
          },
        }],
      });
      const serialized = JSON.parse(JSON.stringify(report));

      assert.equal(serialized.partial_run, true);
      assert.deepEqual(serialized.union.tests, { passed: 0, failed: 1 });
      assert.equal(serialized.tests[0].status, "failed");
      assert.equal(serialized.tests[0].engines[0].status, "failed");
      assert.deepEqual(serialized.tests[0].engines[0].exercised.ids, [
        "component:ParentRoot#mount",
      ]);
    },
  );
});

test("summary formats the union, engine, gaps, and battery activity", () => {
  withBundle(
    [
      {
        tag: "inspector-root",
        className: "InspectorRoot",
        package: "component:inspector-root",
        units: [
          unit("component:InspectorRoot#mount", "mount"),
          unit("component:InspectorRoot#handler:export", "handler", { method: "export" }, 4),
        ],
      },
      {
        tag: "record-data",
        className: "RecordData",
        package: "component:record-data",
        units: [
          unit("component:RecordData#mount", "mount"),
          unit("component:RecordData#template:branch:3", "branch", {
            binding_id: 3,
            branch_index: 0,
          }, 8),
        ],
      },
    ],
    {},
    (root) => {
      const inventory = buildInventory(root);
      const report = {
        partial_run: false,
        union: {
          tests: { passed: 6, failed: 0 },
          duration_ms: 8200,
          exercised: {
            units: 18,
            total: 24,
            percent: 75,
            ids: ["component:InspectorRoot#mount", "component:RecordData#mount"],
          },
          asserted: { units: 11, total: 24, percent: 46, ids: [] },
        },
        engines: [{
          engine: "chromium",
          exercised: { units: 16, total: 24, percent: 67 },
          asserted: { units: 9, total: 24, percent: 38 },
        }],
        packages: [
          { id: "MochiFormat", kind: "ruby" },
          { id: "MochiStore", kind: "ruby" },
        ],
      };

      assert.equal(formatCoverageSummary(report, {
        inventory,
        reportPath: "coverage/mochi-coverage.json",
      }), [
        "Coverage (behavioral)",
        "  tests        6 passed, 0 failed (1 engine, 8.2s)",
        "  exercised    18/24 units (75%)",
        "  asserted     11/24 units (46%)",
        "  chromium     16/24 / 9/24",
        "  top gaps     InspectorRoot#handler:export, RecordData#template:branch:3",
        "  batteries    MochiFormat, MochiStore",
        "  report       coverage/mochi-coverage.json",
      ].join("\n"));
    },
  );
});

test("summary marks partial runs and stays silent when coverage is disabled", () => {
  const report = {
    partial_run: true,
    union: {
      tests: { passed: 1, failed: 0 },
      duration_ms: 1200,
      exercised: { units: 1, total: 2, percent: 50, ids: ["component:A#mount"] },
      asserted: { units: 1, total: 2, percent: 50, ids: ["component:A#mount"] },
    },
    engines: [{
      engine: "chromium",
      exercised: { units: 1, total: 2, percent: 50 },
      asserted: { units: 1, total: 2, percent: 50 },
    }],
    packages: [],
  };

  assert.match(formatCoverageSummary(report), /^Partial coverage \(behavioral\)\n/);
  assert.equal(formatCoverageSummary(report, { coverage: false }), "");
  assert.equal(formatCoverageSummary(null), "");
});

test("summary surfaces unknown identities and report warnings", () => {
  const report = {
    partial_run: false,
    union: {
      tests: { passed: 1, failed: 0 },
      duration_ms: 1000,
      exercised: { units: 1, total: 2, percent: 50, ids: ["component:A#mount"] },
      asserted: { units: 1, total: 2, percent: 50, ids: ["component:A#mount"] },
    },
    engines: [{
      engine: "chromium",
      exercised: { units: 1, total: 2, percent: 50 },
      asserted: { units: 1, total: 2, percent: 50 },
    }],
    packages: [],
    warnings: [
      "coverage: unknown coverage component 'Ghost'",
      "coverage: unknown coverage handler 'missing'",
      "coverage: unknown assertion component 'Ghost'",
      "coverage: unknown assertion component 'Other'",
    ],
    warnings_omitted: 2,
  };

  assert.match(formatCoverageSummary(report),
    /^  warnings     coverage: unknown coverage component 'Ghost'; coverage: unknown coverage handler 'missing'; coverage: unknown assertion component 'Ghost'; \+3 more$/m);
});

test("summary sorts top gaps and caps them at five", () => {
  const report = {
    partial_run: false,
    union: {
      tests: { passed: 1, failed: 0 },
      duration_ms: 1000,
      exercised: { units: 1, total: 8, percent: 13, ids: ["component:G#mount"] },
      asserted: { units: 0, total: 8, percent: 0, ids: [] },
    },
    engines: [{
      engine: "chromium",
      exercised: { units: 1, total: 8, percent: 13 },
      asserted: { units: 0, total: 8, percent: 0 },
    }],
    packages: [],
  };
  const inventory = {
    byId: Object.fromEntries(["A", "B", "C", "D", "E", "F", "G"]
      .map((name) => [`component:${name}#mount`, {}])),
  };
  const summary = formatCoverageSummary(report, { inventory });

  assert.match(summary, /^  top gaps     A#mount, B#mount, C#mount, D#mount, E#mount$/m);
  assert.doesNotMatch(summary, /F#mount/);
});

test("report serialization is deterministic and carries the artifact schema version", () => {
  withBundle(
    [{
      tag: "artifact-root",
      className: "ArtifactRoot",
      units: [
        unit("component:ArtifactRoot#mount", "mount"),
        unit("component:ArtifactRoot#handler:next", "handler", { method: "next" }, 2),
      ],
    }],
    {},
    (root) => {
      const inventory = buildInventory(root);
      const report = buildCoverageReport(inventory, {
        partial_run: false,
        project_root: root,
        records: [{
          engine: "chromium",
          test: { name: "artifact test", file: path.join(root, "test/artifact_test.rb"), line: 3 },
          status: "passed",
          duration_ms: 12,
          coverage: {
            events: [
              { kind: "mount", component: "ArtifactRoot", direct: true },
              { kind: "handler", component: "ArtifactRoot", method: "next" },
            ],
            assertions: { components: ["ArtifactRoot"] },
            packages: [],
            truncated: false,
          },
        }],
      });

      const serialized = serializeCoverageReport(report);
      assert.equal(serialized, serializeCoverageReport(report));
      assert.ok(serialized.endsWith("\n"));
      assert.doesNotMatch(serialized, /"(?:generated_at|timestamp|duration_ms)"/);
      const parsed = JSON.parse(serialized);
      assert.equal(Object.keys(parsed)[0], "schema_version");
      assert.equal(parsed.schema_version, REPORT_SCHEMA_VERSION);
      assert.equal(parsed.warnings_omitted, 0);
      assert.equal(parsed.tests[0].file, "test/artifact_test.rb");

      const slower = JSON.parse(JSON.stringify(report));
      slower.union.duration_ms = 99999;
      slower.engines[0].duration_ms = 99999;
      slower.tests[0].engines[0].duration_ms = 99999;
      assert.equal(serializeCoverageReport(slower), serialized);
    },
  );
});

test("artifact writer replaces its target atomically and preserves unrelated files", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "mochi-coverage-artifact-"));
  const coverageDir = path.join(root, "coverage");
  const keep = path.join(coverageDir, "keep.txt");
  try {
    fs.mkdirSync(coverageDir);
    fs.writeFileSync(keep, "keep\n");
    const first = emptyCoverageReport();

    const result = writeCoverageArtifact(first, { projectRoot: root });
    assert.equal(result.relativePath, COVERAGE_ARTIFACT_RELATIVE_PATH);
    assert.equal(fs.readFileSync(result.path, "utf8"), serializeCoverageReport(first));
    assert.equal(fs.readFileSync(keep, "utf8"), "keep\n");

    const second = { ...first, partial_run: true };
    writeCoverageArtifact(second, { projectRoot: root });
    assert.equal(fs.readFileSync(result.path, "utf8"), serializeCoverageReport(second));
    assert.deepEqual(fs.readdirSync(coverageDir).sort(), ["keep.txt", "mochi-coverage.json"]);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test("artifact remover deletes a stale report but leaves a directory target for the writer", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "mochi-coverage-remove-"));
  const coverageDir = path.join(root, "coverage");
  const target = path.join(coverageDir, "mochi-coverage.json");
  const keep = path.join(coverageDir, "keep.txt");
  try {
    fs.mkdirSync(coverageDir);
    fs.writeFileSync(target, "{\"schema_version\":1,\"stale\":true}\n");
    fs.writeFileSync(keep, "keep\n");

    assert.deepEqual(removeCoverageArtifact({ projectRoot: root }), {
      path: target,
      relativePath: COVERAGE_ARTIFACT_RELATIVE_PATH,
      removed: true,
    });
    assert.equal(fs.existsSync(target), false);
    assert.equal(fs.readFileSync(keep, "utf8"), "keep\n");
    assert.equal(removeCoverageArtifact({ projectRoot: root }).removed, false);

    fs.mkdirSync(target);
    assert.equal(removeCoverageArtifact({ projectRoot: root }).removed, false);
    assert.equal(fs.statSync(target).isDirectory(), true);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test("artifact remover reports a read-only directory and keeps the stale report", (t) => {
  if (typeof process.getuid === "function" && process.getuid() === 0) {
    t.skip("root ignores directory permissions");
    return;
  }
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "mochi-coverage-remove-readonly-"));
  const coverageDir = path.join(root, "coverage");
  const target = path.join(coverageDir, "mochi-coverage.json");
  try {
    fs.mkdirSync(coverageDir);
    fs.writeFileSync(target, "previous\n");
    fs.chmodSync(coverageDir, 0o555);

    assert.throws(
      () => removeCoverageArtifact({ projectRoot: root }),
      (error) => {
        assert.ok(error instanceof CoverageArtifactError);
        assert.equal(error.exitCode, 2);
        assert.equal(error.action, "remove");
        assert.equal(error.target, COVERAGE_ARTIFACT_RELATIVE_PATH);
        assert.match(error.message, /cannot remove stale coverage artifact/);
        assert.match(error.message, /EACCES|permission denied/);
        return true;
      },
    );
    assert.equal(fs.readFileSync(target, "utf8"), "previous\n");
  } finally {
    fs.chmodSync(coverageDir, 0o755);
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test("artifact writer reports a read-only target without truncating the previous report", (t) => {
  if (typeof process.getuid === "function" && process.getuid() === 0) {
    t.skip("root ignores directory permissions");
    return;
  }
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "mochi-coverage-readonly-"));
  const coverageDir = path.join(root, "coverage");
  const target = path.join(coverageDir, "mochi-coverage.json");
  try {
    fs.mkdirSync(coverageDir);
    fs.writeFileSync(target, "previous\n");
    fs.chmodSync(coverageDir, 0o555);

    assert.throws(
      () => writeCoverageArtifact(emptyCoverageReport(), { projectRoot: root }),
      (error) => {
        assert.ok(error instanceof CoverageArtifactError);
        assert.equal(error.exitCode, 2);
        assert.equal(error.target, COVERAGE_ARTIFACT_RELATIVE_PATH);
        assert.match(error.message, /coverage\/mochi-coverage\.json/);
        assert.match(error.message, /EACCES|permission denied/);
        return true;
      },
    );
    assert.equal(fs.readFileSync(target, "utf8"), "previous\n");
    assert.deepEqual(fs.readdirSync(coverageDir), ["mochi-coverage.json"]);
  } finally {
    fs.chmodSync(coverageDir, 0o755);
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test("artifact writer reports a directory target and removes its temporary file", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "mochi-coverage-dir-target-"));
  const coverageDir = path.join(root, "coverage");
  try {
    fs.mkdirSync(path.join(coverageDir, "mochi-coverage.json"), { recursive: true });

    assert.throws(
      () => writeCoverageArtifact(emptyCoverageReport(), { projectRoot: root }),
      (error) => {
        assert.ok(error instanceof CoverageArtifactError);
        assert.equal(error.exitCode, 2);
        assert.equal(error.target, COVERAGE_ARTIFACT_RELATIVE_PATH);
        assert.match(error.message, /coverage\/mochi-coverage\.json/);
        return true;
      },
    );
    assert.deepEqual(fs.readdirSync(coverageDir), ["mochi-coverage.json"]);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test("report caps warnings and unknown identities deterministically", () => {
  withBundle(
    [{
      tag: "bounded-root",
      className: "BoundedRoot",
      units: [unit("component:BoundedRoot#mount", "mount")],
    }],
    {},
    (root) => {
      const inventory = buildInventory(root);
      const records = Array.from({ length: REPORT_WARNINGS_LIMIT + 20 }, (_, index) => ({
        engine: "chromium",
        test: { name: `warning ${String(index).padStart(3, "0")}`, file: "test/warnings_test.rb", line: index + 1 },
        status: "passed",
        duration_ms: 1,
        coverage: {
          events: [],
          assertions: null,
          packages: [],
          truncated: false,
          warning: `warning:${String(index).padStart(3, "0")}`,
        },
      }));
      const report = buildCoverageReport(inventory, { records });

      assert.equal(report.warnings.length, REPORT_WARNINGS_LIMIT);
      assert.equal(report.warnings_omitted, 20);
      assert.deepEqual(report.warnings, report.warnings.slice().sort());

      const unknown = buildCoverageReport(inventory, {
        records: [{
          engine: "chromium",
          test: { name: "unknown identities", file: "test/unknown_test.rb", line: 1 },
          status: "passed",
          duration_ms: 1,
          coverage: {
            events: Array.from({ length: REPORT_UNKNOWN_LIMIT + 20 }, (_, index) => ({
              kind: "handler",
              component: "MissingRoot",
              method: `method_${String(index).padStart(3, "0")}`,
            })),
            assertions: null,
            packages: [],
            truncated: false,
          },
        }],
      });
      const engine = unknown.tests[0].engines[0];
      assert.equal(engine.unknown.coverage.length, REPORT_UNKNOWN_LIMIT);
      assert.equal(engine.unknown_omitted.coverage, 20);
      assert.equal(engine.warnings.length, TEST_WARNINGS_LIMIT);
      assert.equal(engine.warnings_omitted, 45);
      assert.equal(unknown.warnings.length, TEST_WARNINGS_LIMIT);
      assert.equal(unknown.warnings_omitted, 0);
    },
  );
});

test("200-test aggregation stays linear and references inventory unit IDs", () => {
  withBundle(
    [{
      tag: "scale-root",
      className: "ScaleRoot",
      units: [
        unit("component:ScaleRoot#mount", "mount"),
        unit("component:ScaleRoot#handler:next", "handler", { method: "next" }, 2),
        unit("component:ScaleRoot#emit:select", "emit", { event: "select" }, 3),
        unit("component:ScaleRoot#template:branch:0", "branch", {
          binding_id: 0,
          branch_index: 0,
        }, 4),
        unit("component:ScaleRoot#template:row:0", "row", { block_id: 0 }, 5),
        unit("component:ScaleRoot#template:row:0:branch:0", "row_branch", {
          block_id: 0,
          conditional_id: 0,
          branch_index: 0,
        }, 6),
      ],
    }],
    {},
    (root) => {
      const inventory = buildInventory(root);
      const events = [
        { kind: "mount", component: "ScaleRoot", direct: true },
        { kind: "handler", component: "ScaleRoot", method: "next" },
        { kind: "emit", component: "ScaleRoot", event: "select" },
        { kind: "branch", component: "ScaleRoot", binding_id: 0, branch_index: 0 },
        { kind: "row", component: "ScaleRoot", block_id: 0 },
        {
          kind: "row_branch",
          component: "ScaleRoot",
          block_id: 0,
          conditional_id: 0,
          branch_index: 0,
        },
      ];
      const records = Array.from({ length: 200 }, (_, index) => ({
        engine: "chromium",
        test: {
          name: `scale ${String(index).padStart(3, "0")}`,
          file: "test/scale_test.rb",
          line: index + 1,
        },
        status: "passed",
        duration_ms: index % 7,
        coverage: {
          events,
          assertions: { components: ["ScaleRoot"] },
          packages: [],
          truncated: false,
          warning: `scale warning ${String(index).padStart(3, "0")}`,
        },
      }));

      const report = buildCoverageReport(inventory, { records });
      const half = buildCoverageReport(inventory, { records: records.slice(0, 100) });
      const serialized = serializeCoverageReport(report);
      const halfSize = serializeCoverageReport(half).length;

      assert.equal(report.tests.length, 200);
      assert.equal(report.union.tests.passed, 200);
      assert.equal(report.union.exercised.units, 6);
      assert.equal(report.inventory.units, 6);
      assert.equal(report.engines.length, 1);
      assert.equal(report.engines[0].exercised.units, 6);
      assert.equal(report.warnings.length, REPORT_WARNINGS_LIMIT);
      assert.equal(report.warnings_omitted, 100);

      const inventoryIds = new Set(report.union.exercised.ids);
      for (const test of report.tests) {
        const engine = test.engines[0];
        assert.equal(engine.exercised.ids.length, 6);
        assert.equal(engine.exercised.ids.every((id) => typeof id === "string" && inventoryIds.has(id)), true);
        assert.deepEqual(engine.asserted.ids, ["component:ScaleRoot#mount"]);
        assert.equal(Object.prototype.hasOwnProperty.call(engine, "inventory"), false);
      }

      assert.equal((serialized.match(/"inventory":/g) || []).length, 1);
      assert.ok(serialized.length < 500_000, `artifact grew to ${serialized.length} bytes`);
      assert.ok(serialized.length < halfSize * 2.2, `${halfSize} -> ${serialized.length}`);
    },
  );
});

test("large aggregation completes within a linear time budget", () => {
  const units = Array.from({ length: 250 }, (_, index) => unit(
    `component:ScaleRoot#handler:m${index}`,
    "handler",
    { method: `m${index}` },
    index + 2,
  ));
  withBundle([{ tag: "scale-root", className: "ScaleRoot", units }], {}, (root) => {
    const inventory = buildInventory(root);
    const events = units.map((entry) => ({
      kind: "handler",
      component: "ScaleRoot",
      method: entry.method,
    }));
    const records = Array.from({ length: 200 }, (_, index) => ({
      engine: "chromium",
      test: { name: `large ${index}`, file: "test/large_test.rb", line: index + 1 },
      status: "passed",
      coverage: { events, assertions: { components: [] }, packages: [], truncated: false },
    }));

    const started = Date.now();
    const report = buildCoverageReport(inventory, { records });
    const elapsed = Date.now() - started;

    assert.equal(report.union.exercised.units, 250);
    assert.equal(report.tests.length, 200);
    assert.ok(elapsed < 5_000, `250 units x 200 tests took ${elapsed}ms`);
  });
});

test("schema validator accepts a built report and rejects a missing union", () => {
  withBundle([{ tag: "scale-root", className: "ScaleRoot", units: [unit("component:ScaleRoot#mount", "mount")] }], {}, (root) => {
    const inventory = buildInventory(root);
    const report = buildCoverageReport(inventory, {
      records: [{
        engine: "chromium",
        test: { name: "schema", file: "test/schema_test.rb", line: 1 },
        status: "passed",
        coverage: { events: [{ kind: "mount", component: "ScaleRoot", direct: true }], assertions: null },
      }],
    });

    assert.equal(validateCoverageReport(report), report);
    assert.throws(
      () => validateCoverageReport({ ...report, union: undefined }),
      /coverage artifact schema: report.union/,
    );
  });
});

test("assertion resolver rejects a missing inventory", () => {
  assert.throws(() => resolveAssertions(null, {}), (error) => {
    assert.ok(error instanceof CoverageInventoryError);
    assert.equal(error.exitCode, 2);
    assert.match(error.message, /coverage inventory is missing/);
    return true;
  });
});

function unit(id, kind, fields = {}, line = 1) {
  return {
    id,
    kind,
    ...fields,
    source: {
      file: "lib/fixture.rb",
      line,
      column: 1,
      end_line: line,
      end_column: 2,
      length: 1,
    },
  };
}

function withBundle(components, extraPackages, run) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "mochi-coverage-inventory-"));
  fs.mkdirSync(path.join(root, "components"), { recursive: true });
  const manifest = {
    schema_version: 3,
    components: [],
    packages: {},
  };

  for (const component of components) {
    const descriptor = `components/${component.tag}.json`;
    const body = {
      tag_name: component.tag,
      class_name: component.className,
    };
    if (Object.prototype.hasOwnProperty.call(component, "coverage")) {
      body.coverage = component.coverage;
    } else {
      body.coverage = { schema_version: 1, units: component.units };
    }
    fs.writeFileSync(path.join(root, descriptor), JSON.stringify(body));
    manifest.components.push({
      tag_name: component.tag,
      class_name: component.className,
      descriptor,
      package: component.package || `component:${component.tag}`,
    });
    manifest.packages[component.package || `component:${component.tag}`] = {
      kind: "component",
    };
  }

  Object.assign(manifest.packages, extraPackages);
  fs.writeFileSync(path.join(root, "mochi-manifest.json"), JSON.stringify(manifest));

  try {
    return run(root);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
}
