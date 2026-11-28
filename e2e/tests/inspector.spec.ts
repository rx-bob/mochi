// Real-browser proof for the opt-in component inspector (runtime/mochi-inspector.js).
//
// Unit tests can assert the trigger state machine, wrapper suppression, and
// copy formatting in isolation, but they cannot prove that a fixed-position
// overlay leaves the browser's layout engine untouched, that real Chromium
// clipboard state reflects a real click, or that a chord reaches the
// application. This spec builds the fixture with `--inspector` and asserts
// those invariants from the page the user actually sees.
import fs from "node:fs";
import path from "node:path";
import { test, expect, type BrowserContext, type Page } from "@playwright/test";
import { withCompiledProject } from "./framework_helpers";
import { setupConsoleLogging } from "./test_utils";

const fixture = path.resolve(__dirname, "..", "fixtures", "inspector_contracts");

// Build against this checkout's runtime. The compiler resolves the inspector
// from MOCHI_INSPECTOR_HOST, then the `mochi-inspector.js` entry of the
// installation record when MOCHI_INSTALL_RECORD is exported, then the checkout.
// Without the pin, a stale development install would let this suite verify code
// the checkout no longer contains. A caller-provided MOCHI_INSPECTOR_HOST still
// wins, which is what a mutation run against a patched copy needs.
process.env.MOCHI_INSPECTOR_HOST ||= path.resolve(__dirname, "..", "..", "runtime", "mochi-inspector.js");

// Every component in the fixture.
const COMPONENT_TAGS = [
  "inspector-fixture-root",
  "inspector-panel",
  "inspector-leaf",
  "inspector-sibling",
  "inspector-inline",
];

// The manifest is the inspector's only source of identity, so these are the
// exact `ClassName (source.file)` references a click must produce.
const EXPECTED_SOURCE_FILES: Record<string, string> = {
  "inspector-fixture-root": "lib/InspectorFixtureRoot.rb",
  "inspector-panel": "lib/InspectorPanel.rb",
  "inspector-leaf": "lib/InspectorLeaf.rb",
  "inspector-sibling": "lib/InspectorSibling.rb",
  "inspector-inline": "lib/InspectorInlineHost.rb",
};

const MOUNTED_COMPONENTS = 8; // root, panel, leaf, 4 siblings, inline host
const HOLD_MS = 320; // runtime hold delay is 200ms; snapshot well after it
const PINNED_STATUS = "Inspector pinned \u00b7 Esc to close";

test.use({ viewport: { width: 1280, height: 720 } });

// The macOS Command key and Chromium's clipboard permission model are part of
// the contract this story verifies; Firefox and WebKit expose neither the
// `clipboard-read` permission nor a Meta hold. Cowboy's real screens are
// covered by the separate application suite.
test.skip(({ browserName }) => browserName !== "chromium",
  "the inspector contract is verified against Chromium's Meta-key and clipboard model");

type Rect = { left: number; top: number; right: number; bottom: number; width: number; height: number };
type Pill = { label: string; classes: string[]; rect: Rect };
type Overlay = {
  present: boolean;
  display: string;
  pillsVisible: number;
  status: { visible: boolean; text: string };
  breadcrumb: { visible: boolean; chain: string[]; detail: string };
};

// ---------------------------------------------------------------------------
// Fixture plumbing
// ---------------------------------------------------------------------------

async function withInspectorBuild(
  page: Page,
  context: BrowserContext,
  run: (fixture: { manifest: any }) => Promise<void>,
) {
  // The runtime writes through navigator.clipboard first, exactly as a pinned
  // click would; a real permission grant is what makes that path observable.
  await context.grantPermissions(["clipboard-read", "clipboard-write"]);
  await withCompiledProject(fixture, async (baseURL, bundle) => {
    const manifest = JSON.parse(fs.readFileSync(path.join(bundle, "mochi-manifest.json"), "utf8"));
    // An --inspector build is the precondition of every assertion below. Fail
    // here instead of reporting a missing overlay as a runtime defect.
    expect(manifest.inspector_host).toBe("mochi-inspector.js");
    expect(fs.existsSync(path.join(bundle, "mochi-inspector.js"))).toBe(true);

    await page.goto(`${baseURL}/index.html`);
    await waitForFixture(page);
    await run({ manifest });
  }, undefined, ["--inspector"]);
}

