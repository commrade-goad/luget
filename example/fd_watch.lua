-- loop.watch_fd: wake up for a file descriptor instead of polling it.
-- A FIFO is watched; another process writes to it, and the window redraws only then.
--   echo hello > /tmp/ae_demo.fifo
local ffi = require("ffi")
ffi.cdef[[
int open(const char *path, int flags);
long read(int fd, void *buf, unsigned long n);
int close(int fd);
]]
local O_RDWR, O_NONBLOCK = 2, 2048
local FIFO = "/tmp/ae_demo.fifo"

local lines = {}
local f

function init()
    f = font.load("sans", { size = 16 })
    win = window.create({ w = 420, h = 160, title = "watch_fd", ewmh_type = "normal" })
    window.animate(false)                      -- no frames unless something happens
    os.execute("rm -f " .. FIFO .. "; mkfifo " .. FIFO)
    -- O_RDWR: we are our own writer too, so the FIFO never reports hang-up between writers.
    fd = ffi.C.open(FIFO, O_RDWR + O_NONBLOCK)
    loop.watch_fd(fd, function(fd)
        local buf = ffi.new("char[512]")
        local n = tonumber(ffi.C.read(fd, buf, 512))
        if n > 0 then lines[#lines + 1] = (ffi.string(buf, n):gsub("%s+$", "")) end
        window.request_redraw()          -- the callback does not force a frame by itself
    end)
end

function render()
    win:begin_drawing(0.1, 0.11, 0.14, 1)
    draw.text(f, "echo hi > " .. FIFO, 16, 16, "#8890a0")
    for i = math.max(1, #lines - 4), #lines do draw.text(f, lines[i], 16, 40 + (i - math.max(1, #lines - 4)) * 22, "#ffffff") end
    win:end_drawing()
end
