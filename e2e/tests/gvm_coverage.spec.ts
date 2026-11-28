import { test, expect } from "@playwright/test";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { runMochiTest, runRubyProject, withCompiledProject, withRubyProject } from "./framework_helpers";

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

function seedStaleArtifact(project: string): string {
  const file = path.join(project, "coverage", "mochi-coverage.json");
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, "{\"schema_version\":1,\"stale\":true}\n");
  return file;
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

function summaryTally(output: string, label: string): { units: number; total: number; percent: number } {
  const match = output.match(new RegExp(`^\\s+${label}\\s+(\\d+)/(\\d+) units \\((\\d+)%\\)$`, "m"));
  if (!match) throw new Error(`missing ${label} summary line in:\\n${output}`);
  return { units: Number(match[1]), total: Number(match[2]), percent: Number(match[3]) };
}

function summaryTests(output: string): { passed: number; failed: number } {
  const match = output.match(/^\s+tests\s+(\d+) passed, (\d+) failed/m);
  if (!match) throw new Error(`missing tests summary line in:\\n${output}`);
  return { passed: Number(match[1]), failed: Number(match[2]) };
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
  expect(summaryTests(output)).toEqual(artifact.union.tests);
  expect(summaryTally(output, "exercised")).toEqual({
    units: artifact.union.exercised.units,
    total: artifact.union.exercised.total,
    percent: artifact.union.exercised.percent,
  });
  expect(summaryTally(output, "asserted")).toEqual({
    units: artifact.union.asserted.units,
    total: artifact.union.asserted.total,
    percent: artifact.union.asserted.percent,
  });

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

  const probeRecord = artifact.tests.find((record: any) => record.name.includes("coverage probe"));
  const probeEngine = probeRecord.engines[0];
  expect(probeEngine.direct_mounts).toEqual(["CoverageProbe"]);
  expect(probeEngine.indirect_mounts).toEqual([]);
  expect(probeEngine.exercised.ids).toEqual(expect.arrayContaining([
    "component:CoverageProbe#handler:wheel_seen",
    "component:CoverageProbe#handler:pointer_seen",
    "component:CoverageProbe#handler:self_seen",
  ]));

  const routeRecord = artifact.tests.find((record: any) => record.name.includes("coverage route"));
  const routeEngine = routeRecord.engines[0];
  expect(routeEngine.direct_mounts).toEqual(["CoverageRouteRoot"]);
  expect(routeEngine.indirect_mounts).toEqual(["CoverageRouteChild"]);
  expect(routeEngine.exercised.ids).toContain("component:CoverageRouteChild#mount");
  expect(engine.unknown.coverage).toEqual([]);
  expect(engine.unknown.assertions).toEqual([]);
  expect(artifact.warnings).toEqual([]);
  expect(artifact.union.unattributed_assertions).toBe(0);
  expect(artifact.union.suite_only_assertions).toBe(0);

  const nested = artifact.inventory.components.find((component: any) => component.component === "NestedFormRoot");
  const editor = artifact.inventory.components.find((component: any) => component.component === "FieldEditor");
  const routeChild = artifact.inventory.components.find((component: any) => component.component === "CoverageRouteChild");
  const neverMounted = artifact.inventory.components.find((component: any) => component.component === "InspectorRoot");
  expect(nested.counts).toMatchObject({ mount: 1, emit: 0, branch: 2, row: 2 });
  expect(editor.counts).toMatchObject({ mount: 1, emit: 3, branch: 1 });
  expect(routeChild.exercised).toBe(1);
  expect(routeChild.asserted).toBe(1);
  expect(neverMounted.exercised).toBe(0);
  expect(neverMounted.asserted).toBe(0);
  expect(fs.existsSync(path.join(fixture, "coverage"))).toBe(false);
});

test("browser close failure still writes collected coverage", () => {
  test.setTimeout(180_000);
  withRubyProject(fixture, (project) => {
    const result = runMochiTest(project, ["--browsers=chromium"], {
      env: { ...process.env, MOCHI_TEST_SIMULATE_BROWSER_CLOSE_FAILURE: "1" },
    });
    const artifact = readArtifact(project);

    expect(result.status).toBe(2);
    expect(result.stderr).toContain("simulated browser close failure");
    expect(result.stdout).toContain("PASS [chromium]");
    expect(result.stdout).toContain("Coverage (behavioral)");
    expect(artifact).not.toBeNull();
    expect(artifact.schema_version).toBe(1);
    expect(artifact.union.exercised.units).toBeGreaterThan(0);
  }, { prepareProject: onlyCoverageTest });
});

test("--test-file marks the report partial", async () => {
  test.setTimeout(180_000);
  let artifact: any = null;
  const output = runRubyProject(fixture, "chromium", coverageTest, {
    inspectProject: (project) => { artifact = readArtifact(project); },
  });

  expect(artifact).not.toBeNull();
  expect(artifact.partial_run).toBe(true);
  expect(artifact.tests).toHaveLength(3);
  expect(coverageRecord(artifact)).toBeTruthy();
  expect(output).toContain("Partial coverage (behavioral)");
});

