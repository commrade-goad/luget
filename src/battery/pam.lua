-- pam.lua: check a user's password through PAM (libpam.so.0), for a lock screen. LuaJIT ffi only.
--
--   local pam = require("pam")
--   pam.start("alice", typed_password, { service = "animation-engine" }, function(ok, message)
--       if ok then unlock() else show(message) end          -- message: "Authentication failure", ...
--   end)
--   function update(dt) pam.update() end                      -- polls the running checks
--   pam.check(user, password)                                 -- blocking variant: ok, message
--   pam.user()                                                -- name of the account we run as
--
-- The check runs in a forked child, so the delay PAM adds after a wrong password (pam_faildelay,
-- about 2 s with pam_unix) never stalls a frame, and pam_unix's setuid `unix_chkpwd` helper does the
-- /etc/shadow work, so the engine itself needs no privileges. Only the child touches PAM.
--
-- Passwords: a Lua string cannot be wiped (strings are immutable and may linger until GC). If you
-- want it wiped, pass a `char[?]` ffi buffer instead: it is zeroed right after the fork, and the child
-- exits as soon as it has an answer. The password is never written to disk or to a pipe.
--
-- opts: service (default "login"; use a dedicated file, see example/pam.d/animation-engine, or
--       "common-auth" with account_service = "common-account" to need no file of your own),
--       user, timeout (seconds before the child is killed, default 30).

local ffi = require("ffi")
local bit = require("bit")

ffi.cdef[[
typedef struct pam_handle pam_handle_t;
struct pam_message { int msg_style; const char *msg; };
struct pam_response { char *resp; int resp_retcode; };
struct pam_conv {
    int (*conv)(int num_msg, const struct pam_message **msg, struct pam_response **resp, void *appdata_ptr);
    void *appdata_ptr;
};
int pam_start(const char *service_name, const char *user, const struct pam_conv *pam_conversation, pam_handle_t **pamh);
int pam_authenticate(pam_handle_t *pamh, int flags);
int pam_acct_mgmt(pam_handle_t *pamh, int flags);
int pam_end(pam_handle_t *pamh, int pam_status);
const char *pam_strerror(pam_handle_t *pamh, int errnum);

int fork(void);
void _exit(int status);
int waitpid(int pid, int *status, int options);
int kill(int pid, int sig);
int pipe(int fds[2]);
int close(int fd);
int usleep(unsigned int usec);
long read(int fd, void *buf, unsigned long n);
long write(int fd, const void *buf, unsigned long n);
int fcntl(int fd, int cmd, ...);
void *calloc(unsigned long n, unsigned long size);
char *strdup(const char *s);
unsigned int getuid(void);
struct pam_passwd { char *pw_name; };
struct pam_passwd *getpwuid(unsigned int uid);
]]

local M = {}
local libpam
do
    local ok, l = pcall(ffi.load, "libpam.so.0")
    libpam = ok and l or nil
end
M.available = libpam ~= nil

local C = ffi.C
local PAM_SUCCESS, PAM_PROMPT_ECHO_OFF, PAM_PROMPT_ECHO_ON = 0, 1, 2
local PAM_CONV_ERR = 19
local WNOHANG, F_SETFL, O_NONBLOCK, SIGKILL = 1, 4, 2048, 9

function M.user()
    local pw = C.getpwuid(C.getuid())
    if pw ~= nil and pw.pw_name ~= nil then return ffi.string(pw.pw_name) end
    return os.getenv("USER") or os.getenv("LOGNAME")
end

-- Runs in the forked child: never returns.
local PAM_MODULE_UNKNOWN = 28   -- common-auth has no account lines

