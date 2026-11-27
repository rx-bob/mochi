const test = require("node:test");
const assert = require("node:assert/strict");
const { spawnSync } = require("node:child_process");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");

process.env.MOCHI_TEST_RUNNER_LIBRARY = "1";
const { syntheticFiles, assertDownload } = require("../../e2e/mochi_test_runner.cjs");
delete process.env.MOCHI_TEST_RUNNER_LIBRARY;

test("download assertions compare filename and actual bytes with Ruby source diagnostics", () => {
  const actual = {filename: "résumé.bin", bytes: Buffer.from([0, 128, 255])};
  const step = {filename: "résumé.bin", bytes: [0, 128, 255]};
  assertDownload(actual, step, "test/export_test.rb:9");
  assertDownload({...actual, filename: actual.filename.normalize("NFD")}, step, "test/export_test.rb:9");
  assert.throws(() => assertDownload(null, step, "test/export_test.rb:9"), /export_test.rb:9: no captured download/);
  assert.throws(() => assertDownload({...actual, filename: "other"}, step, "test/export_test.rb:9"), /export_test.rb:9: expected download filename/);
  assert.throws(() => assertDownload({...actual, bytes: Buffer.from([0, 129])}, step, "test/export_test.rb:9"), /export_test.rb:9: download bytes differ at offset 1; expected 3 bytes, got 2/);
});

