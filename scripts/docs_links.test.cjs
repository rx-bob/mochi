const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { execFileSync } = require("node:child_process");
const test = require("node:test");

const { COVERAGE_ARTIFACT_RELATIVE_PATH } = require("../e2e/mochi_coverage.cjs");

const repoRoot = path.resolve(__dirname, "..");
const linkPattern = /!?\[[^\]]*\]\(([^)]+)\)/g;

function trackedMarkdown() {
  return execFileSync("git", ["ls-files", "--cached", "--others", "--exclude-standard", "*.md"], {
    cwd: repoRoot,
    encoding: "utf8",
  }).split("\n").filter(Boolean).map((file) => path.join(repoRoot, file));
}

function withoutFences(text) {
  let fence = null;
  return text.split(/\r?\n/).map((line) => {
    const marker = line.match(/^\s*(```+|~~~+)/);
    if (marker) {
      const character = marker[1][0];
      if (fence === null) {
        fence = character;
        return "";
      }
      if (fence === character) {
        fence = null;
        return "";
      }
    }
    return fence === null ? line : "";
  }).join("\n");
}

function inlineCodeRanges(line) {
  return [...line.matchAll(/`+[^`]*`+/g)].map((match) => [
    match.index,
    match.index + match[0].length,
  ]);
}

function headingSlug(title) {
  return title
    .replace(/!\[([^\]]*)\]\([^)]*\)/g, "$1")
    .replace(/\[([^\]]*)\]\([^)]*\)/g, "$1")
    .replace(/<[^>]*>/g, "")
    .replace(/[`*_~]/g, "")
    .trim()
    .toLowerCase()
    .replace(/[^\p{L}\p{N}\s_-]/gu, "")
    .replace(/\s/g, "-");
}

function anchorsFor(file) {
  const anchors = new Set();
  const counts = new Map();
  for (const line of withoutFences(fs.readFileSync(file, "utf8")).split("\n")) {
    const heading = line.match(/^(#{1,6})\s+(.+?)\s*#*\s*$/);
    if (!heading) continue;
    const base = headingSlug(heading[2]);
    if (!base) continue;
    const count = counts.get(base) || 0;
    anchors.add(count === 0 ? base : `${base}-${count}`);
    counts.set(base, count + 1);
  }
  return anchors;
}

function linkTarget(raw) {
  let target = raw.trim();
  if (target.startsWith("<")) {
    const end = target.indexOf(">");
    return end > 0 ? target.slice(1, end) : target;
  }
  return target.split(/\s+/)[0];
}

function decode(value) {
  try {
    return decodeURIComponent(value);
  } catch {
    return value;
  }
}

function relative(file) {
  return path.relative(repoRoot, file).split(path.sep).join("/");
}

function checkDocument(file, failures, anchorCache) {
  const lines = withoutFences(fs.readFileSync(file, "utf8")).split("\n");
  lines.forEach((line, index) => {
    const codeRanges = inlineCodeRanges(line);
    for (const match of line.matchAll(linkPattern)) {
      if (codeRanges.some(([start, end]) => match.index >= start && match.index < end)) continue;
      const target = linkTarget(match[1]);
      if (!target || /^(?:https?|mailto|data|tel):/i.test(target)) continue;

      const fragmentIndex = target.indexOf("#");
      const fragment = fragmentIndex >= 0 ? decode(target.slice(fragmentIndex + 1)) : "";
      const pathPart = (fragmentIndex >= 0 ? target.slice(0, fragmentIndex) : target).split("?")[0];
      if (!pathPart) {
        if (fragment && !anchorsFor(file).has(fragment.toLowerCase())) {
          failures.push(`${relative(file)}:${index + 1} -> ${target} (missing anchor)`);
        }
        continue;
      }

      const resolved = pathPart.startsWith("/")
        ? path.join(repoRoot, pathPart.slice(1))
        : path.resolve(path.dirname(file), decode(pathPart));
      if (!fs.existsSync(resolved)) {
        failures.push(
          `${relative(file)}:${index + 1} -> ${target} (missing ${relative(resolved)})`,
        );
        continue;
      }
      if (!fragment || !resolved.endsWith(".md") || !fs.statSync(resolved).isFile()) continue;

      if (!anchorCache.has(resolved)) anchorCache.set(resolved, anchorsFor(resolved));
      if (!anchorCache.get(resolved).has(fragment.toLowerCase())) {
        failures.push(`${relative(file)}:${index + 1} -> ${target} (missing anchor)`);
      }
    }
  });
}

test("documentation internal links resolve", () => {
  const failures = [];
  const anchorCache = new Map();
  for (const file of trackedMarkdown()) checkDocument(file, failures, anchorCache);
  assert.deepEqual(failures, []);
});

test("coverage docs use the canonical artifact path and link the contract", () => {
  const contract = path.join(repoRoot, "references/COVERAGE_CONTRACT.md");
  assert.ok(fs.existsSync(contract), "references/COVERAGE_CONTRACT.md must exist");
  assert.ok(fs.readFileSync(contract, "utf8").includes(COVERAGE_ARTIFACT_RELATIVE_PATH));

  for (const file of ["README.md", "AGENTS.md"]) {
    const text = fs.readFileSync(path.join(repoRoot, file), "utf8");
    assert.ok(
      text.includes("references/COVERAGE_CONTRACT.md"),
      `${file} links the coverage contract`,
    );
    assert.ok(
      text.includes(COVERAGE_ARTIFACT_RELATIVE_PATH),
      `${file} names the canonical artifact path`,
    );
  }
});