local function child_main(wfd, service, user, password, account_service)
    local code, msg = 3, "PAM unavailable"
    local pw
    if type(password) == "string" then pw = password
    else pw = ffi.string(password) end

    local conv = ffi.cast("int (*)(int, const struct pam_message **, struct pam_response **, void *)",
        function(n, msgs, resp, _)
            local r = ffi.cast("struct pam_response *", C.calloc(n, ffi.sizeof("struct pam_response")))
            if r == nil then return PAM_CONV_ERR end
            for i = 0, n - 1 do
                local style = msgs[i].msg_style
                if style == PAM_PROMPT_ECHO_OFF or style == PAM_PROMPT_ECHO_ON then
                    r[i].resp = C.strdup(pw)          -- PAM frees it
                end
            end
            resp[0] = r
            return PAM_SUCCESS
        end)
    local pc = ffi.new("struct pam_conv[1]")
    pc[0].conv = conv
    pc[0].appdata_ptr = nil

    local h = ffi.new("pam_handle_t *[1]")
    local rc = libpam.pam_start(service, user, pc, h)
    if rc == PAM_SUCCESS then
        rc = libpam.pam_authenticate(h[0], 0)
        if rc == PAM_SUCCESS then
            code = 0
            -- expired or locked accounts must not unlock
            local ah = h
            local second = false
            if account_service then
                ah = ffi.new("pam_handle_t *[1]")
                if libpam.pam_start(account_service, user, pc, ah) == PAM_SUCCESS then second = true
                else ah = h end
            end
            rc = libpam.pam_acct_mgmt(ah[0], 0)
            if rc == PAM_MODULE_UNKNOWN then rc = PAM_SUCCESS end
            if rc ~= PAM_SUCCESS then code = 2; msg = ffi.string(libpam.pam_strerror(ah[0], rc)) end
            if second then libpam.pam_end(ah[0], rc) end
        else
            code = 1
        end
        if code ~= 2 then msg = ffi.string(libpam.pam_strerror(h[0], rc)) end
        libpam.pam_end(h[0], rc)
    else
        msg = "pam_start failed (" .. rc .. ")"
    end
    if code == 0 then msg = "" end
    C.write(wfd, msg, #msg)
    C._exit(code)
end

local pending = {}

-- Starts a check and returns a handle { cancel = fn }. cb(ok, message) runs from update().
function M.start(user, password, opts, cb)
    if type(opts) == "function" then opts, cb = nil, opts end
    opts = opts or {}
    if not libpam then
        if cb then cb(false, "libpam.so.0 not found") end
        return nil
    end
    local service = opts.service or "login"
    user = user or opts.user or M.user()

    local fds = ffi.new("int[2]")
    if C.pipe(fds) ~= 0 then if cb then cb(false, "pipe failed") end return nil end
    local pid = C.fork()
    if pid < 0 then
        C.close(fds[0]); C.close(fds[1])
        if cb then cb(false, "fork failed") end
        return nil
    end
    if pid == 0 then
        C.close(fds[0])
        child_main(fds[1], service, user, password, opts.account_service)   -- does not return
    end
    C.close(fds[1])
    C.fcntl(fds[0], F_SETFL, ffi.cast("int", O_NONBLOCK))
    if type(password) ~= "string" then ffi.fill(password, ffi.sizeof(password), 0) end

    local job = { pid = pid, rfd = fds[0], cb = cb, deadline = require("sysfs").now() + (opts.timeout or 30), buf = {} }
    function job.cancel()
        if job.done then return end
        job.done = true
        C.kill(job.pid, SIGKILL)
        C.waitpid(job.pid, nil, 0)
        C.close(job.rfd)
    end
    pending[#pending + 1] = job
    return job
end

local function finish(job, status)
    job.done = true
    local code = bit.band(bit.rshift(status, 8), 0xff)
    local sig = bit.band(status, 0x7f)
    local buf = ffi.new("char[256]")
    local n = tonumber(C.read(job.rfd, buf, 255))
    C.close(job.rfd)
    local msg = n and n > 0 and ffi.string(buf, n) or ""
    local ok = sig == 0 and code == 0
    if sig ~= 0 then msg = "authentication helper crashed" end
    if job.cb then job.cb(ok, ok and "" or (msg ~= "" and msg or "Authentication failure"), code) end
end

-- Call from update(). Re-arms window.wake_in while checks are running.
function M.update()
    if #pending == 0 then return end
    local status = ffi.new("int[1]")
    local t = require("sysfs").now()
    local i = 1
    while i <= #pending do
        local job = pending[i]
        if job.done then
            table.remove(pending, i)
        elseif C.waitpid(job.pid, status, WNOHANG) == job.pid then
            table.remove(pending, i)
            finish(job, status[0])
        elseif t >= job.deadline then
            table.remove(pending, i)
            job.cancel()
            if job.cb then job.cb(false, "timed out", -1) end
        else
            i = i + 1
        end
    end
    if #pending > 0 and window and window.wake_in then window.wake_in(0.05) end
end

-- Blocking check, for scripts and tests. Returns ok, message.
function M.check(user, password, opts)
    local done, ok, msg
    local job = M.start(user, password, opts, function(o, m) done, ok, msg = true, o, m end)
    if not job then return false, msg end
    while not done do
        M.update()
        if not done then C.usleep(5000) end   -- update() above handles the timeout
    end
    return ok, msg
end

return M
