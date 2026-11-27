# Portable projects

Put `mochi-portable.json` at the project root to build one Mochi screen for
the browser and the experimental macOS host.

```json
{
  "version": 1,
  "root": "record-inspector",
  "app_id": "org.mochi.stations",
  "display_name": "Stations",
  "window": { "inset": 24, "max_width": 520 },
  "fonts": {
    "StationSans": {
      "400": { "file": "public/station-sans.woff2", "license": "public/OFL.txt" },
      "700": { "file": "public/station-sans-bold.woff2", "license": "public/OFL.txt" }
    },
    "StationSymbols": {
      "700": { "file": "public/station-symbols-bold.woff2", "license": "public/OFL.txt" }
    }
  }
}
```

`root` is the component's `@tag_name`. Give `app_id` a stable reverse DNS
identifier and `display_name` the name users should see. Mount the declared
tag in `index.html`. Mochi loads each component's font stylesheet on mount
and the browser downloads the faces needed by its text.

Set `desktop_sans_serif` to an installed font family to use it for desktop
`sans-serif` text. The desktop uses the system sans-serif font when the
family is unavailable. The declaration does not bundle the font.

## Static web deployment

Keep the loader URL relative in the entry page and mount the root component
in the body.

```html
<script src="mochi-loader.js" defer></script>
<record-inspector></record-inspector>
```

Build the station inspector into a nested directory and serve its parent.
Open `http://localhost:8080/deployments/tenant/stations/`, including the
trailing slash so the browser resolves the loader URL inside that directory.

```sh
mochi -i e2e/fixtures/clay_inspector -o build/web/deployments/tenant/stations
python3 -m http.server 8080 --directory build/web
```

Deploy the entire output directory together. The loader finds the manifest
beside itself, the manifest locates descriptors, bytecode and styles, and
generated font stylesheets locate their font files relative to themselves.
The root and station rows load on entry. Opening Details fetches its descriptor,
bytecode and scoped stylesheet and reuses the loaded regular face. Chromium,
Firefox and WebKit verify these requests and the rendered controls.

For an app with deep routes, configure the host to rewrite navigation within
the prefix to its entry page. Set the loader URL to its deployment path, such
as `/deployments/tenant/stations/mochi-loader.js`, or set a document base at the
prefix. Ordinary authored asset URLs follow browser URL rules. Serve framework
and font files directly, with `application/wasm` for WASM and `font/woff2` for
WOFF2.

## Window and component layout

Set `window` when the root owns the window surface. Mount that root directly
under `body` in the browser entry. Mochi sets the document margin to zero and
uses a white window background on both hosts. `inset` defaults to zero and
applies to all edges. `max_width` is optional and caps the root's border-box
width. The root stays left-aligned at its inset when the window is wider than
the cap. Both values are whole logical pixels. Without `window`, the web entry
owns its outer layout. For the native desktop content size, set
`initial_width` (220–9999) and `initial_height` (180–9999) in logical
pixels. Each dimension defaults to 560.

Mochi reads shared CSS depth-first in import order. Local rules follow them.
Only single-class selectors are supported. Rules at equal specificity apply
in stylesheet order even when Ruby returns classes in a different order.
Shared fragments have stable identities and load when a component that uses
them mounts. Styles stay scoped to that component.

Containers stack vertically by default. `display: flex` defaults to a row.
Use `flex-direction` to set either axis explicitly. Automatic width uses the
available space in a column and fits the content in a row. A fixed `width` or
`height` includes padding. `padding` accepts one to four CSS shorthand values
in whole logical pixels. `gap` uses whole logical pixels. Use `max-width` to cap a box's automatic width. Text inherits its color, family, size, weight and line height, including
inside buttons. Buttons start with zero border and padding and left-aligned text.

Use `@container (max-width: 315px)` around single-class rules that change
`flex-direction`. The threshold is inclusive and measures the root's
logical width after the window inset and width cap. Both hosts reevaluate the
rule when the root resizes.

Use `align-items: center` to center children on the cross axis.
For positioned surfaces, give the parent `position: relative` and its direct
child `position: absolute`. Set the child offsets using numeric
`data-clay-x` and `data-clay-y` attributes in logical pixels. Positioning
does not contribute to the parent's measured height. The browser build
uses typed CSS `attr()` for the offsets. Use a whole-pixel `border-radius` to
round a box background.

