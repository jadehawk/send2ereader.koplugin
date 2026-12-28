local source = debug.getinfo(1, "S").source
local plugin_dir = source:match("@(.+)/spec/[^/]+$") or "."
package.path = plugin_dir .. "/?.lua;" .. package.path

local function widget() return { new = function(_, value) return value or {} end } end
package.preload["ui/widget/buttondialog"] = widget
package.preload["ui/widget/infomessage"] = widget
package.preload["ui/uimanager"] = function() return { show = function() end, close = function() end } end
package.preload["gettext"] = function() return function(text) return text end end
package.preload["ffi/util"] = function()
    return { template = function(text, ...)
        local values = { ... }
        return (text:gsub("%%(%d)", function(i) return tostring(values[tonumber(i)]) end))
    end }
end

local Account = require("send2ereader/account")

-- the login is one OPDS catalog, replaced rather than added again
local opds = { servers = { { title = "x", url = "https://other" } }, onFlushSettings = function(self) self.flushed = true end }
Account.save(opds, "https://s/opds", "me", "secret")
Account.save(opds, "https://s/opds", "me", "newer")
assert(#opds.servers == 2 and opds.servers[2].password == "newer" and opds.flushed)
Account.forget(opds, "https://s/opds")
assert(#opds.servers == 1 and opds.servers[1].url == "https://other", "signing out removes only that catalog")

-- one sign-in, used again: signing in for every look gets "too many requests"
local logins = 0
local real_login, real_library = Account.login, Account.library
Account.login = function() logins = logins + 1; return "new" end
Account.library = function(_, token) if token == "old" then return nil, 401 end return {}, 200 end
local got = Account.fetch("s", "me", "pw", "good")
assert(logins == 0 and got.token == "good", "a sign-in that still works is used again")
got = Account.fetch("s", "me", "pw", "old")
assert(logins == 1 and got.token == "new", "an expired one signs in again, once")
Account.library = function() return nil, 429 end
logins = 0
got = Account.fetch("s", "me", "pw", "good")
assert(logins == 0 and got.status == 429, "too many requests: no sign-in on top")
Account.login, Account.library = real_login, real_library

-- a token belongs to one server and one user
Account.remember("https://a", "me", "t1")
assert(Account.token("https://a", "me") == "t1")
assert(Account.token("https://a", "you") == nil, "not for another user")
assert(Account.token("https://b", "me") == nil, "never sent to another server")

Account.pause(1000)
assert(Account.paused(1000 + 299) and not Account.paused(1000 + 301), "waits five minutes after a 429")
assert(Account.refused(429):find("wait", 1, true))
assert(Account.refused(401) == "Wrong user name or password.")

local cleaned = Account.clean({ a = print, b = { c = print, d = 1 } })
assert(cleaned.a == nil and cleaned.b.c == nil and cleaned.b.d == 1, "JSON nulls are dropped")

print("account_test.lua: ok")
