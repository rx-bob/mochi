const fs = require("node:fs");
const path = require("node:path");

const MANIFEST_SCHEMA_VERSION = 3;
const COVERAGE_SCHEMA_VERSION = 1;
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

function nonNegativeInteger(value) {
  return Number.isInteger(value) && value >= 0 ? value : 0;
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
  joinKey,
  emptyCounts,
  CoverageInventoryError,
  UNIT_KINDS,
  MANIFEST_SCHEMA_VERSION,
  COVERAGE_SCHEMA_VERSION,
};
