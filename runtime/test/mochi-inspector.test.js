const test = require("node:test");
const assert = require("node:assert/strict");
const inspector = require("../mochi-inspector.js");
const {
  createTriggerController,
  indexManifestComponents,
  collectComponentTree,
  applyWrapperSuppression,
  layoutPills,
  hitTestNode,
  unionRect,
  formatAgentRef,
  createSelection,
  createNodePool,
  createOverlay,
  interceptEvent,
  writeClipboardText
} = inspector._internals;

const VIEWPORT = { width: 1200, height: 800 };
const ROOT_ATTRIBUTE = "data-mochi-inspector-root";

function rect(left, top, width, height) {
  return { left, top, width, height, right: left + width, bottom: top + height };
}

function eventTargetMethods() {
  return {
    listeners: {},
    addEventListener(type, handler) {
      (this.listeners[type] = this.listeners[type] || []).push(handler);
    },
    removeEventListener(type, handler) {
      const list = this.listeners[type] || [];
      const at = list.indexOf(handler);
      if (at !== -1) list.splice(at, 1);
    },
    listenerCount(type) {
      return (this.listeners[type] || []).length;
    }
  };
}

function makeElement(tag, box) {
  const element = Object.assign({
    nodeType: 1,
    tagName: String(tag).toUpperCase(),
    children: [],
    attributes: {},
    style: {},
    className: "",
    textContent: "",
    isConnected: true,
    shadowRoot: null,
    parentNode: null,
    _box: box || rect(0, 0, 0, 0),
    appendChild(child) {
      child.parentNode = this;
      this.children.push(child);
      return child;
    },
    removeChild(child) {
      const at = this.children.indexOf(child);
      if (at !== -1) this.children.splice(at, 1);
      child.parentNode = null;
      return child;
    },
    setAttribute(name, value) { this.attributes[name] = String(value); },
    getAttribute(name) {
      return Object.prototype.hasOwnProperty.call(this.attributes, name) ? this.attributes[name] : null;
    },
    hasAttribute(name) { return Object.prototype.hasOwnProperty.call(this.attributes, name); },
    getBoundingClientRect() { return this._box; },
    attachShadow() {
      const shadow = makeElement("#shadow-root");
      this.shadowRoot = shadow;
      return shadow;
    }
  }, eventTargetMethods());
  let text = "";
  // Assigning textContent replaces children, as it does in the DOM.
  Object.defineProperty(element, "textContent", {
    get() { return text; },
    set(value) {
      text = String(value);
      element.children.length = 0;
    }
  });
  return element;
}

function append(parent) {
  for (let i = 1; i < arguments.length; i++) parent.appendChild(arguments[i]);
  return parent;
}

const MANIFEST = {
  packages: {
    "component:z-root": { kind: "component", tag_name: "z-root", class_name: "ZRoot",
      source: { file: "lib/ZRoot.rb", line: 3 } },
    "component:canvas-screen": { kind: "component", tag_name: "canvas-screen", class_name: "CanvasScreen",
      source: { file: "lib/canvas/CanvasScreen.rb", line: 7 } },
    "component:canvas-node": { kind: "component", tag_name: "canvas-node", class_name: "CanvasNode",
      source: { file: "lib/canvas/CanvasNode.rb", line: 11 } },
    "component:canvas-node-agent": { kind: "component", tag_name: "canvas-node-agent",
      class_name: "CanvasNodeAgent", source: { file: "lib/canvas/nodes/CanvasNodeAgent.rb", line: 1 } },
    "ruby:lib/helper.rb": { kind: "ruby", file: "lib/helper.rb", source: { file: "lib/helper.rb", line: 1 } }
  },
  components: [
    { tag_name: "z-root", class_name: "ZRoot" },
    { tag_name: "canvas-screen", class_name: "CanvasScreen" },
    { tag_name: "canvas-node", class_name: "CanvasNode" },
    { tag_name: "canvas-node-agent", class_name: "CanvasNodeAgent" }
  ]
};

const COMPONENTS = indexManifestComponents(MANIFEST);

// ---- Trigger state machine ------------------------------------------------

function makeTrigger(overrides) {
  let time = 0;
  let nextId = 0;
  const timers = new Map();
  const states = [];
  const controller = createTriggerController(Object.assign({
    holdDelayMs: 200,
    doubleTapMs: 350,
    onStateChange(next, previous) { states.push([previous, next]); },
    setTimer(callback, delay) {
      const id = ++nextId;
      timers.set(id, { callback, at: time + delay });
      return id;
    },
    clearTimer(id) { timers.delete(id); },
    now() { return time; }
  }, overrides || {}));
  return {
    controller,
    timers,
    states,
    get state() { return controller.state(); },
    advance(ms) {
      time += ms;
      let ran = true;
      while (ran) {
        ran = false;
        for (const [id, timer] of Array.from(timers)) {
          if (timer.at <= time) {
            timers.delete(id);
            ran = true;
            timer.callback();
            break;
          }
        }
      }
    }
  };
}

function meta(extra) {
  return Object.assign({ key: "Meta", repeat: false, ctrlKey: false, altKey: false, shiftKey: false }, extra || {});
}

function chord(key, extra) {
  return Object.assign({ key, repeat: false, ctrlKey: false, altKey: false,
    shiftKey: false, metaKey: true }, extra || {});
}

function recordingEvent(extra) {
  return Object.assign({
    prevented: 0,
    stopped: 0,
    propagated: 0,
    preventDefault() { this.prevented++; },
    stopImmediatePropagation() { this.stopped++; },
    stopPropagation() { this.propagated++; }
  }, extra || {});
}

