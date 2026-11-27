const test = require("node:test");
const assert = require("node:assert/strict");
const { spawnSync } = require("node:child_process");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { JSDOM } = require("jsdom");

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
const {
  collectDiagnostics,
  assertDiagnostics,
  inspectTarget,
  runCase,
} = require("../../e2e/mochi_test_runner.cjs");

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

function writeCoverageBundle(root) {
  const bundle = path.join(root, "bundle");
  const plan = path.join(root, "test-plan.json");
  fs.mkdirSync(path.join(bundle, "components"), { recursive: true });
  fs.writeFileSync(path.join(bundle, "components", "root.json"), JSON.stringify({
    tag_name: "artifact-root",
    class_name: "ArtifactRoot",
    coverage: {
      schema_version: 1,
      units: [{
        id: "component:ArtifactRoot#mount",
        kind: "mount",
        source: { file: "lib/ArtifactRoot.rb", line: 1, column: 1, end_line: 1, end_column: 2, length: 1 },
      }],
    },
  }));
  fs.writeFileSync(path.join(bundle, "mochi-manifest.json"), JSON.stringify({
    schema_version: 3,
    components: [{
      tag_name: "artifact-root",
      class_name: "ArtifactRoot",
      descriptor: "components/root.json",
      package: "component:artifact-root",
    }],
    packages: { "component:artifact-root": { kind: "component" } },
  }));
  fs.writeFileSync(plan, JSON.stringify({ tests: [] }));
  return { bundle, plan };
}

test("runner writes the artifact by default and skips it when coverage is disabled", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "mochi-runner-artifact-"));
  const artifact = path.join(root, "coverage", "mochi-coverage.json");
  try {
    const { bundle, plan } = writeCoverageBundle(root);
    const run = (coverage) => spawnSync(process.execPath, [
      path.join(__dirname, "../../e2e/mochi_test_runner.cjs"),
      bundle,
      plan,
      "",
      coverage,
      "full",
      root,
    ], { encoding: "utf8" });

    const enabled = run("coverage");
    assert.equal(enabled.status, 0, enabled.stderr);
    assert.match(enabled.stdout, /coverage\/mochi-coverage\.json/);
    assert.equal(JSON.parse(fs.readFileSync(artifact, "utf8")).schema_version, 1);

    fs.rmSync(artifact);
    const disabled = run("no-coverage");
    assert.equal(disabled.status, 0, disabled.stderr);
    assert.equal(fs.existsSync(artifact), false);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test("runner reports an artifact write failure with exit 2 and keeps the summary", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "mochi-runner-artifact-failure-"));
  try {
    const { bundle, plan } = writeCoverageBundle(root);
    fs.mkdirSync(path.join(root, "coverage"));
    fs.mkdirSync(path.join(root, "coverage", "mochi-coverage.json"));

    const result = spawnSync(process.execPath, [
      path.join(__dirname, "../../e2e/mochi_test_runner.cjs"),
      bundle,
      plan,
      "",
      "coverage",
      "full",
      root,
    ], { encoding: "utf8" });

    assert.equal(result.status, 2);
    assert.match(result.stdout, /Coverage \(behavioral\)/);
    assert.match(result.stderr, /coverage\/mochi-coverage\.json/);
    assert.match(result.stderr, /Make the coverage directory writable/);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test("runner removes a stale artifact and exits 2 when the browser cannot launch", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "mochi-runner-launch-failure-"));
  const browsers = fs.mkdtempSync(path.join(os.tmpdir(), "mochi-runner-no-browsers-"));
  const artifact = path.join(root, "coverage", "mochi-coverage.json");
  try {
    const { bundle, plan } = writeCoverageBundle(root);
    fs.mkdirSync(path.dirname(artifact), { recursive: true });
    fs.writeFileSync(artifact, "{\"schema_version\":1,\"stale\":true}\n");

    const result = spawnSync(process.execPath, [
      path.join(__dirname, "../../e2e/mochi_test_runner.cjs"),
      bundle,
      plan,
      "chromium",
      "coverage",
      "full",
      root,
    ], {
      encoding: "utf8",
      env: { ...process.env, PLAYWRIGHT_BROWSERS_PATH: browsers },
    });

    assert.equal(result.status, 2, result.stderr);
    assert.match(result.stderr, /mochi test: chromium is unavailable/);
    assert.match(result.stderr, /npx playwright install chromium/);
    assert.equal(fs.existsSync(artifact), false);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
    fs.rmSync(browsers, { recursive: true, force: true });
  }
});