test("--no-coverage writes no artifact and prints no summary", async () => {
  test.setTimeout(180_000);
  let hasArtifact = true;
  const output = runRubyProject(fixture, "chromium", coverageTest, {
    coverage: false,
    prepareProject: seedStaleArtifact,
    inspectProject: (project) => {
      hasArtifact = fs.existsSync(path.join(project, "coverage", "mochi-coverage.json"));
    },
  });

  expect(hasArtifact).toBe(false);
  expect(output).not.toContain("Coverage (behavioral)");
  expect(output).toContain("PASS [chromium]");
});

test("recorder failure removes a stale artifact and reports the Ruby error", () => {
  test.setTimeout(60_000);
  withRubyProject(fixture, (project) => {
    const testDir = path.join(project, "test");
    for (const entry of fs.readdirSync(testDir)) {
      fs.rmSync(path.join(testDir, entry), { recursive: true, force: true });
    }
    fs.writeFileSync(path.join(testDir, "broken_test.rb"), [
      'Mochi::Test.test("broken recorder") do',
      '  mount "nested-form-root"',
      "",
    ].join("\n"));
    const stale = seedStaleArtifact(project);

    const result = runMochiTest(project, ["--browsers=chromium"]);

    expect(result.status).toBe(1);
    expect(result.stderr).toContain("broken_test.rb");
    expect(fs.existsSync(stale)).toBe(false);
  });
});

test("missing Ruby test files keep the abort and remove a stale artifact", () => {
  test.setTimeout(60_000);
  withRubyProject(fixture, (project) => {
    const testDir = path.join(project, "test");
    for (const entry of fs.readdirSync(testDir)) {
      fs.rmSync(path.join(testDir, entry), { recursive: true, force: true });
    }
    const stale = seedStaleArtifact(project);

    const result = runMochiTest(project, ["--browsers=chromium"]);

    expect(result.status).toBe(1);
    expect(result.stderr).toMatch(/no \*_test\.rb files found under/);
    expect(fs.existsSync(stale)).toBe(false);
  });
});

test("--test-file with no match keeps the recorder error and removes a stale artifact", () => {
  test.setTimeout(60_000);
  withRubyProject(fixture, (project) => {
    const stale = seedStaleArtifact(project);

    const result = runMochiTest(project, [
      "--browsers=chromium",
      "--test-file=missing_test.rb",
    ]);

    expect(result.status).toBe(1);
    expect(result.stderr).toMatch(/no Ruby test file 'missing_test\.rb'/);
    expect(fs.existsSync(stale)).toBe(false);
  });
});

test("browser launch failure exits 2 and removes a stale artifact", () => {
  test.setTimeout(120_000);
  const noBrowsers = fs.mkdtempSync(path.join(os.tmpdir(), "mochi-no-browsers-"));
  try {
    withRubyProject(fixture, (project) => {
      onlyCoverageTest(project);
      const stale = seedStaleArtifact(project);

      const result = runMochiTest(project, ["--browsers=chromium"], {
        env: { ...process.env, PLAYWRIGHT_BROWSERS_PATH: noBrowsers },
      });

      expect(result.status).toBe(2);
      expect(result.stderr).toContain("chromium is unavailable");
      expect(result.stderr).toContain("npx playwright install chromium");
      expect(fs.existsSync(stale)).toBe(false);
    });
  } finally {
    fs.rmSync(noBrowsers, { recursive: true, force: true });
  }
});

test("a second identical run replaces the first artifact without truncation", () => {
  test.setTimeout(240_000);
  withRubyProject(fixture, (project) => {
    onlyCoverageTest(project);
    const file = path.join(project, "coverage", "mochi-coverage.json");

    const first = runMochiTest(project, ["--browsers=chromium"]);
    expect(first.status, first.stderr).toBe(0);
    const firstBytes = fs.readFileSync(file, "utf8");
    const firstArtifact = JSON.parse(firstBytes);
    expect(firstArtifact.schema_version).toBe(1);
    expect(firstArtifact.tests).toHaveLength(3);

    const second = runMochiTest(project, ["--browsers=chromium"]);
    expect(second.status, second.stderr).toBe(0);
    const secondBytes = fs.readFileSync(file, "utf8");
    const secondArtifact = JSON.parse(secondBytes);

    expect(secondBytes).toBe(firstBytes);
    expect(secondArtifact.schema_version).toBe(1);
    expect(secondArtifact.tests).toHaveLength(3);
    expect(secondArtifact.tests[0].engines).toHaveLength(1);
    expect(secondArtifact.tests[0].engines[0].exercised.units).toBeGreaterThan(0);
    expect(fs.readdirSync(path.dirname(file)).filter((name) => name.startsWith(".mochi-coverage-")))
      .toEqual([]);
  });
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
    expect(engine.tests.passed).toBe(3);
    expect(engine.exercised.units).toBeGreaterThan(0);
    expect(engine.exercised.ids).toContain("component:NestedFormRoot#mount");
  }

  const union = new Set(artifact.engines.flatMap((engine: any) => engine.exercised.ids));
  expect([...artifact.union.exercised.ids].sort()).toEqual([...union].sort());
  expect(artifact.union.exercised.units).toBe(union.size);
  expect(artifact.union.tests.passed).toBe(3);
});