function holdMeta(trigger) {
  trigger.controller.keydown(meta());
  trigger.advance(200);
  assert.equal(trigger.state, "held");
}

function doubleTapMeta(trigger) {
  trigger.controller.keydown(meta());
  trigger.advance(40);
  trigger.controller.keyup(meta());
  trigger.advance(120);
  trigger.controller.keydown(meta());
  assert.equal(trigger.state, "pinned");
}

test("holding Meta arms, fires at the hold delay, and releases to idle", () => {
  const trigger = makeTrigger();
  trigger.controller.keydown(meta());
  assert.equal(trigger.state, "armed");
  assert.equal(trigger.timers.size, 1);
  trigger.advance(199);
  assert.equal(trigger.state, "armed");
  trigger.advance(1);
  assert.equal(trigger.state, "held");
  trigger.controller.keyup(meta());
  assert.equal(trigger.state, "idle");
  assert.equal(trigger.timers.size, 0);
  assert.deepEqual(trigger.states, [["idle", "armed"], ["armed", "held"], ["held", "idle"]]);
});

test("a short Meta tap cancels the hold timer and returns to idle", () => {
  const trigger = makeTrigger();
  trigger.controller.keydown(meta());
  trigger.advance(60);
  trigger.controller.keyup(meta());
  assert.equal(trigger.state, "idle");
  assert.equal(trigger.timers.size, 0);
  trigger.advance(1000);
  assert.equal(trigger.state, "idle");
});

test("Cmd+K, Cmd+A and Cmd+C cancel before the hold delay and never preventDefault", () => {
  for (const name of ["k", "a", "c"]) {
    const trigger = makeTrigger();
    const press = recordingEvent({ key: name });
    trigger.controller.keydown(meta());
    trigger.controller.keydown(press);
    assert.equal(trigger.state, "idle", name);
    assert.equal(trigger.timers.size, 0, name);
    assert.equal(press.prevented, 0, name);
    trigger.advance(1000);
    assert.equal(trigger.state, "idle", name);
  }
});

test("a repeated Meta keydown is ignored", () => {
  const trigger = makeTrigger();
  trigger.controller.keydown(meta({ repeat: true }));
  assert.equal(trigger.state, "idle");
  assert.equal(trigger.timers.size, 0);
});

test("a second Meta tap within the double-tap window pins", () => {
  const trigger = makeTrigger();
  trigger.controller.keydown(meta());
  trigger.advance(40);
  trigger.controller.keyup(meta());
  trigger.advance(200);
  trigger.controller.keydown(meta());
  assert.equal(trigger.state, "pinned");
  assert.equal(trigger.timers.size, 0);
});

test("a slow second Meta tap only arms the hold timer", () => {
  const trigger = makeTrigger();
  trigger.controller.keydown(meta());
  trigger.advance(40);
  trigger.controller.keyup(meta());
  trigger.advance(400);
  trigger.controller.keydown(meta());
  assert.equal(trigger.state, "armed");
});

test("an intervening key clears the double-tap candidate", () => {
  const trigger = makeTrigger();
  trigger.controller.keydown(meta());
  trigger.advance(40);
  trigger.controller.keyup(meta());
  trigger.advance(20);
  trigger.controller.keydown(chord("a"));
  trigger.advance(20);
  trigger.controller.keydown(meta());
  assert.equal(trigger.state, "armed");
  assert.equal(trigger.state === "pinned", false);
});

test("P while held pins and suppresses the browser print shortcut", () => {
  const trigger = makeTrigger();
  holdMeta(trigger);
  const press = recordingEvent({ key: "p", metaKey: true });
  trigger.controller.keydown(press);
  assert.equal(trigger.state, "pinned");
  assert.equal(press.prevented, 1);
});

test("a bare Shift keydown keeps the overlay held for Shift+Click", () => {
  const trigger = makeTrigger();
  holdMeta(trigger);
  trigger.controller.keydown(chord("Shift", { shiftKey: true }));
  assert.equal(trigger.state, "held");
});

test("any other held chord cancels to idle so Cmd+K, Cmd+A and Cmd+C work", () => {
  for (const name of ["k", "a", "c", "Tab"]) {
    const trigger = makeTrigger();
    holdMeta(trigger);
    const press = recordingEvent({ key: name });
    trigger.controller.keydown(press);
    assert.equal(trigger.state, "idle", name);
    assert.equal(press.prevented, 0, name);
  }
});

test("Escape dismisses a pinned overlay without leaking the key", () => {
  const trigger = makeTrigger();
  doubleTapMeta(trigger);
  const press = recordingEvent({ key: "Escape" });
  trigger.controller.keydown(press);
  assert.equal(trigger.state, "idle");
  assert.equal(press.prevented, 1);
  assert.equal(press.propagated, 1);
});

test("screenshot chords keep a pinned overlay visible", () => {
  const trigger = makeTrigger();
  doubleTapMeta(trigger);
  trigger.controller.keydown(chord("4", { shiftKey: true }));
  assert.equal(trigger.state, "pinned");
});

test("a chord pressed while pinned never dismisses the pin on release", () => {
  // The diagram only lets Escape or an uninterrupted Meta tap leave PINNED, so
  // releasing Meta after Cmd+K, Cmd+C or Cmd+Shift+4 must keep the pin.
  for (const press of [chord("k"), chord("c"), chord("4", { shiftKey: true }),
    chord("Shift", { shiftKey: true })]) {
    const trigger = makeTrigger();
    doubleTapMeta(trigger);
    trigger.controller.keydown(meta());
    trigger.advance(30);
    trigger.controller.keydown(press);
    trigger.controller.keyup(meta());
    assert.equal(trigger.state, "pinned", press.key);
  }

  // A held Meta press is not a tap either, even without a chord.
  const held = makeTrigger();
  doubleTapMeta(held);
  held.controller.keydown(meta());
  held.advance(400);
  held.controller.keyup(meta());
  assert.equal(held.state, "pinned");
});

