const fs = require("node:fs");
const path = require("node:path");

const MANIFEST_SCHEMA_VERSION = 3;
const COVERAGE_SCHEMA_VERSION = 1;
const REPORT_SCHEMA_VERSION = 1;
const REPORT_WARNINGS_LIMIT = 100;
const REPORT_UNKNOWN_LIMIT = 50;
const TEST_WARNINGS_LIMIT = 25;
// Fallback for direct helper tests. The Crystal CLI passes its canonical
// CoveragePaths::ARTIFACT_RELATIVE_PATH to the browser runner at runtime.
const COVERAGE_ARTIFACT_RELATIVE_PATH = "coverage/mochi-coverage.json";
const UNIT_KINDS = Object.freeze([
  "mount",
  "handler",
  "emit",
  "branch",
  "row",
  "row_branch",
]);
const UNIT_KIND_SET = new Set(UNIT_KINDS);

class CoverageInventoryError extends Error {
  constructor(message) {
    super(message);
    this.name = "CoverageInventoryError";
    this.exitCode = 2;
  }
}

class CoverageSchemaError extends Error {
  constructor(path, detail) {
    super(`mochi test: coverage artifact schema: ${path}: ${detail}`);
    this.name = "CoverageSchemaError";
    this.exitCode = 2;
  }
}

class CoverageArtifactError extends Error {
  constructor(target, cause, action = "write") {
    const location = action === "remove"
      ? `stale coverage artifact at ${target}`
      : `coverage artifact to ${target}`;
    const consequence = action === "remove"
      ? "A stale report would make this run look complete."
      : "Test results above are still valid.";
    super(`mochi test: cannot ${action} ${location}: ${cause.message}. ` +
      `Make the coverage directory writable and rerun mochi test; ${consequence}`);
    this.name = "CoverageArtifactError";
    this.exitCode = 2;
    this.target = target;
    this.action = action;
  }
}

function emptyCounts() {
  const counts = {};
  for (const kind of UNIT_KINDS) counts[kind] = 0;
  counts.total = 0;
  return counts;
}

function buildInventory(bundleDir) {
  const root = path.resolve(bundleDir);
  const manifestPath = path.join(root, "mochi-manifest.json");
  const manifest = readJson(manifestPath, "mochi-manifest.json");
  validateManifest(manifest, manifestPath);

  const components = [];
  const byId = Object.create(null);
  const byJoin = Object.create(null);
  const byComponent = Object.create(null);
  const firstIdSource = new Map();
  const totals = emptyCounts();

  for (const entry of manifest.components) {
    const component = readComponent(root, entry, byId, byJoin, firstIdSource);
    components.push(component);
    for (const kind of UNIT_KINDS) totals[kind] += component.counts[kind];
    totals.total += component.counts.total;
  }

  if (components.length === 0) {
    throw new CoverageInventoryError(
      `mochi test: coverage inventory: ${manifestPath} has no component descriptors`,
    );
  }

  components.sort((left, right) => {
    return compareText(left.className, right.className) || compareText(left.tag, right.tag);
  });
  for (const component of components) byComponent[component.className] = component;

  return {
    schemaVersion: COVERAGE_SCHEMA_VERSION,
    components,
    byId,
    byJoin,
    byComponent,
    totals: { units: totals.total, counts: totals },
    packages: activityPackages(manifest),
  };
}

function readComponent(root, entry, byId, byJoin, firstIdSource) {
  if (!entry || typeof entry !== "object" || Array.isArray(entry)) {
    throw new CoverageInventoryError(
      "mochi test: coverage inventory: manifest component entry must be an object",
    );
  }

  const tagName = entry.tag_name;
  const className = entry.class_name;
  const descriptorLabel = entry.descriptor;
  if (typeof tagName !== "string" || tagName.length === 0) {
    throw new CoverageInventoryError(
      "mochi test: coverage inventory: manifest component is missing tag_name",
    );
  }
  if (typeof className !== "string" || className.length === 0) {
    throw new CoverageInventoryError(
      `mochi test: coverage inventory: component ${tagName} is missing class_name`,
    );
  }
  if (typeof descriptorLabel !== "string" || descriptorLabel.length === 0) {
    throw new CoverageInventoryError(
      `mochi test: coverage inventory: component ${className} (${tagName}) is missing a descriptor path`,
    );
  }

  const descriptorPath = path.resolve(root, descriptorLabel);
  if (!isWithin(root, descriptorPath)) {
    throw new CoverageInventoryError(
      `mochi test: coverage inventory: component ${className} (${tagName}) descriptor path escapes the bundle: ${descriptorLabel}`,
    );
  }

  const descriptor = readJson(descriptorPath, descriptorLabel);
  const coverage = descriptor && descriptor.coverage;
  if (!coverage || typeof coverage !== "object" || Array.isArray(coverage)) {
    throw new CoverageInventoryError(
      `mochi test: coverage inventory: component ${className} (${tagName}) is missing coverage data in ${descriptorLabel}`,
    );
  }
  if (coverage.schema_version !== COVERAGE_SCHEMA_VERSION) {
    throw new CoverageInventoryError(
      `mochi test: coverage inventory: component ${className} (${tagName}) has unsupported coverage schema_version ${coverage.schema_version} in ${descriptorLabel}`,
    );
  }
  if (!Array.isArray(coverage.units)) {
    throw new CoverageInventoryError(
      `mochi test: coverage inventory: component ${className} (${tagName}) has malformed coverage units in ${descriptorLabel}: units must be an array`,
    );
  }
  if (coverage.units.length === 0) {
    throw new CoverageInventoryError(
      `mochi test: coverage inventory: component ${className} (${tagName}) has no coverage units in ${descriptorLabel}`,
    );
  }

  const counts = emptyCounts();
  const units = coverage.units.map((unit, index) => {
    validateUnit(unit, index, className, tagName, descriptorLabel);
    if (byId[unit.id]) {
      throw new CoverageInventoryError(
        `mochi test: coverage inventory: duplicate coverage unit '${unit.id}' in component ${className} (${descriptorLabel}) and ${firstIdSource.get(unit.id)}`,
      );
    }

    const owned = {
      ...unit,
      component: className,
      tag: tagName,
      package: entry.package || null,
    };
    const key = joinKey(owned);
    if (byJoin[key]) {
      throw new CoverageInventoryError(
        `mochi test: coverage inventory: duplicate coverage join identity for '${key}' in ${descriptorLabel}: ${byJoin[key].id} and ${unit.id}`,
      );
    }

    byId[unit.id] = owned;
    byJoin[key] = owned;
    firstIdSource.set(unit.id, descriptorLabel);
    counts[unit.kind] += 1;
    counts.total += 1;
    return owned;
  });

  return {
    tag: tagName,
    className,
    package: entry.package || null,
    descriptor: descriptorLabel,
    units,
    counts,
    total: units.length,
  };
}

