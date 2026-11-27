import { test, expect } from "@playwright/test";
import fs from "node:fs";
import path from "node:path";
import { runRubyProject, withCompiledProject } from "./framework_helpers";

const fixture = path.resolve(__dirname, "../fixtures/ui_contracts");
const coverageTest = "coverage_test.rb";
const expectedIds = [
  "component:NestedFormRoot#mount",
  "component:NestedFormRoot#handler:toggle",
  "component:NestedFormRoot#template:branch:0",
  "component:NestedFormRoot#template:branch:1",
  "component:NestedFormRoot#template:row:0",
  "component:NestedFormRoot#template:row:0:branch:0",
  "component:NestedFormRoot#template:row:1",
  "component:FieldEditor#mount",
  "component:FieldEditor#emit:edit",
];

test.describe.configure({ mode: "serial" });

test.beforeEach(({ browserName }) => {
  test.skip(browserName !== "chromium", "coverage contract runs once");
});

function readArtifact(project: string): any | null {
  const file = path.join(project, "coverage", "mochi-coverage.json");
  return fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, "utf8")) : null;
}

function onlyCoverageTest(project: string) {
  const testDir = path.join(project, "test");
  for (const entry of fs.readdirSync(testDir)) {
    if (entry !== coverageTest) {
      fs.rmSync(path.join(testDir, entry), { recursive: true, force: true });
    }
  }
}

function coverageRecord(artifact: any): any {
  return artifact.tests.find((record: any) => record.file === `test/${coverageTest}`);
}

test("default run records every v1 signal and credits the child assertion", async () => {
  test.setTimeout(180_000);
  let artifact: any = null;
  const output = runRubyProject(fixture, "chromium", undefined, {
    prepareProject: onlyCoverageTest,
    inspectProject: (project) => { artifact = readArtifact(project); },
  });

  expect(artifact).not.toBeNull();
  expect(artifact.schema_version).toBe(1);
  expect(artifact.partial_run).toBe(false);
  expect(output).toContain("Coverage (behavioral)");
  expect(output).toContain("coverage/mochi-coverage.json");

  const record = coverageRecord(artifact);
  expect(record).toBeTruthy();
  expect(record.status).toBe("passed");
  expect(record.engines).toHaveLength(1);
  const engine = record.engines[0];
  expect(engine.engine).toBe("chromium");
  for (const id of expectedIds) expect(engine.exercised.ids).toContain(id);
  expect(engine.asserted.ids).toContain("component:FieldEditor#mount");
  expect(engine.direct_mounts).toEqual(["NestedFormRoot"]);
  expect(engine.indirect_mounts).toEqual(["FieldEditor"]);

  const nested = artifact.inventory.components.find((component: any) => component.component === "NestedFormRoot");
  const editor = artifact.inventory.components.find((component: any) => component.component === "FieldEditor");
  expect(nested.counts).toMatchObject({ mount: 1, emit: 0, branch: 2, row: 2 });
  expect(editor.counts).toMatchObject({ mount: 1, emit: 3, branch: 1 });
  expect(fs.existsSync(path.join(fixture, "coverage"))).toBe(false);
});

test("--test-file marks the report partial", async () => {
  test.setTimeout(180_000);
  let artifact: any = null;
  const output = runRubyProject(fixture, "chromium", coverageTest, {
    inspectProject: (project) => { artifact = readArtifact(project); },
  });

  expect(artifact).not.toBeNull();
  expect(artifact.partial_run).toBe(true);
  expect(artifact.tests).toHaveLength(1);
  expect(coverageRecord(artifact)).toBeTruthy();
  expect(output).toContain("Partial coverage (behavioral)");
});

test("--no-coverage writes no artifact and prints no summary", async () => {
  test.setTimeout(180_000);
  let hasArtifact = true;
  const output = runRubyProject(fixture, "chromium", coverageTest, {
    coverage: false,
    inspectProject: (project) => {
      hasArtifact = fs.existsSync(path.join(project, "coverage", "mochi-coverage.json"));
    },
  });

  expect(hasArtifact).toBe(false);
  expect(output).not.toContain("Coverage (behavioral)");
  expect(output).toContain("PASS [chromium]");
});

test("a failing test still writes a failed artifact with evidence", async () => {
  test.setTimeout(180_000);
  let artifact: any = null;
  let failure: Error | null = null;
  try {
    runRubyProject(fixture, "chromium", "failure_test.rb", {
      prepareProject: (project) => {
        fs.writeFileSync(path.join(project, "test", "failure_test.rb"), [
          'Mochi::Test.test("failing coverage proof") do',
          '  mount "nested-form-root"',
          '  assert_text ".toggle", "wrong"',
          "end",
          "",
        ].join("\n"));
      },
      inspectProject: (project) => { artifact = readArtifact(project); },
    });
  } catch (error) {
    failure = error as Error;
  }

  expect(failure).not.toBeNull();
  expect(failure!.message).toContain("failure_test.rb:");
  expect(artifact).not.toBeNull();
  expect(artifact.tests).toHaveLength(1);
  expect(artifact.tests[0].status).toBe("failed");
  expect(artifact.tests[0].engines[0].status).toBe("failed");
  expect(artifact.tests[0].engines[0].exercised.ids).toContain("component:NestedFormRoot#mount");
  expect(artifact.tests[0].engines[0].asserted.ids).toContain("component:NestedFormRoot#mount");
});

test("production builds omit coverage inventory and artifacts", async () => {
  test.setTimeout(180_000);
  await withCompiledProject(fixture, async (_baseURL, bundle) => {
    const project = path.dirname(bundle);
    const manifest = JSON.parse(fs.readFileSync(path.join(bundle, "mochi-manifest.json"), "utf8"));
    expect(manifest.components.length).toBeGreaterThan(0);
    for (const entry of manifest.components) {
      const descriptor = JSON.parse(fs.readFileSync(path.join(bundle, entry.descriptor), "utf8"));
      expect(descriptor).not.toHaveProperty("coverage");
    }
    expect(fs.existsSync(path.join(project, "coverage"))).toBe(false);
    expect(fs.existsSync(path.join(bundle, "test"))).toBe(false);
  });
});

test("three-engine run reports per-engine totals and a deduplicated union", async () => {
  test.setTimeout(240_000);
  let artifact: any = null;
  const output = runRubyProject(fixture, "all", undefined, {
    prepareProject: onlyCoverageTest,
    inspectProject: (project) => { artifact = readArtifact(project); },
  });

  expect(artifact).not.toBeNull();
  expect(artifact.partial_run).toBe(false);
  expect(artifact.engines.map((engine: any) => engine.engine)).toEqual([
    "chromium",
    "firefox",
    "webkit",
  ]);
  expect(output).toContain("PASS [chromium]");
  expect(output).toContain("PASS [firefox]");
  expect(output).toContain("PASS [webkit]");

  for (const engine of artifact.engines) {
    expect(engine.tests.passed).toBe(1);
    expect(engine.exercised.units).toBeGreaterThan(0);
    expect(engine.exercised.ids).toContain("component:NestedFormRoot#mount");
  }

  const union = new Set(artifact.engines.flatMap((engine: any) => engine.exercised.ids));
  expect([...artifact.union.exercised.ids].sort()).toEqual([...union].sort());
  expect(artifact.union.exercised.units).toBe(union.size);
  expect(artifact.union.tests.passed).toBe(1);
});
