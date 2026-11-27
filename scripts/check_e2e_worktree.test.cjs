const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { execFileSync, spawnSync } = require("node:child_process");
const test = require("node:test");

const guard = path.join(__dirname, "check_e2e_worktree.cjs");

function git(root, args) {
  return execFileSync("git", args, { cwd: root, encoding: "utf8" });
}

function initRepo(root) {
  git(root, ["init", "-q"]);
  git(root, ["config", "user.email", "e2e-worktree@example.test"]);
  git(root, ["config", "user.name", "E2E Worktree Test"]);
  fs.writeFileSync(path.join(root, "README.md"), "fixture\n");
  git(root, ["add", "README.md"]);
  git(root, ["commit", "-qm", "initial"]);
}

function runGuard(root, baseline, command) {
  return spawnSync(process.execPath, [guard, command], {
    cwd: root,
    encoding: "utf8",
    env: {
      ...process.env,
      MOCHI_E2E_WORKTREE_ROOT: root,
      MOCHI_E2E_WORKTREE_BASELINE: baseline,
    },
  });
}

test("framework e2e worktree guard rejects a new coverage artifact", () => {
  const workspace = fs.mkdtempSync(path.join(os.tmpdir(), "mochi-e2e-worktree-"));
  const root = path.join(workspace, "repo");
  const baseline = path.join(workspace, "baseline.txt");
  fs.mkdirSync(root);

  try {
    initRepo(root);
    assert.equal(runGuard(root, baseline, "begin").status, 0);

    const coverage = path.join(root, "e2e", "fixtures", "probe", "coverage", "mochi-coverage.json");
    fs.mkdirSync(path.dirname(coverage), { recursive: true });
    fs.writeFileSync(coverage, "{}\n");

    const failed = runGuard(root, baseline, "check");
    assert.equal(failed.status, 1, `${failed.stdout}\n${failed.stderr}`);
    assert.match(failed.stderr, /e2e\/fixtures\/probe\/coverage\/mochi-coverage\.json/);

    fs.rmSync(path.join(root, "e2e"), { recursive: true, force: true });
    assert.equal(runGuard(root, baseline, "check").status, 0);
  } finally {
    fs.rmSync(workspace, { recursive: true, force: true });
  }
});

test("framework e2e worktree guard keeps pre-existing user changes", () => {
  const workspace = fs.mkdtempSync(path.join(os.tmpdir(), "mochi-e2e-worktree-dirty-"));
  const root = path.join(workspace, "repo");
  const baseline = path.join(workspace, "baseline.txt");
  fs.mkdirSync(root);

  try {
    initRepo(root);
    fs.writeFileSync(path.join(root, "user-work.txt"), "uncommitted\n");
    assert.equal(runGuard(root, baseline, "begin").status, 0);
    assert.equal(runGuard(root, baseline, "check").status, 0);
  } finally {
    fs.rmSync(workspace, { recursive: true, force: true });
  }
});