function validateManifest(manifest, manifestPath) {
  if (!manifest || typeof manifest !== "object" || Array.isArray(manifest)) {
    throw new CoverageInventoryError(
      `mochi test: coverage inventory: ${manifestPath} must contain a JSON object`,
    );
  }
  if (manifest.schema_version !== MANIFEST_SCHEMA_VERSION) {
    throw new CoverageInventoryError(
      `mochi test: coverage inventory: ${manifestPath} has unsupported schema_version ${manifest.schema_version}`,
    );
  }
  if (!Array.isArray(manifest.components)) {
    throw new CoverageInventoryError(
      `mochi test: coverage inventory: ${manifestPath} is missing a components array`,
    );
  }
}

function validateUnit(unit, index, className, tagName, descriptorLabel) {
  const where = `component ${className} (${tagName}) coverage unit ${index} in ${descriptorLabel}`;
  if (!unit || typeof unit !== "object" || Array.isArray(unit)) {
    throw new CoverageInventoryError(`mochi test: coverage inventory: ${where} must be an object`);
  }
  if (typeof unit.id !== "string" || unit.id.length === 0) {
    throw new CoverageInventoryError(`mochi test: coverage inventory: ${where} is missing id`);
  }
  if (!unit.id.startsWith(`component:${className}#`)) {
    throw new CoverageInventoryError(
      `mochi test: coverage inventory: ${where} has id '${unit.id}' for component ${className}`,
    );
  }
  if (!UNIT_KIND_SET.has(unit.kind)) {
    throw new CoverageInventoryError(
      `mochi test: coverage inventory: ${where} has unknown kind '${unit.kind}'`,
    );
  }
  const suffix = unit.id.slice(`component:${className}#`.length);
  const suffixPattern = {
    mount: /^mount$/,
    handler: /^handler:[^#]+$/,
    emit: /^emit:[^#]+$/,
    branch: /^template:branch:\d+$/,
    row: /^template:row:\d+$/,
    row_branch: /^template:row:\d+:branch:\d+$/,
  }[unit.kind];
  if (!suffixPattern.test(suffix)) {
    throw new CoverageInventoryError(
      `mochi test: coverage inventory: ${where} has id '${unit.id}' that does not match kind '${unit.kind}'`,
    );
  }
  if (!unit.source || typeof unit.source !== "object" || Array.isArray(unit.source)) {
    throw new CoverageInventoryError(`mochi test: coverage inventory: ${where} is missing source`);
  }
  if (typeof unit.source.file !== "string" || unit.source.file.length === 0) {
    throw new CoverageInventoryError(
      `mochi test: coverage inventory: ${where} has source without file`,
    );
  }
  if (!Number.isInteger(unit.source.line) || unit.source.line < 1) {
    throw new CoverageInventoryError(
      `mochi test: coverage inventory: ${where} has source without a valid line`,
    );
  }

  switch (unit.kind) {
    case "handler":
      requireString(unit, "method", where);
      break;
    case "emit":
      requireString(unit, "event", where);
      break;
    case "branch":
      requireNonNegativeInteger(unit, "binding_id", where);
      requireNonNegativeInteger(unit, "branch_index", where);
      break;
    case "row":
      requireNonNegativeInteger(unit, "block_id", where);
      break;
    case "row_branch":
      requireNonNegativeInteger(unit, "block_id", where);
      requireNonNegativeInteger(unit, "conditional_id", where);
      requireNonNegativeInteger(unit, "branch_index", where);
      break;
  }
}

function requireString(unit, field, where) {
  if (typeof unit[field] !== "string" || unit[field].length === 0) {
    throw new CoverageInventoryError(
      `mochi test: coverage inventory: ${where} is missing ${field}`,
    );
  }
}

function requireNonNegativeInteger(unit, field, where) {
  if (!Number.isInteger(unit[field]) || unit[field] < 0) {
    throw new CoverageInventoryError(
      `mochi test: coverage inventory: ${where} is missing a valid ${field}`,
    );
  }
}

function joinKey(identity) {
  if (!identity || typeof identity !== "object" || Array.isArray(identity)) {
    throw new CoverageInventoryError(
      "mochi test: coverage inventory: join identity must be an object",
    );
  }
  if (typeof identity.component !== "string" || identity.component.length === 0) {
    throw new CoverageInventoryError(
      "mochi test: coverage inventory: join identity is missing component",
    );
  }

  const parts = [identity.kind, identity.component];
  switch (identity.kind) {
    case "mount":
      break;
    case "handler":
      parts.push(requireIdentityField(identity, "method"));
      break;
    case "emit":
      parts.push(requireIdentityField(identity, "event"));
      break;
    case "branch":
      parts.push(
        requireIdentityInteger(identity, "binding_id"),
        requireIdentityInteger(identity, "branch_index"),
      );
      break;
    case "row":
      parts.push(requireIdentityInteger(identity, "block_id"));
      break;
    case "row_branch":
      parts.push(
        requireIdentityInteger(identity, "block_id"),
        requireIdentityInteger(identity, "conditional_id"),
        requireIdentityInteger(identity, "branch_index"),
      );
      break;
    default:
      throw new CoverageInventoryError(
        `mochi test: coverage inventory: join identity has unknown kind '${identity.kind}'`,
      );
  }
  return JSON.stringify(parts);
}

function requireIdentityField(identity, field) {
  if (typeof identity[field] !== "string" || identity[field].length === 0) {
    throw new CoverageInventoryError(
      `mochi test: coverage inventory: ${identity.kind} join identity is missing ${field}`,
    );
  }
  return identity[field];
}

function requireIdentityInteger(identity, field) {
  if (!Number.isInteger(identity[field]) || identity[field] < 0) {
    throw new CoverageInventoryError(
      `mochi test: coverage inventory: ${identity.kind} join identity is missing a valid ${field}`,
    );
  }
  return identity[field];
}

function requireResolvedInventory(inventory) {
  if (!inventory || typeof inventory !== "object" || Array.isArray(inventory) ||
      !inventory.byJoin || typeof inventory.byJoin !== "object" || Array.isArray(inventory.byJoin) ||
      !inventory.byComponent || typeof inventory.byComponent !== "object" ||
      Array.isArray(inventory.byComponent) || Object.keys(inventory.byComponent).length === 0) {
    throw new CoverageInventoryError(
      "mochi test: coverage inventory is missing; rebuild the test bundle with coverage enabled",
    );
  }
  return inventory;
}

function markMountDirectness(events, explicitTags) {
  if (!Array.isArray(events)) return [];
  const tags = explicitTags instanceof Set
    ? explicitTags
    : new Set(Array.isArray(explicitTags) ? explicitTags : []);
  return events.map((event) => {
    if (!event || typeof event !== "object" || Array.isArray(event) || event.kind !== "mount") {
      return event;
    }
    return { ...event, direct: tags.has(event.tag) };
  });
}

function resolveCoverage(inventory, events) {
  requireResolvedInventory(inventory);
  if (!Array.isArray(events)) {
    return {
      exercised: Object.create(null),
      direct_mounts: [],
      indirect_mounts: [],
      unknown: [],
      warnings: ["coverage: events payload was not an array"],
    };
  }

  const exercised = Object.create(null);
  const directMounts = new Set();
  const indirectMounts = new Set();
  const seenIds = new Set();
  const unknown = [];
  const warnings = [];
  const seenUnknown = new Set();

  const recordUnknown = (event, reason, dedupeKey) => {
    const identity = describeCoverageIdentity(event);
    const key = `${dedupeKey}\0${reason}`;
    if (seenUnknown.has(key)) return;
    seenUnknown.add(key);
    const entry = {
      kind: event && typeof event.kind === "string" ? event.kind : "unknown",
      component: event && typeof event.component === "string" ? event.component : "",
      identity,
      reason,
    };
    for (const field of ["method", "event", "binding_id", "block_id", "conditional_id", "branch_index"]) {
      if (event && Object.prototype.hasOwnProperty.call(event, field)) entry[field] = event[field];
    }
    unknown.push(entry);
    warnings.push(`coverage: unknown ${identity} (${reason})`);
  };

  for (let index = 0; index < events.length; index += 1) {
    const event = events[index];
    if (!event || typeof event !== "object" || Array.isArray(event)) {
      recordUnknown(event, "invalid coverage event", `index:${index}`);
      continue;
    }
    let key;
    try {
      key = joinKey(event);
    } catch (error) {
      recordUnknown(
        event,
        error.message.replace(/^mochi test: coverage inventory: /, ""),
        `index:${index}`,
      );
      continue;
    }
    const unit = inventory.byJoin[key];
    if (!unit) {
      recordUnknown(event, unknownReason(inventory, event), key);
      continue;
    }
    if (seenIds.has(unit.id)) continue;
    seenIds.add(unit.id);
    if (!exercised[unit.component]) exercised[unit.component] = [];
    exercised[unit.component].push(unit.id);
    if (unit.kind === "mount") {
      if (event.direct === true) directMounts.add(unit.component);
      else indirectMounts.add(unit.component);
    }
  }

  const ordered = Object.create(null);
  for (const component of Object.keys(exercised).sort(compareText)) {
    exercised[component].sort(compareText);
    ordered[component] = exercised[component];
  }
  unknown.sort((left, right) => {
    return compareText(left.identity, right.identity) || compareText(left.reason, right.reason);
  });
  warnings.sort(compareText);
  return {
    exercised: ordered,
    direct_mounts: Array.from(directMounts).sort(compareText),
    indirect_mounts: Array.from(indirectMounts).sort(compareText),
    unknown,
    warnings,
  };
}

function resolveAssertions(inventory, assertions) {
  requireResolvedInventory(inventory);
  const source = assertions && typeof assertions === "object" && !Array.isArray(assertions)
    ? assertions
    : {};
  const components = Array.isArray(source.components) ? source.components : [];
  const asserted = Object.create(null);
  const seen = new Set();
  const seenUnknown = new Set();
  const unknown = [];
  const warnings = [];
  const noteUnknown = (component, reason) => {
    const key = `${component}\0${reason}`;
    if (seenUnknown.has(key)) return;
    seenUnknown.add(key);
    unknown.push({ component, reason });
    if (!component) warnings.push("coverage: assertion has no component owner");
    else if (reason === "unknown assertion component") {
      warnings.push(`coverage: unknown assertion component '${component}'`);
    } else {
      warnings.push(`coverage: ${reason} for '${component}'`);
    }
  };

  for (const component of components) {
    if (typeof component !== "string" || component.length === 0) {
      noteUnknown("", "assertion has no component owner");
      continue;
    }
    if (!Object.prototype.hasOwnProperty.call(inventory.byComponent, component)) {
      noteUnknown(component, "unknown assertion component");
      continue;
    }
    const unit = inventory.byJoin[joinKey({ kind: "mount", component })];
    if (!unit) {
      noteUnknown(component, "assertion component has no mount unit in the inventory");
      continue;
    }
    if (seen.has(unit.id)) continue;
    seen.add(unit.id);
    asserted[component] = [unit.id];
  }

  const ordered = Object.create(null);
  for (const component of Object.keys(asserted).sort(compareText)) {
    ordered[component] = asserted[component];
  }
  unknown.sort((left, right) => {
    return compareText(left.component, right.component) || compareText(left.reason, right.reason);
  });
  warnings.sort(compareText);
  return {
    asserted: ordered,
    unattributed_assertions: nonNegativeInteger(source.unattributed),
    suite_only_assertions: nonNegativeInteger(source.suite_only),
    unknown,
    warnings,
  };
}

function buildCoverageReport(inventory, run) {
  requireResolvedInventory(inventory);
  const input = run && typeof run === "object" && !Array.isArray(run) ? run : {};
  const records = Array.isArray(input.records) ? input.records : [];
  const projectRoot = typeof input.project_root === "string" ? input.project_root : "";
  const total = inventory.totals.units;
  const tests = new Map();
  const engines = new Map();
  const union = newAggregate();
  const reportWarnings = new Set();
  const reportPackages = new Map();

  for (let index = 0; index < records.length; index += 1) {
    const record = records[index];
    if (!record || typeof record !== "object" || Array.isArray(record)) {
      reportWarnings.add(`coverage: skipped invalid test record ${index}`);
      continue;
    }
    const engine = typeof record.engine === "string" ? record.engine.trim() : "";
    if (!engine) {
      reportWarnings.add(`coverage: skipped test record ${index} without an engine`);
      continue;
    }

    const source = record.test && typeof record.test === "object" && !Array.isArray(record.test)
      ? record.test
      : record;
    const name = typeof source.name === "string" ? source.name : "";
    const rawFile = typeof source.file === "string"
      ? source.file
      : (typeof source.ruby_file === "string" ? source.ruby_file : "");
    const file = relativeTestFile(rawFile, projectRoot);
    const line = Number.isInteger(source.line) && source.line > 0 ? source.line : 0;
    const key = `${file}\0${line}\0${name}`;
    let test = tests.get(key);
    if (!test) {
      test = { name, file, line, engines: [] };
      tests.set(key, test);
    }

    const coverage = record.coverage && typeof record.coverage === "object" && !Array.isArray(record.coverage)
      ? record.coverage
      : null;
    const events = coverage ? coverage.events : [];
    const assertions = coverage ? coverage.assertions : null;
    const resolved = resolveCoverage(inventory, events);
    const asserted = resolveAssertions(inventory, assertions);
    const exercisedIds = flattenResolved(resolved.exercised);
    const assertedIds = flattenResolved(asserted.asserted);
    const warnings = new Set([...resolved.warnings, ...asserted.warnings]);
    if (coverage && typeof coverage.warning === "string" && coverage.warning) {
      warnings.add(coverage.warning);
    }
    if (!coverage) warnings.add("coverage: no coverage data for this test");
    const packages = reportPackagesFrom(coverage ? coverage.packages : []);
    const status = record.status === "passed" ? "passed" : "failed";
    const duration = nonNegativeInteger(record.duration_ms);
    const cappedWarnings = capList([...warnings].sort(compareText), TEST_WARNINGS_LIMIT);
    const cappedCoverageUnknown = capList(resolved.unknown, REPORT_UNKNOWN_LIMIT);
    const cappedAssertionUnknown = capList(asserted.unknown, REPORT_UNKNOWN_LIMIT);

    test.engines.push({
      engine,
      status,
      duration_ms: duration,
      exercised: coverageTally(exercisedIds, total, true),
      asserted: coverageTally(assertedIds, total, true),
      direct_mounts: resolved.direct_mounts.slice(),
      indirect_mounts: resolved.indirect_mounts.slice(),
      packages,
      truncated: !!(coverage && coverage.truncated === true),
      warnings: cappedWarnings.values,
      warnings_omitted: cappedWarnings.omitted,
      unknown: {
        coverage: cappedCoverageUnknown.values,
        assertions: cappedAssertionUnknown.values,
      },
      unknown_omitted: {
        coverage: cappedCoverageUnknown.omitted,
        assertions: cappedAssertionUnknown.omitted,
      },
    });

    addAggregate(union, status, duration, exercisedIds, assertedIds, resolved, asserted);
    let engineAggregate = engines.get(engine);
    if (!engineAggregate) {
      engineAggregate = newAggregate();
      engines.set(engine, engineAggregate);
    }
    addAggregate(engineAggregate, status, duration, exercisedIds, assertedIds, resolved, asserted);
    // Keep the report-level set linear in tests: each test contributes at most
    // its documented warning cap instead of every unknown identity it saw.
    for (const warning of cappedWarnings.values) reportWarnings.add(warning);
    for (const activity of packages) reportPackages.set(activity.id, activity);
  }

  const componentExercised = new Map();
  const componentAsserted = new Map();
  for (const id of union.exercised) {
    const unit = inventory.byId[id];
    if (unit) componentExercised.set(unit.component, (componentExercised.get(unit.component) || 0) + 1);
  }
  for (const id of union.asserted) {
    const unit = inventory.byId[id];
    if (unit) componentAsserted.set(unit.component, (componentAsserted.get(unit.component) || 0) + 1);
  }

  const orderedTests = [...tests.values()].sort((left, right) => {
    return compareText(left.file, right.file) ||
      left.line - right.line ||
      compareText(left.name, right.name);
  }).map((test) => ({
    ...test,
    status: test.engines.some((engine) => engine.status === "failed") ? "failed" : "passed",
    engines: test.engines.slice().sort((left, right) => compareText(left.engine, right.engine)),
  }));

  const orderedEngines = [...engines.entries()].sort((left, right) => compareText(left[0], right[0]))
    .map(([engine, aggregate]) => ({
      engine,
      tests: { ...aggregate.tests },
      duration_ms: aggregate.duration_ms,
      exercised: coverageTally(aggregate.exercised, total),
      asserted: coverageTally(aggregate.asserted, total),
      direct_mounts: [...aggregate.direct].sort(compareText),
      indirect_mounts: [...aggregate.indirect].sort(compareText),
    }));

  const cappedReportWarnings = capList([...reportWarnings].sort(compareText), REPORT_WARNINGS_LIMIT);

  return {
    schema_version: REPORT_SCHEMA_VERSION,
    partial_run: input.partial_run === true,
    engines: orderedEngines,
    union: {
      tests: {
        passed: orderedTests.filter((test) => test.status === "passed").length,
        failed: orderedTests.filter((test) => test.status === "failed").length,
      },
      duration_ms: union.duration_ms,
      exercised: coverageTally(union.exercised, total),
      asserted: coverageTally(union.asserted, total),
      direct_mounts: [...union.direct].sort(compareText),
      indirect_mounts: [...union.indirect].sort(compareText),
      unattributed_assertions: union.unattributed_assertions,
      suite_only_assertions: union.suite_only_assertions,
    },
    inventory: {
      units: total,
      counts: { ...inventory.totals.counts },
      components: inventory.components.map((component) => ({
        component: component.className,
        tag: component.tag,
        units: component.total,
        counts: { ...component.counts },
        exercised: componentExercised.get(component.className) || 0,
        asserted: componentAsserted.get(component.className) || 0,
      })),
    },
    tests: orderedTests,
    packages: [...reportPackages.values()].sort((left, right) => compareText(left.id, right.id)),
    warnings: cappedReportWarnings.values,
    warnings_omitted: cappedReportWarnings.omitted,
  };
}

function capList(values, limit) {
  const list = Array.isArray(values) ? values : [];
  const count = Number.isInteger(limit) && limit > 0 ? limit : 0;
  return {
    values: list.slice(0, count),
    omitted: Math.max(0, list.length - count),
  };
}

function newAggregate() {
  return {
    exercised: new Set(),
    asserted: new Set(),
    direct: new Set(),
    indirect: new Set(),
    tests: { passed: 0, failed: 0 },
    duration_ms: 0,
    unattributed_assertions: 0,
    suite_only_assertions: 0,
  };
}

function addAggregate(aggregate, status, duration, exercisedIds, assertedIds, resolved, asserted) {
  aggregate.tests[status] += 1;
  aggregate.duration_ms += duration;
  aggregate.unattributed_assertions += asserted.unattributed_assertions;
  aggregate.suite_only_assertions += asserted.suite_only_assertions;
  for (const id of exercisedIds) aggregate.exercised.add(id);
  for (const id of assertedIds) aggregate.asserted.add(id);
  for (const component of resolved.direct_mounts) aggregate.direct.add(component);
  for (const component of resolved.indirect_mounts) aggregate.indirect.add(component);
}

function flattenResolved(groups) {
  const ids = new Set();
  for (const values of Object.values(groups)) {
    for (const id of values) ids.add(id);
  }
  return [...ids].sort(compareText);
}

function coverageTally(ids, total, ordered = false) {
  const values = [...ids];
  if (!ordered) values.sort(compareText);
  const units = values.length;
  return {
    units,
    total,
    percent: total === 0 ? 0 : Math.round((units * 100) / total),
    ids: values,
  };
}

function reportPackagesFrom(value) {
  const packages = new Map();
  if (!Array.isArray(value)) return [];
  for (const entry of value) {
    const id = typeof entry === "string"
      ? entry
      : (entry && typeof entry === "object" && !Array.isArray(entry) ? entry.id : null);
    if (typeof id !== "string" || id.length === 0) continue;
    const kind = entry && typeof entry === "object" && !Array.isArray(entry) &&
      typeof entry.kind === "string" && entry.kind
      ? entry.kind
      : (id.startsWith("capability:") ? "capability" : (id.startsWith("ruby:") ? "ruby" : "unknown"));
    packages.set(id, { id, kind });
  }
  return [...packages.values()].sort((left, right) => compareText(left.id, right.id));
}

function formatCoverageSummary(report, options = {}) {
  if (!report || options.coverage === false) return "";
  if (!report.union || !Array.isArray(report.engines)) return "";
  const packages = Array.isArray(report.packages) ? report.packages : [];
  const line = (label, value) => `  ${label.padEnd(13)}${value}`;
  const union = report.union;
  const engineCount = report.engines.length;
  const lines = [
    report.partial_run ? "Partial coverage (behavioral)" : "Coverage (behavioral)",
    line("tests", `${union.tests.passed} passed, ${union.tests.failed} failed ` +
      `(${engineCount} ${engineCount === 1 ? "engine" : "engines"}, ${summaryDuration(union.duration_ms)})`),
    line("exercised", `${union.exercised.units}/${union.exercised.total} units (${union.exercised.percent}%)`),
    line("asserted", `${union.asserted.units}/${union.asserted.total} units (${union.asserted.percent}%)`),
  ];
  for (const engine of report.engines) {
    lines.push(line(engine.engine,
      `${engine.exercised.units}/${engine.exercised.total} / ${engine.asserted.units}/${engine.asserted.total}`));
  }
  if (options.inventory && options.inventory.byId) {
    const exercised = new Set(union.exercised.ids || []);
    const gaps = Object.keys(options.inventory.byId)
      .filter((id) => !exercised.has(id))
      .sort(compareText)
      .slice(0, 5);
    if (gaps.length > 0) {
      lines.push(line("top gaps", gaps.map((id) => id.replace(/^component:/, "")).join(", ")));
    }
  }
  if (packages.length > 0) {
    lines.push(line("batteries", packages.map((activity) => activity.id).join(", ")));
  }
  const warnings = Array.isArray(report.warnings) ? report.warnings : [];
  const warningsOmitted = nonNegativeInteger(report.warnings_omitted);
  if (warnings.length + warningsOmitted > 0) {
    const shown = warnings.slice(0, 3);
    const remaining = warnings.length + warningsOmitted - shown.length;
    lines.push(line("warnings", `${shown.join("; ")}${remaining > 0 ? `; +${remaining} more` : ""}`));
  }
  if (typeof options.reportPath === "string" && options.reportPath.length > 0) {
    lines.push(line("report", options.reportPath));
  }
  return lines.join("\n");
}

function summaryDuration(value) {
  return `${(nonNegativeInteger(value) / 1000).toFixed(1)}s`;
}

function nonNegativeInteger(value) {
  return Number.isInteger(value) && value >= 0 ? value : 0;
}

function relativeTestFile(file, projectRoot) {
  if (!projectRoot || !path.isAbsolute(file)) return file;
  const relative = path.relative(path.resolve(projectRoot), file);
  if (relative.length === 0 || relative.startsWith("..") || path.isAbsolute(relative)) return file;
  return relative.split(path.sep).join("/");
}

function serializeCoverageReport(report) {
  // Wall-clock durations vary between otherwise identical suites. They stay in
  // the in-memory report for the terminal summary but must not reach the
  // durable artifact, which is required to be byte-identical across runs.
  return `${JSON.stringify(artifactReport(report), null, 2)}\n`;
}

function artifactReport(value) {
  if (Array.isArray(value)) return value.map(artifactReport);
  if (!value || typeof value !== "object") return value;
  const copy = {};
  for (const [key, child] of Object.entries(value)) {
    if (key === "duration_ms") continue;
    copy[key] = artifactReport(child);
  }
  return copy;
}

function validateCoverageReport(report) {
  const fail = (where, detail) => {
    throw new CoverageSchemaError(where, detail);
  };
  const object = (value, where) => {
    if (!value || typeof value !== "object" || Array.isArray(value)) fail(where, "must be an object");
  };
  const array = (value, where) => {
    if (!Array.isArray(value)) fail(where, "must be an array");
  };
  const string = (value, where) => {
    if (typeof value !== "string") fail(where, "must be a string");
  };
  const integer = (value, where, minimum = 0) => {
    if (!Number.isInteger(value) || value < minimum) fail(where, `must be an integer >= ${minimum}`);
  };
  const strings = (value, where) => {
    array(value, where);
    value.forEach((entry, index) => string(entry, `${where}[${index}]`));
  };
  const tally = (value, where) => {
    object(value, where);
    integer(value.units, `${where}.units`);
    integer(value.total, `${where}.total`);
    integer(value.percent, `${where}.percent`);
    if (value.units > value.total) fail(`${where}.units`, "must not exceed total");
    if (value.percent > 100) fail(`${where}.percent`, "must be <= 100");
    strings(value.ids, `${where}.ids`);
  };
  const counts = (value, where) => {
    object(value, where);
    for (const kind of [...UNIT_KINDS, "total"]) integer(value[kind], `${where}.${kind}`);
  };

  object(report, "report");
  if (report.schema_version !== REPORT_SCHEMA_VERSION) {
    fail("report.schema_version", `must be ${REPORT_SCHEMA_VERSION}`);
  }
  if (typeof report.partial_run !== "boolean") fail("report.partial_run", "must be a boolean");
  array(report.engines, "report.engines");
  report.engines.forEach((engine, index) => {
    const where = `report.engines[${index}]`;
    object(engine, where);
    string(engine.engine, `${where}.engine`);
    object(engine.tests, `${where}.tests`);
    integer(engine.tests.passed, `${where}.tests.passed`);
    integer(engine.tests.failed, `${where}.tests.failed`);
    tally(engine.exercised, `${where}.exercised`);
    tally(engine.asserted, `${where}.asserted`);
    strings(engine.direct_mounts, `${where}.direct_mounts`);
    strings(engine.indirect_mounts, `${where}.indirect_mounts`);
  });

  object(report.union, "report.union");
  object(report.union.tests, "report.union.tests");
  integer(report.union.tests.passed, "report.union.tests.passed");
  integer(report.union.tests.failed, "report.union.tests.failed");
  tally(report.union.exercised, "report.union.exercised");
  tally(report.union.asserted, "report.union.asserted");
  strings(report.union.direct_mounts, "report.union.direct_mounts");
  strings(report.union.indirect_mounts, "report.union.indirect_mounts");
  integer(report.union.unattributed_assertions, "report.union.unattributed_assertions");
  integer(report.union.suite_only_assertions, "report.union.suite_only_assertions");

  object(report.inventory, "report.inventory");
  integer(report.inventory.units, "report.inventory.units");
  counts(report.inventory.counts, "report.inventory.counts");
  array(report.inventory.components, "report.inventory.components");
  report.inventory.components.forEach((component, index) => {
    const where = `report.inventory.components[${index}]`;
    object(component, where);
    string(component.component, `${where}.component`);
    string(component.tag, `${where}.tag`);
    integer(component.units, `${where}.units`);
    counts(component.counts, `${where}.counts`);
    integer(component.exercised, `${where}.exercised`);
    integer(component.asserted, `${where}.asserted`);
  });

  array(report.tests, "report.tests");
  report.tests.forEach((testRecord, index) => {
    const where = `report.tests[${index}]`;
    object(testRecord, where);
    string(testRecord.name, `${where}.name`);
    string(testRecord.file, `${where}.file`);
    integer(testRecord.line, `${where}.line`);
    if (testRecord.status !== "passed" && testRecord.status !== "failed") {
      fail(`${where}.status`, "must be passed or failed");
    }
    array(testRecord.engines, `${where}.engines`);
    testRecord.engines.forEach((engine, engineIndex) => {
      const engineWhere = `${where}.engines[${engineIndex}]`;
      object(engine, engineWhere);
      string(engine.engine, `${engineWhere}.engine`);
      if (engine.status !== "passed" && engine.status !== "failed") {
        fail(`${engineWhere}.status`, "must be passed or failed");
      }
      if (engine.duration_ms !== undefined) integer(engine.duration_ms, `${engineWhere}.duration_ms`);
      tally(engine.exercised, `${engineWhere}.exercised`);
      tally(engine.asserted, `${engineWhere}.asserted`);
      strings(engine.direct_mounts, `${engineWhere}.direct_mounts`);
      strings(engine.indirect_mounts, `${engineWhere}.indirect_mounts`);
      array(engine.packages, `${engineWhere}.packages`);
      engine.packages.forEach((entry, packageIndex) => {
        object(entry, `${engineWhere}.packages[${packageIndex}]`);
        string(entry.id, `${engineWhere}.packages[${packageIndex}].id`);
        string(entry.kind, `${engineWhere}.packages[${packageIndex}].kind`);
      });
      if (typeof engine.truncated !== "boolean") fail(`${engineWhere}.truncated`, "must be a boolean");
      strings(engine.warnings, `${engineWhere}.warnings`);
      integer(engine.warnings_omitted, `${engineWhere}.warnings_omitted`);
      object(engine.unknown, `${engineWhere}.unknown`);
      for (const key of ["coverage", "assertions"]) {
        array(engine.unknown[key], `${engineWhere}.unknown.${key}`);
        engine.unknown[key].forEach((entry, unknownIndex) => {
          object(entry, `${engineWhere}.unknown.${key}[${unknownIndex}]`);
          string(entry.component, `${engineWhere}.unknown.${key}[${unknownIndex}].component`);
          string(entry.reason, `${engineWhere}.unknown.${key}[${unknownIndex}].reason`);
        });
      }
      object(engine.unknown_omitted, `${engineWhere}.unknown_omitted`);
      integer(engine.unknown_omitted.coverage, `${engineWhere}.unknown_omitted.coverage`);
      integer(engine.unknown_omitted.assertions, `${engineWhere}.unknown_omitted.assertions`);
    });
  });

  array(report.packages, "report.packages");
  report.packages.forEach((entry, index) => {
    object(entry, `report.packages[${index}]`);
    string(entry.id, `report.packages[${index}].id`);
    string(entry.kind, `report.packages[${index}].kind`);
  });
  strings(report.warnings, "report.warnings");
  integer(report.warnings_omitted, "report.warnings_omitted");
  return report;
}

function writeCoverageArtifact(report, options = {}) {
  validateCoverageReport(report);
  if (typeof options.projectRoot !== "string" || options.projectRoot.length === 0) {
    throw new CoverageArtifactError(COVERAGE_ARTIFACT_RELATIVE_PATH, new Error("project root is required"));
  }
  const projectRoot = path.resolve(options.projectRoot);
  const relativePath = normalizeArtifactRelative(options.relativePath);
  const target = path.resolve(projectRoot, relativePath);
  if (target !== projectRoot && !isWithin(projectRoot, target)) {
    throw new CoverageArtifactError(relativePath, new Error("path escapes the project root"));
  }
  const payload = serializeCoverageReport(report);
  const directory = path.dirname(target);
  const temp = path.join(directory, `.mochi-coverage-${process.pid}-${artifactSequence()}.tmp`);
  try {
    fs.mkdirSync(directory, { recursive: true });
    fs.writeFileSync(temp, payload, { encoding: "utf8", mode: 0o644 });
    fs.renameSync(temp, target);
  } catch (error) {
    try {
      fs.unlinkSync(temp);
    } catch (ignored) {
      // The failed write may not have created a temporary file.
    }
    throw error instanceof CoverageArtifactError ? error : new CoverageArtifactError(relativePath, error);
  }
  return { path: target, relativePath, bytes: Buffer.byteLength(payload) };
}

function removeCoverageArtifact(options = {}) {
  if (typeof options.projectRoot !== "string" || options.projectRoot.length === 0) {
    throw new CoverageArtifactError(
      COVERAGE_ARTIFACT_RELATIVE_PATH,
      new Error("project root is required"),
      "remove",
    );
  }
  const projectRoot = path.resolve(options.projectRoot);
  const relativePath = normalizeArtifactRelative(options.relativePath);
  const target = path.resolve(projectRoot, relativePath);
  if (target !== projectRoot && !isWithin(projectRoot, target)) {
    throw new CoverageArtifactError(relativePath, new Error("path escapes the project root"), "remove");
  }
  let entry;
  try {
    entry = fs.lstatSync(target);
  } catch (error) {
    if (error.code === "ENOENT") return { path: target, relativePath, removed: false };
    throw new CoverageArtifactError(relativePath, error, "remove");
  }
  // A directory is not a completed artifact. Leave it in place so the writer
  // still reports the real problem instead of deleting arbitrary user data.
  if (!entry.isFile() && !entry.isSymbolicLink()) {
    return { path: target, relativePath, removed: false };
  }
  try {
    fs.unlinkSync(target);
  } catch (error) {
    throw new CoverageArtifactError(relativePath, error, "remove");
  }
  return { path: target, relativePath, removed: true };
}

let artifactWriteCount = 0;

function artifactSequence() {
  artifactWriteCount += 1;
  return artifactWriteCount;
}

function normalizeArtifactRelative(value) {
  const raw = typeof value === "string" && value.length > 0 ? value : COVERAGE_ARTIFACT_RELATIVE_PATH;
  const relative = raw.split(path.sep).join("/");
  if (path.posix.isAbsolute(relative) || relative.split("/").includes("..") || relative === ".") {
    throw new CoverageArtifactError(relative, new Error("path must stay inside the project root"));
  }
  return relative;
}

function unknownReason(inventory, event) {
  const component = typeof event.component === "string" ? event.component : "";
  if (!component || !Object.prototype.hasOwnProperty.call(inventory.byComponent, component)) {
    return "unknown component";
  }
  if (event.kind === "handler") return `unknown method '${event.method}'`;
  if (event.kind === "emit") return `unknown event '${event.event}'`;
  return "identity not present in inventory";
}

function describeCoverageIdentity(event) {
  if (!event || typeof event !== "object" || Array.isArray(event)) return "coverage event";
  const kind = typeof event.kind === "string" && event.kind ? event.kind : "unknown";
  const component = typeof event.component === "string" && event.component ? event.component : "<missing component>";
  const field = name => {
    const value = event[name];
    return value === undefined ? "?" : String(value);
  };
  switch (kind) {
    case "mount":
      return `mount ${component}`;
    case "handler":
      return `handler ${component}#${field("method")}`;
    case "emit":
      return `emit ${component}#${field("event")}`;
    case "branch":
      return `branch ${component} binding ${field("binding_id")} arm ${field("branch_index")}`;
    case "row":
      return `row ${component} block ${field("block_id")}`;
    case "row_branch":
      return `row_branch ${component} block ${field("block_id")} conditional ${field("conditional_id")} arm ${field("branch_index")}`;
    default:
      return `${kind} ${component}`;
  }
}

function activityPackages(manifest) {
  const packages = [];
  if (!manifest.packages || typeof manifest.packages !== "object" || Array.isArray(manifest.packages)) {
    return packages;
  }
  for (const [id, record] of Object.entries(manifest.packages)) {
    if (!record || typeof record !== "object" || Array.isArray(record)) continue;
    if (record.kind === "component") continue;
    packages.push({ id, kind: record.kind || "unknown" });
  }
  packages.sort((left, right) => compareText(left.id, right.id));
  return packages;
}

function readJson(filePath, label) {
  let text;
  try {
    text = fs.readFileSync(filePath, "utf8");
  } catch (error) {
    throw new CoverageInventoryError(
      `mochi test: coverage inventory: cannot read ${label} at ${filePath}: ${error.message}`,
    );
  }
  try {
    return JSON.parse(text);
  } catch (error) {
    throw new CoverageInventoryError(
      `mochi test: coverage inventory: invalid JSON in ${label} at ${filePath}: ${error.message}`,
    );
  }
}

function isWithin(root, candidate) {
  const relative = path.relative(root, candidate);
  return relative.length > 0 && !relative.startsWith("..") && !path.isAbsolute(relative);
}

function compareText(left, right) {
  if (left < right) return -1;
  if (left > right) return 1;
  return 0;
}

module.exports = {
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
  emptyCounts,
  CoverageInventoryError,
  CoverageArtifactError,
  CoverageSchemaError,
  UNIT_KINDS,
  MANIFEST_SCHEMA_VERSION,
  COVERAGE_SCHEMA_VERSION,
  REPORT_SCHEMA_VERSION,
  REPORT_WARNINGS_LIMIT,
  REPORT_UNKNOWN_LIMIT,
  TEST_WARNINGS_LIMIT,
  COVERAGE_ARTIFACT_RELATIVE_PATH,
};