Use `data-clay-symbol` on a sized box to draw a macOS system symbol in
the box's text color. Use `data-clay-symbol-size` to cap the centered
symbol's width and height. Give the associated control an accessible name.
Set `data-clay-outline` to an eight-digit RGBA hex color to draw a
one-pixel outline following the box's corner radius.
Set `data-clay-outline-dashed="true"` for a dashed 1.5-point outline.
Set `data-clay-border-left` to an eight-digit RGBA hex color to paint a
three-point left border clipped to the box's rounded corners.
`data-clay-focus-fill` replaces a button's focus outline with a rounded
background fill. Use a color that visibly distinguishes the focused button.
`data-clay-hover-fill` paints a rounded button background while the
pointer is over the enabled control.
If the button has an outline, add `data-clay-hover-outline` to change
its color during the same hover state.
Set `data-clay-hatch` to an eight-digit RGBA hex color to draw diagonal
lines inside the box's rounded bounds.
Use `data-clay-truncate="start"` or `"end"` on a fixed-width desktop label
to render a single line with an ellipsis. The accessible label keeps the
full text. Set `data-clay-wrap-hyphens="true"` to allow a line break after an
ASCII hyphen in desktop labels.
A desktop button with `data-clay-hit-only="true"` keeps its title and
keyboard and pointer interactions while its text is painted by nearby
layout boxes.
Use `data-clay-keyboard-only="true"` when a layered button should leave
pointer events to the underlying canvas. It remains focusable and
accessible. On a focused button, `data-clay-enter` handles unmodified
Return and keypad Enter and receives the button's dataset. Space still
activates the click handler.

On desktop, `title` registers an AppKit tooltip over the rendered element.
A tooltip in a scrolling region follows its document.

On desktop, `data-clay-meter` fills a box by a percentage from 0 to 100,
using the box's text color over its background. Pair the visual meter
with a text label that conveys its value.
Use `data-clay-stack` for up to eight comma-separated
`percentage:hex-color` segments that sum to at most 100. Segments start
from the left, or from the bottom when `data-clay-stack-axis="vertical"`.

On desktop, bind `data-clay-ink` and `data-clay-fill` to decimal RGB values
from 0 through 16777215. Ink sets the inherited foreground, and fill sets
the box background. Empty or invalid values leave the CSS color in use.

On desktop, a focusable button with `data-clay-keydown` sends keyboard
input to the named component handler. The handler receives a named key
and modifier mask, printable text, or pasted text. Command shortcuts stay
with AppKit, and Shift–Escape moves focus to the next control.

On desktop, `data-clay-shortcut-alt-up` calls the named component method
for Option–Up outside text editors and dialogs.
`data-clay-shortcut-delete` handles both Backspace and forward Delete in
that same scope.
`data-clay-shortcut-escape` handles unmodified Escape outside text editors
and dialogs. An open dialog keeps its Escape dismissal.
Set `data-clay-arrow-keydown` on a button to dispatch unmodified arrow keys
with a direction of -1 for Left or Up, or 1 for Right or Down. A button
with `data-clay-role="radio"` exposes its `aria-checked` state to desktop accessibility. Assign a common
`data-clay-radio-group` to the options to put only the checked radio in
the Tab order. When none is checked, the first enabled radio is the stop.

Give a search field and its result buttons the same
`data-clay-arrow-group` value to move focus through results with Up and
Down. Up from the first result returns to the search field, and Down from
the last result stays there.

`data-clay-shortcut-question` handles the question-mark character in that
scope, including keyboard layouts that produce it with Shift.

On desktop, `data-clay-modal-max-height` caps the modal's visible height in
logical points. Taller content remains reachable through its native scroll
view. When a modal has one in-flow div marked `data-clay-modal-body="true"`,
only that div scrolls. Place fixed headings and controls before it, and use
the modal height cap to set the combined visible height.
Use `data-clay-modal-inset` to set the minimum horizontal margin on either
side in logical points. The default is 18. A modal with an opaque fill can
use `data-clay-modal-shadow` with horizontal offset, downward offset, blur
radius, and an RGBA hex color. For example, `0 22 100 #0000002b`.

