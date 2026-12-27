local source = debug.getinfo(1, "S").source
local plugin_dir = source:match("@(.+)/spec/[^/]+$") or "."
package.path = plugin_dir .. "/?.lua;" .. package.path

local function widget()
    local class = { new = function(_, value) return value or {} end }
    class.extend = function() return class end
    return class
end
for _, name in ipairs({ "ffi/blitbuffer", "ui/widget/button", "ui/widget/buttondialog", "ui/widget/container/centercontainer",
    "ui/font", "ui/widget/container/framecontainer", "ui/geometry", "ui/widget/horizontalgroup", "ui/widget/horizontalspan",
    "ui/widget/infomessage", "ui/widget/container/inputcontainer", "ui/widget/qrwidget", "ui/size", "ui/widget/textboxwidget",
    "ui/widget/verticalgroup", "ui/widget/verticalspan" }) do
    package.preload[name] = widget
end
package.preload["device"] = function() return { screen = {}, isKindle = function() return false end } end
package.preload["ui/uimanager"] = function() return {} end
package.preload["ffi/util"] = function() return { template = function(text) return text end } end
-- a translation full of characters that would break HTML or a script
local translate = function(text) return text end
package.preload["gettext"] = function() return function(text) return translate(text) end end

local Pairing = require("send2ereader/pairing")

local status, page = Pairing.route("ABC123", "GET", "/abc123")
assert(status == "200 OK" and page:find('type="password"', 1, true), "the page opens with the code")
assert(page:find("Sign in on the Kindle", 1, true) and page:find("Checking the password", 1, true))
assert(Pairing.route("ABC123", "GET", "/") == "404 Not Found", "without the code there is no page")

local _, _, user, password = Pairing.route("ABC123", "POST", "/ABC123", "username=a%40b.com&password=p%26s+s%3D%C3%A9")
assert(user == "a@b.com" and password == "p&s s=é", "any character in the password survives")
assert(Pairing.route("ABC123", "POST", "/ABC123", "username=&password=") == "400 Bad Request")

local code, body = Pairing.route("ABC123", "GET", "/ABC123/status", nil, { name = "checking" })
assert(code == "200 OK" and body:find('"checking"', 1, true))
assert(Pairing.route("ABC123", "GET", "/status", nil, { name = "ok" }) == "404 Not Found", "status needs the code too")

translate = function(text) return "</script><b>'\"\\ " .. text end
local _, hostile = Pairing.route("ABC123", "GET", "/abc123")
local _, closes = hostile:gsub("</script>", "")
assert(closes == 1, "a translation cannot end the script")
assert(not hostile:find("<b>", 1, true), "or add markup")

print("pairing_test.lua: ok")
