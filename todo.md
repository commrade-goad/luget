### 1. ;;PARTIAL;; Drawing Primitives (Jai + Lua)

* [x] **`draw_rect(x, y, w, h, r, g, b, a)`** — wrapper around `Simp.set_shader_for_color()` + `Simp.immediate_quad(...)`
* [ ] **`draw_rect_outline(x, y, w, h, thickness, r, g, b, a)`** — 4 quads (useful for borders & debugging layouts)
* [x] **`draw_circle(cx, cy, radius, r, g, b, a, segments?)`** — triangle fan via `Simp.immediate_triangle` and of course draw_circle_outline
* [x] **`draw_line(x1, y1, x2, y2, thickness, r, g, b, a)`** — oriented quad using a perpendicular normal
* [x] **Scissor / Clipping** — `draw.push_clip(x, y, w, h)` / `draw.pop_clip()`: nested clips intersect, each render target has its own stack
* [x] **Textures / Images** — `image.load` / `image.from_rgba` / `image.size` / `image.destroy`, `draw.image(img, x, y, w?, h?, tint?, { src, flip_x, flip_y })`, images usable as shader uniforms
* [x] **Custom Shaders** — passing custom GLSL fragment shaders (blur, vignette, drop shadow, rounded corners) since `Simp` alone only gives you basic color/texture shaders

### 2. ;;DONE;;    Fonts & Text

* [x] **Font loading** — `load_font(path, pixel_height)` returning a font ID/handle (via `Simp.get_font_at_size`)
* [x] **Basic text drawing** — `draw_text(font, text, x, y, r, g, b, a)` (`Simp.draw_text`)
* [x] **Text measurement** — `measure_text(font, text) -> w, h` (`Simp.prepare_text`) so buttons, labels, and layouts know how big text is
* [x] **Word wrapping** — `draw_text_wrapped(font, text, x, y, max_width, r, g, b, a)` and `measure_text_wrapped(font, text, max_width) -> w, h` (splitting on whitespace, handling `\n`, advancing by line height)
* [x] **Alignment** — left / center / right (built easily on top of `measure_text`)

### 3. ;;ZERO;;    Layout (Flex / Grid)

*(Best written in **Lua** directly on top of `measure_text` + `window_get_size`, rather than in Jai, so you can iterate fast without recompiling.)*

* [ ] **Box model helper** — `{ x, y, w, h, padding, gap }`
* [ ] **Flex layout (row / column)** — `begin_row` / `begin_column` / `end_layout`, supporting `gap`, `padding`, `align` (start/center/end), `justify` (start/center/end/space-between), and `grow`
* [ ] **Grid layout** — `begin_grid(cols, gap, padding)` for icon grids, dashboards, or calendars
* [ ] **Rect hit-testing** — `is_hovered(x, y, w, h)` and `is_clicked(x, y, w, h, btn?)` for immediate-mode widgets

### 4. ;;DONE;;    Input Getters (Wiring Existing + Adding Keyboard)

* [x] **Mouse position** — `get_mouse_pos() -> mx, my` *(watch X11 top-left vs `Simp` bottom-left Y flip)*
* [x] **Mouse buttons** — `is_mouse_down(btn?)`, `is_mouse_pressed(btn?)`, and add `mouse_released` (`is_mouse_released(btn?)`) for click-on-release widgets
* [x] **Mouse wheel** — `get_mouse_wheel() -> delta`
* [x] **Keyboard state** — track `key_down`, `key_pressed`, `key_released` in `window.jai` via `XLookupKeysym` (`KeyPress` / `KeyRelease`), plus `is_key_down(key)` / `is_key_pressed(key)` in Lua
* [x] **Text input buffer** — capture typed UTF-8 characters (`XLookupString` / XIM) for future text inputs/search bars
* [x] **Clipboard** — `get_clipboard()` / `set_clipboard(text)` (later, once you have text inputs)

### 5. ;;DONE;;    Small Window / Cleanup Items Left in Your Files

* [x] **Expose `set_strut` / `clear_strut` & `set_wm_class`** in `window_bindings.jai` (already implemented in `window.jai`)
* [x] **Expose `window_get_pos` / `window_set_pos`** (`XMoveWindow`) so bars and popups can place themselves precisely
* [x] **Multiple windows (later)** — turn `g_win` into Lua userdata when you're ready to run a bar + desktop + overlay in one script




### 1. Core Graphics (Jai)

* **Images & textures:** `image.load` / `image.size` / `draw.image` / `image.destroy` (handling straight-alpha vs. premultiplied and V-flip mismatch), plus extending `shader.set_texture` beyond `buffer_get` so image handles work as shader uniforms.
* **Zero-FBO shader quad:** `draw.shader_rect` backed by a `1x1` white texture so standalone rounded rects, pills, and borders don't need an FBO `Surface`.
* **Sampler wrap & filter:** `buffer.set_wrap` (`GL_CLAMP_TO_EDGE` vs. `GL_REPEAT`) and `buffer.set_filter` so separable blurs and shadows don't bleed opposite edges.
* **Scissor / clip stack:** `draw.push_clip` / `draw.pop_clip` with nested intersection, `Simp.immediate_flush()`, bottom-left `glScissor` Y-flip, and scoping across `g_target_stack`.

### 2. X11 Shell, Workspaces & Input (Jai)

