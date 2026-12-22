-- dbus.lua: a small D-Bus client/server on libdbus-1 through LuaJIT ffi (no C, no Jai).
--
--   local dbus = require("dbus")
--   local bus = dbus.connect("session")            -- or "system"; nil, err when there is no bus
--   local ok, r = bus:call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
--                          "GetNameOwner", "s", { "org.freedesktop.DBus" })  -- ok, { "org.freedesktop.DBus", n = 1 }
--   bus:request_name("org.example.Thing")
--   bus:on_method("/org/example/Thing", "org.example.Thing", "Ping", function(args, msg)
--       return "s", "pong"                          -- reply signature, values (or return nothing)
--   end)
--   bus:subscribe({ interface = "org.freedesktop.DBus", member = "NameOwnerChanged" },
--                 function(msg) print(msg.member, unpack(msg.args)) end)
--   bus:emit("/org/example/Thing", "org.example.Thing", "Changed", "u", 3)   -- sig, values...
--   -- Incoming messages arrive by themselves: the connection is watched with loop.watch_fd, so the engine
--   -- sleeps until the bus has something. (With dbus.connect(which, { watch = false }) call bus:poll()
--   -- from update() and window.wake_in() a timer instead.)
--
-- Signatures use D-Bus syntax: basic types (y b n q i u x t d s o g h), arrays "as", "ai",
-- dicts "a{sv}", structs "(si)" and variants "v" (pass { "s", "text" }, or a plain
-- string/number/boolean to let it pick s / d / b). Incoming values are decoded the same way:
-- arrays are lists, dicts are tables, variants are unwrapped.
-- Calls block until the reply arrives (default timeout 2 s), so keep them to local services.

local ffi = require("ffi")

ffi.cdef[[
typedef struct DBusConnection DBusConnection;
typedef struct DBusMessage DBusMessage;
typedef struct {
    const char *name;
    const char *message;
    unsigned int dummy1 : 1;
    unsigned int dummy2 : 1;
    unsigned int dummy3 : 1;
    unsigned int dummy4 : 1;
    unsigned int dummy5 : 1;
    void *padding1;
} DBusError;
typedef struct { uint64_t _[16]; } DBusMessageIter;

void dbus_error_init(DBusError *error);
void dbus_error_free(DBusError *error);
void dbus_free(void *memory);

DBusConnection *dbus_bus_get_private(int type, DBusError *error);
const char *dbus_bus_get_unique_name(DBusConnection *connection);
int dbus_bus_request_name(DBusConnection *connection, const char *name, unsigned int flags, DBusError *error);
void dbus_bus_add_match(DBusConnection *connection, const char *rule, DBusError *error);
void dbus_connection_set_exit_on_disconnect(DBusConnection *connection, unsigned int exit_on_disconnect);
void dbus_connection_close(DBusConnection *connection);
void dbus_connection_unref(DBusConnection *connection);
void dbus_connection_flush(DBusConnection *connection);
unsigned int dbus_connection_get_is_connected(DBusConnection *connection);
unsigned int dbus_connection_get_unix_fd(DBusConnection *connection, int *fd);
int dbus_connection_get_dispatch_status(DBusConnection *connection);
unsigned int dbus_connection_read_write(DBusConnection *connection, int timeout_ms);
DBusMessage *dbus_connection_pop_message(DBusConnection *connection);
unsigned int dbus_connection_send(DBusConnection *connection, DBusMessage *message, uint32_t *serial);
DBusMessage *dbus_connection_send_with_reply_and_block(DBusConnection *connection, DBusMessage *message, int timeout_ms, DBusError *error);

DBusMessage *dbus_message_new_method_call(const char *dest, const char *path, const char *iface, const char *method);
DBusMessage *dbus_message_new_signal(const char *path, const char *iface, const char *name);
DBusMessage *dbus_message_new_method_return(DBusMessage *method_call);
DBusMessage *dbus_message_new_error(DBusMessage *reply_to, const char *error_name, const char *error_message);
void dbus_message_unref(DBusMessage *message);
int dbus_message_get_type(DBusMessage *message);
const char *dbus_message_get_path(DBusMessage *message);
const char *dbus_message_get_interface(DBusMessage *message);
const char *dbus_message_get_member(DBusMessage *message);
const char *dbus_message_get_sender(DBusMessage *message);
unsigned int dbus_message_get_no_reply(DBusMessage *message);
void dbus_message_set_no_reply(DBusMessage *message, unsigned int no_reply);

unsigned int dbus_message_iter_init(DBusMessage *message, DBusMessageIter *iter);
void dbus_message_iter_init_append(DBusMessage *message, DBusMessageIter *iter);
unsigned int dbus_message_iter_next(DBusMessageIter *iter);
int dbus_message_iter_get_arg_type(DBusMessageIter *iter);
int dbus_message_iter_get_element_type(DBusMessageIter *iter);
void dbus_message_iter_recurse(DBusMessageIter *iter, DBusMessageIter *sub);
void dbus_message_iter_get_basic(DBusMessageIter *iter, void *value);
unsigned int dbus_message_iter_append_basic(DBusMessageIter *iter, int type, const void *value);
unsigned int dbus_message_iter_open_container(DBusMessageIter *iter, int type, const char *contained_signature, DBusMessageIter *sub);
unsigned int dbus_message_iter_close_container(DBusMessageIter *iter, DBusMessageIter *sub);
]]

