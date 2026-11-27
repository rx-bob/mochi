# Shipping one Mochi app to the web and macOS

The **proposed first release** lets a Ruby developer ship a record browser and editor to the web and macOS from the same components, styles, assets and behavior tests. The web app uses semantic DOM elements. The Mac app uses Clay layout and AppKit in a standalone window.

## What developers would do

Declare a portable profile once for the project, including its root component, app identity and bundled fonts. Keep writing Mochi's existing Ruby `html` and `css` methods. Both builds validate the reachable components, shared styles, assets and host capabilities against that profile. A web build during everyday development should already catch an unsupported desktop feature and point to the authored Ruby or stylesheet line.

The proposed workflow uses the prototype's target names.

```sh
mochi -i stations -o dist/web
mochi --target=desktop -i stations -o dist/mac
```

The first output is a directory to serve on a static host. The second contains `Stations.app`. Both use the same Ruby test file through `mochi test` with the chosen target. Portability is opt-in. Existing web projects keep their current template, CSS and testing contracts. A team adopting desktop can start with one screen as its build root, then switch the root to the full app when its reachable components pass.

## What to carry over from the MVP

The local `clay-mvp` branch at `e369bdb` supplies a working inspector, identical component bytecode across targets, native buttons that retain focus across keyed moves, a bundled font and a real macOS window test. Keep these as reference fixtures. The branch's browser canvas runtime also makes a useful diagnostic comparison when a layout differs. The production web target in this plan uses the DOM.

Three shortcuts in the branch shape the integration work. `DesktopScene` reconstructs nodes from emitted HTML, DOM child paths and row markers. The browser Clay surface reads `getComputedStyle`, while the desktop host interprets its own style records. The example's outer margins, maximum width and font declaration live in its web entry page. Move those decisions upstream so both targets know what the developer authored, including at the window edges.

## Compiler and runtime design

| Responsibility | Proposed owner |
| --- | --- |
| Components and bindings | Extend the compiler's existing template walk to create typed, versioned portable nodes before DOM serialization. Record source spans, component and node IDs, VM binding slots, actions, branch and keyed-row templates. Keys identify live row instances across moves. DOM and native emitters consume the same model. |
| Styles and assets | Resolve supported selectors, shared import order, dynamic classes, inherited text properties and control defaults once. Specify sizing, padding, gap, overflow and rounding in logical units. Both hosts receive the same root sizing, font faces, weights, fallback order, line heights and colors. Emit scoped CSS for the DOM and numeric style records for desktop. |
| Application behavior | Keep the existing GVM, package graph and Ruby event/getter compilation. Specify and test patch order, typed child props and events, keyed identity, focus, mount and disposal on both hosts. Validate descriptor schema and VM capacity identity before mounting. |
| Platform services | The Mac host owns drawing, text measurement, native editing, accessibility and window events. Give it a documented native-width GVM interface for instance handles, patches, errors and teardown. Pin host capabilities by operation and version in the existing package graph. A build error names the component and missing operation when either target lacks an adapter. |
| Distribution cost | Keep portable analysis in the compiler. Compile the web output into Mochi's existing descriptor and loader format wherever possible. Ship Clay, desktop hosts and native assets through optional target packages. Audit file membership and compare ordinary DOM bundle bytes against the same revision with the feature disabled. |

Clay computes layout and emits drawing commands. Mochi must own the rules for measuring text, styling controls, and mapping input back to Ruby. Sharing a font family name alone cannot settle wrapping and baselines. Package tested font faces from the same source and exercise accented text, long labels, fallback glyphs and scale changes early. [Clay's layout and text measurement interface](https://github.com/nicbarker/clay#quick-start)

## What counts as looking the same

Compare the **app content area** at the same logical size, font scale, theme, data and interaction state. Keep system window chrome and OS-owned popovers outside the visual comparison. Inside the app, include normal, selected, focused, disabled, editing, validation-error and scrolled states as each control becomes available.

| Check | Proposed release gate |
| --- | --- |
| Layout and text | Match element order, visibility, line breaks, truncation and scroll extents. Allow at most one logical pixel of difference per measured edge. Exercise narrow, medium and wide content widths, including widths immediately around a text-wrap or responsive breakpoint. |
| Paint | Capture at matched display scales and convert both screenshots to sRGB. Check solid fill colors directly. Compare individual controls as well as whole screens. Use reviewed fixture tolerances for text antialiasing and publish both captures and the diff on failure. Geometry, text and focus must pass independently. |
| Behavior and accessibility | Run the same Ruby scenario on both hosts. Assert values, event order, accessible names and roles, keyboard traversal, focus restoration and retained edits after list updates. Exercise real native keyboard, pointer and text input in addition to semantic test actions. |

The prototype provides a first measurement. At 285 logical pixels wide, one native and DOM inspector capture measured 378 logical pixels tall on both targets. About 3.4% of device pixels differed by more than 32 in an RGB channel. The branch's automated 2.5% threshold compares browser Canvas with browser DOM. The first milestone makes DOM versus macOS repeatable in CI and uses measured differences to set the first per-control thresholds. If a supported sizing or font rule repeatedly diverges, fix its mapping or narrow its documented support before release. A move to Clay layout on the web would be a separate product decision with its own accessibility and payload evidence.

## Delivery sequence

| Milestone | Ship when |
| --- | --- |
| **1. Capture the inspector contract** | A macOS CI job builds the same fixture for DOM and native. A shared Ruby scenario can mount, select, reverse, focus, toggle details and remount. Capture matching app content at 285, 320 and 640 logical pixels. Save bounds, line breaks, accessibility observations and screenshots. Deliberately break padding, font choice and keyed focus to prove the checks catch each regression. |
| **2. Put both emitters on the portable model** | The inspector builds from one compiler walk with the same `.chi` on both targets. Compiled defaults, fonts and root constraints replace fixture-specific shell styling. Unsupported tags, style values and host calls produce source-located diagnostics even in a reachable inactive branch. A standard DOM fixture ships zero additional renderer bytes. |
| **3. Ship a multi-component app** | Split the inspector into a list, keyed row and details panel with typed props and child events. Add scrolling and a responsive layout using documented sizing rules. Reorder, remove, resize and remount repeatedly. Selection, focus, component state and disposal match. Publish capacity limits, memory growth and input-to-paint timings on a named fixture and machine. |
| **4. Make editing and persistence portable** | Add a labelled text field, checkbox and validation message to the record editor. Cover binding-before-handler order, selection, paste, IME composition and focus after a failed save. Run one edit–save–close–reopen scenario with the same Ruby storage API. Verify keyboard-only use and VoiceOver in the browser and native app. |
| **5. Make both products deployable** | The installed CLI builds the static bundle and named Mac app from a fresh app checkout using versioned toolchain artifacts. The Mac app launches offline without the compiler or sibling GVM checkout. Test a Developer ID signed, notarized release on a clean Mac, and load the web release from a subdirectory on a static host. Publish the supported OS/CPU matrix, capability table, payload budgets and test command. [Apple distribution guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) |

Rich text, arbitrary CSS, SVG graphs and general browser DOM access sit outside the proposed first release. Expand the portable profile one feature at a time with a real application use case, a capability decision, a cross-target fixture and a measured payload cost.

The **first implementation PR** should bring the inspector and the minimum native build path from `clay-mvp` behind an experimental target, then land the DOM-versus-macOS comparison from milestone 1. That gives the compiler refactor a failing test whenever it moves a row, changes a line break or loses focus.