* **Window/WM hooks:** partial `win:set_input_rects` (full-window click-through is already done), `WM_HINTS.input` for non-focus-stealing bars, cursor shapes (`XCreateFontCursor` / `XDefineCursor`), `_NET_WM_STATE` / `_NET_WM_DESKTOP`, `raise` / `lower` / `focus`, and per-monitor default span in `set_strut` (currently defaults to full virtual screen width/height).
* **Input & IPC:** `EnterWindowMask` / `LeaveWindowMask` (`win:is_hovered()`), `mouse.get_global_pos()`, `keys_repeat` for non-text editing keys (`Backspace`, `Left`, `Right`, etc.—printable repeats already flow through `text_input`), extended `parse_keysym` aliases + `win:has_mod()`, and an IPC toggle channel (`SIGUSR1` self-pipe or socket).
* **`workspace`:** watch EWMH root properties (`_NET_NUMBER_OF_DESKTOPS`, `_NET_CURRENT_DESKTOP`, `_NET_DESKTOP_NAMES`, `_NET_CLIENT_LIST`, `_NET_CLIENT_LIST_STACKING`, `_NET_ACTIVE_WINDOW`) and per-client `_NET_WM_DESKTOP` (`0xFFFFFFFF` = all desktops) via `PropertyNotify`; switch workspaces by sending a `_NET_CURRENT_DESKTOP` `ClientMessage` to root with `data.l[0]` set to the target index.
* **`idler`:** `dlopen` `libXss.so.1` (`XScreenSaverAllocInfo` / `XScreenSaverQueryInfo` reading `info->idle` in ms) for simple polling, or use the `XSync` `IDLETIME` system counter (`XSyncQueryExtension` / `XSyncListSystemCounters`) inside `libXext.so.6` (already loaded for `XShape`) for alarm-driven wakeups; pair with `org.freedesktop.login1.Manager`'s `PrepareForSleep` signal over D-Bus so a locker triggers before suspend (`true`) and resets on resume (`false`).

### 3. D-Bus & System Services (Jai)

* **`dbus` (shared foundation):** runtime-load `libdbus-1.so.3` (Debian `libdbus-1-3`, works on both systemd and non-systemd Linux) instead of GLib/GDBus—or `sd-bus` in `libsystemd` if you want a smaller systemd-only API—supporting both session and system buses, method calls, non-blocking socket dispatch, and `org.freedesktop.DBus.Properties.PropertiesChanged` signals.
* **`mpris` (needs `dbus`):** discover session bus names prefixed with `org.mpris.MediaPlayer2.`, bind `/org/mpris/MediaPlayer2` implementing `org.mpris.MediaPlayer2` (`Identity`, `DesktopEntry`, `Raise`, `Quit`, `CanRaise`, `CanQuit`) and `org.mpris.MediaPlayer2.Player` (`PlaybackStatus`, `Metadata`, `LoopStatus`, `CanControl`, `Seek`, `mpris:trackid`, `MinimumRate` / `MaximumRate`; optional `TrackList` / `Playlists`), and update reactively via `org.freedesktop.DBus.Properties.PropertiesChanged`.
* **`systray` (needs `dbus` for SNI):** start with **StatusNotifierItem**—register a `StatusNotifierHost`, claim `org.kde.StatusNotifierWatcher` with `DBUS_NAME_FLAG_DO_NOT_QUEUE` so an existing DE watcher wins, read `Category`, `Status`, `IconName`, `IconPixmap` (upload as a texture), `OverlayIconName`, `AttentionIconName`, and `ToolTip`, plus optional `com.canonical.dbusmenu` for context menus; only add legacy **XEmbed** (`_NET_SYSTEM_TRAY_S`, `_NET_SYSTEM_TRAY_ORIENTATION`, `_NET_SYSTEM_TRAY_VISUAL`, `_NET_SYSTEM_TRAY_OPCODE` with `SYSTEM_TRAY_REQUEST_DOCK = 0`) if an older app forces it, since embedded child X11 windows won't pass through GLSL `Surface` shaders.
* **`brightness`:** read `/sys/class/backlight/{device}/` (`brightness`, `max_brightness`, `bl_power`) and optional `/sys/class/leds/*::kbd_backlight/`; write unprivileged via `org.freedesktop.login1.Session.SetBrightness` (`"ssu"`, `"backlight"`, device name, raw value) on `/org/freedesktop/login1/session/auto` (works under systemd-logind or elogind), falling back to `brightnessctl`, direct sysfs write, or `ddcutil` (`getvcp` / `setvcp 10`) for external DDC/CI monitors.
* **`battery`:** wrap direct sysfs reads on `/sys/class/power_supply/BAT0` (or `BAT1`: `capacity`, `status`, `energy_now`, `energy_full`, `power_now`) into a reusable module with fallback discovery, and optionally add `org.freedesktop.UPower.Device` over `dbus` (`NativePath`, `State`, `EnergyFull`, `EnergyFullDesign`, `EnergyRate`, `Capacity`, `ChargeStartThreshold`, `ChargeEndThreshold`) for push updates, battery health, and charge thresholds.
* **`pam` (standalone, for lock screen):** runtime-load `libpam.so.0` and run `pam_start` → `pam_authenticate` → `pam_acct_mgmt` → `pam_end` (with `pam_strerror` for errors) against a service file under `/etc/pam.d/`; run authentication on a worker thread so wrong-password delays don't stall rendering, zero password buffers immediately afterward, and note that `pam_unix` delegates `/etc/shadow` verification to the setuid-root `unix_chkpwd` helper so the shell process itself generally doesn't need root.

### 4. Pure-Lua Layer

* Layout solver (`row` / `column` / `stack`), animation/spring helpers + `dt` clamp, string-ID widget state (`hot` / `active` / `focused`), reusable GLSL shader pack, and an on-screen error banner.

---

**Dependency order for the new items:** `workspace`, sysfs `battery`, read-only `brightness`, and `pam` need no D-Bus; `dbus` unlocks `mpris`, `systray` (SNI), logind `brightness` writes, `idler`'s `PrepareForSleep` hook, and optional `UPower` battery events.
