// Fixture-side probe. It is test instrumentation, not application logic: the
// browser spec needs to observe shortcut delivery, per-frame overlay
// visibility, and app-side geometry without reaching into inspector internals.
(function () {
  "use strict";

  var metaDownAt = null;
  var metaKCount = 0;
  var metaKChordMs = null;
  var metaKPrevented = null;

  // Bubble phase on purpose: a capture listener would still observe an event
  // whose propagation the inspector had already stopped. Only a real delivery
  // to the page reaches these calls.
  window.addEventListener("keydown", function (event) {
    var key = String(event.key);
    if (key === "Meta") {
      metaDownAt = performance.now();
      return;
    }
    if (event.metaKey && !event.ctrlKey && !event.altKey && key.toLowerCase() === "k") {
      metaKCount += 1;
      metaKChordMs = metaDownAt === null ? null : performance.now() - metaDownAt;
      metaKPrevented = event.defaultPrevented;
    }
  });

  window.addEventListener("keyup", function (event) {
    if (event.key === "Meta") metaDownAt = null;
  });

  function overlayRoot() {
    return document.querySelector("[data-mochi-inspector-root]");
  }

  function overlayState() {
    var root = overlayRoot();
    if (!root) return "absent";
    return getComputedStyle(root).display;
  }

  window.__inspectorProbe = {
    metaKCount: function () { return metaKCount; },
    metaKChordMs: function () { return metaKChordMs; },
    metaKPrevented: function () { return metaKPrevented; },
    overlayState: overlayState,
    // Samples the observable overlay state once per animation frame so a
    // transient overlay between two point-in-time reads cannot hide.
    sample: function (durationMs) {
      return new Promise(function (resolve) {
        var samples = [];
        var start = performance.now();
        function tick() {
          samples.push(overlayState());
          if (performance.now() - start < durationMs) requestAnimationFrame(tick);
          else resolve(samples);
        }
        requestAnimationFrame(tick);
      });
    }
  };
})();