On desktop, `data-clay-blink="true"` alternates a box's paint between
visible and hidden every 500 ms. Layout and keyboard focus stay in place.

Use `flex-grow: 1` on an auto-width item in a row to share remaining width.
On desktop, `data-clay-horizontal-scroll="true"` creates one horizontal
scroll view for a bounded-width row, including a row with `flex-grow: 1`.
Set `data-clay-horizontal-reveal` to a descendant's
`data-clay-horizontal-reveal-id` to reveal it when that selection changes
or the viewport resizes. Manual scrolling stays in place between changes.
It can coexist with a separate vertical scroll view. An unscaled
box can opt into `data-clay-foreground="true"` to paint above both scroll
views. Its controls accept input and empty space passes input through
unless the box sets `data-clay-foreground-block="true`.
A vertical scroll container can set `data-clay-scroll-background="true"`
to paint its background color in the native scroll view. Use it when the
viewport floats over other Clay content.
Several non-nested vertical scroll containers can coexist. A child in a
fixed-height column can use `data-clay-grow-height="true"` to take the
remaining height, including when the child is a vertical scroll view.
Use `data-clay-width` or `data-clay-height` for a bound size in logical points. An optional
`data-clay-height-reserve` caps it at the window height minus the header
and the supplied reserve, leaving space for neighboring content.
Set `data-clay-width-reserve` on a fixed-width box to cap its width at the
window width minus the supplied reserve.
A scroll view with a maximum height can use
`data-clay-scroll-fit-height="true"` to reserve its measured content
height up to that cap before siblings grow. This also applies the height
reserve when supplied. `data-clay-padding-left` overrides a box's left
padding in logical points, leaving the other edges at their CSS values.
`data-clay-line-overflow="ellipsis"` limits each wrapped line to the
inner width, including single words that are wider than the line.
The `left-center` anchor aligns the vertical centers of a floating box
and its parent.
A vertical scroll container can use one in-flow div marked
`data-clay-scroll-spacer="true"` to absorb unused height. It collapses
when the content overflows.
Use `data-clay-anchor="top-right"` or `"top-center"` to align the corresponding point of an
absolute box to its parent. Use `data-clay-image-size` to center a square
image inside a larger box without changing its hit area.
`data-clay-focus-fallback` accepts space-separated refs and is used when
a requested ref in the same component is absent from the rendered layout. Use
`data-clay-layout-width="true"` when a box should use the configured
window content width, even when its siblings overflow.
Give an in-flow header with an explicit responsive height
`data-clay-viewport-header="true"`. Boxes that follow it can use
`data-clay-viewport-content-height` to fill the window below the header
minus the specified additional inset in logical points.

The `width` and `height` properties accept fractional pixels. Width also accepts
percentages from 0% to 100% for in-flow children. Clay uses the parent’s
available width after padding and horizontal gaps.
Painted text supports inherited `letter-spacing` in pixels and em units.
Use `normal` to reset inherited spacing.
On desktop,
set `data-clay-text-align="center"` to center text lines within their box.
Use `data-clay-focus-outline` on an AppKit button to set its focused outline
color. An optional `data-clay-focus-halo` adds a second stroke behind it.
Both values are eight-digit RGBA colors. The outline follows the button
border radius.
On desktop, set `data-clay-grid` to six hex digits to paint a 20-point
dot grid within a box.

The desktop painter draws one cubic curve when a box has a
`data-clay-curve` attribute with eight whitespace-separated numbers. Supply
the start, first control point, second control point and end as x/y pairs
relative to the box origin. The stroke uses the box text color.

The desktop host scales a static drawing subtree with `data-clay-scale`.
Set a factor between 0.1 and 4 on a box. Its bounds stay fixed and clip the
scaled descendants. Button frames follow the scaled drawing and clip to the
scale root. Editors, scroll regions, and nested scale roots are outside this
drawing profile.

