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
  joinKey,
  CoverageInventoryError,
} = require("../../e2e/mochi_coverage.cjs");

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
    unit("component:InspectorRoot#template:row_branch:1", "row_branch", {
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
        "component:InspectorRoot#template:row_branch:1",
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
    unit("component:InspectorRoot#template:row_branch:1", "row_branch", {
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
          "component:InspectorRoot#template:row_branch:1",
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
