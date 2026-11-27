const fs = require("node:fs");
const path = require("node:path");
const { spawnSync } = require("node:child_process");

const repoRoot = path.resolve(process.env.MOCHI_E2E_WORKTREE_ROOT || path.join(__dirname, ".."));
const baselinePath = path.resolve(
  process.env.MOCHI_E2E_WORKTREE_BASELINE ||
  path.join(repoRoot, ".task", "framework-e2e-worktree.txt"),
);

function status() {
  const result = spawnSync(
    "git",
    ["status", "--porcelain=v1", "--untracked-files=all"],
    { cwd: repoRoot, encoding: "utf8" },
  );
  if (result.error) throw result.error;
  if (result.status !== 0) {
    process.stderr.write(result.stderr);
    process.exit(result.status ?? 1);
  }
  return result.stdout;
}

function changedLines(before, after) {
  const beforeLines = new Set(before.split("\n").filter(Boolean));
  const afterLines = new Set(after.split("\n").filter(Boolean));
  return {
    added: [...afterLines].filter((line) => !beforeLines.has(line)),
    removed: [...beforeLines].filter((line) => !afterLines.has(line)),
  };
}

function main(command) {
  if (command === "begin") {
    fs.mkdirSync(path.dirname(baselinePath), { recursive: true });
    fs.writeFileSync(baselinePath, status());
    return;
  }

  if (command === "check") {
    if (!fs.existsSync(baselinePath)) {
      process.stderr.write(`ERROR: missing framework e2e worktree baseline at ${baselinePath}\n`);
      process.exit(2);
    }

    const before = fs.readFileSync(baselinePath, "utf8");
    const after = status();
    if (before === after) return;

    const { added, removed } = changedLines(before, after);
    process.stderr.write("ERROR: task framework:e2e changed the working tree\n");
    for (const line of added) process.stderr.write(`  added: ${line}\n`);
    for (const line of removed) process.stderr.write(`  removed: ${line}\n`);
    process.exit(1);
  }

  process.stderr.write("usage: check_e2e_worktree.cjs begin|check\n");
  process.exit(2);
}

try {
  main(process.argv[2]);
} catch (error) {
  process.stderr.write(`ERROR: ${error.message}\n`);
  process.exit(2);
}