async function waitForFixture(page: Page) {
  // The nested leaf only resolves after the root, panel, and leaf descriptors,
  // packages, and styles have loaded, so its label proves the deepest mount.
  await expect(page.locator("inspector-fixture-root").locator("inspector-panel")
    .locator("inspector-leaf").locator(".leaf-button")).toHaveText("Clicks: 0");
  await expect(page.locator("inspector-fixture-root").locator("inspector-sibling")).toHaveCount(4);
  // The overlay root appears when the optional inspector finishes attaching:
  // attach() appends it as its last step, so its presence proves the optional
  // script loaded and ran.
  await expect.poll(() => page.evaluate(() =>
    document.querySelectorAll("[data-mochi-inspector-root]").length)).toBe(1);
}

/** Reads the overlay's observable state without touching inspector internals. */
async function readOverlay(page: Page): Promise<Overlay> {
  return page.evaluate(() => {
    const root = document.querySelector("[data-mochi-inspector-root]") as HTMLElement | null;
    if (!root || !root.shadowRoot) {
      return {
        present: false, display: "absent", pillsVisible: 0,
        status: { visible: false, text: "" },
        breadcrumb: { visible: false, chain: [], detail: "" },
      };
    }
    // checkVisibility() follows display:none ancestors, which is exactly how a
    // hidden overlay becomes non-rendering without mutating its own children.
    const visible = (element: Element | null) => !!element && (element as any).checkVisibility();
    const shadow = root.shadowRoot;
    const status = shadow.querySelector(".status");
    const bar = shadow.querySelector(".crumbs");
    return {
      present: true,
      display: getComputedStyle(root).display,
      pillsVisible: Array.from(shadow.querySelectorAll("button.pill")).filter((pill) => visible(pill)).length,
      status: { visible: visible(status), text: status?.textContent || "" },
      breadcrumb: {
        visible: visible(bar),
        chain: Array.from(shadow.querySelectorAll(".crumb")).map((crumb) => crumb.textContent || ""),
        detail: shadow.querySelector(".detail")?.textContent || "",
      },
    };
  });
}

/** Every pill the user can actually see, with its screen rect. */
async function readPills(page: Page): Promise<Pill[]> {
  return page.evaluate(() => {
    const root = document.querySelector("[data-mochi-inspector-root]") as HTMLElement | null;
    if (!root || !root.shadowRoot) return [];
    return Array.from(root.shadowRoot.querySelectorAll("button.pill"))
      .filter((pill) => (pill as any).checkVisibility())
      .map((pill) => {
        const box = pill.getBoundingClientRect();
        return {
          label: pill.textContent || "",
          classes: String(pill.className).split(/\s+/).filter(Boolean),
          rect: {
            left: box.left, top: box.top, width: box.width, height: box.height,
            right: box.right, bottom: box.bottom,
          },
        };
      });
  });
}

async function overlaySerialization(page: Page): Promise<string> {
  return page.evaluate(() => {
    const root = document.querySelector("[data-mochi-inspector-root]") as HTMLElement | null;
    if (!root || !root.shadowRoot) return "absent";
    return root.style.cssText + "\n" + root.shadowRoot.innerHTML;
  });
}

/**
 * Serializes the app's own layout: every Mochi component host and every element
 * inside its light and shadow trees, plus the document and body rows, with exact
 * rects, attributes, inline styles, scroll metrics, and child counts. Two
 * snapshots must match byte for byte.
 */
