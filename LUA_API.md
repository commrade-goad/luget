# Luget Lua API

Complete reference for the Lua API provided by luget. It covers every built-in
module, every function/method, accepted arguments, options, return values, failure
values, and the conventions that apply across the API.

The engine embeds **LuaJIT** and opens its standard libraries (`string`, `table`,
`math`, `io`, `os`, `package`, `debug`, `bit`, `jit`, ...). Everything documented
below is added on top of those standard libraries.

---

## Table of contents

1. [Quick start and global rules](#quick-start-and-global-rules)
2. [Script callbacks and lifecycle](#script-callbacks-and-lifecycle)
3. [Paths, hot reload, and `require`](#paths-hot-reload-and-require)
4. [Colors](#colors)
5. [Coordinate systems](#coordinate-systems)
6. [`window` module](#window-module)
7. [`win` object methods](#win-object-methods)
8. [`monitor` module](#monitor-module)
9. [`mouse` module](#mouse-module)
10. [`key` module](#key-module)
11. [`clipboard` module](#clipboard-module)
12. [`workspace` module](#workspace-module)
13. [`draw` module](#draw-module)
14. [`font` module](#font-module)
15. [`image` module](#image-module)
16. [`shader` module](#shader-module)
17. [`buffer` module](#buffer-module)
18. [Built-in `require("surface")`](#built-in-requiresurface)
19. [Built-in `require("utf8")`](#built-in-requireutf8)
20. [Built-in `require("textbox")`](#built-in-requiretextbox)
21. [`proc` module](#proc-module)
22. [`loop` module](#loop-module)
23. [Key names accepted by key APIs](#key-names-accepted-by-key-apis)
24. [Cursor shape names](#cursor-shape-names)
25. [Modifier names for `has_mod`](#modifier-names-for-has_mod)
26. [EWMH window types](#ewmh-window-types)
27. [Embedded Lua modules](#embedded-lua-modules)

---

## Quick start and global rules

The following modules are created as globals at startup:

- `window`
- `monitor`
- `mouse`
- `key`
- `clipboard`
- `workspace`
- `draw`
- `font`
- `image`
- `shader`
- `buffer`
- `proc`
- `loop`

The following are loaded on demand with `require` rather than created as globals:

- Embedded Lua modules: `surface`, `textbox`, `utf8`, `battery`, `brightness`,
  `dbus`, `idle_inhibit`, `layout`, `logind`, `mpris`, `pam`, `pipewire`,
  `sysfs`, `xss`. See [Embedded Lua modules](#embedded-lua-modules).
- Any normal Lua files next to the script or on the standard Lua `package.path`.

General rules:

- "No return" means the function returns **zero Lua values** (so assigning it to a
  variable produces `nil`).
- Functions that say a return is a boolean return `true` or `false`. Invalid or
  closed window handles generally produce `false`, `0`, empty tables, or no-op
  behavior rather than throwing; exact behavior is documented per method.
- Functions using `luaL_check*` arguments raise a normal Lua runtime error when a
  required argument is missing or the wrong type. Required booleans documented as
  "strict boolean" also raise on non-boolean arguments.
- Numeric arguments are converted to integers where the API needs an integer
  (coordinates, sizes, FPS, indices). Fractional values are truncated.
- Handles are plain Lua numbers:
  - Window handles are objects (`{ id = N }`) with methods, but internal helpers
    also accept raw numeric window IDs.
  - Font `font.load` returns an object (`{ id, name, size, bold, italic }`); font
    APIs accept either that object or a raw numeric font ID.
  - Buffer handles start at `1`.
  - Image handles start at `1 << 20` (`1048576`), so buffers and images can share
    the same texture parameter (e.g. `shader.set_texture`).
  - Shader handles start at `1`.
- Invalid/destroyed font, image, buffer, shader, and window handles are generally
  ignored, but some APIs return `nil`/`false`/empty values as documented. Many
  `win` methods return early on an invalid window handle **before** checking
  their other arguments; strict boolean methods (`set_input_enabled`,
  `set_click_through`, `set_wm_input`/`set_focusable`, `set_resizable`) still
  validate their boolean argument regardless of handle validity.
- Frames:
  - `update(dt)` runs every frame while animating, and on every wake-up while in
    idle mode (`window.animate(false)`). `dt` is seconds since the previous
    `update`.
  - `render()` (or `draw()` fallback) runs only when a frame is due and at least
    one window is open.
  - Input edge flags (`is_mouse_pressed`, `is_mouse_released`,
    `is_key_pressed`, `is_key_released`, `is_key_repeated`, `get_text`,
    `get_mouse_wheel`) are accumulated between frames and cleared by the engine
    **after `update()` returns**. They remain visible during that frame's
    `render()` too. Held state (`is_mouse_down`, `is_key_down`) persists until a
    release event or focus loss.

---

## Script callbacks and lifecycle

The script file is executed by the engine. It may define any of these global
functions. All are optional; missing ones are simply skipped.

| Callback | Arguments | When it is called |
| --- | --- | --- |
| `init()` | none | Once after the script is first loaded successfully. If the first load fails, the engine waits for a fix and calls `init()` after the first successful reload. |
| `on_reload()` | none | After a successful hot reload, once the script has already been initialized. |
| `update(dt)` | `dt`: number, seconds since last update | Every animating frame, and on every loop wake-up in idle mode. |
| `render()` | none | Once per due frame, if defined. If `render` is not defined, `draw()` is used instead. |
| `draw()` | none | Fallback for `render()`. Only used when there is no global `render` function. |
| `shutdown()` | none | Once when the main loop exits (after `window.quit()`, closing the last window, etc.), before windows and GPU objects are torn down. |
| `on_monitors_changed(monitors)` | `monitors`: same array as `monitor.get_all()` | When XRandR reports a monitor configuration change after the first window has been created. |
| `on_workspace_changed(state)` | `state`: same table as `workspace.state()` | When any watched EWMH root/client property changes. Without this global the workspace poll loop is skipped; `workspace.state()` / `workspace.switch()` still select the root watch. |

Other loop behavior:

- The engine exits automatically once at least one window has been created and
  all windows are closed/no longer open.
- `window.quit()` exits immediately regardless of open windows. `shutdown()` is
  still called.
- While idle (`window.animate(false)`), `update(dt)` still runs on every wake-up
  (input, exposure, file reload, timer, callback), but rendering only happens
  when explicitly requested with `window.request_redraw()` or
  `window.wake_in(seconds)`, or when an engine event asks for a redraw.
- Lua errors in callbacks are caught, logged, and shown as a red on-screen error
  banner; the loop keeps running so the script can be fixed and hot-reloaded.
  Errors inside `init`, `update`, `render`, `on_reload`, `on_workspace_changed`,
  etc. do not terminate the process.

---

## Paths, hot reload, and `require`

- The directory of the main script is remembered as the script directory, and
  relative resource paths are resolved against it when the file exists there:
  - `image.load(path, ...)`
  - `shader.load(path, ...)`
  - `font.load(path, ...)` (when the name looks like a file path)
  - `require(name)`
- `require` checks `package.preload` first, then the normal Lua searchers
  (including the script-directory paths prepended to `package.path`), and finally
  the engine's embedded-module searcher. Embedded modules include `surface`,
  `textbox`, and `utf8`; they are not inserted into `package.preload`. A same-named
  Lua file found by an earlier searcher overrides an embedded module. Embedded
  modules have no backing file, are loaded once per process, and keep their state
  (D-Bus connections, watchers, FFI declarations) across script reloads; they are
  never hot reloaded.
- The engine wraps `require` to track which module required which. When a
  required file changes, only that module and the modules that (directly or
  indirectly) require it are invalidated (`package.loaded` cleared), then the
  main script runs again. Unrelated modules keep their state and are not re-run;
  editing only the main script re-runs no module. Globals (including
  `state = state or { ... }`) survive the same Lua state, so keeping state in a
  global table is how values persist across reloads.
- `ffi.cdef` with an identical declaration string is skipped on reload, since
  C types belong to the persistent Lua state. If a declaration changes after
  being made, the resulting "redefine" error includes a note that restarting
  the program is required.
- Shaders are watched for edits as well. A failed shader recompile keeps the
  previous working shader and logs an error.
- If the main script fails to load initially, the engine stays alive, shows the
  error, and polls/watches for a fix.

---

## Colors

Most drawing functions accept either:

1. A color string: `"#rgb"`, `"#rrggbb"`, `"#rrggbbaa"` (the leading `#` is
   optional; `"#rgb"` expands each nibble, e.g. `"#f80"` = `#ff8800`).
   Invalid or unsupported-length strings silently become opaque white
   `(1, 1, 1, 1)`.
2. Numeric channels: `r, g, b, a` in `0..1` (float or int). Missing numeric
   channels default to `1.0` in `draw_color`-based APIs, so
   `draw.rect(x, y, w, h)` is opaque white and `draw.rect(x, y, w, h, 1, 0, 0)`
   is opaque red.

`draw.text` and `draw.text_wrapped` accept the color in the documented argument
position as either a string or numeric channels. `image`/`shader_rect` tinting
follows the same convention at their documented positions.

---

## Coordinate systems

Windows have a coordinate system selected at creation with
`coords = "pixels"` (default) or `coords = "normalized"`, changeable at runtime
with `win:set_coords`. Buffers and `Surface`s are always pixel-based.

In **normalized** mode on the active window:

- Values are fractions of the live window size (`0..1`, top-left origin), so
  resizing the window automatically changes their pixel meaning.
- `draw.rect`: `x, y, w, h` scale by window width/height respectively.
- `draw.circle`: `cx` by width, `cy` by height, `radius` by `min(width, height)`.
- `draw.line`: `x1, y1, x2, y2` scale by width/height, `thickness` by
  `min(width, height)`.
- `draw.text` / `draw.text_wrapped`: `x, y` scale by width/height, `max_w` by
  width; the loaded font's pixel size is unchanged. Returned `w, h` are converted
  back to normalized fractions.
- `draw.image`: `x, y` and explicit `w, h` scale by width/height; if width/height
  are omitted, the native pixel size is kept.
- `draw.shader_rect`: `x, y, w, h` scale by width/height.
- `draw.push_clip`: `x, y, w, h` scale by width/height.
- `buffer.draw`: `x, y` and explicit `w, h` scale by width/height; omitted
  width/height keep native buffer pixels.
- `draw.rect_outline` and `draw.circle_outline` currently do **not** apply the
  automatic normalized scaling; they use the numeric values as target pixels.
- Mouse position APIs: `win:get_mouse_pos()` is always window-local pixels;
  `win:get_mouse_pos_norm()` returns fractions of the window size.
  `mouse.get_global_pos()` is always root/screen pixels.

One frame may draw to multiple windows. The active drawing target is the last
window passed to `win:begin_drawing()` / `win:clear()`, or a buffer while inside
`buffer.begin()`/`Surface:begin_draw()`.

---

## `window` module

### `window.create(opts?) -> window_object | nil`

Creates a window. Returns a Lua window object (`{ id = N }` with methods) or
`nil` if monitor resolution/creation fails. `opts` is optional; with no table,
defaults are used.

Recognized `opts` fields:

| Field | Type | Default | Meaning |
| --- | --- | --- | --- |
| `x`, `y` | number | `0`, `0` | Window position in pixels. With `monitor`/fullscreen, added to the resolved monitor origin. |
| `w`, `h` | number | `800`, `600` | Window size in pixels. |
| `title` | string | `"window"` | Window title. |
| `msaa` | number | `0` | MSAA sample count. |
| `fps` | number | unchanged (initial 60) | Sets the **global** target FPS (shared by all windows). |
| `override_redirect` | boolean | `false` | Bypass the window manager. |
| `keep_below` | boolean | `true` for `desktop` windows, else `false` | Stay at the bottom of the stacking order: the window puts itself back whenever something raises it or another window ends up below it (a window manager restart or reload, a bar being restacked). Rate-limited to 20 times per second so a window manager that keeps fighting it cannot make it spin. |
| `ewmh_type` | string or array of strings | none | One or more EWMH window types; see [EWMH window types](#ewmh-window-types). Unknown entries log and are ignored. |
| `wm_class` | `{ res_name, res_class }` (array indices `1`, `2`) | none | Both must be non-empty strings to set `WM_CLASS`. |
| `strut` | table | none | `{ edge = "top"\|"bottom"\|"left"\|"right", thickness = N, start = ?, stop = ? }`. Applied only with a valid edge and `thickness > 0`. Negative/omitted `start`/`stop` mean the monitor span in the window's monitor. |
| `monitor` | number, string, or table | none | Target monitor: 1-based index, monitor name, `"primary"`, `"all"` (bounding box of all monitors), or `{ x, y, w, h }` with `w > 0, h > 0`. With `fullscreen=false`, monitor origin is added to `x, y`. |
| `fullscreen` | boolean | `false` | Use the full resolved monitor rectangle. If no `monitor` given, uses the primary monitor (or fails with `nil` if none). |
| `input` | boolean | `true` | `false` disables input (click-through). |
| `click_through` | boolean | `false` | `true` disables input (takes precedence over `input`). |
| `resizable` | boolean | `true` | `false` pins `WM_NORMAL_HINTS` min/max to the current size. |
| `coords` | string | `"pixels"` | `"pixels"` or `"normalized"`. Invalid value logs and returns `nil`. |
| `decorations` | boolean | `true` | `false` asks the WM for no frame or title bar (`_MOTIF_WM_HINTS`). |
| `wm_input` | boolean | `true` | `WM_HINTS.input` focusability hint. `false` creates a non-focus-stealing window (bars, panels). |
| `desktop` | string or number | none (default `0xFFFFFFFF` for `desktop`/`dock` types) | 0-based EWMH desktop index (negative clamped to `0`), or `"all"` / `"sticky"` for all workspaces (`0xFFFFFFFF`). Other strings log an error. |
| `sticky` | boolean | `false` | `true` puts the window on all workspaces (`desktop` = `"all"`) and adds the `"sticky"` EWMH state. |
| `state` | string or array of strings | none | EWMH state name(s) to add before mapping; **replaces** the default state list and any states added by `sticky`. See `win:set_state` for accepted names. |

Other behavior:

- EWMH type, WM class, strut, size hints, WM input hint, input shape, desktop,
  and states are applied before mapping so the WM sees them from the start.
- If `ewmh_type` includes `"desktop"` or `"dock"`, the window defaults to all
  workspaces with `"sticky"`, `"skip_taskbar"`, and `"skip_pager"` states;
  `"desktop"` also adds `"below"`. Providing `state` replaces that whole state
  list, while `sticky` and `desktop` can still override the workspace.
- The first created window becomes the active GL window immediately, so
  `Surface`/`buffer` objects can be created inside `init()` right after
  `window.create()`.
- Invalid `monitor` values log an error and return `nil`.

### `window.create_mirror(opts?) -> { win, ... } | nil`

Creates one window per targeted monitor. Same option fields as `window.create`
for visual/behavior settings; `x/y/w/h` act as offsets/base size when not
fullscreen.

- `monitor` omitted or `"all"`: create one window for every monitor.
- `monitor` set to `"primary"`, an index, a name, or a `{x, y, w, h}` table:
  create one window for that specific monitor.
- `fullscreen = true`: each window fills its target monitor.
- `fullscreen = false`: each window is placed at `monitor.x + x`,
  `monitor.y + y` with size `w x h` (defaults `0,0`, `800x600`).
- Returns an array of created window objects, or `nil` if there are no monitors,
  the monitor option is invalid, or no windows could be created.

### `window.set_fps(fps)`

Sets the global target FPS (integer). No return. `fps <= 0` results in a zero
frame interval (render whenever the loop wakes), useful for uncapped behavior.

### `window.get_fps() -> integer`

Current target FPS.

### `window.get_time() -> number`

Seconds since program start (float). Same value as `win:get_time()`.

### `window.quit()`

Requests application exit regardless of open windows. No return. `shutdown()` is
still called.

### `window.animate(enabled)`

Sets animation mode. No return. Missing/false argument switches to idle mode;
any truthy argument resumes continuous rendering at the target FPS. Switching
from idle to animating requests a redraw.

### `window.is_animating() -> boolean`

`true` if continuous frame rendering is enabled.

### `window.request_redraw()`

Requests one more render frame as soon as possible. No return. Useful from
input callbacks, `proc.exec` callbacks, `loop.watch_fd` callbacks, or idle-mode
code.

### `window.wake_in(seconds)`

Schedules a frame in at least `seconds` seconds (number; negative clamps to 0).
The soonest of multiple calls wins. No return.

---

## `win` object methods

All methods below are called on the object returned by `window.create` /
`window.create_mirror`, e.g. `win:get_size()`. They can also be called using
colon syntax on a table containing `id`, or with the underlying integer ID via
the engine's internal helpers.

### Lifecycle and visibility

#### `win:is_open() -> boolean`

`true` while the window handle is valid and not closed/quit. A hidden window is
still open.

#### `win:should_close() -> boolean`

`true` if the handle is invalid or the window has been closed/quit.

#### `win:close()`

Marks the window as closed and unmaps/hides it. No return. The window slot is
still allocated until `destroy()` or engine teardown; `is_open()` becomes
`false`.

#### `win:destroy()`

Destroys the X window and frees the slot. No return. If called on a window
table, sets `win.id = 0`, so later methods on that object are invalid/no-op.
Other windows become active if needed.

#### `win:show()` / `win:map()`

Maps the window. No return. Calling on an invalid handle does nothing.

#### `win:hide()` / `win:unmap()`

Unmaps the window. No return. Does not mark it closed.

### Drawing and presentation

#### `win:begin_drawing([r, g, b, a])`

Binds this window as the active GL render target. No return.

- Ends any open frame/buffer/clip stack from the previous active target.
- If **any** argument is supplied (`r` present), clears the window using
  `r, g, b, a`; missing components default to `0.0`. The clear color is also
  stored as the window's X background pixel, preventing resize flashes.
- With no arguments, binds the window without clearing.
- No-op for invalid/closed windows.

#### `win:clear([r, g, b, a])`

Clears the window using `r, g, b, a` (missing components default to `0.0`). If a
buffer is currently active or another window is active, it ends that frame and
switches to this window first. Updates the resize background pixel. No return.

#### `win:end_drawing()`

Ends the current frame: closes any unfinished buffers left open by the script,
resets clips, flushes immediate geometry, draws an error banner if a script
error is active, swaps the window buffers, and resets the drawing flag. No
return. No-op for invalid/closed windows.

### Geometry and coordinates

#### `win:set_pos(x, y)`

Moves the window to root coordinates `x, y` via `XMoveWindow`. Requires integer
numbers. No return. The window manager may override placement.

#### `win:get_pos() -> x, y`

Returns the window's current root position in pixels (integers), queried from X.
Returns `0, 0` for an invalid handle.

#### `win:set_size(w, h)`

Resizes the window. Requires integer numbers; ignores `w <= 0` or `h <= 0`. No
return. Also updates `WM_NORMAL_HINTS` if the window is non-resizable and
updates the engine's cached size.

#### `win:get_size() -> w, h`

Returns the current cached window width and height in pixels (integers). Returns
`0, 0` for invalid handles.

#### `win:set_coords(mode)`

Sets the drawing coordinate system to `"pixels"` or `"normalized"`. Required
string; unknown values log an error and leave the previous mode unchanged. No
return.

#### `win:get_coords() -> "pixels" | "normalized"`

Current coordinate system. Returns `"pixels"` for an invalid handle.

#### `win:set_resizable(enabled)`

Strict boolean. No return. `false` pins min and max size to the current window
size (and updates them if `set_size` is called later); `true` removes
`WM_NORMAL_HINTS` constraints.

#### `win:is_resizable() -> boolean`

`true` if resizable; `false` for invalid handles.

#### `win:get_time() -> number`

Seconds since program start (float).

### Titles, classes, types, and struts

#### `win:set_title(title)`

Required string. Sets `WM_NAME` (`XStoreName`). No return.

#### `win:set_ewmh_type(type1, type2, ...)`

Required string arguments, one or more valid EWMH type names (see
[EWMH window types](#ewmh-window-types)). ORs all recognized flags and replaces
the `_NET_WM_WINDOW_TYPE` property. Unknown names log an error and are ignored.
If no names are valid, does nothing. No return.

#### `win:set_wm_class(res_name, res_class)` / `win:set_wmclass(res_name, res_class)`

Required strings. Sets `WM_CLASS` (`res_name`, `res_class`). No return.

#### `win:set_strut(edge, thickness, start?, stop?)`

Reserves screen/panel space with `_NET_WM_STRUT_PARTIAL` and
`_NET_WM_STRUT`. Returns no values.

- `edge`: required string, one of `"left"`, `"right"`, `"top"`, `"bottom"`
  (unknown edge logs and does nothing).
- `thickness`: required integer, reserved thickness in pixels.
- `start`, `stop`: optional integers, default `-1`. Negative values mean the
  monitor's edges along the strut axis, so omitting them spans only the monitor
  containing the window. Non-negative values are explicit screen coordinates.
- The reserved strip is computed relative to the window's current monitor, so a
  bar on a secondary monitor reserves only the appropriate screen-edge gap.

#### `win:clear_strut()`

Deletes `_NET_WM_STRUT_PARTIAL` and `_NET_WM_STRUT`. No return.

### Input shaping, click-through, and cursors

#### `win:set_input_enabled(enabled)`

Strict boolean. No return. `true` restores the full-window XShape input region;
`false` makes the whole window click-through. Logs an error and does nothing if
the XShape extension is unavailable.

#### `win:is_input_enabled() -> boolean`

`true` if the window accepts input (full or partial input shape), `false` if
click-through or invalid.

#### `win:set_click_through(enabled)`

Strict boolean. No return. `true` is equivalent to `set_input_enabled(false)`;
`false` restores full-window input.

#### `win:set_input_rects(rects?) -> boolean` (valid window)

Replaces the window's XShape input region.

- `nil` / omitted: restores the full-window input region. Returns the boolean
  result of restoring it.
- A table of rect tables, e.g. `{ {x=0,y=0,w=200,h=80}, ... }`, or a single rect
  table `{x=0,y=0,w=200,h=80}`.
  - Rect keys: `x`, `y` default `0`; `w`/`width`, `h`/`height` accepted.
  - Rects with `w <= 0` or `h <= 0` are skipped.
  - If no valid rects remain, the whole window becomes click-through.
  - Coordinates are window-local pixels, independent of `coords` mode.
- Returns `true` on success, `false` if XShape is unavailable.
- If argument is a non-table/non-nil, logs an error and returns `false`.
- If the window handle itself is invalid, returns **zero values**.

#### `win:clear_input_rects() -> boolean`

Resets the input shape to the full window. Returns `true` on success, `false` if
the handle is invalid or XShape is unavailable.

#### `win:set_cursor(shape_or_nil)`

Sets the X cursor shape for the window. No return.

- `shape_or_nil`: string name (case-insensitive; accepted names listed in
  [Cursor shape names](#cursor-shape-names)), an empty string, or `nil`.
- `nil`, empty string, or any non-string resets to the parent/root default
  cursor (`XUndefineCursor`).
- Unknown shape names log an error and leave the current cursor unchanged.
- Invalid window handles do nothing.

### Window-manager behavior

#### `win:set_wm_input(enabled)` / `win:set_focusable(enabled)`

Strict boolean. No return. Sets `WM_HINTS.input` (`1`/`0`) to hint whether the
window manager should give this window keyboard focus. Useful for panels/bars
that should not steal focus.

#### `win:is_wm_input() -> boolean` / `win:is_focusable() -> boolean`

Reads `WM_HINTS.input`. Returns `true` when the hint is absent (ICCCP default),
and `false` for invalid handles.

#### `win:set_state(name, enabled?)`

Adds or removes an EWMH `_NET_WM_STATE_*` atom. No return.

- `name`: required string. Short names are uppercased and prefixed with
  `_NET_WM_STATE_` (e.g. `"above"` -> `_NET_WM_STATE_ABOVE`); full
  `_net_wm_state_*` names are also accepted. `"maximized"` and
  `"maximized_both"` are conveniences that apply to both
  `_NET_WM_STATE_MAXIMIZED_VERT` and `_NET_WM_STATE_MAXIMIZED_HORZ`.
- `enabled`: optional boolean, default `true`. If provided and non-nil it must
  be a boolean or Lua raises an argument error.
- If the window has not yet been mapped/known to the WM, the property is edited
  directly; otherwise a `_NET_WM_STATE` ClientMessage (action ADD=1/REMOVE=0,
  source=1) is sent to the root window.
- The WM decides whether to honor a state. Invalid/unknown names log an error and
  do nothing. No return from the Lua call.

#### `win:get_states() -> { "above", "maximized_vert", ... }`

Reads `_NET_WM_STATE` and returns an array of lowercase state names, stripping
the `_NET_WM_STATE_` prefix. Examples: `"above"`, `"below"`, `"fullscreen"`,
`"sticky"`, `"skip_taskbar"`, `"skip_pager"`, `"maximized_vert"`,
`"maximized_horz"`, `"focused"`, `"demands_attention"`. Returns an empty table
(not `nil`) for invalid windows or missing/malformed properties.

#### `win:set_desktop(n | "all")`

Moves the window to a 0-based EWMH desktop index or makes it sticky on all
desktops. No return.

- Number: integer in `0..0xFFFFFFFE`. Out of range logs an error and does
  nothing.
- String: case-insensitive `"all"`, `"any"`, or `"sticky"` -> `0xFFFFFFFF`.
- Any other string logs an error and does nothing.
- Unmapped windows update `_NET_WM_DESKTOP` directly; mapped windows send a
  `_NET_WM_DESKTOP` ClientMessage to the root.

#### `win:get_desktop() -> integer | "all" | nil`

Reads `_NET_WM_DESKTOP`. Returns the 0-based integer index, the string `"all"`
for `0xFFFFFFFF`, or `nil` if the window handle is invalid or the property is
missing/unreadable (for example before the WM sets it).

#### `win:raise()`

Raises the window with `XRaiseWindow` and marks stacking data dirty. No return.

#### `win:lower()`

Lowers the window with `XLowerWindow` and marks stacking data dirty. No return. `raise()` and `lower()`
act on the top-level window, so they also work when a window manager has put the window in a frame.

#### `win:set_keep_below(on)`

Turns the `keep_below` option on or off (see `window.create`). Turning it on lowers the window now.

#### `win:grab_input() -> boolean` / `win:ungrab_input()`

Grabs the keyboard and the pointer for this window, so no other client sees keys or clicks until
`ungrab_input`. Returns `false` if the window is not viewable yet or another client holds a grab (a WM
menu, say): try again on the next `update`.

#### `win:focus()`

Requests keyboard focus via `XSetInputFocus`. No return. If the window is not
viewable yet (not mapped), the request is remembered and applied when `MapNotify`
arrives, avoiding an X `BadMatch`.

### State queries

#### `win:is_focused() -> boolean`

`true` if the window currently has X input focus (tracked through FocusIn/FocusOut
events).

#### `win:is_hovered() -> boolean`

`true` while the pointer is inside the window (tracked through
EnterNotify/LeaveNotify; cleared on unmap). Independent of focus.

#### `win:is_covered() -> boolean`

`true` if another mapped top-level window occludes any part of this window.

#### `win:get_occluding_rects() -> { {x, y, w, h}, ... }`

Returns occlusion rectangles relative to this window's top-left in pixels. Each
entry has `x`, `y`, `w`, `h` integers. For an invalid handle, returns an empty
table. The list is refreshed when window stacking/geometry changes.

### Per-window mouse input

All mouse button arguments accept `"left"`, `"middle"`, or `"right"` (optional
string; default `"left"`). Unknown button names behave as "not pressed/down"
(`false`) rather than raising.

#### `win:get_mouse_pos() -> x, y`

Last known pointer position in window-local pixels. Returns `0, 0` for invalid
windows. Updated by motion and enter/leave events.

#### `win:get_mouse_pos_norm() -> nx, ny`

Pointer position divided by window width/height as numbers. Returns `0.0, 0.0`
if width/height is zero or window is invalid. Values are not clamped (can be
outside `0..1` while leaving/dragging).

#### `win:is_mouse_down(button?) -> boolean`

`true` while the button is held.

#### `win:is_mouse_pressed(button?) -> boolean`

`true` on the frame the button was pressed. Edge state cleared after `update()`.

#### `win:is_mouse_released(button?) -> boolean`

`true` on the frame the button was released. Edge state cleared after `update()`.

#### `win:get_mouse_wheel() -> integer`

Accumulated wheel delta for the frame: X11 button 4 adds `+1`, button 5 adds
`-1`. Reset after `update()`. Returns `0` for invalid windows.

### Per-window keyboard and text input

#### `win:is_key_down(key) -> boolean`

`true` while the key is held.

#### `win:is_key_pressed(key) -> boolean`

`true` on the frame the key initially went down (not on auto-repeat events).
Edge state cleared after `update()`.

#### `win:is_key_released(key) -> boolean`

`true` on the frame the key was released (auto-repeat fake releases are
filtered out). Edge state cleared after `update()`.

#### `win:is_key_repeated(key) -> boolean`

`true` on frames where X11 auto-repeat sent repeated KeyPress events for the
key. Edge state cleared after `update()`. This is what makes held Backspace,
Delete, Left, Right, etc. usable in editors; printable repeats also appear in
`get_text()`.

#### `win:get_text() -> string`

UTF-8 text typed into the window during this frame. Empty string when nothing
was typed or handle is invalid. Control keys (bytes below `0x20` and `0x7f`) are
not appended; key events with Ctrl/Alt/Super held are skipped for text. Uses XIM
`Xutf8LookupString` when available, otherwise Latin-1 `XLookupString`. Cleared
after `update()`.

#### `win:has_mod(mod1, mod2, ...) -> boolean`

Returns `true` when **all** named modifiers are currently held. No arguments
returns `false`. Unknown modifier names log an error and return `false`.
Modifier reading combines live X server pointer state (`XQueryPointer`) with
synthetic `keys_down`, so it also works for keys held before focus. Accepted
names are case-insensitive; see [Modifier names](#modifier-names-for-has_mod).

---

## `monitor` module

Monitor coordinates are root/screen pixels; sizes are pixels; `mm_w`/`mm_h` are
physical millimeter dimensions.

### `monitor.get_all() -> { monitor, ... }`

Returns an array of monitor tables. Each table has:

| Field | Type | Meaning |
| --- | --- | --- |
| `id` | integer | 1-based monitor index (same order as returned array). |
| `x`, `y` | integer | Top-left in root coordinates. |
| `w`, `h` | integer | Size in pixels. |
| `mm_w`, `mm_h` | integer | Physical size in millimeters. |
| `primary` | boolean | Whether this is the primary monitor. |
| `name` | string | Output/connector name (e.g. `"HDMI-2"`). |

Returns an empty table if no monitors are reported.

### `monitor.get_primary() -> monitor_table | nil`

Returns the monitor with `primary = true`, or the first monitor if none is
flagged, or `nil` when there are no monitors.

---

## `mouse` module

Convenience globals that read from the currently focused window, falling back to
the active window. If no window exists they return `false`/`0, 0`/`0`.
Button names are `"left"`, `"middle"`, `"right"`; default `"left"`.

| Function | Returns | Meaning |
| --- | --- | --- |
| `mouse.get_pos()` | `x, y` | Last pointer position in the focused/active window's local pixels, or `0, 0`. |
| `mouse.get_global_pos()` | `x, y` | Live root/screen pointer position via `XQueryPointer`, or `0, 0` if unavailable. |
| `mouse.is_down(btn?)` | boolean | Button currently held. |
| `mouse.is_pressed(btn?)` | boolean | Button pressed this frame. |
| `mouse.is_released(btn?)` | boolean | Button released this frame. |
| `mouse.get_wheel()` | integer | Accumulated wheel delta this frame. |

---

## `key` module

Convenience globals that read from the focused window, falling back to the
active window. Key strings use the same parser as `win:is_key_*`; see
[Key names accepted by key APIs](#key-names-accepted-by-key-apis). Missing
window or unknown key gives `false` / empty text.

| Function | Returns | Meaning |
| --- | --- | --- |
| `key.is_down(key)` | boolean | Key currently held. |
| `key.is_pressed(key)` | boolean | Key initially pressed this frame. |
| `key.is_released(key)` | boolean | Key released this frame. |
| `key.is_repeated(key)` | boolean | Key auto-repeated this frame. |
| `key.get_text()` | string | UTF-8 text typed this frame (empty when none). |

Bare modifier names (`"shift"`, `"ctrl"`, `"control"`, `"alt"`, `"meta"`,
`"super"`, `"win"`, `"windows"`, `"cmd"`, `"command"`) query either left or
right key of the pair. Explicit `lshift`/`rshift`, `lctrl`/`rctrl`, etc. query
that specific side.

---

## `clipboard` module

__NOTE:__ This module only support text for now...

### `clipboard.get() -> string`

Reads the X11 clipboard as a string. Returns an empty string if there is no text
or the clipboard is unavailable.

### `clipboard.set(text)`

Sets the X11 clipboard to `text` (required string). No return.

---

## `workspace` module

EWMH workspace/desktop observation and switching. All functions require an X11
display; if none is available, `workspace.state()` returns an empty table and
switch operations do nothing.

### `workspace.state() -> table`

Reads and returns a fresh snapshot table of the current EWMH state. Fields
(with aliases):

| Field | Alias | Type | Meaning |
| --- | --- | --- | --- |
| `number` | `count`, `number_of_desktops` | integer | `_NET_NUMBER_OF_DESKTOPS`, falling back to number of names if absent. |
| `current` | `current_desktop` | integer | `_NET_CURRENT_DESKTOP` (0-based, default `0`). |
| `active` | `active_window` | integer | `_NET_ACTIVE_WINDOW` XID (default `0`). |
| `names` | `desktop_names` | `{ string, ... }` | `_NET_DESKTOP_NAMES` entries (NUL-separated UTF-8 from X), 1-based array. `names` and `desktop_names` point to the same table. |
| `client_list` | — | `{ xid, ... }` | `_NET_CLIENT_LIST` window IDs, 1-based array. |
| `stacking` | `client_list_stacking` | `{ xid, ... }` | `_NET_CLIENT_LIST_STACKING` window IDs; both keys point to the same table, 1-based. |
| `clients` | — | `{ { window = xid, desktop = n\|"all"\|nil }, ... }` | Union of `client_list` and `stacking` (order preserved, duplicates removed), each with its `_NET_WM_DESKTOP` value. |
| `client_desktops` | — | map `[xid] = n\|"all"\|nil` | Same per-client desktop values keyed by window XID. |

Desktop values:

- Integer `0..N-1` for a specific desktop.
- `"all"` when `_NET_WM_DESKTOP` is `0xFFFFFFFF` (sticky/all desktops).
- `nil` if the client property is missing/unreadable (in `clients` it is the
  absent `desktop` field value; in `client_desktops` the key maps to `nil`).

Calling `workspace.state()` also ensures the engine selects `PropertyChangeMask`
on the root window and refreshes its watches on foreign clients. When
`on_workspace_changed` is not defined, the main loop skips workspace poll
processing and refreshes.

### `workspace.switch(index)` / `workspace.set_current(index)`

Sends an EWMH `_NET_CURRENT_DESKTOP` ClientMessage to the root window to switch
to the 0-based desktop `index`. No return.

- `index` must be an integer in `0..0xFFFFFFFE`; out-of-range logs an error and
  does nothing.
- Does not update `workspace.state()` directly; the WM's property update triggers
  the normal change/callback path.
- Only works with a live X display and a WM supporting EWMH desktop switching.

### `on_workspace_changed(state)` callback

When this global function exists, the engine:

- Selects `PropertyChangeMask` on the root window and on top-level clients in
  `_NET_CLIENT_LIST` / `_NET_CLIENT_LIST_STACKING`.
- Listens for changes to `_NET_NUMBER_OF_DESKTOPS`, `_NET_CURRENT_DESKTOP`,
  `_NET_DESKTOP_NAMES`, `_NET_CLIENT_LIST`, `_NET_CLIENT_LIST_STACKING`,
  `_NET_ACTIVE_WINDOW` on root and `_NET_WM_DESKTOP` on clients.
- Coalesces changes and calls `on_workspace_changed(workspace.state())` once per
  main-loop iteration when dirty.
- Forces a redraw after the callback.
- If the callback errors, logs the error and shows it through the error banner;
  the loop continues.

---

## `draw` module

All drawing functions draw into the current active render target (active window,
or the top buffer of the buffer target stack). Coordinates are top-left origin,
Y down. See [Coordinate systems](#coordinate-systems) for normalized scaling.

`draw.rect`, `draw.rect_outline`, `draw.circle`, `draw.circle_outline`,
`draw.line`, `draw.image`, and `draw.shader_rect` return no values.

### `draw.rect(x, y, w, h, [r, g, b, a | "#rrggbb"])`

Filled rectangle. Numeric color channels default to `1.0` individually
(omitting all yields opaque white). No return.

### `draw.rect_outline(x, y, w, h, thickness, [r, g, b, a | "#rrggbb"])`

Filled rectangle border made from four quads inside the box. `thickness` is
required and clamped to `0 .. min(w, h)/2`; no drawing if clamped to 0. No
return. Uses raw pixel values (not auto-scaled in normalized mode).

### `draw.circle(cx, cy, radius, [r, g, b, a | "#rrggbb"], segments?)`

Filled circle triangulated as a fan. `segments` is optional integer; when
omitted it is auto-chosen as `clamp(radius * 1.5, 16, 128)` (after normalized
scaling), and any value below 3 is clamped to 3. No return.

### `draw.circle_outline(cx, cy, radius, thickness, [r, g, b, a | "#rrggbb"], segments?)`

Ring inside `radius`. `thickness` is clamped to `0 .. radius`; no drawing if 0.
`segments` is argument 9, auto-chosen and clamped to at least 3 as above. No
return. Uses raw pixel values (not auto-scaled in normalized mode).

### `draw.line(x1, y1, x2, y2, [thickness], [r, g, b, a | "#rrggbb"])`

Line segment as an oriented quad. `thickness` is argument 5 (optional, default
`1.0`), and color starts at argument 6 (a hex string, or numeric `r, g, b, a`
with missing channels defaulting to `1.0`); you cannot omit `thickness` to pass
a color directly. If the segment length is <= `0.0001`, nothing is drawn. No
return.

### `draw.text(font, text, x, y, [r, g, b, a | "#rrggbb"], [opts]) -> w, h`

Draws text at `(x, y)` (top-left of first line). `font` is the object from
`font.load` or numeric font handle; `text` is a string.

Color is either:

- a string at argument 5, e.g. `draw.text(f, "hi", x, y, "#ff8800", opts)`;
  or
- numeric `r, g, b, a` starting at argument 5, with missing channels defaulting
  to `1.0`, followed by `opts` at argument 9.

`opts` (optional table):

| Key | Type | Default | Meaning |
| --- | --- | --- | --- |
| `align` | string | `"left"` | `"left"`, `"center"`, `"right"`; other values behave as left. Each line is offset by `box/2 - width/2` for `"center"` or `box - width` for `"right"`, where `box` is `0` for `draw.text` (so offsets are relative to `x`, often negative) and `max_w` for `draw.text_wrapped` (relative to `[x, x + max_w]`). |
| `underline` | boolean | `false` | Draw an underline per line. |
| `strike` | boolean | `false` | Draw a strike-through per line. |
| `line_height` | number | font default line spacing | Vertical distance between lines in pixels. |

- `\n` always breaks lines.
- Missing glyphs use automatic fontconfig fallback fonts. The lookup is done
  in-process with libfontconfig, once per character, and the font is used in
  the same frame (fonts found earlier are tried first, so a run of CJK text is
  not one lookup per character). The first use of a large font file takes a
  moment while FreeType loads it.
- Returns `w, h`: widest line width and `line_count * line_height`.
  In normalized mode, `x, y` are interpreted as fractions and returned `w, h`
  are normalized fractions too.
- Invalid/destroyed font handle logs once and returns **zero values**.

### `draw.text_wrapped(font, text, x, y, max_w, [r, g, b, a | "#rrggbb"], [opts]) -> w, h`

Same as `draw.text` with word wrapping to `max_w` pixels. Color starts at
argument 6; `opts` comes immediately after the color (`arg 7` for a hex string,
`arg 10` for numeric RGBA). `align` is relative to `[x, x + max_w]`. Breaks at
spaces and inside words only when a single word is wider than `max_w`; never
splits UTF-8 sequences. Returns `w, h` (widest wrapped line width and
`line_count * line_height`; normalized as described above). Invalid font returns
zero values.

### `draw.image(image, x, y, [w, h, [tint]], [opts])`

Draws an image handle (`image.load` / `image.from_rgba`). No return. Invalid
image logs and does nothing.

Flexible arguments:

- `draw.image(img, x, y)` — draws at native pixel size.
- `draw.image(img, x, y, w)` — draws scaled to width `w`; height defaults to
  source height.
- `draw.image(img, x, y, w, h)` — draws at `w x h`.
- Tint can be a hex string at argument 6 or numeric `r, g, b, a` starting at
  argument 6 (channels default to `1.0`).
- `opts` table may be argument 4 (when no explicit size), argument 6 (when size
  then opts), argument 7 after a hex tint, or argument 10 after numeric RGBA.

`opts` fields:

| Key | Type | Default | Meaning |
| --- | --- | --- | --- |
| `src` | `{ x, y, w, h }` (array indices `1..4`) | full image | Source rectangle in image pixels, measured from the image top-left. Read positionally via `src[1]..src[4]`; named keys are ignored, and missing indices keep full-image values. |
| `flip_x` | boolean | `false` | Mirror horizontally. |
| `flip_y` | boolean | `false` | Mirror vertically. |

Default drawn size equals the source rectangle size. In normalized mode, `x, y`
and explicitly provided `w/h` are fractions; omitted sizes remain native pixels.
Images are internally premultiplied RGBA8 with top row at `v = 1` and are lazily
uploaded to the GPU on first use.

### `draw.shader_rect(x, y, w, h, [tint])`

Draws a rectangle using the currently active custom shader (`shader.use`) over
a 1x1 white texture, without needing a buffer. `tint` may be a hex color string
at argument 5 or numeric `r, g, b, a` starting at argument 5. `rect_size` and
`rect_pos()` work in the shader. No return.

### `draw.push_clip(x, y, w, h)`

Pushes a scissor/clip rectangle. Nested clips intersect with the current top.
Coordinates are floor/ceil-rounded to integer pixels. Each render target has
its own saved clip stack; `buffer.begin` starts a fresh clip stack and
`buffer.finish` restores the interrupted one. In normalized mode `x, y, w, h`
scale by window size. No return.

### `draw.pop_clip()`

Pops the current clip. No return. Calling it with an empty stack logs an error
once and does nothing.

### `draw.clip_depth() -> integer`

Number of active clip rectangles on the current target (0 when no clip).

---

## `font` module

Fonts are loaded via fontconfig family patterns or direct font file paths. A
`font.load` return value is a table `{ id, name, size, bold, italic }` with the
`font` metatable as `__index`, so methods like `f:measure(text)` also work on
the object. All font functions below accept either the loaded object or the raw
integer font ID.

### `font.__open(name, size?, bold?, italic?) -> handle | nil`

Low-level loader called by `font.load`. `name` is used as a string (non-string
becomes `""` -> `"sans"`); `size` defaults to `16` and is clamped to `1..1000`
pixels; `bold` and `italic` are booleans (truthy). Returns a positive integer
font handle, or `nil` if font loading fails.

### `font.load(name, style?) -> font_object | nil`

Lua wrapper around `font.__open`. `name` should be a string; non-string values
become `""` -> `"sans"`. Family name (e.g. `"sans"`, `"Noto Serif"`, `""` ->
`"sans"`). If it contains `/` or ends with `.ttf`, `.otf`, `.ttc`, or `.pfb`
(case insensitive), it is treated as a file path resolved like other resources.

- `style`: optional table:
  - `size` (number, default `16`; internally clamped to `1..1000` pixels).
  - `bold` (boolean/truthy; ignored for file paths).
  - `italic` (boolean/truthy; ignored for file paths).
- Family lookup asks fontconfig (libfontconfig, the same answer as
  `fc-match`) for `family[:bold][:italic]`; if the family is not found/does not
  match, it logs an error and uses what fontconfig returns.
- Returns `nil` if loading fails; otherwise a table
  `{ id = handle, name = name, size = style.size or 16, bold = style.bold,
  italic = style.italic }` with `font` as metatable `__index` (so `f:measure`
  works). The stored `size` mirrors the passed value even when the internal
  size was clamped.

### `font.destroy(font)`

Destroys/invalidates a font handle. No return. Invalid handles do nothing.
Using a destroyed font in drawing/measurement logs and produces no drawing or
nil/no-value results as documented per function.

### `font.measure(font, text) -> width, height`

Measures a (possibly multi-line, `\n` separated) string with no wrapping.
Returns `width` = widest line width in pixels and `height` = `line_count *
default_line_spacing`, both numbers. Returns a single `nil` for an invalid font
handle.

### `font.measure_wrapped(font, text, max_w) -> width, height, line_count`

Measures text wrapped to `max_w` pixels (same wrapping rules as
`draw.text_wrapped`; `max_w <= 0` disables wrapping except for explicit `\n`).
Returns width (widest line), height, and line count. Returns a single `nil` for
an invalid font handle.

### `font.wrap(font, text, max_w) -> { line, ... }`

Returns a plain 1-based array of wrapped line strings. Returns a single `nil` for
an invalid font handle.

### `font.metrics(font) -> ascent, descent, line_height`

Returns three numbers: typical ascender, typical descender, default line
spacing. Returns a single `nil` for an invalid font handle.

---

## `image` module

Images are CPU-decoded and lazily uploaded to the GPU on first use. Handles are
integers starting at `1 << 20`. Images use premultiplied RGBA8 internally and
are flipped so the top row is at `v = 1`. Default sampler: linear filtering,
clamp wrap.

### `image.load(path, opts?) -> handle, width, height | nil, message`

Loads and decodes an image file via Simp's bitmap loader.

`opts` optional table:

| Key | Type | Default | Accepted values |
| --- | --- | --- | --- |
| `filter` | string | `"linear"` | `"nearest"` gives nearest; any other string gives linear. |
| `wrap` | string | `"clamp"` | `"clamp"`, `"repeat"`, `"mirror"`. Unknown logs an error and falls back to clamp. |

- Success: returns three values: integer handle, pixel width, pixel height.
- Failure to read/decode: returns `nil, "cannot read or decode '<resolved path>'"`.
- Unsupported pixel format: returns `nil, "'<resolved path>' has an unsupported pixel format"`.
- Supports 1/2/3/4-channel source bitmaps from Simp, converted to premultiplied
  RGBA8.

### `image.from_rgba(width, height, bytes, opts?) -> handle | nil`

Creates an image from raw RGBA8 pixel data.

- `width`, `height`: positive integers.
- `bytes`: byte string of **exactly** `width * height * 4` bytes, 4 channels in
  R,G,B,A order, straight (non-premultiplied) alpha, row-major top-to-bottom.
- `opts`: optional same `{ filter, wrap }` table as `image.load` (argument 4).
- Returns the integer image handle, or `nil` on invalid dimensions/wrong byte
  length (logs an error).

### `image.size(image) -> width, height | nil`

Returns pixel dimensions for a valid handle, or a single `nil` for an invalid or
destroyed handle.

### `image.destroy(image)`

Releases CPU pixels and GPU texture, nulls the handle slot. No return. Double
destroy/invalid handles are harmless no-ops.

### `image.set_filter(image, min_mode, mag_mode?)`

Sets magnification/minification filter on an image. No return.

- `min_mode`: required string for a valid handle; `"nearest"` -> nearest, any
  other string -> linear.
- `mag_mode`: optional string; defaults to the same mode as `min_mode`. If not
  a string/omitted, same as min.
- Applies immediately if the image is already uploaded; otherwise stored for
  upload time. Invalid handle does nothing.

### `image.set_wrap(image, s_mode, t_mode?)`

Sets texture wrap modes. No return.

- `s_mode`: required string for valid handle; `"clamp"`, `"repeat"`, or
  `"mirror"`. Unknown logs an error and keeps that axis's previous mode.
- `t_mode`: optional string; defaults to `s_mode` when omitted/non-string.
- Applies immediately if uploaded. Invalid handle does nothing.

---

## `shader` module

Shaders are fragment shader source files. The engine compiles a standard
fullscreen-quad vertex shader and wraps the file contents as the fragment stage.
Source paths resolve like other resources and are watched for hot reload. A
failed recompile keeps the previous working shader.

### Shader source conventions

Available in the prelude automatically:

- Vertex stage provides `position` (`vec3`), `color_scale` (`vec4`), `uv_0`
  (`vec2`), uniform `mat4 transform`, and varies to the fragment shader
  `vertex_color` and `texture_uv`.
- Fragment stage declares `out vec4 result`, `uniform sampler2D diffuse_texture`,
  `uniform vec2 rect_size` (pixel size of the quad being drawn for
  `draw.image`, `draw.shader_rect`, `buffer.draw`), helper
  `vec2 rect_pos()` (pixel position from the quad's top-left), and
  `vec4 unpremultiply(vec4 c)`.
- Your fragment shader must define `void main()` and write `result`.
- If the source begins with a `#version` line, that first line is removed before
  wrapping. The shader body is inserted after the engine's prelude.

### `shader.load(path) -> handle`

Loads or looks up a shader by resolved path. Returns a positive integer handle
(1-based); loading the same path again returns the same handle. Required string
path. The file is watched for edits. If no active window exists yet, loading is
deferred until one is created; compile errors log an error but still return a
handle (drawing with a failed/uncompiled shader falls back to no custom shader
where applicable).

### `shader.use(handle)`

Flushes queued immediate geometry and makes the shader active for subsequent
drawing. No return. An invalid/destroyed/uncompiled handle clears the active
custom shader (default composite shader is used).

### `shader.reset()`

Flushes queued geometry and restores the default composite shader. No return.

### Uniform setters

All return no values. Unknown uniform names or invalid/uncompiled shader
handles are silently ignored (no Lua error). Except for `set_texture`, value
arguments are only type-checked when the shader handle and uniform location are
valid.

- `shader.set_int(handle, name, value)` — `value` integer.
- `shader.set_float(handle, name, value)` — `value` number.
- `shader.set_vec2(handle, name, x, y)`
- `shader.set_vec3(handle, name, x, y, z)`
- `shader.set_vec4(handle, name, x, y, z, w)`
- `shader.set_texture(handle, name, texture, slot?)`
  - `texture`: integer buffer handle or image handle (required integer; checked
    even if the shader handle/uniform is invalid). Invalid texture handles
    ignored when binding.
  - `slot`: optional integer, default `0` (also checked regardless of shader
    validity). The texture is bound to GL texture unit `slot + 1` (unit 0 is
    reserved for `diffuse_texture`), and the sampler uniform is set to that
    unit. Binds the texture immediately.

---

## `buffer` module

Offscreen RGBA8 render targets. Handles are integers starting at `1` (distinct
from image handles). Default sampler: linear filtering, clamp wrap. Buffers are
premultiplied-alpha textures and can be sampled as shader textures or drawn with
`buffer.draw` (which un-premultiplies/tints via the default shader).

### `buffer.create(width, height) -> handle | nil`

Creates a render target cleared to transparent black. `width` and `height` must
be positive integers, and an active GL window must exist (create a window first
in `init()`). Returns an integer handle, or `nil` if dimensions are invalid, no
window/GL context exists, or texture creation fails (logs an error). Destroyed
slots are reused.

### `buffer.resize(buffer, width, height) -> boolean`

Resizes a buffer, preserving its sampler settings and clearing it to transparent
black. Returns `true` on success or if dimensions already match; returns `false`
if the handle is invalid, either dimension is <= 0, there is no active window,
the buffer is currently the active render target, or reallocation fails.
Reallocated textures get the same sampler settings.

### `buffer.begin(buffer, [r, g, b, a])`

Pushes the current render target and makes `buffer` active, then clears it with
`r, g, b, a` (all default `0.0`, i.e. transparent black). Also saves the current
clip stack and starts a fresh empty clip stack for the buffer. No return.

- Invalid handle logs `buffer.begin: invalid buffer` and does not change targets.
- Target stack is LIFO and can be nested; `graphics_end_frame` auto-closes any
  buffers left open at end of frame and logs a one-time warning.

### `buffer.finish()`

Flushes immediate geometry and pops one render target, restoring the previous
target and its clip stack. No return. If the stack is empty, does nothing.

### `buffer.draw(buffer, x, y, [w, h])`

Draws `buffer`'s texture at `(x, y)` in the current target. `w` and `h` default
to the buffer's native width/height when omitted. In normalized window mode,
`x, y` and explicitly supplied `w/h` scale by window size; omitted sizes stay
native pixels. No return. Invalid handle or drawing a buffer into itself logs
an error and does nothing.

### `buffer.destroy(buffer)`

Destroys the render target and nulls its slot. No return. Destroying the
currently active target is ignored; destroying an invalid/handle-already-null
does nothing.

### `buffer.set_filter(buffer, min_mode, mag_mode?)` / `buffer.set_wrap(buffer, s_mode, t_mode?)`

Same accepted values and semantics as `image.set_filter` / `image.set_wrap`
(handle is a buffer; applies immediately when a window/GL context is active).
No return.

---

## Built-in `require("surface")`

A convenience wrapper around a buffer and optional shader, loaded on demand as
an embedded Lua module with `require("surface")`.

```lua
local Surface = require("surface")
local s = Surface.new({ w = 640, h = 480, shader = "shaders/blur.frag" })
```

### `Surface.new(opts) -> Surface`

`opts` table:

| Field | Type | Meaning |
| --- | --- | --- |
| `w`, `h` | number | Required dimensions; passed to `buffer.create(w, h)`. |
| `shader` | string or nil | Optional shader path passed to `shader.load`. |

Object fields: `w`, `h`, `buf` (buffer handle), `shader` (shader handle or nil),
`uniforms` (table of stored uniform specs). `buf` is `nil` if `buffer.create`
failed (for example if no window exists), so create a window first in `init()`.

Methods:

#### `surface:resize(w, h)`

If dimensions differ, updates `w`/`h` and calls `buffer.resize(self.buf, w, h)`.
No return.

#### `surface:set(name, ...)` / typed setters

Stores a uniform value in `self.uniforms[name]` for application at draw time,
returns `self` for chaining. The final argument may be a kind string:
`"int"`, `"float"`, `"vec2"`, `"vec3"`, `"vec4"`, `"texture"`. If omitted, kind
is inferred at draw time:

- 1 number -> `float`
- 1 boolean -> `int` (`1`/`0`)
- 1 table with `.buf` -> `texture`
- 2/3/4 numbers -> `vec2`/`vec3`/`vec4`

Examples: `s:set("u_count", 3, "int")`, `s:set("u_tex", other_surface, "texture")`.

Typed convenience methods (all return `self`):

- `surface:set_int(name, value)`
- `surface:set_float(name, value)`
- `surface:set_vec2(name, x, y)`
- `surface:set_vec3(name, x, y, z)`
- `surface:set_vec4(name, x, y, z, w)`
- `surface:set_texture(name, texture, slot?)` — `texture` may be a `Surface`
  (uses `.buf`), a raw numeric buffer/image handle, or `{ buf = handle }`;
  optional `slot` passes through to `shader.set_texture`.

#### `surface:begin_draw([r, g, b, a])`

Calls `buffer.begin(self.buf, r or 0, g or 0, b or 0, a or 0)`. No return.

#### `surface:end_draw()`

Calls `buffer.finish()`. No return.

#### `surface:draw(x, y, w, h, [override_shader])`

Draws the surface buffer into the current target at `(x, y)` with size `w, h`.
No return.

- If a shader is present (`override_shader` or `self.shader`): activates it,
  sets its `resolution` uniform to `(self.w, self.h)`, applies all stored
  uniforms (assigning free `slot + 1` texture units to auto textures and
  avoiding explicit slots), draws, then calls `shader.reset()`.
- If no shader is present, draws through the default composite shader.

#### `surface:draw_to(dst, [override_shader])`

Renders this surface into another `Surface` object `dst`: calls
`dst:begin_draw(0, 0, 0, 0)`, draws this surface at `(0, 0, dst.w, dst.h)` with
the optional override shader, then `dst:end_draw()`. Useful for ping-pong /
multi-pass rendering. No return.

#### `surface:destroy()`

Destroys the underlying buffer and sets `self.buf = nil`. No return. Calling
again is safe; does not destroy the shader handle.

---

## Built-in `require("utf8")`

Because LuaJIT does not include a `utf8` library, the engine supplies one as an
embedded module loaded with `require("utf8")` (it is not installed as a global).
Functions operate on byte strings and move by whole UTF-8 characters; malformed
bytes count as single characters.

### `utf8.len(s) -> integer`

Number of characters (code points/sequences treated as units) in `s`.

### `utf8.next(s, i) -> integer`

Byte index immediately after the character starting at byte index `i`. If `i`
is at/after the end, returns an index beyond `#s`. Use with 1-based Lua indices.

### `utf8.prev(s, i) -> integer`

Byte index where the character before position `i` starts. Returns `1` when
`i <= 1`. Used for backspace/cursor movement.

### `utf8.offset(s, n) -> integer`

Byte index of the `n`-th character (1-based). Returns `#s + 1` when `n` is past
the last character (e.g. `n == utf8.len(s) + 1`). Values `n <= 1` return `1`.

### `utf8.sub(s, i, j) -> string`

Character-based substring from character `i` to `j` inclusive. Negative indices
count from the end (like `string.sub`). Out-of-range endpoints are clamped;
returns `""` when `i > j`.

### `utf8.chars(s) -> iterator`

Returns a Lua iterator function yielding each character string in `s`, then
`nil` when finished. Suitable for `for ch in utf8.chars(s) do ... end`.

### `utf8.char(code1, code2, ...) -> string`

Encodes each code point argument into UTF-8 and concatenates them. No
validation of surrogates/ranges beyond the standard 1–4 byte encoding branches.

### `utf8.codepoint(s, i?) -> integer | nil`

Returns the code point of the character starting at byte index `i` (default 1),
or `nil` if there is no byte at that index.

---

## Built-in `require("textbox")`

A small editable single-line/multiline text state helper loaded on demand as
an embedded module with `require("textbox")`. It does not create a window or
draw automatically; you call `update(win)` and `draw(...)` in your script.

```lua
local TextBox = require("textbox")
local box = TextBox.new({ font = f, text = "hello", max_length = 80 })
```

### `TextBox.new(opts?) -> TextBox`

`opts` optional table:

| Field | Type | Default | Meaning |
| --- | --- | --- | --- |
| `font` | font object/handle | `nil` | Font used by `draw`/`cursor_x`/`index_at`. |
| `text` | string | `""` | Initial text. |
| `max_length` | integer or nil | `nil` | Maximum length in UTF-8 characters; `nil` = unlimited. |
| `multiline` | boolean | `false` | Allows `\n` insertion and Enter key handling. |
| `blink` | number | `0.5` | Caret blink half-period in seconds. |

Object fields:

- `font`, `text`, `max_length`, `multiline`, `blink`, `changed_at`.
- `cursor`: byte index of the character **after** the caret (1 = before first
  character; `#text + 1` = at end).

### `box:insert(str) -> boolean`

Inserts `str` at the cursor, filtering out control characters (bytes `< 0x20`
and `0x7f`), except `\n` when `multiline` is true. If `max_length` is set, text
is truncated to the remaining character room. Returns `false` if nothing was
inserted (only filtered characters or no room); otherwise inserts, advances the
cursor by the inserted byte length, updates `changed_at`, requests a redraw, and
returns `true`.

### `box:backspace() -> boolean`

Removes one UTF-8 character before the cursor. Returns `false` at the start of
text or no removal; otherwise updates text/cursor, touches change time, and
returns `true`.

### `box:delete() -> boolean`

Removes one UTF-8 character at the cursor. Returns `false` at end of text;
otherwise removes, touches, and returns `true`.

### `box:left()` / `box:right()` / `box:home()` / `box:finish()`

Move the cursor by one character left/right, to start, or to end. Return no
values. `left`/`right` only touch/redraw when movement occurs; `home`/`finish`
always touch.

### `box:set_text(text)`

Replaces text and puts the cursor at the end. No return. Touches/redraws.

### `box:update(win) -> boolean`

Applies the input currently reported by window `win`:

- Appends typed text from `win:get_text()` using `insert`.
- Backspace, Delete, Left, Right are processed when `win:is_key_pressed(key)`
  **or** `win:is_key_repeated(key)` is true (so holding them repeats at the X11
  key-repeat rate).
- Home, End are processed on initial press.
- Enter inserts `\n` when `multiline` is true.
- Returns `true` if the text changed (typing, backspace, delete, multiline
  enter); cursor-only movement returns `false`.

### `box:cursor_x() -> number`

Pixel distance from the start of the text to the caret:
`font.measure(self.font, text before cursor)`. Returns a number (first return
value of `font.measure`).

### `box:index_at(px) -> integer`

Given `px` pixels from the start of the text, returns the byte index of the
caret position (character boundary) closest to `px`, including the start and
end positions. Useful for click-to-position-caret.

### `box:draw(x, y, [color], [opts]) -> width, height`

Draws `self.text` at `(x, y)` using `draw.text(self.font, ...)` and draws a
blinking caret unless disabled. Returns the `width, height` returned by
`draw.text`.

- `color`: color argument for the text (default `"#fff"`).
- `opts` optional table:
  - `caret`: `false` to disable the caret, or a color (e.g. `"#000"`) for the
    caret. When omitted, the text color is used (falling back to `"#fff"`).
- Blink phase is computed from `window.get_time()` minus `changed_at` modulo
  `blink * 2`; the caret is solid for the first half of each cycle. In a live
  window it calls `window.wake_in(...)` to request the next blink frame.

---

## `proc` module

Background command execution on worker processes. Callbacks run on the script's
Lua thread between frames and request a redraw.

### `proc.exec(command, [options], [callback]) -> job_id`

Starts a command (queued/async) and returns an increasing numeric job ID.

- `command`:
  - string: executed via `/bin/sh -c "<command>"`.
  - table/array of strings: executed directly as program + arguments (no
    shell), iterating indices `1..length`; entries should be strings.
- `callback`: optional function called when the job finishes:
  `callback(stdout, code, reason, stderr)`
  - `stdout`, `stderr`: strings containing captured output, each truncated to
    `max_output` bytes.
  - `code`: number — exit status on normal exit, `-1` for timeout, signal, or
    failure to start.
  - `reason`: `nil` on normal exit, otherwise one of:
    - `"timeout"` — exceeded `timeout` seconds and was killed.
    - `"signal"` — killed by a signal.
    - `"failed"` — could not start / process result failure.
- `options` optional table:

  | Key | Type | Default | Meaning |
  | --- | --- | --- | --- |
  | `timeout` | number | `10` | Seconds before killing the process. `0` or negative means no timeout. Timeout starts when the job actually starts (not while queued). |
  | `cwd` | string | `""` | Working directory; `""` inherits the engine's cwd. |
  | `queue` | string | `""` | Jobs with the same non-empty queue name run one at a time in submission order. |
  | `max_output` | integer | `1048576` (1 MiB) | Maximum bytes retained separately for stdout and stderr; excess is discarded. |

- At most 8 jobs run concurrently; additional jobs wait in order and are started
  as slots free up.
- Callback errors are logged by the engine; the loop continues.

### `proc.spawn(command, [options]) -> pid`

Starts a detached process that outlives the engine. No callback, no output
capture; the child's stdin is closed. Returns its numeric process ID, or `0` if
it could not be started.

- `command`: same string-shell / table-argv rules as `proc.exec`.
- `options`: optional table; only `cwd` (string, default `""`) is recognized.
- Detached children are reaped while the engine runs; they are not counted by
  `proc.pending()` and cannot be cancelled with `proc.cancel`.

### `proc.cancel(job_id) -> boolean`

Cancels a job started by `proc.exec`. If found, kills a running process (or
removes a queued one), frees it, and prevents its callback from running. Returns
`true` if a matching job existed, `false` otherwise. No-op for already finished
jobs or detached spawns.

### `proc.pending() -> integer`

Number of `proc.exec` jobs still tracked (running + waiting to run). Detached
`proc.spawn` children are not counted.

---

## `loop` module

### `loop.watch_fd(fd, callback, [mode]) -> boolean`

Registers a callback for a file descriptor to be included in the engine's
`poll(2)` wait set (e.g. D-Bus socket, FIFO, pipe, socket).

- `fd`: integer descriptor.
- `callback`: required function
  `callback(fd, readable, writable, closed)`.
  - `fd`: the descriptor integer.
  - `readable`: boolean, `POLLIN`/`POLLPRI`.
  - `writable`: boolean, `POLLOUT`.
  - `closed`: boolean, `POLLHUP`/`POLLERR`; this is the last callback and the
    watch is dropped afterward.
- `mode`: optional string, default `"r"`. Characters `r` add `POLLIN`, `w` adds
  `POLLOUT`; any mode with no recognized characters defaults to `POLLIN`.
- Returns `false` if `fd < 0`; raises a Lua error if `callback` is not a
  function; otherwise returns `true`.
- The callback is level-triggered and runs between frames when poll reports the
  descriptor ready. It does **not** automatically request a frame; call
  `window.request_redraw()` if the UI changed.
- Watching an already-watched `fd` replaces its callback/events and returns
  `true`.
- If the callback errors, the error is logged/shown on the error banner and the
  watch is dropped. If the fd was closed externally (`POLLNVAL`), the watch is
  silently dropped.

### `loop.unwatch_fd(fd) -> boolean`

Removes a descriptor watch. Returns `true` if it was watched and removed,
`false` otherwise.

---

## Key names accepted by key APIs

Key APIs (`win:is_key_*`, `key.is_*`, `win:has_mod` for modifiers separately)
accept a string parsed by `parse_keysym`:

1. Case-insensitive aliases below (matched by lowercasing the input):
   - Escape: `esc`, `escape`
   - Enter: `enter`, `return`, `kp_enter`, `keypadenter`
   - Space: `space`, `spacebar`
   - Tab: `tab`, `backtab`
   - Editing/navigation: `backspace`, `bksp`, `back`; `delete`, `del`;
     `insert`, `ins`; `left`, `arrowleft`, `leftarrow`; `right`,
     `arrowright`, `rightarrow`; `up`, `arrowup`, `uparrow`; `down`,
     `arrowdown`, `downarrow`; `home`; `end`; `begin`; `pageup`, `page_up`,
     `pgup`, `prior`; `pagedown`, `page_down`, `pgdn`, `next`
   - Modifiers/keys: `shift`, `lshift`, `shift_l`; `rshift`, `shift_r`;
     `ctrl`, `control`, `lctrl`, `control_l`; `rctrl`, `control_r`;
     `alt`, `lalt`, `alt_l`; `ralt`, `alt_r`; `meta`, `lmeta`, `meta_l`;
     `rmeta`, `meta_r`; `super`, `win`, `windows`, `cmd`, `command`, `lsuper`,
     `super_l`; `rsuper`, `super_r`; `capslock`, `caps`; `numlock`;
     `scrolllock`; `pause`; `print`, `printscreen`, `sysrq`; `menu`
   - Digits: `"0"`–`"9"`
   - Function keys: `f1`–`f24`
   - Keypad: `kp0`–`kp9`, `kp_add`, `kp_subtract`, `kp_sub`, `kp_multiply`,
     `kp_mul`, `kp_divide`, `kp_div`, `kp_decimal`, `kp_period`,
     `kp_separator`, `kp_equal`
2. Single ASCII letters: `"A"`–`"Z"` are converted to their lowercase keysym for
   matching (so `is_key_pressed("A")` matches the `a` key; use `has_mod("shift")`
   to require Shift).
3. Anything else: passed to X11 `XStringToKeysym(name)`; if X11 knows the name,
   that keysym is used, otherwise it is `NoSymbol` and key queries return
   `false`. Examples of X11 keysym names include `"BackSpace"`, `"Page_Up"`,
   `"F12"`, `"Delete"`, `"Home"`, `"End"`, etc.

Keypad keys with NumLock off are normalized to their numeric/navigation keysym
so a physical keypad key behaves the same whether NumLock is on or off.

Bare modifier names (`shift`, `ctrl`, `control`, `alt`, `meta`, `super`, `win`,
`windows`, `cmd`, `command`) match either the left or right key of the pair in
`is_key_*` queries.

---

## Cursor shape names

Accepted by `win:set_cursor(name)` (case-insensitive). Unknown names log an
error and leave the current cursor unchanged. `nil` / `""` resets to default.

- Default/arrow: `default`, `arrow`, `left_ptr`, `normal`
- Pointer/hand: `pointer`, `hand`, `hand2`, `link`
- Open/grab hand: `grab`, `openhand`, `hand1`
- Closed/grab hand: `grabbing`, `closedhand`, `fist`
- Text/I-beam: `text`, `ibeam`, `xterm`, `i-beam`
- Move/fleur: `move`, `fleur`, `all-scroll`
- Crosshair: `crosshair`, `cross`
- Busy/wait: `wait`, `watch`, `busy`
- Help: `help`, `question`, `question_arrow`
- Horizontal resize: `ew-resize`, `h-resize`, `col-resize`,
  `sb_h_double_arrow`
- Vertical resize: `ns-resize`, `v-resize`, `row-resize`,
  `sb_v_double_arrow`
- Diagonal resize: `nesw-resize`, `sw-resize`, `ne-resize` (maps to
  top-right-corner cursor / `/`), `nwse-resize`, `se-resize`, `nw-resize` (maps
  to top-left-corner cursor / `\`)
- Sizing: `sizing`, `resize`
- Pencil/edit: `pencil`, `edit`
- Target: `target`
- Reverse crosshair: `cross-reverse`
- Pointers: `right_ptr`, `center_ptr`
- Misc: `plus`, `exchange`

---

## Modifier names for `has_mod`

Used by `win:has_mod(...)` (case-insensitive; all named modifiers must be held):

| Modifier names | X11 mask |
| --- | --- |
| `shift` | `ShiftMask` |
| `ctrl`, `control` | `ControlMask` |
| `alt`, `mod1` | `Mod1Mask` |
| `super`, `meta`, `win`, `windows`, `cmd`, `command`, `mod4` | `Mod4Mask` |
| `altgr`, `mod5` | `Mod5Mask` |
| `caps`, `capslock`, `lock` | `LockMask` |
| `num`, `numlock`, `mod2` | `Mod2Mask` |
| `mod3` | `Mod3Mask` |

Unknown modifier names log an error and return `false`. Calling `has_mod()` with
no names returns `false`.

---

## EWMH window types

Accepted by `window.create({ ewmh_type = ... })` and
`win:set_ewmh_type(...)` (exact lowercase names):

- `desktop`
- `dock`
- `toolbar`
- `menu`
- `utility`
- `splash`
- `dialog`
- `dropdown_menu`
- `popup_menu`
- `tooltip`
- `notification`
- `combo`
- `dnd`
- `normal`

`window.create` accepts one string or an array of strings. `win:set_ewmh_type`
accepts one or more string arguments. Unknown names log an error and are
ignored; valid names are OR-combined into `_NET_WM_WINDOW_TYPE`.

---

## Embedded Lua modules

These modules are embedded into the luget executable at build time by
`src/stdlib.jai`, which reads the Lua files in `src/battery/`, and are loaded
with `require("<name>")`; no files need to be shipped beside the script.
They are loaded once per process and keep their state across script hot reloads.
A Lua file of the same name found earlier by `require` overrides an embedded
module. Many of them use `ffi.cdef` and `loop.watch_fd`, so they work with the
engine's [hot reload rules](#paths-hot-reload-and-require).

### `require("battery")`

Battery/AC state from `/sys/class/power_supply`, with optional UPower push
updates on the system bus.

- `battery.read([name]) -> table | nil`: first battery (or named one) with
  `name`, `status`, `percent`, `plugged`, `energy_now`, `energy_full`,
  `energy_full_design` (Wh), `watts`, `voltage`, `time_remaining` (seconds, nil
  when unknown), `health`, `cycle_count`, `technology`, `manufacturer`, `model`,
  `charge_start_threshold`, `charge_end_threshold`.
- `battery.list() -> { name, ... }`, `battery.ac() -> boolean`.
- `battery.set_charge_thresholds(start, stop [, name])`: writes charge
  thresholds (needs root or a udev rule).
- `battery.upower() -> { props, ... } | nil, err`: UPower device property
  tables (`State`, `Percentage`, `EnergyRate`, `Capacity`, `state_name`, ...).
- `battery.start({ on_change = fn, name = ?, poll = 30,
  poll_discharging = 10, bus_poll = ? }) -> boolean`: subscribes to UPower
  when available (returns `true`) and/or polls sysfs; calls `on_change(b)` on
  changes, requests a redraw, and re-arms `window.wake_in`.
- `battery.stop()`, `battery.update()`: call `update()` from `update(dt)`.

### `require("brightness")`

Backlight and keyboard backlight read/write via sysfs, logind, or
`brightnessctl`.

- `brightness.devices()` / `brightness.keyboard()` -> arrays of device tables
  `{ class, name, path, value, max, percent, kind, type, power }`.
- `brightness.get({ device = ?, class = ? }) -> percent, raw, max`.
- `brightness.set(value, opts?) -> true, method | nil, err`: `value` is a
  percent; `opts` accepts `device`, `class`, `methods` (ordered list of
  `"logind"`, `"sysfs"`, `"brightnessctl"`, default logind first).
- `brightness.adjust(delta, opts?)`: relative percent change, clamped to
  `1..100`.
- `brightness.ddc_get([opts], cb)` / `brightness.ddc_set(percent, [opts], cb)`:
  async external-monitor DDC via `ddcutil`; `opts.display` selects a display.
  Callbacks receive `(percent, max)` and `(ok)` respectively.

### `require("pipewire")`

Control the default PipeWire/PulseAudio output (sink), input (source), and
available audio devices. The module prefers `wpctl` (WirePlumber) and falls
back to `pactl` for sink/source volume and mute. Reads and writes are normally
launched as asynchronous `proc.exec` jobs; `read_sync` is the blocking
exception. Change notifications use `pactl subscribe` when available and
otherwise fall back to polling.

The common state table returned by reads and `get` has these fields:

- `volume`: linear volume level (for example, `0.4` means 40%).
- `percent`: rounded percentage.
- `muted`: boolean.

- `pipewire.backend() -> "wpctl" | "pactl" | nil`: detects the available command
  once and caches the result. `wpctl` is preferred.
- `pipewire.get([kind]) -> state | nil`: returns the cached state for `"sink"`
  (default output) or `"source"` (default input). It does not perform a read.
- `pipewire.read_sync([target]) -> state | nil, err`: performs one blocking read
  with a two-second command timeout. `target` may be omitted or be `"sink"`,
  `"source"`, a `wpctl` node ID, or a node name. Successful reads of the default
  sink/source update the cache; arbitrary node reads do not. With the `pactl`
  backend, arbitrary node targets are not supported.
- `pipewire.read([target], [callback])`: performs one asynchronous read. The
  callback receives `(state | nil, err)`. `target` follows the same rules as
  `read_sync`; the callback is optional. Successful default sink/source reads
  update the cache and may trigger `on_change`.
- `pipewire.refresh()`: asynchronously reads both the default sink and source.
  Overlapping refreshes are coalesced so an in-flight refresh is followed by at
  most one additional refresh.
- `pipewire.set_volume(level, opts?) -> number`: asynchronously sets the target
  volume and immediately returns the clamped level. `level` is clamped to
  `0..opts.limit` (default limit `1.0`). `opts.target` is `"sink"` (default),
  `"source"`, or a `wpctl` node ID/name; `opts.unmute` defaults to `true`.
  Writes to the same target are coalesced, retaining the latest requested
  level. For the default sink/source, the cached state is updated optimistically
  and refreshed after the write. Node targets require `wpctl`.
- `pipewire.adjust(delta, opts?) -> number | nil`: adds `delta` to the current
  target volume and delegates to `set_volume`. It uses the cached state first,
  otherwise performs a synchronous read; returns `nil` if no state is available.
- `pipewire.set_mute(state, opts?) -> boolean`: asynchronously sets mute state
  on `opts.target` (same target rules as `set_volume`). `state` is a boolean or
  `"toggle"`. Returns `false` when the selected backend cannot perform the
  operation (for example, a node target with the `pactl` backend); otherwise
  returns `true` after scheduling the command. Cached default sink/source state
  is updated optimistically.
- `pipewire.toggle_mute(opts?) -> boolean`: shorthand for
  `pipewire.set_mute("toggle", opts)`.
- `pipewire.devices([callback])`: asynchronously lists sinks and sources using
  `wpctl status`. The callback receives
  `({ sinks = { device, ... }, sources = { device, ... } } | nil, err)`;
  each device has `id`, `name`, `default`, and may include `volume` and `muted`.
  This operation requires `wpctl`; the callback receives an error when it is
  unavailable or no devices could be parsed.
- `pipewire.set_default(id, [callback])`: selects the default device using
  `wpctl set-default`. The callback receives `(ok, err?)`; the module then
  refreshes sink/source state. This operation requires `wpctl`.
- `pipewire.start(opts?) -> boolean`: starts monitoring. `opts.on_change` is
  called as `on_change(state, kind)`, where `state` contains the cached `sink`
  and `source` states and `kind` is the one that changed (`"sink"` or
  `"source"`). `opts.events` defaults to `true` and enables the
  `pactl subscribe` event stream; set it to `false` to disable events.
  `opts.poll` defaults to `5` seconds and is used when the event stream is
  unavailable or disabled. An initial asynchronous refresh
  is started. Returns `true` if the event stream is running, or `false` if the
  module will rely on polling.
- `pipewire.update()`: call from `update(dt)`. When `on_change` is installed,
  retries a dropped event stream; when no event stream is running, refreshes on
  the polling interval. It uses `window.wake_in` to schedule the next wake when
  an `on_change` callback is installed.
- `pipewire.stop()`: closes the event stream and removes the change callback.

The parser helpers are also exported for testing or custom command output:

- `pipewire.parse_wpctl_volume(text) -> state | nil`: parses `wpctl get-volume`
  output.
- `pipewire.parse_pactl(volume_text, mute_text) -> state | nil`: parses
  `pactl` volume and mute output.
- `pipewire.parse_status(text) -> { sinks, sources }`: parses the audio section
  of `wpctl status` into device tables.

### `require("sysfs")`

Small helpers for `/sys` (and `/proc`) files:

- `sysfs.now() -> number`: monotonic seconds.
- `sysfs.list(dir) -> { name, ... }`: sorted directory names, empty if missing.
- `sysfs.read(path) -> string | nil`: trimmed file contents.
- `sysfs.read_num(path) -> number | nil`, `sysfs.write(path, value) -> boolean`,
  `sysfs.exists(path) -> boolean`.

### `require("layout")`

Pure-Lua box/flex/grid layout solver and rectangle hit-testing.

- Box model: `layout.box(x, y, w, h [, padding [, gap]]) -> { x, y, w, h,
  padding, gap }`; `layout.inset(box [, padding]) -> inner_box`. `padding` is
  a number, or a table with `left`/`l`/`right`/`r`/`top`/`t`/`bottom`/`b` or
  `x`/`y`. `gap` may be a number or `{ x =, y = }`.
- Flex containers use a builder/stack API:
  `layout.begin_row(opts)`, `layout.begin_column(opts)`,
  `layout.item(spec)`, `layout.end_layout([callback]) -> boxes`.
  `opts`: `x`, `y`, `w`, `h` (with `win = window_object`, missing `w`/`h`
  default to `win:get_size()`), `gap`, `padding`, `align` (`"stretch"` default,
  `"start"`, `"center"`, `"end"` cross-axis), `justify` (`"start"` default,
  `"center"`, `"end"`, `"space-between"` main-axis).
- Flex item `spec`: `w`, `h` fixed sizes (an omitted cross-axis size
  stretches when aligned `"stretch"`; an omitted main-axis size is `0`),
  `grow` (non-negative weight sharing leftover main-axis space
  proportionally), per-item `align`, `min_w`/`max_w`/`min_h`/`max_h` clamps,
  and optional `id`.
- Grid: `layout.begin_grid(cols, gap, padding, opts)` or
  `layout.begin_grid{ cols =, gap =, padding =, x =, y =, w =, h =, cell_h =,
  row_h =, win = }`. Each item is `layout.item{ id?, colspan = 1, w?, h?,
  min_w?, max_w?, min_h?, max_h?, align?, valign? }`. Columns share the
  inner width equally; `colspan` spans columns; row height is
  `cell_h`/`row_h` or the tallest explicit `h` in that row (a row with neither
  is height `0`). `align`/`valign` default to `"stretch"` and also accept
  `"start"`, `"center"`, `"end"` when an explicit item size is smaller.
- `layout.end_layout([callback])` solves and pops the current container,
  returning a 1-based array of boxes `{ x, y, w, h, id?, spec, index, ... }`;
  grid boxes also have `row`, `col`, `colspan`. `boxes.by_id[id]` maps item
  `id`s to their boxes. If `callback(box, spec, index)` is given it runs for
  each box after solving (nested `begin_*` layouts may be opened/called there).
- Hit testing: `layout.is_hovered(x, y, w, h [, win])` or
  `layout.is_hovered(box [, win])`; `layout.is_clicked(x, y, w, h [, btn
  [, win]])` or `layout.is_clicked(box [, btn [, win]])`. `btn` defaults to
  `"left"`; without `win` the global `mouse.*` helpers are used. A rectangle
  is half-open (`x <= px < x + w`); `is_clicked` is true on the frame the
  button is pressed while hovered.

### `require("dbus")`

D-Bus client/server on `libdbus-1` through LuaJIT FFI (`dbus.available` reports
whether the library was found).

- `dbus.connect("session" | "system" [, { watch = false }]) -> bus | nil, err`:
  by default the connection's fd is registered with `loop.watch_fd` so incoming
  messages arrive on their own; with `watch = false`, call `bus:poll()` from
  `update(dt)` and use `window.wake_in()`.
- Signatures use D-Bus syntax (`y b n q i u x t d s o g h`, arrays `as`, dicts
  `a{sv}`, structs `(si)`, variants `v`). Incoming values are decoded to Lua
  lists/tables with variants unwrapped.
- `bus:fd() -> integer | nil`, `bus:watch() -> boolean`, `bus:unwatch()`,
  `bus:name() -> string`, `bus:connected() -> boolean`, `bus:close()`.
- `bus:request_name(name) -> ok, reason`: requests a well-known name without
  queueing.
- `bus:call(dest, path, iface, method, sig?, args?, timeout_ms?) -> ok, results | errtext`:
  blocking call (default timeout 2000 ms); `results` is a list with `.n` set.
- `bus:send(dest, path, iface, method, sig?, args?) -> boolean`: fire-and-forget.
- `bus:get(dest, path, iface, prop, timeout?)` / `bus:get_all(dest, path, iface, timeout?)`
  / `bus:set(dest, path, iface, prop, vsig, value, timeout?)`.
- `bus:emit(path, iface, name, sig, ...)`: broadcast a signal.
- `bus:on_method(path, iface, member, fn)`: serve a method; `fn(args, msg)`
  returns a reply signature followed by values (or nothing).
- `bus:subscribe({ sender=?, path=?, interface=?, member=? }, fn)`: match
  signals; `fn(info)` receives `{ path, interface, member, sender, args }`.
- `bus:poll() -> count | nil, "disconnected" | "closed"`: non-blocking dispatch.

### `require("xss")`

X11 idle time via MIT-SCREEN-SAVER (`libXss`) through FFI, on its own X
connection; `xss.available()` reports whether it works.

- `xss.idle() -> number | nil`: seconds since last keyboard/mouse input.
- `xss.idle_ms() -> integer | nil`, `xss.now() -> number` (monotonic seconds).
- `xss.reset()`: reset the screensaver/DPMS timers.
- `xss.suspend(on)`: ask the X server not to blank while this client is connected.
- `xss.watch({ after = 300, poll = 1, on_idle = fn, on_active = fn }) -> watcher`:
  callbacks receive idle seconds; call `watcher:stop()` to remove.
- `xss.update()`: drives watchers and re-arms `window.wake_in`; call from
  `update(dt)`. `xss.close()` closes the X connection.

### `require("idle_inhibit")`

Serves `org.freedesktop.ScreenSaver` on the session bus and suspends X
screensaver/DPMS while inhibitors are held. Built on `dbus` and `xss`.

- `idle_inhibit.start({ poll = 0.25, keepalive = 30, on_change = fn, on_lock = fn }) -> boolean | false, err`:
  `on_lock()` runs when a client calls `org.freedesktop.ScreenSaver.Lock` (or `SetActive(true)`), which is
  how an idle daemon can ask for the screen to be locked.
  `on_change(active, list)` fires when the inhibitor set changes. Fails if
  another service already owns the name.
- `idle_inhibit.active() -> boolean`, `idle_inhibit.list() -> { { cookie, app, reason, sender, since }, ... }`.
- `idle_inhibit.hold(app, reason) -> { cookie, release }`: inhibitor of your own.
- `idle_inhibit.update()` (from `update(dt)`), `idle_inhibit.stop()`.
- Inhibitors owned by a client that exits are dropped when its bus name
  disappears.

### `require("logind")`

`org.freedesktop.login1` on the system bus; needs `dbus`.

- `logind.start({ on_sleep = fn, on_resume = fn, on_lock = fn, on_unlock = fn }) -> boolean | false, err`:
  `on_sleep` fires on `PrepareForSleep(true)`, `on_resume` on
  `PrepareForSleep(false)`; `Lock`/`Unlock` come from the session signals.
- `logind.inhibit(what, who, why, mode) -> { fd, release } | nil, err`: takes a
  logind inhibitor lock (`what`: `"sleep"`, `"idle"`, `"shutdown"`, ...;
  `mode`: `"delay"`, `"block"`). `logind.inhibit_sleep(who, why)` is the
  `"sleep"`/`"delay"` shorthand.
- `logind.update()` (from `update(dt)`), `logind.stop()`.

### `require("mpris")`

Control and watch MPRIS media players on the session bus; needs `dbus`.

- `mpris.start({ poll = 0.25, on_change = fn }) -> boolean | false, err`:
  discovers `org.mpris.MediaPlayer2.*` players and tracks `PropertiesChanged`;
  `on_change(players)` fires on updates.
- `mpris.players() -> { player, ... }`, `mpris.active() -> player | nil` (the
  playing player, else the most recently active one). Each player has `name`,
  `id`, `owner`, `identity`, `desktop_entry`, `status` (`"Playing"`/`"Paused"`/
  `"Stopped"`), `loop`, `shuffle`, `volume`, `rate`, `can_*`, `last_active`,
  and `metadata` (`title`, `artist`, `artists`, `album`, `length` in µs,
  `art_url`, `track_id`, `url`, `raw`).
- Controls take an optional player argument (default: active player):
  `play`, `pause`, `play_pause`, `stop_playback`, `next`, `previous`,
  `seek(us)`, `set_position(us)`, `set_volume(v)`, `raise`, `quit`.
- `mpris.position([player]) -> number | nil`: current position in seconds
  (one short blocking call).
- `mpris.update()` (from `update(dt)`), `mpris.stop()` (disconnect).

### `require("pam")`

Check passwords through PAM (`libpam.so.0`) in a forked child, so PAM delays
never stall a frame; `pam.available` reports whether the library was found.

- `pam.user() -> string`: name of the current account.
- `pam.start(user, password, opts?, cb) -> handle | nil`: starts an async check;
  `cb(ok, message)` runs from `pam.update()`. `opts` accepts `service` (default
  `"login"`), `account_service` (a second PAM service for the account check, for
  setups that use `common-auth` as `service`; see `src/battery/pam.lua`), `user`,
  `timeout` (default 30 seconds). `password` may be a Lua
  string or an FFI `char[?]` buffer (zeroed right after the fork). The returned
  handle has `cancel()`.
- `pam.check(user, password, opts?) -> ok, message`: blocking variant.
- `pam.update()`: polls running checks; call from `update(dt)`.

### `require("systray")`

A StatusNotifierItem host (needs `dbus`; no XEmbed). It owns
`org.kde.StatusNotifierWatcher` when nothing else does and registers as a host
with the existing one otherwise.

- `systray.start({ on_change = fn }) -> true | false, err`: `on_change()` runs when an item appears,
  disappears or changes.
- `systray.items() -> list`: items in registration order. Fields: `key`, `id`, `title`,
  `status` (`"Active"`, `"Passive"`, `"NeedsAttention"`), `icon` (image handle or `nil`; from
  `IconPixmap`, else a PNG found through `IconName`), `has_menu`, `is_menu` (left click should open the
  menu).
- `item:activate(x, y)`, `item:secondary(x, y)`, `item:context_menu(x, y)`, `item:scroll(delta, orientation?)`:
  one-way calls to the item.
- `item:menu() -> entry | nil, err`: the `com.canonical.dbusmenu` tree as
  `{ id, label, enabled, separator, toggle, checked, submenu, children }` (mnemonic underscores removed,
  hidden entries dropped). `item:menu_event(id)` sends the click.
- `systray.stop()`.
