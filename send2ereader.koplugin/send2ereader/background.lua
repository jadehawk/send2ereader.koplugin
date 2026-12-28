-- Runs `work` in another process so the screen keeps answering. `done` gets its result, or nil.
local UIManager = require("ui/uimanager")
local ffiutil = require("ffi/util")
local json = require("rapidjson")

return function(work, done)
    local pid, fd = ffiutil.runInSubProcess(function(_, write_fd)
        local ok, value = pcall(work)
        ffiutil.writeToFD(write_fd, json.encode({ ok = ok, value = value }), true)
    end, true)
    -- no double fork: isSubProcessDone would answer "done" at once and the read below would block
    if not pid then return done(nil) end
    local function reap()
        if not ffiutil.isSubProcessDone(pid) then UIManager:scheduleIn(1, reap) end
    end
    local function poll()
        local finished = ffiutil.isSubProcessDone(pid)
        if not finished and ffiutil.getNonBlockingReadSize(fd) == 0 then return UIManager:scheduleIn(0.5, poll) end
        local raw = ffiutil.readAllFromFD(fd)
        if not finished then reap() end
        local ok, data = pcall(json.decode, raw)
        done(ok and type(data) == "table" and data.ok and data.value or nil)
    end
    UIManager:scheduleIn(0.3, poll)
end