function coveragePage({ coverage = null, drainError = null, inspectResult = null } = {}) {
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
      actions.push("drain");
      if (drainError) throw drainError;
      return coverage;
    }
    if (source.includes("componentOwner")) return inspectResult;
    if (source.includes("__mochiTestErrors")) return [];
    return undefined;
  };
  page.close = async () => { actions.push("close"); closed = true; };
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
  assert.deepEqual(result.coverage, {
    ...drained,
    events: [{ ...drained.events[0], direct: false }],
    assertions: { components: [], unattributed: 0, suite_only: 0 },
  });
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
  const drain = harness.actions.indexOf("drain");
  const close = harness.actions.indexOf("close");
  assert.equal(drain > harness.actions.indexOf("goto"), true);
  assert.equal(drain < close, true);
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

test("assertion ownership resolves nested child, parent, and no host", () => {
  const dom = new JSDOM("<!doctype html><body><parent-root></parent-root></body>");
  const document = dom.window.document;
  const parent = document.querySelector("parent-root");
  parent._mochiComponent = { class_name: "ParentRoot" };
  const parentRoot = parent.attachShadow({ mode: "open" });
  parentRoot.innerHTML = '<span class="parent-label">Parent</span><child-badge></child-badge>';
  const child = parentRoot.querySelector("child-badge");
  child._mochiComponent = { class_name: "ChildBadge" };
  child.attachShadow({ mode: "open" }).innerHTML =
    '<span class="label">Child</span><span class="label">Second</span>';
  const plain = document.createElement("plain-host");
  document.body.appendChild(plain);
  plain.attachShadow({ mode: "open" }).innerHTML = '<span class="plain">Plain</span>';

  const previous = globalThis.document;
  globalThis.document = document;
  try {
    assert.deepEqual(inspectTarget({
      tag: "parent-root",
      step: { operation: "assert_text", selector: "child-badge >>> .label" },
    }), { actual: "Child", component: "ChildBadge" });
    assert.deepEqual(inspectTarget({
      tag: "parent-root",
      step: { operation: "assert_text", selector: ".parent-label" },
    }), { actual: "Parent", component: "ParentRoot" });
    assert.deepEqual(inspectTarget({
      tag: "plain-host",
      step: { operation: "assert_text", selector: ".plain" },
    }), { actual: "Plain", component: null });
  } finally {
    if (previous === undefined) delete globalThis.document;
    else globalThis.document = previous;
  }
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
  assert.deepEqual(failure.result.coverage, {
    ...partial,
    assertions: { components: [], unattributed: 0, suite_only: 0 },
  });
  assert.equal(harness.closed(), true);
});

test("runner records asserted component ownership for selector assertions", async () => {
  const drained = {
    enabled: true,
    events: [],
    packages: [],
    truncated: false,
  };
  const harness = coveragePage({
    coverage: drained,
    inspectResult: { actual: "ok", component: "ChildBadge" },
  });
  const result = await runCase(harness.driver, "chromium", "http://127.0.0.1", {
    name: "assertion owner",
    ruby_file: "coverage_test.rb",
    line: 11,
    steps: [{
      operation: "mount",
      tag: "parent-root",
      props: {},
      ruby_file: "coverage_test.rb",
      line: 10,
    }, {
      operation: "assert_text",
      selector: "child-badge >>> .label",
      expected: "ok",
      ruby_file: "coverage_test.rb",
      line: 11,
    }],
  }, { coverage: true });

  assert.deepEqual(result.coverage.assertions, {
    components: ["ChildBadge"],
    unattributed: 0,
    suite_only: 0,
  });
});