async function snapshotLayout(page: Page): Promise<string> {
  return page.evaluate((tags: string[]) => {
    const known = new Set(tags);
    const rows: any[] = [];
    const describe = (element: Element, elementPath: string) => {
      const box = element.getBoundingClientRect();
      const shadow = (element as any).shadowRoot as ShadowRoot | null;
      rows.push({
        path: elementPath,
        tag: element.tagName.toLowerCase(),
        // Exact floats: rounding first could hide a sub-pixel shift.
        rect: [box.left, box.top, box.width, box.height],
        attributes: Array.from(element.attributes).map((attribute) => [attribute.name, attribute.value]),
        inlineStyle: element.getAttribute("style"),
        childNodes: element.childNodes.length,
        children: element.children.length,
        adoptedStyleSheets: shadow ? (shadow.adoptedStyleSheets || []).length : -1,
      });
      if (shadow) {
        rows.push({
          path: `${elementPath}/#shadow`,
          tag: "#shadow-root",
          childNodes: shadow.childNodes.length,
          children: shadow.children.length,
        });
        Array.from(shadow.children).forEach((child, index) => {
          describe(child, `${elementPath}/#shadow/${index}:${child.tagName.toLowerCase()}`);
        });
      }
      Array.from(element.children).forEach((child, index) => {
        describe(child, `${elementPath}/${index}:${child.tagName.toLowerCase()}`);
      });
    };
    const walk = (container: ParentNode, containerPath: string) => {
      Array.from(container.children).forEach((element, index) => {
        const tag = element.tagName.toLowerCase();
        const childPath = `${containerPath}/${index}:${tag}`;
        if (known.has(tag)) {
          // describe() already recurses through the host's whole subtree.
          describe(element, childPath);
          return;
        }
        const shadow = (element as any).shadowRoot as ShadowRoot | null;
        if (shadow) walk(shadow, `${childPath}/#shadow`);
        walk(element, childPath);
      });
    };
    walk(document.body, "body");
    // The app document is part of the layout contract too. An overlay that
    // writes body/documentElement styles, adds flow content of its own, or
    // introduces a scrollbar shifts the application even when every component
    // rect still matches, so those rows are measured with the same strictness.
    // Inspector-owned body children are excluded: the overlay root is allowed
    // to exist, it is just not allowed to hold layout.
    const owned = new Set(Array.from(document.querySelectorAll("[data-mochi-inspector-root]")));
    const describeDocument = (element: Element, elementPath: string) => {
      const box = element.getBoundingClientRect();
      rows.push({
        path: elementPath,
        tag: element.tagName.toLowerCase(),
        rect: [box.left, box.top, box.width, box.height],
        attributes: Array.from(element.attributes).map((attribute) => [attribute.name, attribute.value]),
        inlineStyle: element.getAttribute("style"),
        childNodes: Array.from(element.childNodes).filter((node) => !owned.has(node as Element)).length,
        children: Array.from(element.children).filter((node) => !owned.has(node)).length,
        client: [element.clientWidth, element.clientHeight, element.scrollWidth, element.scrollHeight],
      });
    };
    describeDocument(document.documentElement, "#document");
    describeDocument(document.body, "body");
    return JSON.stringify(rows);
  }, COMPONENT_TAGS);
}

/** First differing row between two snapshots, or null when they are identical. */
function layoutDifference(before: string, after: string): string | null {
  const previous = JSON.parse(before);
  const current = JSON.parse(after);
  if (previous.length !== current.length) {
    return `${previous.length} app nodes became ${current.length} app nodes`;
  }
  for (let index = 0; index < previous.length; index += 1) {
    if (JSON.stringify(previous[index]) !== JSON.stringify(current[index])) {
      return `${previous[index].path}\n  before: ${JSON.stringify(previous[index])}\n  after:  ${JSON.stringify(current[index])}`;
    }
  }
  return null;
}

function hostsIn(snapshot: string): any[] {
  return JSON.parse(snapshot).filter((row: any) => COMPONENT_TAGS.includes(row.tag));
}

/** Viewport rectangle of a component or element, piercing open shadow roots. */
async function locatorRect(page: Page, selector: string): Promise<Rect> {
  const box = await page.locator(selector).boundingBox();
  if (!box) throw new Error(`no bounding box for ${selector}`);
  return {
    left: box.x, top: box.y, width: box.width, height: box.height,
    right: box.x + box.width, bottom: box.y + box.height,
  };
}

async function leafCounter(page: Page): Promise<string> {
  return page.locator("inspector-leaf").locator(".leaf-button").textContent().then((text) => text || "");
}

/** The leaf's authored button, read through its open shadow root. */
async function leafButtonRect(page: Page): Promise<Rect> {
  return page.evaluate(() => {
    const leaf = document.querySelector("inspector-fixture-root")!.shadowRoot!
      .querySelector("inspector-panel")!.shadowRoot!.querySelector("inspector-leaf") as HTMLElement;
    const button = leaf.shadowRoot!.querySelector(".leaf-button")!;
    const box = button.getBoundingClientRect();
    return {
      left: box.left, top: box.top, width: box.width, height: box.height,
      right: box.right, bottom: box.bottom,
    };
  });
}

function center(rect: Rect) {
  return { x: rect.left + rect.width / 2, y: rect.top + rect.height / 2 };
}

