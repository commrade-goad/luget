-- sysfs.lua: tiny helpers for /sys (and /proc) files, shared by battery.lua and brightness.lua.
local ffi = require("ffi")

ffi.cdef[[
typedef struct DIR DIR;
struct sysfs_dirent { uint64_t d_ino; int64_t d_off; unsigned short d_reclen; unsigned char d_type; char d_name[256]; };
DIR *opendir(const char *name);
struct sysfs_dirent *readdir(DIR *dirp);
int closedir(DIR *dirp);
]]

ffi.cdef("typedef struct { long tv_sec; long tv_nsec; } sysfs_timespec; int clock_gettime(int clk, sysfs_timespec *ts);")
local ts = ffi.new("sysfs_timespec[1]")

local M = {}

-- Monotonic seconds.
function M.now()
    ffi.C.clock_gettime(1, ts)
    return tonumber(ts[0].tv_sec) + tonumber(ts[0].tv_nsec) * 1e-9
end

-- Names in a directory (without . and ..), sorted. Empty list when it does not exist.
function M.list(dir)
    local out = {}
    local d = ffi.C.opendir(dir)
    if d == nil then return out end
    while true do
        local e = ffi.C.readdir(d)
        if e == nil then break end
        local name = ffi.string(e.d_name)
        if name ~= "." and name ~= ".." then out[#out + 1] = name end
    end
    ffi.C.closedir(d)
    table.sort(out)
    return out
end

-- Whole file as a trimmed string, or nil.
function M.read(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    if not s then return nil end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

function M.read_num(path)
    local s = M.read(path)
    return s and tonumber(s) or nil
end

-- Writes a value. Returns true, or false and the error text (EACCES without root or a udev rule).
function M.write(path, value)
    local f, err = io.open(path, "w")
    if not f then return false, err end
    local ok, werr = f:write(tostring(value))
    local ok2, cerr = f:close()   -- sysfs reports write errors on close/flush
    if not ok or not ok2 then return false, werr or cerr end
    return true
end

function M.exists(path)
    local f = io.open(path, "r")
    if f then f:close() return true end
    return false
end

return M