test("a clean Meta tap dismisses a pinned overlay", () => {
  const trigger = makeTrigger();
  doubleTapMeta(trigger);
  trigger.controller.keyup(meta());
  trigger.controller.keydown(meta());
  trigger.advance(50);
  trigger.controller.keyup(meta());
  assert.equal(trigger.state, "idle");
});

test("blur and visibility cancellation clear armed and held but keep a pin", () => {
  const armed = makeTrigger();
  armed.controller.keydown(meta());
  armed.controller.cancel();
  assert.equal(armed.state, "idle");
  assert.equal(armed.timers.size, 0);

  const held = makeTrigger();
  holdMeta(held);
  held.controller.cancel();
  assert.equal(held.state, "idle");
  assert.equal(held.timers.size, 0);

  const pinned = makeTrigger();
  doubleTapMeta(pinned);
  pinned.controller.cancel();
  assert.equal(pinned.state, "pinned");
});

test("reset clears everything including a pin and pending timers", () => {
  const trigger = makeTrigger();
  holdMeta(trigger);
  trigger.controller.reset();
  assert.equal(trigger.state, "idle");
  assert.equal(trigger.timers.size, 0);
  assert.equal(trigger.states[trigger.states.length - 1][1], "idle");
});

// ---- Manifest index ------------------------------------------------------

test("manifest packages index components with source locations", () => {
  assert.equal(COMPONENTS.size, 4);
  const agent = COMPONENTS.get("canvas-node-agent");
  assert.deepEqual(agent, {
    tagName: "canvas-node-agent",
    className: "CanvasNodeAgent",
    sourceFile: "lib/canvas/nodes/CanvasNodeAgent.rb",
    sourceLine: 1
  });
  assert.equal(COMPONENTS.has("ruby:lib/helper.rb"), false);
  assert.equal(COMPONENTS.has("helper"), false);
});

test("a minimal packages table falls back to the component index", () => {
  const index = indexManifestComponents({
    packages: {},
    components: [{ tag_name: "TopBar", class_name: "TopBar", source: { file: "lib/TopBar.rb", line: 9 } }]
  });
  assert.deepEqual(index.get("topbar"), {
    tagName: "TopBar", className: "TopBar", sourceFile: "lib/TopBar.rb", sourceLine: 9
  });
});

// ---- Discovery -----------------------------------------------------------

test("nested open shadow roots produce outermost-to-self ancestor chains", () => {
  const body = makeElement("body");
  const zroot = makeElement("z-root", rect(0, 0, 1200, 800));
  const screen = makeElement("canvas-screen", rect(0, 0, 1200, 800));
  const node = makeElement("canvas-node", rect(40, 40, 200, 120));
  append(body, zroot);
  append(zroot.attachShadow(), screen);
  append(screen.attachShadow(), node);

  const nodes = collectComponentTree(body, COMPONENTS, VIEWPORT);
  assert.deepEqual(nodes.map(entry => entry.className), ["ZRoot", "CanvasScreen", "CanvasNode"]);
  assert.deepEqual(nodes[2].ancestors.map(entry => entry.className),
    ["ZRoot", "CanvasScreen", "CanvasNode"]);
  assert.equal(nodes[2].parent, nodes[1]);
  assert.equal(nodes[0].parent, null);
  assert.equal(nodes[2].sourceFile, "lib/canvas/CanvasNode.rb");
});

test("an inline 0x0 host resolves to the union of visible shadow children", () => {
  const body = makeElement("body");
  const host = makeElement("canvas-node-agent", rect(10, 10, 0, 0));
  append(body, host);
  append(host.attachShadow(),
    makeElement("style", rect(0, 0, 0, 0)),
    makeElement("div", rect(20, 30, 120, 40)),
    makeElement("div", rect(20, 80, 120, 40)),
    makeElement("div", rect(0, 0, 0, 0)));

  const nodes = collectComponentTree(body, COMPONENTS, VIEWPORT);
  assert.equal(nodes.length, 1);
  assert.deepEqual(nodes[0].rect, {
    left: 20, top: 30, width: 120, height: 90, right: 140, bottom: 120
  });
});

test("tiny and off-screen components are culled while their descendants survive", () => {
  const body = makeElement("body");
  const tiny = makeElement("canvas-node", rect(10, 10, 10, 10));
  append(body, tiny);
  const tinyChild = makeElement("canvas-node-agent", rect(60, 60, 100, 40));
  append(tiny.attachShadow(), tinyChild);

  const offscreen = makeElement("canvas-screen", rect(-400, -400, 100, 100));
  append(body, offscreen);
  const visibleChild = makeElement("canvas-node", rect(200, 200, 120, 60));
  append(offscreen.attachShadow(), visibleChild);

  const nodes = collectComponentTree(body, COMPONENTS, VIEWPORT);
  assert.deepEqual(nodes.map(entry => entry.className), ["CanvasNodeAgent", "CanvasNode"]);
  // The culled wrappers stay in the chain so breadcrumbs remain complete.
  assert.deepEqual(nodes[0].ancestors.map(entry => entry.className), ["CanvasNode", "CanvasNodeAgent"]);
  assert.deepEqual(nodes[1].ancestors.map(entry => entry.className), ["CanvasScreen", "CanvasNode"]);
});

