# luget

**luget** (“Lua widget”) is an immediate-mode widget system for X11, scripted in Lua. It includes windowing, drawing, input, and built-in Lua modules for building desktop widgets and small graphical applications.

_Some screenshot:_
![example rikka-wall config - Popup/overlay mode](./.github/overlay.png)


> **Wayland branch, work in progress.** X11 is gone. Parts 0 to 2 are done (bindings, layer
> surfaces with EGL, Simp); Lua scripts come back in part 3, and `LUA_API.md` still describes X11.
>
>     jacket jaic first.jai            # add `- bindings` to regenerate the protocol bindings
>     ./build/luget                    # demo bar on every monitor
>     ./build/luget --image icon.png
>     ./build/luget --globals
>
> Needs `wayland-client`, `wayland-egl`, `EGL`, `wayland-scanner` and `wayland-protocols` (for
> their XML), FreeType, and a compositor with wlr-layer-shell.
> `modules/Simp` and `modules/Linux_Display` hold code from the Focus editor, which is GPL-3.

## Features

- Create windows, inspect monitors, and handle keyboard and mouse input.
- Draw shapes and text; load images, fonts, and shaders; render to buffers and reusable surfaces.
- Use `init`, `update`, and `render` callbacks, idle-friendly redraws, and timers.
- Hot-reload scripts, required Lua files, and shaders while running.
- Run background processes and watch file descriptors.
- Use included modules for text input, UTF-8, battery and brightness information, D-Bus, audio, media controls, system idle, login sessions, and more.

## Build requirements

- An X11 development package and OpenGL development libraries/headers. Package names vary by distribution.
- fontconfig (libfontconfig and its development files, e.g. `libfontconfig-dev` on Debian/Ubuntu). It is linked, so `fc-match` is not needed at runtime.
- A Jai compiler. The official Jai compiler has not been released yet; luget has been tested with the Jai compiler from [**Jacket**](https://github.com/matteopolak/jacket).
- LuaJIT 2.1, cloned into the repository and built manually before compiling luget.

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

To request an optimized build:

```sh
jai first.jai - opt
```

Depending on your Jai setup, invoke the compiler as `jaic` instead of `jai`. On the tested setup, a debug build took about 0.5 seconds and an optimized LLVM build about 1.5 seconds.

Run a Lua script with:

```sh
./luget path/to/script.lua
```

## Quick start

Save this as `hello.lua`:

```lua
local win

function init()
    local m = monitor.get_primary()
    win = window.create({
        x = m.x + 80,
        y = m.y + 80,
        w = 480,
        h = 300,
        title = "Hello, luget",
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
./luget hello.lua
```

Press **Escape** to close the window. See [`example/`](example/) for more scripts, including input handling, shaders, hot reload, and system integrations.

If you want to see the example of full implementation like a desktop shell (lock screen, start menu, wallpaper) you can see [`example/rikka-wall`](example/rikka-wall/).

## Lua API

[`LUA_API.md`](LUA_API.md) is the complete reference for callbacks, windows, drawing, input, graphics resources, and built-in modules.
