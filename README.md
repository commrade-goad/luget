# luget

**luget** (“Lua widget”) is an immediate-mode widget system for Wayland, scripted in Lua. It includes windowing, drawing, input, and built-in Lua modules for building desktop widgets and small graphical applications.

_Some screenshot:_
![example rikka-wall config - Popup/overlay mode](./.github/overlay.png)


## Features

- Make bars, panels, wallpapers, overlays, popups and lock screens; inspect monitors and handle keyboard and mouse input.
- Draw shapes and text; load images, fonts, and shaders; render to buffers and reusable surfaces.
- Use `init`, `update`, and `render` callbacks, idle-friendly redraws, and timers.
- Hot-reload scripts, required Lua files, and shaders while running.
- Run background processes and watch file descriptors.
- Use included modules for text input, UTF-8, battery and brightness information, D-Bus, audio, media controls, idle, workspaces, the system tray, login sessions, and more.

## Compositor requirements

luget needs `wlr-layer-shell`, so it runs on wlroots compositors (sway, sawitland, ...),
Hyprland, niri and KDE, but not GNOME. These are used when present: fractional scaling,
`cursor-shape`, `ext-data-control`, `ext-workspace`, `ext-idle-notify`, `idle-inhibit`
and `ext-session-lock`. `./build/luget --globals` lists what yours offers.

## Build requirements

- Development packages for `wayland-client`, `wayland-egl`, EGL, OpenGL, `xkbcommon` and FreeType.
- `wayland-scanner` and `wayland-protocols` (for the protocol XML), and `pkg-config`.
- fontconfig (libfontconfig and its development files, e.g. `libfontconfig-dev` on Debian/Ubuntu). It is linked, so `fc-match` is not needed at runtime.
- A Jai compiler. The official Jai compiler has not been released yet; luget has been tested with the Jai compiler from [**Jacket**](https://github.com/matteopolak/jacket).
- LuaJIT 2.1, cloned into the repository and built manually before compiling luget.

`modules/Simp` and `modules/Linux_Display` hold code from the Focus editor, which is GPL-3.

### Build LuaJIT

From the repository root:

```sh
make -C src/modules/luajit/LuaJIT -j$(nproc)
```

### Build luget

From the repository root, run the Jai build script:

```sh
jai first.jai
```

The executable is `build/luget`. For an optimized build:

```sh
jai first.jai - release
```

Add `bindings` to regenerate the protocol bindings (this also happens on its own when
`wayland-protocols` changes). Depending on your Jai setup, invoke the compiler as
`jaic` instead of `jai`.

Run a Lua script with:

```sh
./build/luget path/to/script.lua
```

## Quick start

Save this as `hello.lua`:

```lua
local win

function init()
    win = window.create({
        w = 480,
        h = 300,
    })

    window.animate(true)
end

function update(dt)
    if win:is_key_pressed("escape") then
        win:close()
    end
end

function render()
    win:begin_drawing(0.08, 0.09, 0.12, 1)
    draw.rect(40, 40, 180, 90, 0.25, 0.55, 0.95, 1)
    draw.circle(300, 100, 40, 0.95, 0.45, 0.3, 1)
    win:end_drawing()
end

function shutdown()
    if win then
        win:destroy()
    end
end
```

Run it:

```sh
./build/luget hello.lua
```

Click the window, then press **Escape** to close it. See [`example/`](example/) for more scripts, including input handling, shaders, hot reload, and system integrations.

If you want to see the example of full implementation like a desktop shell (lock screen, start menu, wallpaper) you can see [`example/rikka-wall`](example/rikka-wall/):

```sh
./build/luget example/rikka-wall/init.lua
```

It is controlled over D-Bus (lock screen, popup); [`example/lock.lua`](example/lock.lua)
is the small version of the lock screen. A locked session stays locked if the script
dies, so keep a TTY at hand while trying either.

## Lua API

[`LUA_API.md`](LUA_API.md) is the complete reference for callbacks, windows, drawing, input, graphics resources, and built-in modules.