test("runner marks a nested child mount indirect while keeping assertion credit", async () => {
  const coverage = {
    enabled: true,
    events: [
      { kind: "mount", component: "ParentRoot", tag: "parent-root" },
      { kind: "mount", component: "ChildBadge", tag: "child-badge" },
    ],
    packages: [],
    truncated: false,
  };
  const harness = coveragePage({
    coverage,
    inspectResult: { actual: "ok", component: "ChildBadge" },
  });
  const result = await runCase(harness.driver, "chromium", "http://127.0.0.1", {
    name: "indirect child",
    ruby_file: "coverage_test.rb",
    line: 26,
    steps: [{
      operation: "mount",
      tag: "parent-root",
      props: {},
      ruby_file: "coverage_test.rb",
      line: 25,
    }, {
      operation: "assert_text",
      selector: "child-badge >>> .label",
      expected: "ok",
      ruby_file: "coverage_test.rb",
      line: 26,
    }],
  }, { coverage: true });

  assert.deepEqual(result.coverage.events, [
    { kind: "mount", component: "ParentRoot", tag: "parent-root", direct: true },
    { kind: "mount", component: "ChildBadge", tag: "child-badge", direct: false },
  ]);
  assert.deepEqual(result.coverage.assertions.components, ["ChildBadge"]);
});

test("runner marks an explicit remount tag direct", async () => {
  const coverage = {
    enabled: true,
    events: [
      { kind: "mount", component: "ParentRoot", tag: "parent-root" },
      { kind: "mount", component: "OtherRoot", tag: "other-root" },
    ],
    packages: [],
    truncated: false,
  };
  const harness = coveragePage({ coverage });
  const result = await runCase(harness.driver, "chromium", "http://127.0.0.1", {
    name: "explicit remount",
    ruby_file: "coverage_test.rb",
    line: 30,
    steps: [{
      operation: "mount",
      tag: "parent-root",
      props: {},
      ruby_file: "coverage_test.rb",
      line: 28,
    }, {
      operation: "unmount",
      ruby_file: "coverage_test.rb",
      line: 29,
    }, {
      operation: "remount",
      tag: "other-root",
      props: {},
      ruby_file: "coverage_test.rb",
      line: 30,
    }],
  }, { coverage: true });

  assert.deepEqual(result.coverage.events.map((event) => event.direct), [true, true]);
});

test("runner counts selector assertions without a component as unattributed", async () => {
  const drained = {
    enabled: true,
    events: [],
    packages: [],
    truncated: false,
  };
  const harness = coveragePage({
    coverage: drained,
    inspectResult: { missing: true, component: null },
  });
  let failure = null;
  try {
    await runCase(harness.driver, "chromium", "http://127.0.0.1", {
      name: "unattributed assertion",
      ruby_file: "coverage_test.rb",
      line: 13,
      steps: [{
        operation: "mount",
        tag: "parent-root",
        props: {},
        ruby_file: "coverage_test.rb",
        line: 12,
      }, {
        operation: "assert_text",
        selector: ".missing",
        expected: "anything",
        ruby_file: "coverage_test.rb",
        line: 13,
      }],
    }, { coverage: true });
  } catch (error) {
    failure = error;
  }

  assert.match(failure.message, /selector '\.missing' matched no visible element/);
  assert.deepEqual(failure.result.coverage.assertions, {
    components: [],
    unattributed: 1,
    suite_only: 0,
  });
});

test("runner attributes assert_state through the >>> selector walk", async () => {
  const harness = coveragePage({
    coverage: { enabled: true, events: [], packages: [], truncated: false },
    inspectResult: { actual: "State", component: "ChildBadge" },
  });
  const result = await runCase(harness.driver, "chromium", "http://127.0.0.1", {
    name: "assert state owner",
    ruby_file: "coverage_test.rb",
    line: 15,
    steps: [{
      operation: "mount",
      tag: "parent-root",
      props: {},
      ruby_file: "coverage_test.rb",
      line: 14,
    }, {
      operation: "assert_state",
      selector: "child-badge >>> .state",
      expected: "State",
      ruby_file: "coverage_test.rb",
      line: 15,
    }],
  }, { coverage: true });

  assert.deepEqual(result.coverage.assertions, {
    components: ["ChildBadge"],
    unattributed: 0,
    suite_only: 0,
  });
});