test("the inspector overlay root and its subtree are never inspected", () => {
  const body = makeElement("body");
  const overlayRoot = makeElement("div", rect(0, 0, 1200, 800));
  overlayRoot.setAttribute(ROOT_ATTRIBUTE, "");
  const inner = makeElement("z-root", rect(0, 0, 1200, 800));
  append(overlayRoot.attachShadow(), inner);
  append(body, overlayRoot);

  assert.deepEqual(collectComponentTree(body, COMPONENTS, VIEWPORT), []);
});

test("component attributes keep up to three distinguishing values", () => {
  const body = makeElement("body");
  const component = makeElement("canvas-node", rect(10, 10, 100, 100));
  component.setAttribute("id", "node-1");
  component.setAttribute("kind", "agent");
  component.setAttribute("title", "Node one");
  // Allowed names beyond the cap, plus an attribute that is never extracted.
  component.setAttribute("role", "listitem");
  component.setAttribute("data-node-id", "n-9");
  component.setAttribute("class", "ignored");
  append(body, component);

  const nodes = collectComponentTree(body, COMPONENTS, VIEWPORT);
  assert.deepEqual(nodes[0].attrs, { id: "node-1", kind: "agent", title: "Node one" });
});

test("unmounted and disconnected elements are not components", () => {
  const body = makeElement("body");
  const unmounted = makeElement("canvas-node", rect(10, 10, 100, 100));
  unmounted._mochiMountState = "unmounted";
  const detached = makeElement("canvas-node", rect(200, 10, 100, 100));
  detached.isConnected = false;
  append(body, unmounted, detached);
  assert.deepEqual(collectComponentTree(body, COMPONENTS, VIEWPORT), []);
});

test("hit testing prefers the deepest visible component", () => {
  const body = makeElement("body");
  const wrapper = makeElement("z-root", rect(0, 0, 1200, 800));
  const leaf = makeElement("canvas-node", rect(100, 100, 200, 100));
  append(body, wrapper);
  append(wrapper.attachShadow(), leaf);
  const nodes = collectComponentTree(body, COMPONENTS, VIEWPORT);
  assert.equal(hitTestNode(nodes, 150, 150), nodes[1]);
  assert.equal(hitTestNode(nodes, 900, 700), nodes[0]);
  assert.equal(hitTestNode(nodes, 1500, 1500), null);
});

// ---- Suppression & pill layout ------------------------------------------

function treeNode(className, box, parent) {
  const node = {
    element: makeElement(className, box),
    className,
    tagName: className.toLowerCase(),
    sourceFile: "lib/" + className + ".rb",
    rect: box,
    pillRect: null,
    parent: parent || null,
    ancestors: [],
    suppressed: false,
    attrs: {},
    visible: true
  };
  node.ancestors = parent ? parent.ancestors.concat([node]) : [node];
  return node;
}

test("a viewport shell wrapper is suppressed without touching its child", () => {
  const shell = treeNode("ZRoot", rect(0, 0, 1200, 800));
  const child = treeNode("CanvasNode", rect(100, 100, 200, 100), shell);
  applyWrapperSuppression([shell, child], VIEWPORT);
  assert.equal(shell.suppressed, true);
  assert.equal(child.suppressed, false);
  assert.equal(child.ancestors[0], shell);
});

test("a single-child wrapper with a near-identical rect is suppressed", () => {
  const wrapper = treeNode("CanvasNode", rect(100, 100, 200, 100));
  const child = treeNode("CanvasNodeAgent", rect(101, 101, 198, 98), wrapper);
  applyWrapperSuppression([wrapper, child], VIEWPORT);
  assert.equal(wrapper.suppressed, true);
  assert.equal(child.suppressed, false);
});

test("a wrapper whose child is visibly smaller is not suppressed", () => {
  const wrapper = treeNode("CanvasNode", rect(100, 100, 200, 100));
  const child = treeNode("CanvasNodeAgent", rect(100, 100, 150, 100), wrapper);
  applyWrapperSuppression([wrapper, child], VIEWPORT);
  assert.equal(wrapper.suppressed, false);
});

test("a full-screen leaf is never suppressed", () => {
  const leaf = treeNode("EmptyScreen", rect(0, 0, 1200, 800));
  applyWrapperSuppression([leaf], VIEWPORT);
  assert.equal(leaf.suppressed, false);
});

test("repeated siblings each keep their own pill under a suppressed wrapper", () => {
  const wrapper = treeNode("CanvasWorld", rect(0, 0, 1200, 800));
  const siblings = [0, 1, 2, 3].map(index =>
    treeNode("CanvasNodeAgent", rect(20 + index * 120, 40, 100, 60), wrapper));
  const nodes = [wrapper].concat(siblings);
  applyWrapperSuppression(nodes, VIEWPORT);
  assert.equal(wrapper.suppressed, true);
  siblings.forEach(sibling => assert.equal(sibling.suppressed, false));
  assert.equal(siblings[3].ancestors[0], wrapper);
  layoutPills(siblings, VIEWPORT);
  const anchors = new Set(siblings.map(sibling => sibling.pillRect.left));
  assert.equal(anchors.size, 4);
});

test("50 stacked pills never overlap and stay clamped in the viewport", () => {
  const viewport = { width: 1200, height: 1200 };
  const nodes = [];
  for (let index = 0; index < 50; index++) {
    nodes.push(treeNode("Component" + index,
      rect(8 + (index % 5) * 40, 4, 300, 1200)));
  }
  layoutPills(nodes, viewport);
  for (let a = 0; a < nodes.length; a++) {
    const box = nodes[a].pillRect;
    assert.equal(box.height, 18);
    assert.ok(box.left >= 4 && box.top >= 4, "clamped origin");
    assert.ok(box.right <= viewport.width - 4, "clamped right");
    assert.ok(box.bottom <= viewport.height - 4, "clamped bottom");
    for (let b = a + 1; b < nodes.length; b++) {
      const other = nodes[b].pillRect;
      const overlaps = box.left < other.right && box.right > other.left &&
        box.top < other.bottom && box.bottom > other.top;
      assert.equal(overlaps, false, "pills " + a + " and " + b + " overlap");
    }
  }
});