function intersects(a: Rect, b: Rect) {
  return a.left < b.right && a.right > b.left && a.top < b.bottom && a.bottom > b.top;
}

async function holdMeta(page: Page) {
  await page.keyboard.down("Meta");
  await page.waitForTimeout(HOLD_MS);
  await expect.poll(() => readPills(page).then((pills) => pills.length)).toBeGreaterThan(0);
}

async function doubleTapMeta(page: Page) {
  await page.keyboard.down("Meta");
  await page.keyboard.up("Meta");
  // Two clean taps inside the 350ms double-tap window; the second one pins.
  await page.waitForTimeout(60);
  await page.keyboard.down("Meta");
  await page.keyboard.up("Meta");
  await expect.poll(() => readOverlay(page).then((state) => state.status.text)).toBe(PINNED_STATUS);
}

function captureFailures(page: Page, failures: string[]) {
  page.on("pageerror", (error) => failures.push(`pageerror: ${error.message}`));
  page.on("console", (message) => {
    if (message.type() === "error") failures.push(`console.error: ${message.text()}`);
  });
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test("holding Meta adds no layout shift and no app DOM mutation", async ({ page, context }) => {
  const failures: string[] = [];
  captureFailures(page, failures);
  setupConsoleLogging(page);

  await withInspectorBuild(page, context, async ({ manifest }) => {
    // The manifest is the overlay's identity source, so assert the fixture
    // really carries the lib/ paths the breadcrumb and clipboard must show.
    for (const tag of COMPONENT_TAGS) {
      const record = manifest.packages[`component:${tag}`];
      expect(record, `manifest is missing component:${tag}`).toBeTruthy();
      expect(record.source.file).toBe(EXPECTED_SOURCE_FILES[tag]);
      expect(record.class_name).toBeTruthy();
    }

    // --- Idle: the inspector is attached, hidden, and inert -----------------
    const idle = await readOverlay(page);
    expect(idle.present).toBe(true);
    expect(idle.display).toBe("none");
    expect(idle.pillsVisible).toBe(0);
    expect(idle.status.visible).toBe(false);
    expect(idle.breadcrumb.visible).toBe(false);

    const before = await snapshotLayout(page);
    expect(hostsIn(before)).toHaveLength(MOUNTED_COMPONENTS);

    // The authored trees, before the inspector is ever shown. Anything the
    // overlay had added at attach time would already be visible here.
    const authored = JSON.parse(before);
    for (const row of authored.filter((entry: any) => entry.tag !== "#shadow-root")) {
      expect(row.inlineStyle, `${row.path} carries an un-authored inline style`).toBeNull();
    }
    const hosts = hostsIn(before);
    // Hosts carry exactly the attributes the app authored and nothing else.
    expect(hosts.map((host: any) => [host.tag, host.attributes])).toEqual([
      ["inspector-fixture-root", []],
      ["inspector-panel", []],
      ["inspector-leaf", [["label", "Leaf"]]],
      ["inspector-sibling", [["id", "sibling-alpha"], ["label", "Alpha"]]],
      ["inspector-sibling", [["id", "sibling-bravo"], ["label", "Bravo"]]],
      ["inspector-sibling", [["id", "sibling-charlie"], ["label", "Charlie"]]],
      ["inspector-sibling", [["id", "sibling-delta"], ["label", "Delta"]]],
      ["inspector-inline", []],
    ]);
    for (const host of hosts) {
      expect(host.children, `${host.tag} gained light-DOM children`).toBe(0);
      expect(host.childNodes, `${host.tag} gained light-DOM nodes`).toBe(0);
    }
    // Shadow trees keep exactly the elements the app authored: the root frame,
    // the panel title plus leaf, the leaf button plus label, two spans per
    // sibling card, and the inline box.
    expect(authored.filter((entry: any) => entry.tag === "#shadow-root")
      .map((entry: any) => entry.children)).toEqual([1, 2, 2, 2, 2, 2, 2, 1]);

    // Exactly one inspector-owned tree, and it lives outside every component.
    const ownership = await page.evaluate((tags: string[]) => {
      const known = new Set(tags);
      const hosts: Element[] = [];
      const collect = (container: ParentNode) => {
        Array.from(container.querySelectorAll("*")).forEach((element) => {
          if (known.has(element.tagName.toLowerCase())) hosts.push(element);
          const shadow = (element as any).shadowRoot as ShadowRoot | null;
          if (shadow) collect(shadow);
        });
      };
      collect(document);
      const root = document.querySelector("[data-mochi-inspector-root]");
      return {
        roots: document.querySelectorAll("[data-mochi-inspector-root]").length,
        parentIsBody: root?.parentElement === document.body,
        nested: hosts.filter((host) => host.querySelector("[data-mochi-inspector-root]") !== null ||
          (host as any).shadowRoot?.querySelector("[data-mochi-inspector-root]") !== null).length,
      };
    }, COMPONENT_TAGS);
    expect(ownership).toEqual({ roots: 1, parentIsBody: true, nested: 0 });

    // --- Held: pills render, wrappers are suppressed, layout is untouched --
    const heldAt = Date.now();
    await holdMeta(page);
    expect(Date.now() - heldAt).toBeGreaterThanOrEqual(250);

    const during = await snapshotLayout(page);
    expect(layoutDifference(before, during), "layout shifted while Meta was held").toBeNull();

    const pills = await readPills(page);
    const labels = pills.map((pill) => pill.label);
    // The full-screen root covers the viewport and has visible Mochi
    // descendants, so its pill is suppressed while every leaf keeps one.
    expect(labels).not.toContain("InspectorFixtureRoot");
    expect(labels.filter((label) => label === "InspectorSibling")).toHaveLength(4);
    expect(labels).toContain("InspectorPanel");
    expect(labels).toContain("InspectorLeaf");
    expect(labels).toContain("InspectorInlineHost");
    expect(pills).toHaveLength(MOUNTED_COMPONENTS - 1);

    const viewport = await page.evaluate(() => ({ width: innerWidth, height: innerHeight }));
    for (const pill of pills) {
      expect(pill.rect.left, `${pill.label} pill left`).toBeGreaterThanOrEqual(0);
      expect(pill.rect.top, `${pill.label} pill top`).toBeGreaterThanOrEqual(0);
      expect(pill.rect.right, `${pill.label} pill right`).toBeLessThanOrEqual(viewport.width);
      expect(pill.rect.bottom, `${pill.label} pill bottom`).toBeLessThanOrEqual(viewport.height);
    }
    for (let a = 0; a < pills.length; a += 1) {
      for (let b = a + 1; b < pills.length; b += 1) {
        expect(intersects(pills[a].rect, pills[b].rect),
          `${pills[a].label} pill overlaps ${pills[b].label} pill`).toBe(false);
      }
    }

    // The 0x0 inline host must be reported at the union of its shadow child.
    const inlineHost = hostsIn(during).find((row: any) => row.tag === "inspector-inline");
    expect(inlineHost.rect).toEqual([0, 0, 0, 0]);
    const shadowBox = JSON.parse(during)
      .find((row: any) => row.path.includes("inspector-inline") && row.tag === "div");
    expect(shadowBox.rect[2]).toBeGreaterThan(0);
    expect(shadowBox.rect[3]).toBeGreaterThan(0);
    const inlinePill = pills.find((pill) => pill.label === "InspectorInlineHost")!;
    expect(inlinePill.rect.left).toBeCloseTo(shadowBox.rect[0] + 2, 0);
    expect(inlinePill.rect.top).toBeCloseTo(shadowBox.rect[1] + 2, 0);

    // --- Hover a component: suppressed ancestor and source file -----------
    const leaf = await locatorRect(page, "inspector-leaf");
    await page.mouse.move(leaf.right - 20, leaf.bottom - 8);
    await expect.poll(() => readOverlay(page).then((state) => state.breadcrumb.chain.join(" > ")))
      .toBe("InspectorFixtureRoot > InspectorPanel > InspectorLeaf");
    const leafCrumb = await readOverlay(page);
    expect(leafCrumb.breadcrumb.visible).toBe(true);
    expect(leafCrumb.breadcrumb.detail).toContain("lib/InspectorLeaf.rb");
    expect(layoutDifference(before, await snapshotLayout(page)), "hovering shifted layout").toBeNull();

    // --- Hover a repeated sibling's pill: own chain and instance ----------
    const alpha = await locatorRect(page, 'inspector-sibling[id="sibling-alpha"]');
    const siblingPill = pills.find((pill) =>
      pill.label === "InspectorSibling" && Math.abs(pill.rect.left - (alpha.left + 2)) < 1)!;
    expect(siblingPill, "sibling-alpha has no anchored pill").toBeTruthy();
    await page.mouse.move(siblingPill.rect.left + 10, siblingPill.rect.top + siblingPill.rect.height / 2);
    await expect.poll(() => readOverlay(page).then((state) => state.breadcrumb.chain.join(" > ")))
      .toBe("InspectorFixtureRoot > InspectorSibling");
    const siblingCrumb = await readOverlay(page);
    expect(siblingCrumb.breadcrumb.detail).toContain("lib/InspectorSibling.rb");
    // Repeated instances stay distinguishable through extracted attributes.
    expect(siblingCrumb.breadcrumb.detail).toContain("id=sibling-alpha");

    // --- Released: identical layout, hidden overlay -------------------------
    await page.keyboard.up("Meta");
    await expect.poll(() => readOverlay(page).then((state) => state.display)).toBe("none");
    const after = await snapshotLayout(page);
    expect(layoutDifference(before, after), "layout shifted after Meta was released").toBeNull();
    expect(await readOverlay(page)).toMatchObject({ pillsVisible: 0, breadcrumb: { visible: false } });
  });

  expect(failures).toEqual([]);
});

test("Meta+K inside the hold window stays an application shortcut", async ({ page, context }) => {
  const failures: string[] = [];
  captureFailures(page, failures);
  setupConsoleLogging(page);

  await withInspectorBuild(page, context, async () => {
    // Sample every animation frame across the chord so a single-frame overlay
    // flash cannot slip between two point-in-time reads.
    await page.evaluate(() => {
      (window as any).__chordSamples = (window as any).__inspectorProbe.sample(700);
    });
    await page.keyboard.down("Meta");
    await page.keyboard.press("k");
    await page.keyboard.up("Meta");

    const samples: string[] = await page.evaluate(() => (window as any).__chordSamples);
    expect(samples.length).toBeGreaterThan(10);
    expect(Array.from(new Set(samples))).toEqual(["none"]);

    const probe = await page.evaluate(() => ({
      count: (window as any).__inspectorProbe.metaKCount(),
      chordMs: (window as any).__inspectorProbe.metaKChordMs(),
      prevented: (window as any).__inspectorProbe.metaKPrevented(),
    }));
    expect(probe.count, "the app never received Meta+K").toBe(1);
    expect(probe.chordMs, "Meta+K did not land inside the 150ms cancellation window")
      .toBeLessThan(150);
    expect(probe.prevented, "the inspector canceled the application shortcut").toBe(false);

    // Nothing survives the chord.
    const state = await readOverlay(page);
    expect(state.display).toBe("none");
    expect(state.pillsVisible).toBe(0);
    expect(state.breadcrumb.visible).toBe(false);

    // Positive control: a plain hold on this same page still arms and shows
    // pills, so the clean sweep above cannot pass because the trigger never ran.
    await holdMeta(page);
    await page.keyboard.up("Meta");
    await expect.poll(() => readOverlay(page).then((overlay) => overlay.display)).toBe("none");
  });

  expect(failures).toEqual([]);
});

test("pinning copies agent references, intercepts clicks, and Escape dismisses", async ({ page, context }) => {
  const failures: string[] = [];
  captureFailures(page, failures);
  setupConsoleLogging(page);

  await withInspectorBuild(page, context, async () => {
    const button = await leafButtonRect(page);
    expect(await leafCounter(page)).toBe("Clicks: 0");

    // --- Double-tap pins ------------------------------------------------
    await doubleTapMeta(page);
    const pinned = await readOverlay(page);
    expect(pinned.display).toBe("block");
    expect(pinned.status).toEqual({ visible: true, text: PINNED_STATUS });
    expect(pinned.pillsVisible).toBe(MOUNTED_COMPONENTS - 1);

    // The leaf pill sits on top of the authored button, so a click there
    // would fire the Ruby handler if the overlay did not own the gesture.
    const leafPill = (await readPills(page)).find((pill) => pill.label === "InspectorLeaf")!;
    const pillCenter = center(leafPill.rect);
    expect(pillCenter.x).toBeGreaterThan(button.left);
    expect(pillCenter.x).toBeLessThan(button.right);
    expect(pillCenter.y).toBeGreaterThan(button.top);
    expect(pillCenter.y).toBeLessThan(button.bottom);

    await page.mouse.click(pillCenter.x, pillCenter.y);
    await expect.poll(() => page.evaluate(() => navigator.clipboard.readText()))
      .toBe("InspectorLeaf (lib/InspectorLeaf.rb)");
    expect(await leafCounter(page), "the pill click reached the app button").toBe("Clicks: 0");
    await expect.poll(async () => (await readPills(page))
      .find((pill) => pill.label === "InspectorLeaf")?.classes ?? []).toContain("selected");

    // A click on the component itself, away from every pill, proves the
    // capture-phase interception rather than the pill's own hit target: the
    // overlay is transparent there, so without interception this event lands
    // on the Ruby button and the counter becomes 1.
    await page.mouse.click(button.right - 8, button.bottom - 8);
    await expect.poll(async () => (await readPills(page))
      .filter((pill) => pill.classes.includes("selected")).map((pill) => pill.label))
      .toEqual(["InspectorLeaf"]);
    expect(await leafCounter(page), "a click inside the active overlay reached the app button")
      .toBe("Clicks: 0");

    // --- Escape dismisses and leaves nothing interactive -----------------
    await page.keyboard.press("Escape");
    await expect.poll(() => readOverlay(page).then((state) => state.display)).toBe("none");
    const dismissed = await readOverlay(page);
    expect(dismissed.pillsVisible).toBe(0);
    expect(dismissed.status.visible).toBe(false);
    expect(dismissed.breadcrumb.visible).toBe(false);
    const hit = await page.evaluate(({ x, y }) => {
      const element = document.elementFromPoint(x, y);
      return element ? element.tagName.toLowerCase() : "";
    }, pillCenter);
    expect(hit, "the dismissed overlay still receives pointer hits").toBe("inspector-fixture-root");

    // Idle means idle: no animation frame rewrites the hidden overlay.
    const quietStart = await overlaySerialization(page);
    await page.waitForTimeout(350);
    expect(await overlaySerialization(page), "the overlay changed while idle").toBe(quietStart);

    // The button under the pill is a real button once the overlay is idle.
    await page.locator("inspector-leaf").locator(".leaf-button").click();
    await expect.poll(() => leafCounter(page)).toBe("Clicks: 1");

    // --- Shift+Click accumulates an ordered multi-line list --------------
    await doubleTapMeta(page);
    const leafPillAgain = (await readPills(page)).find((pill) => pill.label === "InspectorLeaf")!;
    const alpha = await locatorRect(page, 'inspector-sibling[id="sibling-alpha"]');
    const siblingPill = (await readPills(page)).find((pill) =>
      pill.label === "InspectorSibling" && Math.abs(pill.rect.left - (alpha.left + 2)) < 1)!;
    await page.keyboard.down("Shift");
    await page.mouse.click(center(leafPillAgain.rect).x, center(leafPillAgain.rect).y);
    await page.mouse.click(center(siblingPill.rect).x, center(siblingPill.rect).y);
    await page.keyboard.up("Shift");
    await expect.poll(() => page.evaluate(() => navigator.clipboard.readText()))
      .toBe("InspectorLeaf (lib/InspectorLeaf.rb)\nInspectorSibling (lib/InspectorSibling.rb)");
    await expect.poll(async () => (await readPills(page))
      .filter((pill) => pill.classes.includes("selected")).map((pill) => pill.label).sort())
      .toEqual(["InspectorLeaf", "InspectorSibling"]);
    expect(await leafCounter(page), "a Shift+Click reached the app button").toBe("Clicks: 1");

    // A second Shift+Click on the same pill removes the entry, so the
    // accumulation is a real toggle and the copied list shrinks with it.
    await page.keyboard.down("Shift");
    await page.mouse.click(center(siblingPill.rect).x, center(siblingPill.rect).y);
    await page.keyboard.up("Shift");
    await expect.poll(async () => (await readPills(page))
      .filter((pill) => pill.classes.includes("selected")).map((pill) => pill.label))
      .toEqual(["InspectorLeaf"]);
    await expect.poll(() => page.evaluate(() => navigator.clipboard.readText()))
      .toBe("InspectorLeaf (lib/InspectorLeaf.rb)");

    await page.keyboard.press("Escape");
    await expect.poll(() => readOverlay(page).then((state) => state.display)).toBe("none");
    expect((await readOverlay(page)).pillsVisible).toBe(0);
  });

  expect(failures).toEqual([]);
});