test("runner does not count actions as assertions", async () => {
  const harness = coveragePage({
    coverage: { enabled: true, events: [], packages: [], truncated: false },
    inspectResult: { ok: true, component: "ParentRoot" },
  });
  const result = await runCase(harness.driver, "chromium", "http://127.0.0.1", {
    name: "action only",
    ruby_file: "coverage_test.rb",
    line: 17,
    steps: [{
      operation: "mount",
      tag: "parent-root",
      props: {},
      ruby_file: "coverage_test.rb",
      line: 16,
    }, {
      operation: "click",
      selector: ".next",
      ruby_file: "coverage_test.rb",
      line: 17,
    }],
  }, { coverage: true });

  assert.deepEqual(result.coverage.assertions, {
    components: [],
    unattributed: 0,
    suite_only: 0,
  });
});

test("runner counts download and expect_error assertions as suite-only", async () => {
  for (const steps of [
    [{
      operation: "assert_download",
      filename: "report.csv",
      bytes: [1],
      ruby_file: "coverage_test.rb",
      line: 19,
    }],
    [{
      operation: "expect_error",
      message: "expected failure",
      ruby_file: "coverage_test.rb",
      line: 20,
    }, {
      operation: "wait",
      ruby_file: "coverage_test.rb",
      line: 21,
    }],
  ]) {
    const harness = coveragePage();
    let failure = null;
    try {
      await runCase(harness.driver, "chromium", "http://127.0.0.1", {
        name: "suite assertion", ruby_file: "coverage_test.rb", line: steps[0].line, steps,
      }, { coverage: true });
    } catch (error) {
      failure = error;
    }
    assert.equal(failure.result.coverage.assertions.suite_only, 1);
  }
});

test("runner counts pointer release assertions as unattributed", async () => {
  const harness = coveragePage({
    coverage: { enabled: true, events: [], packages: [], truncated: false },
  });
  const result = await runCase(harness.driver, "chromium", "http://127.0.0.1", {
    name: "pointer assertion",
    ruby_file: "coverage_test.rb",
    line: 23,
    steps: [{
      operation: "assert_pointer_capture_released",
      ruby_file: "coverage_test.rb",
      line: 23,
    }],
  }, { coverage: true });

  assert.deepEqual(result.coverage.assertions, {
    components: [],
    unattributed: 1,
    suite_only: 0,
  });
});

test("runner fails with an explicit warning when the page crashes before coverage drains", async (t) => {
  const log = t.mock.method(console, "log", () => {});
  const harness = coveragePage({ drainError: new Error("Target crashed") });
  let failure = null;
  try {
    await runCase(harness.driver, "chromium", "http://127.0.0.1", {
      name: "coverage crash", ruby_file: "coverage_test.rb", line: 9, steps: [],
    }, { coverage: true });
  } catch (error) {
    failure = error;
  }

  assert.match(failure.message, /coverage_test\.rb:9: coverage drain failed: Target crashed/);
  assert.equal(failure.result.status, "failed");
  assert.equal(failure.result.coverage.enabled, true);
  assert.deepEqual(failure.result.coverage.events, []);
  assert.match(failure.result.coverage.warning, /coverage drain failed: Target crashed/);
  assert.equal(log.mock.calls.some((call) => String(call.arguments[0]).startsWith("PASS ")), false);
  assert.equal(harness.closed(), true);
});

test("runner keeps partial events with a failed status when a drain is incomplete", async () => {
  const partial = {
    enabled: true,
    events: [{ kind: "handler", component: "MyCounter", method: "increment" }],
    packages: [],
    truncated: false,
    warning: "coverage drain failed: Target crashed",
  };
  const harness = coveragePage({ coverage: partial });
  let failure = null;
  try {
    await runCase(harness.driver, "chromium", "http://127.0.0.1", {
      name: "coverage crash", ruby_file: "coverage_test.rb", line: 9, steps: [],
    }, { coverage: true });
  } catch (error) {
    failure = error;
  }

  assert.match(failure.message, /coverage_test\.rb:9: coverage drain failed: Target crashed/);
  assert.equal(failure.result.status, "failed");
  assert.deepEqual(failure.result.coverage.events, partial.events);
  assert.equal(failure.result.coverage.warning, partial.warning);
  assert.equal(harness.closed(), true);
});

test("driver errors keep one authored location rather than repeated prefixes", () => {
  const error = new Error("test.rb:10: selector missing");
  assert.throws(() => assertDiagnostics([], "test.rb:10", null, error), actual => actual === error);
});