test("pill width estimates grow with the class name", () => {
  const short = treeNode("A", rect(10, 10, 100, 100));
  const long = treeNode("CanvasNodeAgent", rect(10, 200, 100, 100));
  layoutPills([short, long], VIEWPORT);
  assert.equal(short.pillRect.width, 1 * 6.5 + 14);
  assert.equal(long.pillRect.width, "CanvasNodeAgent".length * 6.5 + 14);
  assert.equal(long.pillRect.top, 202);
});

// ---- Pools ---------------------------------------------------------------

test("the node pool reuses nodes and hides surplus entries", () => {
  let created = 0;
  const parent = makeElement("div");
  const pool = createNodePool(() => { created++; return makeElement("div"); }, parent);
  for (let index = 0; index < 10; index++) pool.take(index);
  assert.equal(pool.size(), 10);
  assert.equal(created, 10);
  assert.equal(parent.children.length, 10);

  pool.release(3);
  assert.equal(pool.size(), 10);
  assert.equal(created, 10);
  for (let index = 3; index < 10; index++) {
    assert.equal(parent.children[index].style.display, "none");
  }
  pool.take(0).style.display = "block";
  assert.equal(pool.size(), 10);
  assert.equal(created, 10);
});

function fakeOverlayDocument() {
  const doc = makeElement("#document");
  doc.body = makeElement("body");
  doc.documentElement = { clientWidth: VIEWPORT.width, clientHeight: VIEWPORT.height };
  doc.visibilityState = "visible";
  doc.defaultView = null;
  doc.createElement = tag => makeElement(tag);
  return doc;
}

test("overlay rendering reuses pooled outlines and pills across ticks", () => {
  const doc = fakeOverlayDocument();
  const overlay = createOverlay(doc);
  assert.ok(overlay);
  const nodes = [0, 1, 2, 3, 4].map(index => {
    const node = treeNode("Component" + index, rect(20 + index * 10, 20 + index * 20, 100, 60));
    layoutPills([node], VIEWPORT);
    return node;
  });
  overlay.render({ nodes, pinned: false, selection: createSelection() });
  const first = overlay.poolSizes();
  assert.deepEqual(first, { outlines: 5, pills: 5 });
  overlay.render({ nodes, pinned: false, selection: createSelection() });
  overlay.render({ nodes, pinned: true, selection: createSelection() });
  assert.deepEqual(overlay.poolSizes(), first);
  overlay.render({ nodes: nodes.slice(0, 2), pinned: true, selection: createSelection() });
  assert.deepEqual(overlay.poolSizes(), first);
});

test("overlay shows the pinned chip and toggles its own visibility", () => {
  const doc = fakeOverlayDocument();
  const overlay = createOverlay(doc);
  assert.equal(overlay.root.getAttribute(ROOT_ATTRIBUTE), "");
  overlay.setVisible(true);
  assert.equal(overlay.root.style.display, "block");
  overlay.setVisible(false);
  assert.equal(overlay.root.style.display, "none");
  const layer = overlay.root.shadowRoot.children[1];
  const status = layer.children.filter(child => child.className === "status")[0];
  overlay.render({ nodes: [], pinned: true, selection: createSelection() });
  assert.equal(status.textContent, "Inspector pinned \u00b7 Esc to close");
  overlay.render({ nodes: [], pinned: false, selection: createSelection() });
  assert.equal(status.style.display, "none");
});

test("breadcrumb lists every ancestor plus the source file and three attributes", () => {
  const doc = fakeOverlayDocument();
  const overlay = createOverlay(doc);
  const wrapper = treeNode("ZRoot", rect(0, 0, 1200, 800));
  const leaf = treeNode("CanvasNodeAgent", rect(10, 10, 100, 60), wrapper);
  leaf.sourceFile = "lib/canvas/nodes/CanvasNodeAgent.rb";
  leaf.attrs = { id: "n1", kind: "agent", title: "Node" };

  overlay.setBreadcrumb(leaf);
  const layer = overlay.root.shadowRoot.children[1];
  const bar = layer.children.filter(child => child.className === "crumbs")[0];
  const chain = bar.children[0];
  const detail = bar.children[1];
  assert.deepEqual(chain.children.filter(child => child.className === "crumb")
    .map(child => child.textContent), ["ZRoot", "CanvasNodeAgent"]);
  assert.equal(bar.style.display, "block");
  assert.match(detail.textContent, /lib\/canvas\/nodes\/CanvasNodeAgent\.rb/);
  assert.match(detail.textContent, /id=n1/);

  overlay.setBreadcrumb(null);
  assert.equal(bar.style.display, "none");
});