Set `data-clay-fit` to the reserved top space in logical points to center
marked descendants (`data-clay-fit-item="true"`). The supplied scale becomes
the maximum. `data-clay-fit-inset` sets the remaining margin (default 20).
A second scale root with `data-clay-overview` matching a
`data-clay-camera` value outlines which world coordinates that camera shows.
With `data-clay-fit`, its fitted area includes both the marked descendants and
the camera viewport after panning. The same margin applies to both.
On a pannable scale root, `data-clay-wheel-zoom="method"` routes vertical wheel
and trackpad input to a Ruby method with a proposed `percent` in its payload.
When the method changes the scale, the world point under the pointer stays
fixed. AppKit retains ordinary scrolling outside the camera and in dialogs.
Set `data-clay-overview-fixed="true"` to fit only graph items and clip the
viewport indicator as the camera moves, keeping the map scale stable.
Use `data-clay-curve-opacity` for a curve stroke alpha between 0 and 1.
Set `data-clay-curve-dashed="true"` for a dashed stroke. Within a camera,
`data-clay-curve-pointer="true"` draws the curve to the mouse position while
it is inside the camera, keeping the second control point relative to the
endpoint. The authored coordinates remain the fallback.

On desktop, `data-clay-anchor="bottom-right"` or `"bottom-left"` changes an
absolute box's attachment corner. `data-clay-viewport-height` sets a box height to the
content view height minus the supplied nonnegative inset.

A scale root can opt into native drag panning with `data-clay-pan`.
Use `background` to leave boxes marked `data-clay-pan-block="true"`
out of drag initiation, or `hand` to allow dragging from anywhere on the
layer. Native controls handle clicks above the layer. Set
`data-clay-space-pan="true"` to allow a Space-held drag to pan temporarily
without changing the active tool. Space taps still activate focused controls.
Text input and dialogs retain their usual key handling. Change
`data-clay-pan-reset` to clear the stored offset.

A desktop button can start a drag with `data-clay-drop` naming a Ruby method
and `data-clay-drop-target` matching the pannable layer's
`data-clay-camera`. The method receives x and y in the layer's world
coordinates. Releasing outside the layer cancels the drag. Clicking or
activating the button by keyboard calls its usual click handler.

A static box marked `data-clay-pan-block="true"` can handle a move in
background pan mode. Set `data-clay-move` to the handler name and
`data-clay-move-id` to the item identifier. After an in-viewport release,
the handler receives the identifier and world-space dx/dy.
Set `data-clay-select` to receive the identifier after a stationary click on
the same box, even when `data-clay-move` is empty. A pannable background can
call `data-clay-background-click` after a stationary click outside its cards.
A Space-held drag skips these click handlers.

An unscaled absolute box can use `data-clay-follow` to follow a drawn box
identified by `data-clay-follow-id` inside a scale root. Desktop places it
below the target, clamps it to the scale root, and retains its original
control size while the camera pans or zooms.


The portable profile supports one vertical scroll region. Give a column
`div` an explicit `height` or `max-height` and `overflow-y: auto`. Rows retain
their natural height and keep their keys as the viewport moves. Keyboard focus
reveals the focused row. Updates preserve the scroll offset and clamp it when
content shrinks. The scroll region clips paint and pointer hits at its viewport.
Use `tabindex="0"` on row buttons to put them in the browser's keyboard order.

On desktop, add `data-clay-fill-viewport="true"` to the scroll region to
give it the remaining window height after the rest of the scene is laid
out, including any controls below it.

On desktop, put `data-clay-modal="true"` on a positioned `div` to center it
in the window above a dim backdrop. Bind it to `"false"` to use normal
positioning for the same box. Width is clamped to the window and
may be capped with `max-width`. The panel scrolls when its contents exceed
the available height, and keyboard focus reveals the focused control.
Focus stays inside the modal and returns
to the prior control when the modal closes. Set `data-clay-dismiss` to a
zero-argument method to handle Escape or a click outside the panel. One
modal is supported outside scaled or scrolling content.
Set `data-clay-backdrop` to an eight-digit RGBA hex color to tint and blur
a snapshot of the underlying view when the modal opens.

The native Clay frame accepts up to 2046 explicit boxes and nonempty text
leaves, including Mochi's app wrapper, and up to 131,072 UTF-8 text bytes.
An over-limit frame names the component and limit. A fresh mount can render
after a capacity failure.