test("browser runner resolves Ruby test file paths and preserves inline bytes", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "mochi-runner-files-"));
  const source = path.join(root, "files_test.rb");
  const fixture = path.join(root, "sample.bin");
  fs.writeFileSync(fixture, Buffer.from([0, 128, 255]));
  try {
    const files = syntheticFiles({
      ruby_file: source,
      line: 7,
      files: [
        { path: "sample.bin", type: "application/octet-stream" },
        { name: "inline.bin", bytes: [0, 255] },
      ],
    });
    assert.equal(files[0].name, "sample.bin");
    assert.deepEqual([...files[0].bytes], [0, 128, 255]);
    assert.deepEqual([...files[1].bytes], [0, 255]);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test("browser runner reports invalid test paths at the calling Ruby line", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "mochi-runner-bad-file-"));
  try {
    assert.throws(
      () => syntheticFiles({ ruby_file: path.join(root, "files_test.rb"), line: 19, files: [{ path: "missing.bin" }] }),
      /files_test\.rb:19: cannot read test file 'missing\.bin'/,
    );
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

const { EventEmitter } = require("node:events");
const { collectDiagnostics, assertDiagnostics, runCase } = require("../../e2e/mochi_test_runner.cjs");

function diagnosticPage() {
  const page = new EventEmitter();
  page.runtimeErrors = [];
  page.evaluate = async () => page.runtimeErrors.splice(0);
  return page;
}

function consoleError(text, error) {
  return { type: () => "error", text: () => text,
    args: () => error ? [{ evaluate: async fn => fn(error) }] : [] };
}

test("unexpected initial-render console errors fail at the authored Ruby line", async () => {
  const page = diagnosticPage();
  const drain = collectDiagnostics(page);
  page.emit("console", consoleError("invalid initial SVG path"));
  const diagnostics = await drain();
  assert.throws(() => assertDiagnostics(diagnostics, "inspector_test.rb:12"),
    /inspector_test\.rb:12: console error: invalid initial SVG path/);
});

test("matching browser diagnostics are consumed and do not poison later steps", async () => {
  const page = diagnosticPage();
  const drain = collectDiagnostics(page);
  page.emit("console", consoleError("[mochi] mount failed Error", new Error("expected mount failure")));
  page.emit("pageerror", new Error("expected mount failure"));
  page.runtimeErrors.push({ message: "expected mount failure", source: "lib/Root.rb:7" });
  const diagnostics = await drain();
  assert.equal(diagnostics.length, 3);
  assertDiagnostics(diagnostics, "test.rb:3", "expected mount failure", new Error("expected mount failure"));
  assertDiagnostics(await drain(), "test.rb:4");
  page.emit("console", consoleError("later unexpected error"));
  const later = await drain();
  assert.throws(() => assertDiagnostics(later, "test.rb:5"), /later unexpected error/);
});

test("negative steps reject unrelated errors even after matching runtime errors", async () => {
  const page = diagnosticPage();
  const drain = collectDiagnostics(page);
  page.runtimeErrors.push({ message: "expected failure" }, { message: "unrelated failure", source: "lib/Root.rb:9" });
  const diagnostics = await drain();
  assert.throws(() => assertDiagnostics(diagnostics, "test.rb:8", "expected failure"),
    /test\.rb:8: Mochi runtime error \(lib\/Root\.rb:9\): unrelated failure/);
  assert.throws(() => assertDiagnostics([], "test.rb:9", "expected failure"), /but no error occurred/);
  assert.throws(() => assertDiagnostics([], "test.rb:10", "expected failure", new Error("expected failure")),
    /test\.rb:10: expected failure/);
});

test("runner labels setup failures and closes the page even before navigation", async () => {
  const { runCase } = require("../../e2e/mochi_test_runner.cjs");
  const page = diagnosticPage();
  let closed = false;
  page.addInitScript = async () => { throw new Error("controlled setup failure"); };
  page.close = async () => { closed = true; };
  await assert.rejects(runCase({ newPage: async () => page }, "chromium", "http://127.0.0.1", {
    name: "setup", ruby_file: "scenario_test.rb", line: 6, steps: [],
  }), /scenario_test\.rb:6: controlled setup failure/);
  assert.equal(closed, true);
});

test("runner fails before launching browsers when coverage inventory is missing", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "mochi-runner-no-inventory-"));
  try {
    const plan = path.join(root, "test-plan.json");
    fs.writeFileSync(plan, JSON.stringify({ tests: [] }));
    const result = spawnSync(process.execPath, [
      path.join(__dirname, "../../e2e/mochi_test_runner.cjs"),
      root,
      plan,
      "chromium",
    ], { encoding: "utf8" });

    assert.equal(result.status, 2);
    assert.match(result.stderr, /coverage inventory/);
    assert.match(result.stderr, /mochi-manifest\.json/);
    assert.match(result.stderr, /rebuild the test bundle with coverage enabled/);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

function coveragePage({ coverage = null, drainError = null } = {}) {
  const page = new EventEmitter();
  const initScripts = [];
  const evaluations = [];
  const actions = [];
  let closed = false;
  page.addInitScript = async (fn) => {
    actions.push("init");
    initScripts.push(fn);
  };
  page.goto = async () => { actions.push("goto"); };
  page.waitForFunction = async () => {};
  page.evaluate = async (fn) => {
    evaluations.push(fn);
    const source = String(fn);
    if (source.includes("takeCoverage")) {
      if (drainError) throw drainError;
      return coverage;
    }
    if (source.includes("__mochiTestErrors")) return [];
    return undefined;
  };
  page.close = async () => { closed = true; };
  return {
    driver: { newPage: async () => page },
    initScripts,
    evaluations,
    actions,
    closed: () => closed,
  };
}

test("runner enables coverage before navigation and drains it once per test", async () => {
  const drained = {
    enabled: true,
    events: [{ kind: "mount", component: "MyCounter", tag: "my-counter" }],
    packages: [],
    truncated: false,
  };
  const harness = coveragePage({ coverage: drained });
  const result = await runCase(harness.driver, "chromium", "http://127.0.0.1", {
    name: "coverage pass", ruby_file: "coverage_test.rb", line: 3, steps: [],
  }, { coverage: true });

  assert.equal(result.status, "passed");
  assert.equal(Number.isInteger(result.duration_ms), true);
  assert.deepEqual(result.coverage, drained);
  assert.equal(harness.initScripts.length, 2);
  assert.equal(harness.actions.indexOf("goto") > harness.actions.indexOf("init"), true);

  const previous = globalThis.window;
  globalThis.window = {};
  try {
    harness.initScripts[0]();
    assert.equal(globalThis.window.__MOCHI_COVERAGE__, true);
  } finally {
    if (previous === undefined) delete globalThis.window;
    else globalThis.window = previous;
  }

  assert.equal(harness.evaluations.filter(fn => String(fn).includes("takeCoverage")).length, 1);
  assert.equal(harness.closed(), true);
});

test("runner omits coverage setup and drain when disabled", async () => {
  const harness = coveragePage();
  const result = await runCase(harness.driver, "chromium", "http://127.0.0.1", {
    name: "coverage disabled", ruby_file: "coverage_test.rb", line: 5, steps: [],
  }, { coverage: false });

  assert.equal(result.status, "passed");
  assert.equal(result.coverage, null);
  assert.equal(harness.initScripts.length, 1);
  assert.equal(String(harness.initScripts[0]).includes("__mochiTestErrors"), true);
  assert.equal(harness.evaluations.some(fn => String(fn).includes("takeCoverage")), false);
  assert.equal(harness.closed(), true);
});

test("runner keeps partial coverage when a step fails", async () => {
  const partial = {
    enabled: true,
    events: [{ kind: "handler", component: "MyCounter", method: "increment" }],
    packages: [],
    truncated: false,
  };
  const harness = coveragePage({ coverage: partial });
  let failure = null;
  try {
    await runCase(harness.driver, "chromium", "http://127.0.0.1", {
      name: "coverage failure",
      ruby_file: "coverage_test.rb",
      line: 7,
      steps: [{ operation: "unsupported", ruby_file: "coverage_test.rb", line: 7 }],
    }, { coverage: true });
  } catch (error) {
    failure = error;
  }

  assert.match(failure.message, /coverage_test\.rb:7: unsupported Ruby test operation 'unsupported'/);
  assert.equal(failure.result.status, "failed");
  assert.deepEqual(failure.result.coverage, partial);
  assert.equal(harness.closed(), true);
});

test("runner reports an explicit empty coverage warning when the drain fails", async () => {
  const harness = coveragePage({ drainError: new Error("Target crashed") });
  const result = await runCase(harness.driver, "chromium", "http://127.0.0.1", {
    name: "coverage crash", ruby_file: "coverage_test.rb", line: 9, steps: [],
  }, { coverage: true });

  assert.equal(result.status, "passed");
  assert.equal(result.coverage.enabled, true);
  assert.deepEqual(result.coverage.events, []);
  assert.match(result.coverage.warning, /coverage drain failed: Target crashed/);
  assert.equal(harness.closed(), true);
});

test("driver errors keep one authored location rather than repeated prefixes", () => {
  const error = new Error("test.rb:10: selector missing");
  assert.throws(() => assertDiagnostics([], "test.rb:10", null, error), actual => actual === error);
});