test("the breadcrumb chain stays put while the pointer is over the bar", () => {
  const doc = fakeOverlayDocument();
  const overlay = createOverlay(doc);
  const layer = overlay.root.shadowRoot.children[1];
  const bar = layer.children.filter(child => child.className === "crumbs")[0];
  const chain = bar.children[0];
  const labels = () => chain.children.filter(child => child.className === "crumb")
    .map(child => child.textContent);
  const wrapper = treeNode("ZRoot", rect(0, 0, 1200, 800));
  const leaf = treeNode("CanvasNode", rect(10, 10, 100, 60), wrapper);
  const other = treeNode("CanvasNodeAgent", rect(20, 20, 50, 30), wrapper);

  overlay.setBreadcrumb(leaf);
  assert.deepEqual(labels(), ["ZRoot", "CanvasNode"]);
  bar.listeners.mouseenter[0]();
  assert.equal(overlay.barHovered(), true);
  overlay.setBreadcrumb(other);
  assert.deepEqual(labels(), ["ZRoot", "CanvasNode"]);

  bar.listeners.mouseleave[0]();
  assert.equal(overlay.barHovered(), false);
  overlay.setBreadcrumb(other);
  assert.deepEqual(labels(), ["ZRoot", "CanvasNodeAgent"]);
});

test("hover highlight renders a box even for a suppressed wrapper", () => {
  const doc = fakeOverlayDocument();
  const overlay = createOverlay(doc);
  const layer = overlay.root.shadowRoot.children[1];
  const hover = layer.children.filter(child => child.className === "hover")[0];
  const wrapper = treeNode("ZRoot", rect(0, 0, 1200, 800));
  overlay.render({ nodes: [], hovered: wrapper, pinned: false, selection: createSelection() });
  assert.equal(hover.style.display, "block");
  assert.equal(hover.style.width, "1200px");
  assert.equal(hover.style.height, "800px");
  overlay.render({ nodes: [], hovered: null, pinned: false, selection: createSelection() });
  assert.equal(hover.style.display, "none");
});

// ---- Copy, selection, interception, clipboard ---------------------------

test("agent references use ClassName (sourceFile) with className fallbacks", () => {
  assert.equal(formatAgentRef({ className: "CanvasNodeAgent",
    sourceFile: "lib/canvas/nodes/CanvasNodeAgent.rb" }),
    "CanvasNodeAgent (lib/canvas/nodes/CanvasNodeAgent.rb)");
  assert.equal(formatAgentRef({ className: "TopBar" }), "TopBar");
  assert.equal(formatAgentRef({ className: "TopBar", sourceFile: "" }), "TopBar");
  assert.equal(formatAgentRef({ tagName: "z-root" }), "z-root");
  assert.equal(formatAgentRef(null), "");
});

test("selection accumulates in click order, toggles off, and clears", () => {
  const selection = createSelection();
  const a = treeNode("A", rect(0, 0, 10, 10));
  const b = treeNode("B", rect(0, 0, 10, 10));
  const c = treeNode("C", rect(0, 0, 10, 10));

  selection.replace(a);
  assert.deepEqual(selection.refs(), ["A (lib/A.rb)"]);
  assert.equal(selection.toggle(b), true);
  assert.equal(selection.toggle(c), true);
  assert.deepEqual(selection.refs(), ["A (lib/A.rb)", "B (lib/B.rb)", "C (lib/C.rb)"]);
  assert.equal(selection.toggle(b), false);
  assert.deepEqual(selection.refs(), ["A (lib/A.rb)", "C (lib/C.rb)"]);
  assert.equal(selection.has(b), false);
  selection.replace(c);
  assert.deepEqual(selection.refs(), ["C (lib/C.rb)"]);
  selection.clear();
  assert.equal(selection.size(), 0);
  assert.deepEqual(selection.refs(), []);
});

test("interception owns active gestures and leaves idle gestures untouched", () => {
  const active = recordingEvent();
  assert.equal(interceptEvent(active, true), true);
  assert.equal(active.prevented, 1);
  assert.equal(active.stopped, 1);

  const idle = recordingEvent();
  assert.equal(interceptEvent(idle, false), false);
  assert.equal(idle.prevented, 0);
  assert.equal(idle.stopped, 0);
  assert.equal(idle.propagated, 0);
});

function clipboardDocument(commandResult) {
  const doc = makeElement("#document");
  doc.body = makeElement("body");
  doc.createElement = tag => makeElement(tag);
  doc.execCommand = function (command) {
    assert.equal(command, "copy");
    this.copied = this.body.children.length ? this.body.children[0].value : null;
    return commandResult;
  };
  return doc;
}

test("clipboard prefers navigator.clipboard.writeText", async () => {
  const writes = [];
  const env = {
    navigator: { clipboard: { writeText(text) { writes.push(text); return Promise.resolve(); } } },
    document: null
  };
  assert.equal(await writeClipboardText("CanvasNodeAgent (lib/agent.rb)", env), true);
  assert.deepEqual(writes, ["CanvasNodeAgent (lib/agent.rb)"]);
});

test("clipboard falls back to a hidden textarea when writeText fails", async () => {
  const doc = clipboardDocument(true);
  const env = {
    navigator: { clipboard: { writeText() { return Promise.reject(new Error("denied")); } } },
    document: doc
  };
  assert.equal(await writeClipboardText("CanvasNode (lib/node.rb)", env), true);
  assert.equal(doc.copied, "CanvasNode (lib/node.rb)");
  assert.equal(doc.body.children.length, 0);
});

test("clipboard falls back when writeText throws synchronously", async () => {
  const doc = clipboardDocument(true);
  const env = {
    navigator: { clipboard: { writeText() { throw new Error("insecure"); } } },
    document: doc
  };
  assert.equal(await writeClipboardText("TopBar (lib/TopBar.rb)", env), true);
  assert.equal(doc.copied, "TopBar (lib/TopBar.rb)");
});

test("clipboard never throws when neither path exists", async () => {
  const env = { navigator: {}, document: { body: makeElement("body"), createElement: null } };
  assert.equal(await writeClipboardText("A", env), false);
  assert.equal(await writeClipboardText("B", { navigator: {}, document: null }), false);
});

// ---- Attach lifecycle ----------------------------------------------------