Layout, hit testing, and accessibility use logical bounds. AppKit maps
each paint edge to the active drawing target's device coordinates and rounds
each edge independently to the nearest device pixel. Layout keeps fractional
widths, including widths measured from text.

## Local fonts

Use static WOFF2, OTF or TTF files under `public/` and declare each face's
weight from 100 to 900 in steps of 100. A string path is shorthand for weight
400 and picks up an adjacent `OFL.txt` when present. The weighted form can
name a local license file explicitly. The macOS toolchain includes a WOFF2
decoder. For a checkout-backed build, install `woff2_decompress` or set
`MOCHI_WOFF2_DECOMPRESS`. Mochi packages the faces that can reach a text leaf
and their licenses through the font resource graph.

List local faces in order, for example
`font-family: StationSans, StationSymbols, sans-serif;`. Mochi resolves the
exact declared weight and assigns glyphs to the first matching face.
If the local stack has no face for the requested weight, both builds report
the authored CSS location. The optional generic tail uses the platform
default for glyphs outside the local stack's coverage. An empty `fonts`
object supports a generic-only screen.

The inspector verifies printable ASCII, precomposed é, and Ω from its
bundled symbol face. Regular and bold text share explicit line heights
and the AppKit baseline is rounded to the nearest logical pixel.
The parity fixture exercises 1× and 2× captures around its wrap boundary.

```sh
mochi -i . -o build/web
mochi --target=desktop -i . -o build/mac
mochi test -i .
mochi test --target=desktop -i .
```

Both builds validate the declared root, including inactive branches, required
Ruby packages and shared CSS imports. Diagnostics name the component and the
Ruby or stylesheet line. Both builds compile the root's package closure.
Projects without the declaration use the ordinary DOM build.

| Feature | Browser and AppKit |
| --- | --- |
| Layout and styling | `div` and `span`, single-class flex styles, one vertical scroll region, and a root container-width rule |
| Controls | Text labels, buttons, text inputs, and checkboxes with accessible names, disabled state, and keyboard focus |
| Composition | Ruby state, conditionals, keyed flat rows, typed child props, and scoped child events |
| Editing and persistence | Live field bindings, focus refs, polite status messages, and confirmed local storage writes |
| Fonts | Declared static faces and a generic platform fallback |

The first profile covers the features in this table. Rich text, arbitrary
DOM access, SVG and general CSS are outside it. For a rejected feature, read
the component and Ruby, template, or stylesheet location in the compiler
message. Check inactive template branches, stylesheet imports and the
declared package closure as well as the visible screen.

## Child components

Mount an empty child tag in a component, conditional branch, or keyed row. Declare its
inputs with `prop` and connect its declared events with
`on:confirm="{confirm_station($event)}"`. Use dashed attribute names for
declared props with underscores. Each mounted child owns its own Ruby
instance and styles. Constructor inputs are independent snapshots, and a
parent patch installs all changed inputs before the child's bindings run.
The child can emit the same typed payload to its owning parent on either host.

A bad mount leaves the other controls active. A rejected input update keeps
the previous child inputs. An invalid event reports its declaration and
skips the parent handler. Closing a branch disposes its child. Reopening
creates a fresh instance with the current parent inputs.

A keyed row retains its mounted children, local state and controls when it
moves. Key identity includes the parent mount, the list site and the key's
type. Duplicate keys report the template location and leave the previous list
in place. A removed row unmounts once. Tab follows the current row order. If
the focused row disappears, focus moves to the first focusable control in a
surviving row at or after the old position, then tries preceding rows. If no
surviving row has a focusable control, focus leaves the list.
See the [station inspector](../e2e/fixtures/clay_inspector) for a working
project and its shared Ruby scenario.

## Text fields and checkboxes

Use a text `input` with `bind:value` and an optional `oninput` handler.
Use `type="checkbox"` with `bind:checked` and an optional `onchange`
handler. Associate a text-only `label` using `for` and the input's
`id`, or supply `aria-label`. Bind `disabled` to a Ruby Boolean to
control editing and keyboard activation on inputs and buttons. Use
`tabindex="0"` on controls that must participate in the keyboard order
across browsers.

