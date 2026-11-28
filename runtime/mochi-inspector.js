// Optional, build-time component inspector. Nothing here runs until the
// manifest names this file and the loader attaches it. While idle the module
// owns no timers, no animation frames, and no pointer listeners; every frame
// reads application geometry in one pass before writing inspector-owned nodes.
(function (global) {
  "use strict";

  var IDLE = "idle", ARMED = "armed", HELD = "held", PINNED = "pinned";
  var ROOT_ATTRIBUTE = "data-mochi-inspector-root";
  var PILL_HEIGHT = 18;
  var MIN_COMPONENT_SIZE = 12;
  var WRAPPER_COVERAGE = 0.9;
  var WRAPPER_TOLERANCE = 4;
  var PILL_NUDGE_LIMIT = 64;
  var PILL_SCAN_LIMIT = 64;
  var COPIED_FLASH_MS = 700;
  var ATTRIBUTE_NAMES = ["id", "name", "kind", "title", "role", "data-node-id", "data-id"];
  var PINNED_STATUS = "Inspector pinned \u00b7 Esc to close";
  var COPIED_STATUS = "Copied";

  var OVERLAY_CSS = [
    ".layer { position: fixed; inset: 0; margin: 0; padding: 0; pointer-events: none;",
    "  color: #f8fafc; text-align: left;",
    "  font-family: ui-monospace, SFMono-Regular, Menlo, monospace; }",
    ".outline { position: fixed; left: 0; top: 0; box-sizing: border-box; pointer-events: none;",
    "  border: 1px solid rgba(56, 189, 248, 0.45); }",
    ".hover { position: fixed; left: 0; top: 0; box-sizing: border-box; display: none;",
    "  pointer-events: none; border: 2px solid #38bdf8; background: rgba(56, 189, 248, 0.10); }",
    ".pill { position: fixed; left: 0; top: 0; box-sizing: border-box; display: none; margin: 0;",
    "  padding: 0 5px; background: #0f172a; color: #f8fafc;",
    "  border: 1px solid rgba(56, 189, 248, 0.7); border-radius: 4px;",
    "  font: 11px/16px ui-monospace, SFMono-Regular, Menlo, monospace;",
    "  pointer-events: auto; cursor: pointer; white-space: nowrap; overflow: hidden; }",
    ".pill.selected { border-color: #fbbf24; }",
    ".pill.copied { border-color: #34d399; }",
    ".crumbs { position: fixed; left: 8px; right: 8px; bottom: 8px; box-sizing: border-box;",
    "  display: none; z-index: 2; padding: 6px 8px; background: rgba(15, 23, 42, 0.94);",
    "  border: 1px solid rgba(56, 189, 248, 0.7); border-radius: 6px; pointer-events: auto;",
    "  font: 11px/16px ui-monospace, SFMono-Regular, Menlo, monospace; }",
    ".chain { display: flex; flex-wrap: wrap; align-items: center; gap: 2px; }",
    ".crumb { margin: 0; padding: 0 2px; border: 0; background: none; color: #7dd3fc;",
    "  font: inherit; cursor: pointer; pointer-events: auto; }",
    ".crumb:hover { color: #f8fafc; text-decoration: underline; }",
    ".sep { color: #64748b; }",
    ".detail { margin-top: 3px; color: #cbd5e1; }",
    ".status { position: fixed; top: 8px; right: 8px; display: none; z-index: 3; padding: 3px 7px;",
    "  background: #0f172a; color: #f8fafc; border: 1px solid rgba(56, 189, 248, 0.7);",
    "  border-radius: 4px; font: 11px/16px ui-monospace, SFMono-Regular, Menlo, monospace;",
    "  pointer-events: none; }"
  ].join("\n");

  function numberOr(value, fallback) {
    return typeof value === "number" && isFinite(value) ? value : fallback;
  }

  function clamp(value, minimum, maximum) {
    if (value < minimum) return minimum;
    if (maximum < minimum) return minimum;
    return value > maximum ? maximum : value;
  }

  // ---- Trigger state machine ------------------------------------------------
  // Pure: every effect arrives through the injected timer and state hooks so
  // the same transitions are exercised headlessly and in the browser.

  function createTriggerController(options) {
    var settings = options || {};
    var holdDelayMs = numberOr(settings.holdDelayMs, 200);
    var doubleTapMs = numberOr(settings.doubleTapMs, 350);
    var onChange = typeof settings.onStateChange === "function" ? settings.onStateChange : function () {};
    var setTimer = typeof settings.setTimer === "function" ? settings.setTimer :
      function (callback, delay) { return global.setTimeout(callback, delay); };
    var clearTimer = typeof settings.clearTimer === "function" ? settings.clearTimer :
      function (id) { if (id !== null && id !== undefined) global.clearTimeout(id); };
    var now = typeof settings.now === "function" ? settings.now : function () { return Date.now(); };

    var state = IDLE;
    var timer = null;
    var metaDownAt = 0;
    // Release time of the previous clean Meta tap; any other key clears it so
    // only two uninterrupted taps can pin.
    var lastCleanTapAt = null;
    var chordTainted = false;
    var pinnedTapPending = false;

    function stopTimer() {
      if (timer === null) return;
      clearTimer(timer);
      timer = null;
    }
    function transition(next) {
      if (next === state) return;
      var previous = state;
      state = next;
      if (state !== ARMED) stopTimer();
      onChange(state, previous);
    }
    function arm() {
      stopTimer();
      timer = setTimer(function () {
        timer = null;
        if (state === ARMED) transition(HELD);
      }, holdDelayMs);
      transition(ARMED);
    }
    function tapRecorded() {
      lastCleanTapAt = now();
    }

    function metaKeyDown(event) {
      if (event.repeat) return;
      if (event.ctrlKey || event.altKey || event.shiftKey) {
        // A modified Meta press is never a hold trigger or a clean tap, so it
        // cannot be the dismissal tap of a pinned overlay either.
        chordTainted = true;
        pinnedTapPending = false;
        lastCleanTapAt = null;
        if (state === ARMED || state === HELD) transition(IDLE);
        return;
      }
      if (state === IDLE || state === ARMED) {
        if (state === IDLE && lastCleanTapAt !== null && now() - lastCleanTapAt <= doubleTapMs) {
          lastCleanTapAt = null;
          metaDownAt = now();
          chordTainted = false;
          transition(PINNED);
          return;
        }
        metaDownAt = now();
        chordTainted = false;
        arm();
        return;
      }
      if (state === PINNED) {
        // A second clean tap dismisses, but only if it stays a tap.
        pinnedTapPending = true;
        metaDownAt = now();
      }
    }

    function metaKeyUp() {
      var elapsed = now() - metaDownAt;
      var tainted = chordTainted;
      chordTainted = false;
      if (state === PINNED) {
        if (pinnedTapPending && !tainted && elapsed <= holdDelayMs) transition(IDLE);
        pinnedTapPending = false;
        return;
      }
      if (state === ARMED) {
        stopTimer();
        transition(IDLE);
        if (!tainted) tapRecorded();
        return;
      }
      if (state === HELD) {
        // Releasing Meta always ends a hands-free activation.
        lastCleanTapAt = null;
        transition(IDLE);
      }
    }

    function otherKeyDown(event) {
      var key = String(event.key);
      if (state === ARMED) {
        // Any second key joins the chord: cancel now and never preventDefault,
        // so Cmd+K / Cmd+C / Cmd+Tab reach the application untouched.
        chordTainted = true;
        lastCleanTapAt = null;
        transition(IDLE);
        return;
      }
      if (state === HELD) {
        if (key === "Shift") {
          // Shift+Click selects without dropping the overlay.
          chordTainted = true;
          return;
        }
        if ((key === "p" || key === "P") && !event.ctrlKey && !event.altKey) {
          if (typeof event.preventDefault === "function") event.preventDefault();
          transition(PINNED);
          return;
        }
        chordTainted = true;
        lastCleanTapAt = null;
        transition(IDLE);
        return;
      }
      if (state === PINNED) {
        if (key === "Escape") {
          if (typeof event.preventDefault === "function") event.preventDefault();
          if (typeof event.stopPropagation === "function") event.stopPropagation();
          transition(IDLE);
          return;
        }
        // Any other key joins the Meta press into a chord, so releasing Meta
        // afterwards must not count as the dismissal tap. Cmd+K, Cmd+C and
        // Cmd+Shift+4 stay usable while the overlay is pinned.
        pinnedTapPending = false;
        return;
      }
      lastCleanTapAt = null;
    }

    return {
      state: function () { return state; },
      isActive: function () { return state === HELD || state === PINNED; },
      keydown: function (event) {
        if (!event || typeof event.key !== "string") return;
        if (event.key === "Meta") metaKeyDown(event);
        else otherKeyDown(event);
      },
      keyup: function (event) {
        if (event && event.key === "Meta") metaKeyUp();
      },
      // Blur and hidden tabs cancel an in-flight activation; a pinned overlay
      // survives because screenshots steal focus.
      cancel: function () {
        chordTainted = false;
        pinnedTapPending = false;
        lastCleanTapAt = null;
        if (state === ARMED || state === HELD) transition(IDLE);
      },
      reset: function () {
        chordTainted = false;
        pinnedTapPending = false;
        lastCleanTapAt = null;
        stopTimer();
        if (state !== IDLE) transition(IDLE);
      }
    };
  }

  // ---- Manifest index & discovery -----------------------------------------

  function sourceOf(value) {
    return value && typeof value === "object" ? value : {};
  }

  function indexManifestComponents(manifest) {
    var index = new Map();
    var packages = manifest && manifest.packages;
    if (packages && typeof packages === "object") {
      Object.keys(packages).forEach(function (id) {
        var pkg = packages[id];
        if (!pkg || typeof pkg !== "object") return;
        // Ruby and style packages share the table; only components carry tags.
        if (pkg.kind && pkg.kind !== "component") return;
        var tag = typeof pkg.tag_name === "string" && pkg.tag_name ? pkg.tag_name :
          (id.indexOf("component:") === 0 ? id.slice("component:".length) : "");
        if (!tag) return;
        var source = sourceOf(pkg.source);
        index.set(tag.toLowerCase(), {
          tagName: tag,
          className: typeof pkg.class_name === "string" ? pkg.class_name : "",
          sourceFile: typeof source.file === "string" ? source.file : "",
          sourceLine: Number.isSafeInteger(source.line) ? source.line : 0
        });
      });
    }
    var components = manifest && manifest.components;
    if (Array.isArray(components)) {
      components.forEach(function (entry) {
        if (!entry || typeof entry.tag_name !== "string" || !entry.tag_name) return;
        var key = entry.tag_name.toLowerCase();
        // The package table carries the source location, so it wins.
        if (index.has(key)) return;
        var source = sourceOf(entry.source);
        index.set(key, {
          tagName: entry.tag_name,
          className: typeof entry.class_name === "string" ? entry.class_name : "",
          sourceFile: typeof source.file === "string" ? source.file : "",
          sourceLine: Number.isSafeInteger(source.line) ? source.line : 0
        });
      });
    }
    return index;
  }

  function elementChildren(container) {
    if (!container) return [];
    var children = container.children;
    if (children && typeof children.length === "number") return children;
    var nodes = container.childNodes, result = [];
    if (nodes && typeof nodes.length === "number") {
      for (var i = 0; i < nodes.length; i++) {
        if (nodes[i] && nodes[i].nodeType === 1) result.push(nodes[i]);
      }
    }
    return result;
  }

  function isInspectorRoot(element) {
    if (!element) return false;
    if (typeof element.hasAttribute === "function") return element.hasAttribute(ROOT_ATTRIBUTE);
    if (typeof element.getAttribute === "function") return element.getAttribute(ROOT_ATTRIBUTE) !== null;
    return false;
  }

  function normalizeRect(value) {
    var left = numberOr(value && value.left, 0);
    var top = numberOr(value && value.top, 0);
    var width = numberOr(value && value.width, 0);
    var height = numberOr(value && value.height, 0);
    return { left: left, top: top, width: width, height: height,
      right: left + width, bottom: top + height };
  }

  function unionRect(rects) {
    var union = null;
    (rects || []).forEach(function (rect) {
      if (!rect) return;
      if (!union) {
        union = { left: rect.left, top: rect.top, right: rect.right, bottom: rect.bottom };
        return;
      }
      if (rect.left < union.left) union.left = rect.left;
      if (rect.top < union.top) union.top = rect.top;
      if (rect.right > union.right) union.right = rect.right;
      if (rect.bottom > union.bottom) union.bottom = rect.bottom;
    });
    if (!union) return null;
    return { left: union.left, top: union.top, width: union.right - union.left,
      height: union.bottom - union.top, right: union.right, bottom: union.bottom };
  }

  // A custom element defaults to display:inline, so an inline host can report
  // 0x0 while its shadow children fill the screen. The union of visible direct
  // shadow children is the honest visual box in that case.
  function shadowChildRects(shadowRoot) {
    var rects = [];
    var children = elementChildren(shadowRoot);
    for (var i = 0; i < children.length; i++) {
      var child = children[i];
      if (!child || typeof child.tagName !== "string") continue;
      var tag = child.tagName.toLowerCase();
      if (tag === "style" || tag === "script" || tag === "template") continue;
      var rect = normalizeRect(typeof child.getBoundingClientRect === "function" ?
        child.getBoundingClientRect() : null);
      if (rect.width < 1 || rect.height < 1) continue;
      rects.push(rect);
    }
    return rects;
  }

  function elementRect(element) {
    var rect = normalizeRect(typeof element.getBoundingClientRect === "function" ?
      element.getBoundingClientRect() : null);
    if ((rect.width < 1 || rect.height < 1) && element.shadowRoot) {
      var union = unionRect(shadowChildRects(element.shadowRoot));
      if (union) return union;
    }
    return rect;
  }

  function visibleInViewport(rect, viewport) {
    if (!rect) return false;
    if (rect.width < MIN_COMPONENT_SIZE || rect.height < MIN_COMPONENT_SIZE) return false;
    var width = numberOr(viewport && viewport.width, 0);
    var height = numberOr(viewport && viewport.height, 0);
    if (width > 0 && !(rect.right > 0 && rect.left < width)) return false;
    if (height > 0 && !(rect.bottom > 0 && rect.top < height)) return false;
    return true;
  }

  function extractAttributes(element) {
    var attrs = {};
    var count = 0;
    for (var i = 0; i < ATTRIBUTE_NAMES.length && count < 3; i++) {
      var name = ATTRIBUTE_NAMES[i];
      var value = typeof element.getAttribute === "function" ? element.getAttribute(name) : null;
      if (value === null || value === undefined || value === "") continue;
      attrs[name] = String(value);
      count++;
    }
    return attrs;
  }

  function componentRecord(element, index) {
    if (!element || typeof element.tagName !== "string") return null;
    if (element.isConnected === false) return null;
    if (element._mochiMountState === "unmounted") return null;
    return index.get(element.tagName.toLowerCase()) || null;
  }

  function collectComponentTree(root, componentIndex, viewport) {
    var result = [];
    if (!root) return result;
    var index = componentIndex instanceof Map ? componentIndex :
      indexManifestComponents(componentIndex || {});
    var view = viewport || { width: 0, height: 0 };

    function visit(container, ancestors) {
      var children = elementChildren(container);
      for (var i = 0; i < children.length; i++) {
        var element = children[i];
        if (!element) continue;
        // The overlay is the only subtree the inspector must never report.
        if (isInspectorRoot(element)) continue;
        var record = componentRecord(element, index);
        var node = null;
        var chain = ancestors;
        if (record) {
          var rect = elementRect(element);
          node = {
            element: element,
            tagName: record.tagName,
            className: record.className,
            sourceFile: record.sourceFile,
            sourceLine: record.sourceLine,
            rect: rect,
            pillRect: null,
            parent: ancestors.length ? ancestors[ancestors.length - 1] : null,
            ancestors: [],
            suppressed: false,
            attrs: extractAttributes(element),
            visible: false
          };
          chain = ancestors.concat([node]);
          node.ancestors = chain;
          node.visible = visibleInViewport(rect, view);
          if (node.visible) result.push(node);
        }
        if (element.shadowRoot) visit(element.shadowRoot, chain);
        visit(element, chain);
      }
    }

    visit(root, []);
    return result;
  }

  // ---- Wrapper suppression -------------------------------------------------

  function descendantsOf(children, node) {
    var found = [];
    var pending = (children.get(node) || []).slice();
    while (pending.length) {
      var child = pending.shift();
      found.push(child);
      var nested = children.get(child);
      if (nested) pending = pending.concat(nested);
    }
    return found;
  }

  function coversViewport(rect, width, height) {
    if (width <= 0 || height <= 0) return false;
    return rect.width >= width * WRAPPER_COVERAGE && rect.height >= height * WRAPPER_COVERAGE;
  }

  function matchesWithin(wrapper, union, tolerance) {
    return Math.abs(wrapper.left - union.left) <= tolerance &&
      Math.abs(wrapper.top - union.top) <= tolerance &&
      Math.abs(wrapper.right - union.right) <= tolerance &&
      Math.abs(wrapper.bottom - union.bottom) <= tolerance;
  }

  function applyWrapperSuppression(nodes, viewport) {
    var list = Array.isArray(nodes) ? nodes : [];
    var children = new Map();
    list.forEach(function (node) {
      if (!node || !node.parent) return;
      var bucket = children.get(node.parent);
      if (!bucket) { bucket = []; children.set(node.parent, bucket); }
      bucket.push(node);
    });
    var width = numberOr(viewport && viewport.width, 0);
    var height = numberOr(viewport && viewport.height, 0);
    list.forEach(function (node) {
      if (!node || !node.rect) return;
      node.suppressed = false;
      var descendants = descendantsOf(children, node);
      // A leaf keeps its pill even when it fills the viewport.
      if (!descendants.length) return;
      if (coversViewport(node.rect, width, height)) { node.suppressed = true; return; }
      var union = unionRect(descendants.map(function (child) { return child.rect; }));
      if (union && matchesWithin(node.rect, union, WRAPPER_TOLERANCE)) node.suppressed = true;
    });
    return list;
  }

  // ---- Pill layout ---------------------------------------------------------

  function pillWidth(node) {
    var label = node && (node.className || node.tagName) || "";
    return label.length * 6.5 + 14;
  }

  function pillBox(left, top, width, height) {
    return { left: left, top: top, width: width, height: height,
      right: left + width, bottom: top + height };
  }

  // Two pixels of margin keeps neighbouring chips legible without wasting room.
  function overlappingPill(placed, left, top, width, height) {
    for (var i = 0; i < placed.length; i++) {
      var box = placed[i];
      if (left < box.left + box.width + 2 && left + width + 2 > box.left &&
          top < box.top + box.height + 2 && top + height + 2 > box.top) return box;
    }
    return null;
  }

  function placePill(placed, anchorX, anchorY, width, height, rect, viewportWidth, viewportHeight) {
    var x = anchorX, y = anchorY;
    var maximumX = viewportWidth > 0 ? viewportWidth - 4 : anchorX + width * 4;
    // Nudging stays inside the component unless the anchor row is full; the
    // bounded scan below is the only path that may leave it.
    var bottomLimit = viewportHeight > 0 ? Math.min(rect.bottom, viewportHeight - 4) : rect.bottom;
    for (var attempt = 0; attempt < PILL_NUDGE_LIMIT; attempt++) {
      var hit = overlappingPill(placed, x, y, width, height);
      if (!hit) return pillBox(x, y, width, height);
      var down = hit.top + hit.height + 3;
      if (down + height <= bottomLimit) { y = down; continue; }
      var right = hit.left + hit.width + 4;
      if (right + width <= maximumX) { x = right; y = anchorY; continue; }
      break;
    }
    // Bounded downward scan is the last resort. The cap trades the no-overlap
    // guarantee for bounded work: past roughly a screenful of pills sharing one
    // anchor the scan repeats positions and the pill is placed at its anchor.
    var step = height + 3;
    var scanY = anchorY;
    for (var scan = 0; scan < PILL_SCAN_LIMIT; scan++) {
      if (!overlappingPill(placed, x, scanY, width, height)) return pillBox(x, scanY, width, height);
      scanY += step;
      if (viewportHeight > 0 && scanY + height > viewportHeight - 4) scanY = 4;
    }
    return pillBox(x, anchorY, width, height);
  }

  function layoutPills(visibleNodes, viewport) {
    var nodes = Array.isArray(visibleNodes) ? visibleNodes : [];
    var width = numberOr(viewport && viewport.width, 0);
    var height = numberOr(viewport && viewport.height, 0);
    var placed = [];
    var ordered = nodes.slice().sort(function (a, b) {
      var left = a.rect || {}, right = b.rect || {};
      if (left.top !== right.top) return left.top - right.top;
      if (left.left !== right.left) return left.left - right.left;
      // Stable tie-break keeps two instances with identical anchors ordered.
      return String(a.className || "").localeCompare(String(b.className || ""));
    });
    ordered.forEach(function (node) {
      if (!node || !node.rect) return;
      var pillW = pillWidth(node);
      var anchorX = clamp(node.rect.left + 2, 4, width - pillW - 4);
      var anchorY = clamp(node.rect.top + 2, 4, height - PILL_HEIGHT - 4);
      node.pillRect = placePill(placed, anchorX, anchorY, pillW, PILL_HEIGHT, node.rect, width, height);
      placed.push(node.pillRect);
    });
    return nodes;
  }

  function hitTestNode(nodes, x, y) {
    var best = null, bestDepth = -1, bestArea = Infinity;
    (nodes || []).forEach(function (node) {
      var rect = node && node.rect;
      if (!rect || node.visible === false) return;
      if (x < rect.left || y < rect.top || x > rect.right || y > rect.bottom) return;
      var depth = node.ancestors ? node.ancestors.length : 1;
      var area = rect.width * rect.height;
      if (depth > bestDepth || (depth === bestDepth && area < bestArea)) {
        best = node; bestDepth = depth; bestArea = area;
      }
    });
    return best;
  }

  // ---- Copy, selection, clipboard -----------------------------------------

  function formatAgentRef(node) {
    if (!node) return "";
    var name = node.className || node.tagName || "";
    var file = typeof node.sourceFile === "string" ? node.sourceFile : "";
    return file ? name + " (" + file + ")" : name;
  }

  function createSelection() {
    var entries = [];
    function indexOf(element) {
      for (var i = 0; i < entries.length; i++) if (entries[i].element === element) return i;
      return -1;
    }
    return {
      size: function () { return entries.length; },
      has: function (node) { return !!node && indexOf(node.element) !== -1; },
      elements: function () { return entries.map(function (entry) { return entry.element; }); },
      refs: function () { return entries.map(function (entry) { return entry.ref; }); },
      toggle: function (node) {
        if (!node) return false;
        var at = indexOf(node.element);
        if (at !== -1) { entries.splice(at, 1); return false; }
        entries.push({ element: node.element, ref: formatAgentRef(node) });
        return true;
      },
      replace: function (node) {
        entries = node ? [{ element: node.element, ref: formatAgentRef(node) }] : [];
      },
      clear: function () { entries = []; }
    };
  }

  // Capture-phase helper: active inspection owns the gesture, idle inspection
  // must not touch the event at all.
  function interceptEvent(event, active) {
    if (!active || !event) return false;
    if (typeof event.preventDefault === "function") event.preventDefault();
    if (typeof event.stopImmediatePropagation === "function") event.stopImmediatePropagation();
    else if (typeof event.stopPropagation === "function") event.stopPropagation();
    return true;
  }

  function legacyCopy(text, doc) {
    if (!doc || typeof doc.createElement !== "function" || !doc.body) return false;
    var area = null;
    try {
      area = doc.createElement("textarea");
      area.value = text;
      area.setAttribute("readonly", "");
      if (area.style) {
        area.style.position = "fixed";
        area.style.top = "0";
        area.style.left = "0";
        area.style.opacity = "0";
        area.style.pointerEvents = "none";
      }
      doc.body.appendChild(area);
      if (typeof area.select === "function") area.select();
      if (typeof area.setSelectionRange === "function") area.setSelectionRange(0, text.length);
      return typeof doc.execCommand === "function" && doc.execCommand("copy") === true;
    } catch (error) {
      return false;
    } finally {
      if (area && area.parentNode) area.parentNode.removeChild(area);
    }
  }

  // Resolves true when the text reached either clipboard path and false when
  // neither is available; it never throws into the inspector's click handler.
  function writeClipboardText(text, env) {
    var value = typeof text === "string" ? text :
      (text === null || text === undefined ? "" : String(text));
    var environment = env || {};
    var nav = environment.navigator || global.navigator;
    var doc = environment.document || global.document;
    var PromiseType = global.Promise;
    function fallback() { return legacyCopy(value, doc); }
    if (nav && nav.clipboard && typeof nav.clipboard.writeText === "function") {
      try {
        var pending = nav.clipboard.writeText(value);
        if (pending && typeof pending.then === "function") {
          return pending.then(function () { return true; }, function () { return fallback(); });
        }
        return PromiseType.resolve(true);
      } catch (error) {
        return PromiseType.resolve(fallback());
      }
    }
    return PromiseType.resolve(fallback());
  }

  function createNodePool(create, parent) {
    var nodes = [];
    return {
      size: function () { return nodes.length; },
      take: function (index) {
        if (index < nodes.length) return nodes[index];
        while (nodes.length <= index) {
          var node = create();
          nodes.push(node);
          if (parent && typeof parent.appendChild === "function") parent.appendChild(node);
        }
        return nodes[index];
      },
      release: function (count) {
        for (var i = count; i < nodes.length; i++) {
          if (nodes[i].style && nodes[i].style.display !== "none") nodes[i].style.display = "none";
        }
      }
    };
  }

  // ---- Overlay -------------------------------------------------------------

  function toggleClass(element, name, on) {
    var current = typeof element.className === "string" ? element.className : "";
    var names = current ? current.split(/\s+/) : [];
    var at = names.indexOf(name);
    if (on && at === -1) names.push(name);
    else if (!on && at !== -1) names.splice(at, 1);
    else return;
    element.className = names.join(" ");
  }

  function placeBox(element, cache, index, rect) {
    var left = Math.round(rect.left), top = Math.round(rect.top);
    var width = Math.max(0, Math.round(rect.width));
    var height = Math.max(0, Math.round(rect.height));
    if (element.style.display !== "block") element.style.display = "block";
    var last = cache[index];
    if (last && last.left === left && last.top === top && last.width === width && last.height === height) return;
    cache[index] = { left: left, top: top, width: width, height: height };
    element.style.transform = "translate3d(" + left + "px," + top + "px,0)";
    element.style.width = width + "px";
    element.style.height = height + "px";
  }

  function createOverlay(doc) {
    if (!doc || typeof doc.createElement !== "function" || !doc.body) return null;
    var root = doc.createElement("div");
    if (!root || typeof root.attachShadow !== "function") return null;
    root.setAttribute(ROOT_ATTRIBUTE, "");
    root.style.cssText = "all: initial; position: fixed; inset: 0; z-index: 2147483647;" +
      " pointer-events: none; display: none;";
    root.style.display = "none";
    var shadow = root.attachShadow({ mode: "open" });
    var style = doc.createElement("style");
    style.textContent = OVERLAY_CSS;
    shadow.appendChild(style);
    var layer = doc.createElement("div");
    layer.className = "layer";
    shadow.appendChild(layer);

    var outlinePool = createNodePool(function () {
      var node = doc.createElement("div");
      node.className = "outline";
      return node;
    }, layer);
    var hover = doc.createElement("div");
    hover.className = "hover";
    layer.appendChild(hover);
    var pillPool = createNodePool(function () {
      var node = doc.createElement("button");
      node.className = "pill";
      node.setAttribute("type", "button");
      return node;
    }, layer);
    var bar = doc.createElement("div");
    bar.className = "crumbs";
    layer.appendChild(bar);
    var chain = doc.createElement("div");
    chain.className = "chain";
    bar.appendChild(chain);
    var detail = doc.createElement("div");
    detail.className = "detail";
    bar.appendChild(detail);
    var status = doc.createElement("div");
    status.className = "status";
    layer.appendChild(status);

    var outlineCache = [], pillCache = [], hoverCache = [];
    var breadcrumbElement = null;
    var barHovered = false;
    var crumbHandler = null;

    function setStatus(options) {
      var text = options && options.copied ? COPIED_STATUS :
        (options && options.pinned ? PINNED_STATUS : "");
      if (status.textContent !== text) status.textContent = text;
      var display = text ? "block" : "none";
      if (status.style.display !== display) status.style.display = display;
    }

    function render(options) {
      var nodes = options && options.nodes || [];
      var selection = options && options.selection;
      var copied = options && options.copied;
      var index, node, element, shown = 0;
      for (index = 0; index < nodes.length; index++) {
        node = nodes[index];
        if (!node || !node.rect) continue;
        element = outlinePool.take(shown);
        placeBox(element, outlineCache, shown, node.rect);
        shown++;
      }
      outlinePool.release(shown);
      var pills = 0;
      for (index = 0; index < nodes.length; index++) {
        node = nodes[index];
        if (!node || !node.pillRect) continue;
        element = pillPool.take(pills);
        placeBox(element, pillCache, pills, node.pillRect);
        var label = node.className || node.tagName || "";
        if (element.textContent !== label) element.textContent = label;
        element.__mochiInspectorNode = node;
        toggleClass(element, "selected", !!(selection && selection.has(node)));
        toggleClass(element, "copied", !!copied && copied === node.element);
        pills++;
      }
      pillPool.release(pills);
      var hovered = options && options.hovered;
      if (hovered && hovered.rect) placeBox(hover, hoverCache, 0, hovered.rect);
      else if (hover.style.display !== "none") hover.style.display = "none";
      setStatus(options);
    }

    function setBreadcrumb(node) {
      // Keep the chain clickable while the pointer travels inside the bar.
      if (!node && barHovered) return;
      var element = node ? node.element : null;
      if (element === breadcrumbElement) {
        if (!node) { if (bar.style.display !== "none") bar.style.display = "none"; }
        return;
      }
      breadcrumbElement = element;
      chain.textContent = "";
      if (!node) { bar.style.display = "none"; return; }
      var ancestors = node.ancestors && node.ancestors.length ? node.ancestors : [node];
      ancestors.forEach(function (ancestor, index) {
        if (index) {
          var separator = doc.createElement("span");
          separator.className = "sep";
          separator.textContent = "\u203a";
          chain.appendChild(separator);
        }
        var crumb = doc.createElement("button");
        crumb.className = "crumb";
        crumb.setAttribute("type", "button");
        crumb.textContent = ancestor.className || ancestor.tagName || "component";
        crumb.__mochiInspectorNode = ancestor;
        if (typeof crumb.addEventListener === "function") {
          crumb.addEventListener("mouseover", function () {
            if (crumbHandler) crumbHandler(ancestor);
          });
        }
        chain.appendChild(crumb);
      });
      var bits = [];
      if (node.sourceFile) bits.push(node.sourceFile);
      var attrs = node.attrs || {};
      Object.keys(attrs).forEach(function (name) { bits.push(name + "=" + attrs[name]); });
      detail.textContent = bits.join("  ");
      bar.style.display = "block";
    }

    if (typeof bar.addEventListener === "function") {
      bar.addEventListener("mouseenter", function () { barHovered = true; });
      bar.addEventListener("mouseleave", function () {
        barHovered = false;
        if (crumbHandler) crumbHandler(null);
      });
    }

    return {
      root: root,
      setVisible: function (visible) {
        var display = visible ? "block" : "none";
        if (root.style.display !== display) root.style.display = display;
        if (!visible) {
          // A hidden overlay cannot receive the mouseleave that would clear
          // this, so settle the breadcrumb back to its empty state here.
          barHovered = false;
          breadcrumbElement = null;
          if (bar.style.display !== "none") bar.style.display = "none";
          if (hover.style.display !== "none") hover.style.display = "none";
        }
      },
      render: render,
      setBreadcrumb: setBreadcrumb,
      setCrumbHandler: function (handler) { crumbHandler = handler; },
      barHovered: function () { return barHovered; },
      poolSizes: function () { return { outlines: outlinePool.size(), pills: pillPool.size() }; },
      destroy: function () {
        root.style.display = "none";
        if (root.parentNode && typeof root.parentNode.removeChild === "function") {
          root.parentNode.removeChild(root);
        }
      }
    };
  }

  // ---- Session -------------------------------------------------------------

  var session = null;

  function resolveDocument(loader) {
    var doc = loader && loader.document;
    if (!doc) {
      var win = global.window;
      doc = (win && win.document) || global.document;
    }
    return doc || null;
  }

  function resolveWindow(doc) {
    if (doc && doc.defaultView) return doc.defaultView;
    return global.window || global;
  }

  function viewportOf(doc) {
    var width = 0, height = 0;
    var win = global.window;
    if (win && numberOr(win.innerWidth, 0) > 0) width = win.innerWidth;
    if (win && numberOr(win.innerHeight, 0) > 0) height = win.innerHeight;
    var root = doc && doc.documentElement;
    if (!width && root) width = numberOr(root.clientWidth, 0);
    if (!height && root) height = numberOr(root.clientHeight, 0);
    return { width: width, height: height };
  }

  function addListener(target, type, handler, capture, records, passive) {
    if (!target || typeof target.addEventListener !== "function") return;
    var options = passive ? { capture: !!capture, passive: true } : !!capture;
    target.addEventListener(type, handler, options);
    records.push({ target: target, type: type, handler: handler, options: options });
  }

  function removeListeners(records) {
    while (records.length) {
      var record = records.pop();
      if (typeof record.target.removeEventListener === "function") {
        record.target.removeEventListener(record.type, record.handler, record.options);
      }
    }
  }

  function startFrame(current) {
    if (current.frame !== null) return;
    if (typeof global.requestAnimationFrame !== "function") return;
    current.frame = global.requestAnimationFrame(function () { runFrame(current); });
  }

  function stopFrame(current) {
    if (current.frame === null) return;
    if (typeof global.cancelAnimationFrame === "function") global.cancelAnimationFrame(current.frame);
    current.frame = null;
  }

  function runFrame(current) {
    current.frame = null;
    if (!current.active || current !== session) return;
    try {
      renderFrame(current);
    } catch (error) {
      // An inspector fault hides the overlay instead of disturbing the app.
      stopFrame(current);
      current.overlay.setVisible(false);
      current.active = false;
      return;
    }
    if (current.active) startFrame(current);
  }

  function pillNodeAt(nodes, point) {
    for (var i = 0; i < nodes.length; i++) {
      var box = nodes[i].pillRect;
      if (!box) continue;
      if (point.x >= box.left - 2 && point.x <= box.right + 2 &&
          point.y >= box.top - 2 && point.y <= box.bottom + 2) return nodes[i];
    }
    return null;
  }

  function pointerNode(current, nodes) {
    if (!current.pointer) return null;
    var pill = pillNodeAt(nodes, current.pointer);
    if (pill) return pill;
    return hitTestNode(nodes, current.pointer.x, current.pointer.y);
  }

  function copiedElement(current) {
    if (!current.copied) return null;
    if (current.copied.until > Date.now()) return current.copied.element;
    current.copied = null;
    return null;
  }

  function renderFrame(current) {
    var viewport = viewportOf(current.doc);
    var nodes = collectComponentTree(current.root, current.index, viewport);
    applyWrapperSuppression(nodes, viewport);
    var shown = [];
    for (var i = 0; i < nodes.length; i++) if (!nodes[i].suppressed) shown.push(nodes[i]);
    layoutPills(shown, viewport);
    var under = pointerNode(current, shown);
    current.shown = shown;
    current.nodes = nodes;
    current.hovered = current.crumbNode || under;
    current.overlay.render({
      nodes: shown,
      hovered: current.hovered,
      selection: current.selection,
      pinned: current.controller.state() === PINNED,
      copied: copiedElement(current)
    });
    current.overlay.setBreadcrumb(under);
  }

  function pointerCoordinates(event) {
    if (!event) return null;
    var x = event.clientX, y = event.clientY;
    if (typeof x !== "number" || typeof y !== "number") return null;
    return { x: x, y: y };
  }

  function clickTargetNode(event) {
    if (!session) return null;
    var path = typeof event.composedPath === "function" ? event.composedPath() : null;
    if (path) {
      for (var i = 0; i < path.length; i++) {
        var marker = path[i] && path[i].__mochiInspectorNode;
        if (marker) return marker;
      }
    }
    var point = pointerCoordinates(event);
    if (!point) return null;
    return hitTestNode(session.shown || [], point.x, point.y);
  }

  function onKeyDown(event) {
    if (session) session.controller.keydown(event);
  }

  function onKeyUp(event) {
    if (session) session.controller.keyup(event);
  }

  function onBlur() {
    if (session) session.controller.cancel();
  }

  function onVisibilityChange() {
    if (session && session.doc && session.doc.visibilityState === "hidden") {
      session.controller.cancel();
    }
  }

  function onPointerMove(event) {
    if (!session || !session.active) return;
    var point = pointerCoordinates(event);
    if (point) session.pointer = point;
  }

  function onPointerPress(event) {
    if (!session || !session.active) return;
    if (!clickTargetNode(event)) return;
    interceptEvent(event, true);
  }

  function onPointerClick(event) {
    if (!session || !session.active) return;
    var node = clickTargetNode(event);
    if (!node) return;
    interceptEvent(event, true);
    var additive = !!event.shiftKey;
    if (additive) session.selection.toggle(node);
    else session.selection.replace(node);
    var refs = session.selection.refs();
    if (refs.length) {
      writeClipboardText(refs.join("\n"), { navigator: global.navigator, document: session.doc });
      session.copied = { element: node.element, until: Date.now() + COPIED_FLASH_MS };
    } else {
      session.copied = null;
    }
  }

  function setActiveListeners(current, active) {
    if (active === current.pointerListening) return;
    if (active) {
      addListener(current.win, "pointermove", onPointerMove, true, current.listeners, true);
      addListener(current.win, "pointerdown", onPointerPress, true, current.listeners);
      addListener(current.win, "mousedown", onPointerPress, true, current.listeners);
      addListener(current.win, "click", onPointerClick, true, current.listeners);
    } else {
      var kept = [];
      current.listeners.forEach(function (record) {
        if (record.type === "pointermove" || record.type === "pointerdown" ||
            record.type === "mousedown" || record.type === "click") {
          if (typeof record.target.removeEventListener === "function") {
            record.target.removeEventListener(record.type, record.handler, record.options);
          }
        } else {
          kept.push(record);
        }
      });
      current.listeners = kept;
    }
    current.pointerListening = active;
  }

  function handleStateChange(next) {
    if (!session) return;
    var active = next === HELD || next === PINNED;
    session.active = active;
    setActiveListeners(session, active);
    if (active) {
      session.overlay.setVisible(true);
      startFrame(session);
      return;
    }
    stopFrame(session);
    session.pointer = null;
    session.crumbNode = null;
    session.hovered = null;
    session.shown = [];
    session.nodes = [];
    session.selection.clear();
    session.copied = null;
    session.overlay.setBreadcrumb(null);
    session.overlay.setVisible(false);
  }

  function attach(loader, manifest) {
    if (session) return publicApi;
    var doc = resolveDocument(loader);
    if (!doc || !doc.body) return null;
    var overlay = createOverlay(doc);
    if (!overlay) return null;
    var current = {
      doc: doc,
      win: resolveWindow(doc),
      root: doc.body,
      overlay: overlay,
      index: indexManifestComponents(manifest || {}),
      selection: createSelection(),
      controller: null,
      nodes: [],
      shown: [],
      hovered: null,
      pointer: null,
      crumbNode: null,
      copied: null,
      frame: null,
      active: false,
      pointerListening: false,
      listeners: []
    };
    current.controller = createTriggerController({ onStateChange: handleStateChange });
    session = current;
    doc.body.appendChild(overlay.root);
    overlay.setCrumbHandler(function (node) { if (session) session.crumbNode = node; });
    addListener(current.win, "keydown", onKeyDown, true, current.listeners);
    addListener(current.win, "keyup", onKeyUp, true, current.listeners);
    addListener(current.win, "blur", onBlur, false, current.listeners);
    addListener(doc, "visibilitychange", onVisibilityChange, false, current.listeners);
    return publicApi;
  }

  function detach() {
    if (!session) return;
    var current = session;
    session = null;
    current.controller.reset();
    stopFrame(current);
    removeListeners(current.listeners);
    current.pointerListening = false;
    current.selection.clear();
    current.overlay.destroy();
  }

  var internals = {
    STATES: { IDLE: IDLE, ARMED: ARMED, HELD: HELD, PINNED: PINNED },
    createTriggerController: createTriggerController,
    indexManifestComponents: indexManifestComponents,
    collectComponentTree: collectComponentTree,
    applyWrapperSuppression: applyWrapperSuppression,
    layoutPills: layoutPills,
    hitTestNode: hitTestNode,
    unionRect: unionRect,
    formatAgentRef: formatAgentRef,
    createSelection: createSelection,
    createNodePool: createNodePool,
    createOverlay: createOverlay,
    interceptEvent: interceptEvent,
    writeClipboardText: writeClipboardText
  };

  var publicApi = { attach: attach, detach: detach, _internals: internals };
  global.MochiInspector = publicApi;
  if (typeof module === "object" && module.exports) module.exports = publicApi;
})(typeof globalThis !== "undefined" ? globalThis : window);