function installFakeBrowser() {
  const previous = {
    window: global.window,
    document: global.document,
    setTimeout: global.setTimeout,
    clearTimeout: global.clearTimeout,
    requestAnimationFrame: global.requestAnimationFrame,
    cancelAnimationFrame: global.cancelAnimationFrame
  };
  const doc = fakeOverlayDocument();
  const win = Object.assign(eventTargetMethods(), {
    innerWidth: VIEWPORT.width,
    innerHeight: VIEWPORT.height,
    document: doc
  });
  doc.defaultView = win;

  const timers = new Map();
  let timerId = 0;
  let frame = null;
  let frameId = 0;

  global.window = win;
  global.document = doc;
  global.setTimeout = (callback, delay) => {
    const id = ++timerId;
    timers.set(id, { callback, delay });
    return id;
  };
  global.clearTimeout = id => { timers.delete(id); };
  global.requestAnimationFrame = callback => {
    frame = { id: ++frameId, callback };
    return frame.id;
  };
  global.cancelAnimationFrame = id => { if (frame && frame.id === id) frame = null; };

  return {
    win,
    doc,
    timers,
    keydown(event) { (win.listeners.keydown || []).forEach(handler => handler(event)); },
    keyup(event) { (win.listeners.keyup || []).forEach(handler => handler(event)); },
    blur() { (win.listeners.blur || []).forEach(handler => handler()); },
    visibility(state) {
      doc.visibilityState = state;
      (doc.listeners.visibilitychange || []).forEach(handler => handler());
    },
    pointerMove(x, y) {
      (win.listeners.pointermove || []).forEach(handler => handler({ clientX: x, clientY: y }));
    },
    click(event) { (win.listeners.click || []).forEach(handler => handler(event)); },
    runTimers() {
      for (const [id, timer] of Array.from(timers)) {
        timers.delete(id);
        timer.callback();
      }
    },
    pendingFrame() { return frame; },
    runFrame() {
      const current = frame;
      frame = null;
      assert.ok(current, "expected a scheduled frame");
      current.callback();
    },
    overlayRoot() {
      return doc.body.children.filter(child => child.hasAttribute(ROOT_ATTRIBUTE))[0] || null;
    },
    restore() {
      inspector.detach();
      global.window = previous.window;
      global.document = previous.document;
      global.setTimeout = previous.setTimeout;
      global.clearTimeout = previous.clearTimeout;
      global.requestAnimationFrame = previous.requestAnimationFrame;
      global.cancelAnimationFrame = previous.cancelAnimationFrame;
    }
  };
}

test("attach owns no timers, frames, or visible overlay while idle", () => {
  const env = installFakeBrowser();
  try {
    inspector.attach(null, MANIFEST);
    const root = env.overlayRoot();
    assert.ok(root, "overlay root is installed once");
    assert.equal(env.doc.body.children.length, 1);
    assert.equal(root.style.display, "none");
    assert.equal(env.pendingFrame(), null);
    assert.equal(env.timers.size, 0);
    assert.equal(env.win.listenerCount("pointermove"), 0);
    assert.equal(env.win.listenerCount("keydown"), 1);

    // Duplicate attach must not duplicate listeners.
    inspector.attach(null, MANIFEST);
    assert.equal(env.win.listenerCount("keydown"), 1);
    assert.equal(env.doc.body.children.length, 1);
  } finally {
    env.restore();
  }
});

test("holding Meta starts one frame loop and releasing it cancels cleanly", () => {
  const env = installFakeBrowser();
  try {
    inspector.attach(null, MANIFEST);
    const root = env.overlayRoot();
    env.keydown(meta());
    assert.equal(env.timers.size, 1);
    env.runTimers();
    assert.equal(root.style.display, "block");
    assert.equal(env.win.listenerCount("pointermove"), 1);
    assert.ok(env.pendingFrame(), "held state schedules a frame");
    env.runFrame();
    assert.ok(env.pendingFrame(), "each finished frame schedules the next");
    env.runFrame();
    env.keyup(meta());
    assert.equal(root.style.display, "none");
    assert.equal(env.pendingFrame(), null);
    assert.equal(env.win.listenerCount("pointermove"), 0);
    assert.equal(env.win.listenerCount("click"), 0);
    assert.equal(env.timers.size, 0);
  } finally {
    env.restore();
  }
});

test("blur, visibility, Escape, and detach all leave zero pending work", () => {
  const env = installFakeBrowser();
  try {
    inspector.attach(null, MANIFEST);
    const root = env.overlayRoot();

    env.keydown(meta());
    env.runTimers();
    env.runFrame();
    env.blur();
    assert.equal(root.style.display, "none");
    assert.equal(env.pendingFrame(), null);

    env.keydown(meta());
    env.runTimers();
    env.visibility("hidden");
    assert.equal(root.style.display, "none");
    assert.equal(env.pendingFrame(), null);
    env.visibility("visible");

    env.keydown(meta());
    env.runTimers();
    env.keydown({ key: "Escape" });
    assert.equal(root.style.display, "none");
    assert.equal(env.pendingFrame(), null);
    assert.equal(env.timers.size, 0);

    inspector.detach();
    assert.equal(env.overlayRoot(), null);
    assert.equal(env.win.listenerCount("keydown"), 0);
    assert.equal(env.win.listenerCount("keyup"), 0);
    assert.equal(env.win.listenerCount("blur"), 0);
    assert.equal(env.doc.listenerCount("visibilitychange"), 0);
  } finally {
    env.restore();
  }
});