Ordinary text edits and paste commit on input. IME marks remain in the host
editor until the composition commits. The Ruby handler runs once with the
new value already installed. Checkbox activation installs the checked
Boolean before its handler runs. Unrelated patches preserve editor identity,
focus, selection and marked text. AppKit uses the native field editor and
switch control, with standard Edit menu shortcuts. The web editing adapter
loads with the first portable component that uses these bindings.

The [standalone station editor](../e2e/fixtures/clay_editor) runs the same
Ruby edit scenario on both targets.

Give a button or input a static `ref` to focus it with `Mochi.focus(:name)`.
The ref belongs to the component that declares it. The host applies the focus
request after rendering, so it can reach a newly enabled control. Keep an
`aria-live="polite"` text span mounted and change its text to announce
validation or storage errors. AppKit posts the corresponding accessibility
announcement when the text changes.

## Editing a station

The inspector opens a draft for the selected station and focuses **Station
name**. **Save station** stays disabled until a field changes. A blank or
whitespace-only name shows **Enter a station name.** and returns focus to
the name field. The editor stores the name and **Open to public** checkbox in
one JSON value under the station ID. Only a confirmed save updates the row and
returns focus to **Edit station**. A failed write shows **Could not save
station. Try again.** and keeps the current controls, draft and focus.
**Cancel** discards the draft and returns focus to the same button.

Run the authored scenario from the repository root. Each invocation uses
isolated storage by default. An archive-installed CLI needs the Playwright
dependencies from the checkout for browser tests.

```sh
MOCHI_E2E_NODE_MODULES="$PWD/e2e/node_modules" \
  mochi test -i e2e/fixtures/clay_inspector --test-file=editor_test.rb --browsers=all
mochi test --target=desktop -i e2e/fixtures/clay_inspector --test-file=editor_test.rb
task desktop:parity
```

For multiline editing in the desktop host, set `data-clay-multiline="true"`
on a bound text input and give it enough height for multiple lines. Return
inserts a newline and Tab moves to the next control.
Set `data-clay-field-border` to an eight-digit RGBA hex color for a one-pixel
border and inset text on a bound desktop text input.
Set `data-clay-field-placeholder-color` to an eight-digit RGBA hex color
to style the placeholder while retaining the field's font.
Use `data-clay-field-focus-outline` for a two-point external focus outline
on a text input. It uses an eight-digit RGBA hex color.
For a dark desktop text input, set `data-clay-field-selection` to an
eight-digit RGBA hex color for the active selection background. The editor
uses the field's text color for selected text and the caret, and macOS
supplies the inactive highlight in Dark Aqua.

## Native loopback requests

The desktop host supports `Mochi.fetch(path, callback)` and
`Mochi.cancel_fetch(id)` for mounted components. Set
`MOCHI_DESKTOP_API_ORIGIN` to an HTTP loopback origin and pass a path that
starts with a slash. The host supports GET and POST with optional UTF-8 JSON
bodies up to 32768 bytes. The host rejects redirects. Responses
larger than 5000 bytes return an error. Closing a mount cancels its requests.
Callbacks run on the AppKit thread and receive the status, success flag, body,
parsed JSON, error, and Unix-second `received_at` in the fetch response hash.

For a GET that returns a file, pass a basename in the `save_as` option.
On a successful response, the desktop host opens the AppKit Save dialog
with up to 16 MiB of response bytes. The callback reports whether the
request reached the dialog. The response body stays in the native host.

Set the request option `session` to `true` to use a loopback session. The
desktop host reads the named HTML meta tag from the origin root, using
`MOCHI_DESKTOP_SESSION_META`, and sends its token in
`MOCHI_DESKTOP_SESSION_HEADER`. The bootstrap response stays in the native
host. A GET that receives 403 refreshes the token and retries once.

Set `data-clay-refresh` to a no-argument Ruby method and
`data-clay-refresh-ms` to an interval from 1000 to 3600000 milliseconds.
The desktop host schedules it on the AppKit run loop while the box is
mounted. Up to eight refresh timers can run in a view.

