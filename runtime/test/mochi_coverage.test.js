const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");

const {
  buildInventory,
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