test("a pending hold timer never survives a chord that reaches the app", () => {
  const env = installFakeBrowser();
  try {
    inspector.attach(null, MANIFEST);
    const root = env.overlayRoot();
    env.keydown(meta());
    const press = recordingEvent({ key: "k" });
    env.keydown(press);
    env.runTimers();
    assert.equal(press.prevented, 0);
    assert.equal(root.style.display, "none");
    assert.equal(env.pendingFrame(), null);
    assert.equal(env.timers.size, 0);
  } finally {
    env.restore();
  }
});

test("pinned clicks select, copy, and intercept without reaching the app", async () => {
  const env = installFakeBrowser();
  const writes = [];
  const previousNavigator = global.navigator;
  try {
    Object.defineProperty(global, "navigator", {
      configurable: true,
      value: { clipboard: { writeText(text) { writes.push(text); return Promise.resolve(); } } }
    });
    const body = makeElement("body");
    env.doc.body = body;
    const component = makeElement("canvas-node", rect(40, 40, 240, 120));
    component.setAttribute("id", "node-7");
    append(body, component);

    inspector.attach(null, MANIFEST);
    env.keydown(meta());
    env.runTimers();
    env.pointerMove(100, 100);
    env.runFrame();

    const press = recordingEvent({ clientX: 100, clientY: 100, composedPath: () => [] });
    env.click(press);
    assert.equal(press.prevented, 1);
    assert.equal(press.stopped, 1);
    await Promise.resolve();
    assert.deepEqual(writes, ["CanvasNode (lib/canvas/CanvasNode.rb)"]);
  } finally {
    Object.defineProperty(global, "navigator", { configurable: true, value: previousNavigator });
    env.restore();
  }
});

test("clicking the same component twice with Shift toggles it out of the copy list", async () => {
  const env = installFakeBrowser();
  const writes = [];
  const previousNavigator = global.navigator;
  try {
    Object.defineProperty(global, "navigator", {
      configurable: true,
      value: { clipboard: { writeText(text) { writes.push(text); return Promise.resolve(); } } }
    });
    const body = makeElement("body");
    env.doc.body = body;
    const first = makeElement("canvas-node", rect(40, 40, 200, 120));
    const second = makeElement("canvas-node-agent", rect(40, 240, 200, 120));
    append(body, first, second);
    append(first.attachShadow(), makeElement("div", rect(0, 0, 0, 0)));

    inspector.attach(null, MANIFEST);
    env.keydown(meta());
    env.runTimers();
    env.pointerMove(60, 60);
    env.runFrame();

    env.click(recordingEvent({ clientX: 60, clientY: 60, shiftKey: true }));
    await Promise.resolve();
    assert.deepEqual(writes, ["CanvasNode (lib/canvas/CanvasNode.rb)"]);
    env.click(recordingEvent({ clientX: 60, clientY: 60, shiftKey: true, composedPath: () => [] }));
    await Promise.resolve();
    // The second Shift+Click on the same element removes it, so nothing new is copied.
    assert.deepEqual(writes, ["CanvasNode (lib/canvas/CanvasNode.rb)"]);

    env.pointerMove(60, 260);
    env.runFrame();
    env.click(recordingEvent({ clientX: 60, clientY: 260, shiftKey: true }));
    await Promise.resolve();
    assert.deepEqual(writes, [
      "CanvasNode (lib/canvas/CanvasNode.rb)",
      "CanvasNodeAgent (lib/canvas/nodes/CanvasNodeAgent.rb)"
    ]);
  } finally {
    Object.defineProperty(global, "navigator", { configurable: true, value: previousNavigator });
    env.restore();
  }
});

test("selection styling and the copy flash clear when the overlay idles", () => {
  const env = installFakeBrowser();
  const previousNavigator = global.navigator;
  try {
    Object.defineProperty(global, "navigator", {
      configurable: true,
      value: { clipboard: { writeText() { return Promise.resolve(); } } }
    });
    const body = makeElement("body");
    env.doc.body = body;
    append(body, makeElement("canvas-node", rect(40, 40, 200, 120)));

    inspector.attach(null, MANIFEST);
    env.keydown(meta());
    env.runTimers();
    env.pointerMove(60, 60);
    env.runFrame();

    const layer = env.overlayRoot().shadowRoot.children[1];
    const pill = () => layer.children.filter(child =>
      typeof child.className === "string" && child.className.indexOf("pill") === 0)[0];

    env.click(recordingEvent({ clientX: 60, clientY: 60, composedPath: () => [] }));
    env.runFrame();
    assert.match(pill().className, /selected/);
    assert.match(pill().className, /copied/);

    env.keyup(meta());
    env.keydown(meta());
    env.runTimers();
    env.pointerMove(60, 60);
    env.runFrame();
    assert.doesNotMatch(pill().className, /selected/);
    assert.doesNotMatch(pill().className, /copied/);
  } finally {
    Object.defineProperty(global, "navigator", { configurable: true, value: previousNavigator });
    env.restore();
  }
});

test("idle events pass through untouched", () => {
  const env = installFakeBrowser();
  try {
    const body = makeElement("body");
    env.doc.body = body;
    append(body, makeElement("canvas-node", rect(40, 40, 200, 120)));
    inspector.attach(null, MANIFEST);
    const click = recordingEvent({ clientX: 100, clientY: 100, composedPath: () => [] });
    env.click(click);
    assert.equal(click.prevented, 0);
    assert.equal(click.stopped, 0);
  } finally {
    env.restore();
  }
});

test("unionRect ignores empty input and spans every rect", () => {
  assert.equal(unionRect([]), null);
  assert.deepEqual(unionRect([rect(10, 10, 10, 10), rect(30, 40, 10, 10)]), {
    left: 10, top: 10, width: 30, height: 40, right: 40, bottom: 50
  });
});