local lib
do
    local ok, l = pcall(ffi.load, "libdbus-1.so.3")
    if not ok then ok, l = pcall(ffi.load, "dbus-1") end
    lib = ok and l or nil
end

local M = {}
M.available = lib ~= nil

local T = {
    byte = 121, boolean = 98, int16 = 110, uint16 = 113, int32 = 105, uint32 = 117, int64 = 120,
    uint64 = 116, double = 100, string = 115, object_path = 111, signature = 103, unix_fd = 104,
    array = 97, variant = 118, struct = 114, dict_entry = 101,
}
local MSG_METHOD_CALL, MSG_METHOD_RETURN, MSG_ERROR, MSG_SIGNAL = 1, 2, 3, 4

local function cstr(p) return p ~= nil and ffi.string(p) or nil end

local value_t = ffi.typeof([==[union {
    uint8_t y; uint32_t b; int16_t n; uint16_t q; int32_t i; uint32_t u;
    int64_t x; uint64_t t; double d; const char *s; int32_t h;
}[1]]==])

-- Decoding ---------------------------------------------------------------------------------------

local decode_iter

local function decode_one(it)
    local t = lib.dbus_message_iter_get_arg_type(it)
    if t == T.string or t == T.object_path or t == T.signature then
        local v = value_t(); lib.dbus_message_iter_get_basic(it, v); return ffi.string(v[0].s)
    elseif t == T.boolean then
        local v = value_t(); lib.dbus_message_iter_get_basic(it, v); return v[0].b ~= 0
    elseif t == T.byte then
        local v = value_t(); lib.dbus_message_iter_get_basic(it, v); return tonumber(v[0].y)
    elseif t == T.int16 then
        local v = value_t(); lib.dbus_message_iter_get_basic(it, v); return tonumber(v[0].n)
    elseif t == T.uint16 then
        local v = value_t(); lib.dbus_message_iter_get_basic(it, v); return tonumber(v[0].q)
    elseif t == T.int32 then
        local v = value_t(); lib.dbus_message_iter_get_basic(it, v); return tonumber(v[0].i)
    elseif t == T.uint32 then
        local v = value_t(); lib.dbus_message_iter_get_basic(it, v); return tonumber(v[0].u)
    elseif t == T.int64 then
        local v = value_t(); lib.dbus_message_iter_get_basic(it, v); return tonumber(v[0].x)
    elseif t == T.uint64 then
        local v = value_t(); lib.dbus_message_iter_get_basic(it, v); return tonumber(v[0].t)
    elseif t == T.double then
        local v = value_t(); lib.dbus_message_iter_get_basic(it, v); return tonumber(v[0].d)
    elseif t == T.unix_fd then
        local v = value_t(); lib.dbus_message_iter_get_basic(it, v); return tonumber(v[0].h)
    elseif t == T.variant then
        local sub = ffi.new("DBusMessageIter[1]")
        lib.dbus_message_iter_recurse(it, sub)
        return decode_one(sub)
    elseif t == T.array then
        local sub = ffi.new("DBusMessageIter[1]")
        lib.dbus_message_iter_recurse(it, sub)
        local out = {}
        if lib.dbus_message_iter_get_element_type(it) == T.dict_entry then
            while lib.dbus_message_iter_get_arg_type(sub) ~= 0 do
                local e = ffi.new("DBusMessageIter[1]")
                lib.dbus_message_iter_recurse(sub, e)
                local k = decode_one(e); lib.dbus_message_iter_next(e)
                out[k] = decode_one(e)
                lib.dbus_message_iter_next(sub)
            end
        else
            while lib.dbus_message_iter_get_arg_type(sub) ~= 0 do
                out[#out + 1] = decode_one(sub)
                lib.dbus_message_iter_next(sub)
            end
        end
        return out
    elseif t == T.struct or t == T.dict_entry then
        local sub = ffi.new("DBusMessageIter[1]")
        lib.dbus_message_iter_recurse(it, sub)
        local out = {}
        while lib.dbus_message_iter_get_arg_type(sub) ~= 0 do
            out[#out + 1] = decode_one(sub)
            lib.dbus_message_iter_next(sub)
        end
        return out
    end
    return nil
end

decode_iter = function(msg)
    local out, n = {}, 0
    local it = ffi.new("DBusMessageIter[1]")
    if lib.dbus_message_iter_init(msg, it) ~= 0 then
        while lib.dbus_message_iter_get_arg_type(it) ~= 0 do
            n = n + 1
            out[n] = decode_one(it)
            lib.dbus_message_iter_next(it)
        end
    end
    out.n = n
    return out
end

-- Encoding ---------------------------------------------------------------------------------------

-- Length of the single complete type starting at sig[pos].
local function type_end(sig, pos)
    local c = sig:sub(pos, pos)
    if c == "a" then return type_end(sig, pos + 1) end
    if c == "(" or c == "{" then
        local close = c == "(" and ")" or "}"
        local depth = 0
        for i = pos, #sig do
            local ch = sig:sub(i, i)
            if ch == "(" or ch == "{" then depth = depth + 1 end
            if ch == ")" or ch == "}" then
                depth = depth - 1
                if depth == 0 then return i end
            end
        end
        error("dbus: unbalanced signature '" .. sig .. "'")
    end
    return pos
end

local append

local function append_basic(it, code, v)
    local b = ffi.new(value_t)
    local c = string.char(code)
    if c == "s" or c == "o" or c == "g" then
        local s = tostring(v)
        b[0].s = s
        lib.dbus_message_iter_append_basic(it, code, b)  -- `s` stays referenced until here
        return
    elseif c == "b" then b[0].b = (v and v ~= 0) and 1 or 0
    elseif c == "y" then b[0].y = v
    elseif c == "n" then b[0].n = v
    elseif c == "q" then b[0].q = v
    elseif c == "i" then b[0].i = v
    elseif c == "u" then b[0].u = v
    elseif c == "x" then b[0].x = v
    elseif c == "t" then b[0].t = v
    elseif c == "d" then b[0].d = v
    elseif c == "h" then b[0].h = v
    end
    lib.dbus_message_iter_append_basic(it, code, b)
end

append = function(it, sig, pos, v)
    local c = sig:sub(pos, pos)
    local e = type_end(sig, pos)
    if c == "a" then
        local elem = sig:sub(pos + 1, e)
        local sub = ffi.new("DBusMessageIter[1]")
        lib.dbus_message_iter_open_container(it, T.array, elem, sub)
        if elem:sub(1, 1) == "{" then
            for k, val in pairs(v or {}) do
                local d = ffi.new("DBusMessageIter[1]")
                lib.dbus_message_iter_open_container(sub, T.dict_entry, nil, d)
                local kend = type_end(elem, 2)
                append(d, elem, 2, k)
                append(d, elem, kend + 1, val)
                lib.dbus_message_iter_close_container(sub, d)
            end
        else
            for _, val in ipairs(v or {}) do append(sub, elem, 1, val) end
        end
        lib.dbus_message_iter_close_container(it, sub)
    elseif c == "(" then
        local sub = ffi.new("DBusMessageIter[1]")
        lib.dbus_message_iter_open_container(it, T.struct, nil, sub)
        local p, i = pos + 1, 1
        while p < e do
            append(sub, sig, p, v[i])
            p = type_end(sig, p) + 1
            i = i + 1
        end
        lib.dbus_message_iter_close_container(it, sub)
    elseif c == "v" then
        local vsig, val
        if type(v) == "table" then vsig, val = v[1], v[2]
        elseif type(v) == "string" then vsig, val = "s", v
        elseif type(v) == "boolean" then vsig, val = "b", v
        else vsig, val = "d", v end
        local sub = ffi.new("DBusMessageIter[1]")
        lib.dbus_message_iter_open_container(it, T.variant, vsig, sub)
        append(sub, vsig, 1, val)
        lib.dbus_message_iter_close_container(it, sub)
    else
        append_basic(it, c:byte(), v)
    end
    return e + 1
end

local function append_all(msg, sig, values)
    if not sig or sig == "" then return end
    local it = ffi.new("DBusMessageIter[1]")
    lib.dbus_message_iter_init_append(msg, it)
    local pos, i = 1, 1
    while pos <= #sig do
        pos = append(it, sig, pos, values[i])
        i = i + 1
    end
end

-- Connection -------------------------------------------------------------------------------------

local Bus = {}
Bus.__index = Bus

local function new_error()
    local e = ffi.new("DBusError[1]")
    lib.dbus_error_init(e)
    return e
end

local function error_text(e)
    local s = (cstr(e[0].name) or "error") .. ": " .. (cstr(e[0].message) or "")
    lib.dbus_error_free(e)
    return s
end

-- dbus.connect("session" | "system", { watch = true })
-- When the engine has loop.watch_fd the connection is watched: the loop sleeps in poll(2) on the bus
-- socket and wakes only when a message arrives, so there is nothing to poll. `watch = false` opts out
-- (then call bus:poll() yourself from update() and window.wake_in() a timer).
function M.connect(which, o)
    if not lib then return nil, "libdbus-1 not found" end
    local e = new_error()
    local conn = lib.dbus_bus_get_private(which == "system" and 1 or 0, e)
    if conn == nil then return nil, error_text(e) end
    lib.dbus_connection_set_exit_on_disconnect(conn, 0) -- libdbus would exit() the whole engine
    local bus = setmetatable({ conn = conn, methods = {}, subs = {}, closed = false }, Bus)
    if not (o and o.watch == false) then bus:watch() end
    return bus
end

local fd_out = ffi.new("int[1]")

-- The socket descriptor of the connection (nil when libdbus has none).
function Bus:fd()
    if self.closed or lib.dbus_connection_get_unix_fd(self.conn, fd_out) == 0 then return nil end
    return fd_out[0]
end

-- Has the engine wake up when the bus has something to read. Returns true when it is watched.
-- Needs the engine's loop.watch_fd; without it you keep polling with bus:poll().
function Bus:watch()
    if self.watched then return true end
    if not (loop and loop.watch_fd) then return false end
    local fd = self:fd()
    if not fd then return false end
    self.watched_fd = fd
    self.watched = loop.watch_fd(fd, function(_, _, _, closed)
        if self.closed then return end
        local r, why = self:poll()
        if closed or r == nil then
            self.watched = false
            if self.on_disconnect then self.on_disconnect(why or "disconnected") end
        end
    end)
    return self.watched
end

function Bus:unwatch()
    if self.watched and loop then loop.unwatch_fd(self.watched_fd) end
    self.watched = false
end

function Bus:name() return cstr(lib.dbus_bus_get_unique_name(self.conn)) end
function Bus:connected() return not self.closed and lib.dbus_connection_get_is_connected(self.conn) ~= 0 end

function Bus:close()
    if self.closed then return end
    self:unwatch()
    self.closed = true
    lib.dbus_connection_close(self.conn)
    lib.dbus_connection_unref(self.conn)
end

-- Claims a well-known name. Returns true when we own it now.
function Bus:request_name(name)
    local e = new_error()
    local r = lib.dbus_bus_request_name(self.conn, name, 4, e) -- DO_NOT_QUEUE
    if r < 0 then return false, error_text(e) end
    return r == 1 or r == 4, r  -- PRIMARY_OWNER / ALREADY_OWNER
end

-- bus:call(dest, path, iface, method, sig?, args?, timeout_ms?) -> ok, results | errtext
-- `args` is a list matching `sig`; results is the decoded reply (a list, with .n = count).
function Bus:call(dest, path, iface, method, sig, args, timeout)
    args = args or {}
    timeout = timeout or 2000
    local msg = lib.dbus_message_new_method_call(dest, path, iface, method)
    if msg == nil then return false, "out of memory" end
    append_all(msg, sig, args)
    local e = new_error()
    local reply = lib.dbus_connection_send_with_reply_and_block(self.conn, msg, timeout, e)
    lib.dbus_message_unref(msg)
    if reply == nil then return false, error_text(e) end
    local out = decode_iter(reply)
    lib.dbus_message_unref(reply)
    -- Messages that arrived while we waited for the reply sit in libdbus's queue, where the socket
    -- no longer shows them: ask for a wake-up so they are dispatched.
    if lib.dbus_connection_get_dispatch_status(self.conn) == 0 and window and window.wake_in then
        window.wake_in(0)
    end
    return true, out
end

-- Fire and forget: no reply is awaited (use for player controls and anything that may hang).
function Bus:send(dest, path, iface, method, sig, args)
    local msg = lib.dbus_message_new_method_call(dest, path, iface, method)
    if msg == nil then return false end
    lib.dbus_message_set_no_reply(msg, 1)
    append_all(msg, sig, args or {})
    local ok = lib.dbus_connection_send(self.conn, msg, nil) ~= 0
    lib.dbus_message_unref(msg)
    lib.dbus_connection_flush(self.conn)
    return ok
end

-- org.freedesktop.DBus.Properties helpers. get -> ok, value; get_all -> ok, { name = value }
function Bus:get(dest, path, iface, prop, timeout)
    local ok, r = self:call(dest, path, "org.freedesktop.DBus.Properties", "Get", "ss", { iface, prop }, timeout)
    if not ok then return false, r end
    return true, r[1]
end

function Bus:get_all(dest, path, iface, timeout)
    local ok, r = self:call(dest, path, "org.freedesktop.DBus.Properties", "GetAll", "s", { iface }, timeout)
    if not ok then return false, r end
    return true, r[1]
end

function Bus:set(dest, path, iface, prop, vsig, value, timeout)
    return self:call(dest, path, "org.freedesktop.DBus.Properties", "Set", "ssv", { iface, prop, { vsig, value } }, timeout)
end

function Bus:emit(path, iface, name, sig, ...)
    local msg = lib.dbus_message_new_signal(path, iface, name)
    append_all(msg, sig, { ... })
    lib.dbus_connection_send(self.conn, msg, nil)
    lib.dbus_message_unref(msg)
    lib.dbus_connection_flush(self.conn)
end

-- Handles method calls to `path` (nil = any path) / `iface` / `member`.
-- fn(args, info) returns reply_signature, values... (or nothing); error("text") sends an error reply.
function Bus:on_method(path, iface, member, fn)
    self.methods[#self.methods + 1] = { path = path, iface = iface, member = member, fn = fn }
end

-- spec: { sender?, path?, interface?, member? }; fn(info) gets { path, interface, member, sender, args }.
function Bus:subscribe(spec, fn)
    local parts = { "type='signal'" }
    for _, k in ipairs({ "sender", "path", "interface", "member" }) do
        if spec[k] then parts[#parts + 1] = k .. "='" .. spec[k] .. "'" end
    end
    local e = new_error()
    lib.dbus_bus_add_match(self.conn, table.concat(parts, ","), e)
    self.subs[#self.subs + 1] = { spec = spec, fn = fn }
end

local function reply_error(self, msg, name, text)
    local r = lib.dbus_message_new_error(msg, name, text)
    lib.dbus_connection_send(self.conn, r, nil)
    lib.dbus_message_unref(r)
end

local function handle_call(self, msg, info)
    for _, m in ipairs(self.methods) do
        if (not m.path or m.path == info.path) and m.iface == info.interface and m.member == info.member then
            local res = { pcall(m.fn, info.args, info) }
            if lib.dbus_message_get_no_reply(msg) ~= 0 and res[1] then return end
            if not res[1] then
                reply_error(self, msg, "org.freedesktop.DBus.Error.Failed", tostring(res[2]))
                return
            end
            local r = lib.dbus_message_new_method_return(msg)
            local sig = res[2]
            if sig and sig ~= "" then
                local vals = {}
                for i = 3, #res do vals[#vals + 1] = res[i] end
                append_all(r, sig, vals)
            end
            lib.dbus_connection_send(self.conn, r, nil)
            lib.dbus_message_unref(r)
            return
        end
    end
    reply_error(self, msg, "org.freedesktop.DBus.Error.UnknownMethod",
        "no such method " .. tostring(info.interface) .. "." .. tostring(info.member))
end

-- Reads whatever arrived and dispatches it. Returns the number of messages handled.
-- Never blocks. Returns nil, "disconnected" once the bus connection is gone.
function Bus:poll()
    if self.closed then return nil, "closed" end
    lib.dbus_connection_read_write(self.conn, 0)
    if lib.dbus_connection_get_is_connected(self.conn) == 0 then return nil, "disconnected" end
    local handled = 0
    while true do
        local msg = lib.dbus_connection_pop_message(self.conn)
        if msg == nil then break end
        handled = handled + 1
        local t = lib.dbus_message_get_type(msg)
        if t == MSG_METHOD_CALL or t == MSG_SIGNAL then
            local info = {
                path = cstr(lib.dbus_message_get_path(msg)),
                interface = cstr(lib.dbus_message_get_interface(msg)),
                member = cstr(lib.dbus_message_get_member(msg)),
                sender = cstr(lib.dbus_message_get_sender(msg)),
                args = decode_iter(msg),
            }
            if t == MSG_METHOD_CALL then
                handle_call(self, msg, info)
            else
                for _, s in ipairs(self.subs) do
                    local sp = s.spec
                    if (not sp.path or sp.path == info.path) and (not sp.interface or sp.interface == info.interface)
                        and (not sp.member or sp.member == info.member) then
                        local ok, err = pcall(s.fn, info)
                        if not ok then io.stderr:write("dbus: signal handler: ", tostring(err), "\n") end
                    end
                end
            end
        end
        lib.dbus_message_unref(msg)
    end
    lib.dbus_connection_flush(self.conn)
    return handled
end

return M