To start a server bundled alongside the desktop executable, add a
`MochiDesktopBackend` dictionary to the package's `Info.plist`. Supply an
`executable` basename, optional `arguments`, and a `readiness_prefix`.
The server reports its loopback port as a line on stdout beginning with
that prefix. It should treat stdin EOF as a shutdown request. Optional
`session_meta` and `session_header` specify loopback session discovery
for that server. Set this metadata before signing the bundle.


The portable `Time.now` clock uses host wall time on both renderers.

On desktop, `Mochi.download(filename, content_type, content)` opens an
AppKit Save dialog. Supply a basename and a String or an array of up to
1024 Strings. The native host copies up to 1 MiB before returning and
writes atomically after the user chooses a destination.

## App storage

The portable profile supports `Mochi.storage_get`, `storage_set`,
`storage_remove`, their existing aliases, and `storage_subscribe`.
`MochiStore` uses the same operations. The desktop target loads confirmed
values before Ruby initialization. Empty strings stay present, and removing
a key restores the caller's default.

macOS stores data under `~/Library/Application Support/Mochi/Storage/`.
The SQLite filename is a SHA-256 hash of the declared `app_id`. App code
uses its storage receipt to confirm the local transaction. A failed write
reports `quota` or `unavailable` and restores the last confirmed value
in the VM. The native quota keeps a key and two copies of any stored value
within the VM's callback argument limit, including JSON escaping. SQLite
full and size-limit errors also report `quota`. [SQLite synchronous settings](https://www.sqlite.org/pragma.html#pragma_synchronous)

Same-app mounts receive the existing `same_tab` source for effective local
changes. Equal writes produce no receipt. Unmounting releases the subscription.
Desktop reads observe external changes at relaunch. A write compares the
current durable value for its key so concurrent launches can update different
keys independently. Browser storage continues to report external tab changes
under the existing web contract.

Each `mochi test --target=desktop` invocation uses a temporary store. Use
`MOCHI_DESKTOP_STORAGE_DIR` with an isolated directory for tests that
intentionally share storage across processes. See the
[station storage fixture](../e2e/fixtures/clay_storage).

## Installed macOS toolchain

Produce both archives from a built Mochi checkout with `task toolchain:package`.
This uses Xcode command line tools, `woff2_decompress`, Goose, and a matching
`mochi-gvm` checkout with current web and standalone Goose artifacts. Set
`MOCHI_GVM_DIR` when that checkout is outside the default sibling directory.
Run packaging on each target architecture, `arm64` or `x86_64`, with system
and library deployment targets appropriate for the intended Macs. For the
core archive alone, run `ruby scripts/package_toolchain.rb` after `task build`.

Install from the directory containing the two archives. Choose a prefix on
your PATH or invoke the installed launcher by its full path.

```sh
arch=$(uname -m)
mkdir -p mochi-installer
tar -xzf "mochi-macos-$arch.tar.gz" -C mochi-installer
ruby mochi-installer/install.rb --prefix "$HOME/Tools/mochi" \
  --desktop "mochi-desktop-macos-$arch.tar.gz"
```

Omit `--desktop` for a web-only install. From the same installer, use `update`
with the new matching archive pair or `remove` with the existing prefix.
The installed desktop CLI uses a prelinked AppKit and Clay executable and
uses a separate prelinked runner for Ruby tests. The app checkout only needs
its project sources and assets. App packaging uses system Ruby and `plutil`.

The installer records absolute resource paths and validates the matching CPU,
bundle and scene schemas, native ABI, and capacity fingerprint. Set
`MOCHI_DESKTOP_TOOLCHAIN` to an extracted matching desktop archive to
override the recorded package. An invalid explicit path fails the build.
`MOCHI_WOFF2_DECOMPRESS` also takes precedence over the recorded decoder.

`mochi --target=desktop -i . -o build/mac` uses the application's
`display_name` for the bundle filename and its `app_id` for the bundle
identifier. A successful build can replace a previous Mochi product with
the same filename and identifier. You can move and launch the finished
`.app` offline.

## Distributing Stations

`task stations:candidate` packages the toolchains and installs them under a
temporary prefix. It builds the static directory and `Stations.app` from
one copy of the project, then unpacks the resulting ZIPs into a separate
directory. The shared [Ruby editor scenario](../e2e/fixtures/clay_inspector/test/editor_test.rb)
runs against the web entry under `/deployments/tenant/stations/` in Chromium,
Firefox and WebKit. The AppKit runner uses the extracted app's resources and
a fresh storage directory. The extracted executable also mounts its own
resources with networking denied. The macOS CI job stages the verified
candidate ZIPs and matching toolchain archives as build artifacts.

The local candidate was verified on **Apple silicon (arm64), macOS 26.6.2**.
Its Mach-O deployment minimum is **macOS 15.5**. The candidate log reports
both versions. Use `xcrun vtool -show-build Stations.app/Contents/MacOS/Mochi`
to confirm the deployment minimum for the app you plan to ship. Claim other
versions or architectures after the same artifact checks and recipient test
pass there.

The bundled regular and bold faces cover printable ASCII and precomposed
é. The bold symbol face covers Ω. Other glyphs use the host fallback.
The Clay frame allows 2046 boxes and nonempty text leaves, including the
app wrapper, and 131,072 UTF-8 text bytes. See the
[fixed VM capacities](../docs/fixed-capacities.md) and [app storage](#app-storage)
for runtime and write limits. The [parity report](../e2e/fixtures/clay_inspector/PARITY.md)
records the widths and scales checked. Measured box edges and line metrics
agree within one logical point. The native field bezel, checkbox glyph,
focus rings, window chrome and system popovers keep host appearance.

### Sign and verify the recipient ZIP

On the signing Mac, install a Developer ID Application certificate in the
Keychain and create a `notarytool` profile interactively. Use Xcode's
`notarytool` and `stapler` tools. Keep the private key and Apple credentials
in the Keychain.

```sh
security find-identity -v -p codesigning
xcrun notarytool store-credentials mochi-release
MOCHI_SIGNING_IDENTITY='Developer ID Application: Your Name (TEAMID)' \
  MOCHI_NOTARY_PROFILE=mochi-release \
  ruby runtime/desktop/distribute.rb package \
  build/stations-mac/Stations.app build/stations-macos-arm64.zip
ruby runtime/desktop/distribute.rb verify build/stations-macos-arm64.zip
```

The packager signs a staged copy with hardened runtime and a secure
timestamp, submits it to Apple, staples the accepted ticket to the app
and creates the recipient ZIP. The verifier checks the extracted app's
Developer ID signature, ticket and Gatekeeper assessment. [Apple notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)

Run the same release contract on the final ZIP pair with the matching
toolchain archives from the same revision.

```sh
ruby scripts/stations_release.rb verify build/toolchains \
  /path/to/stations-web.zip build/stations-macos-arm64.zip
```

On a separate clean Mac for each supported architecture, download the final
ZIP through a browser to retain quarantine and extract it with Finder.
Disconnect the network before first launch. Open **Stations**, select **Café**,
click **Edit station**, and save **Café North** with **Open to public** checked.
Quit and reopen the app, then reopen the editor and confirm both values.
Record the macOS version, architecture and ZIP SHA-256 with the result.

When publication is authorized, attach the verified web and signed Mac ZIPs,
the matching toolchain archives and this guide to the project's tagged GitHub
release. Use the app ZIP that passed the recipient check. For static hosting,
deploy the extracted `stations/` directory under the chosen prefix. The
[payload audit](PAYLOAD_BUDGETS.md#shipped-loader-formatting) verifies the
shared web runtime and existing size ceilings.

## Checkout-backed native build

`task desktop:demo` links the AppKit host using the matching GVM source
checkout and writes `build/desktop-mvp/Stations.app`. The macOS CI workflow
pins the matching companion source revision by full commit SHA. The host
requires native ABI v3 and validates the scene's capacity fingerprint before
loading Ruby.

The ABI uses a single VM with serialized calls and loads identical Ruby
packages once per process. Each successful mount owns
its own instance handle until unmount. Dispatch and patch reads run on the
AppKit thread. Native patch and error buffers are borrowed, and AppKit
decodes and copies a complete patch batch before publishing any values.
