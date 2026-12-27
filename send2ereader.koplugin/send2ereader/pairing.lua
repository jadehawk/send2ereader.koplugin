-- Sign in from the phone: the reader serves one small page on the Wi-Fi until the login works, the
-- screen is closed, or five minutes pass. It is plain HTTP, so the password crosses the local network
-- unencrypted; the address carries a random code.
local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local QRWidget = require("ui/widget/qrwidget")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Account = require("send2ereader/account")
local _ = require("gettext")

local PORT, LIFETIME = 8134, 300
local Pairing = {}

local function decode(value)
    return (value:gsub("+", " "):gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
end

function Pairing.form(body)
    local fields = {}
    for name, value in body:gmatch("([^&=]+)=([^&]*)") do fields[decode(name)] = decode(value) end
    return fields.username, fields.password
end

-- Translations go into HTML and into quoted script strings, so both kinds of quote and the
-- characters that open tags are all written as entities or escapes.
local function html(text)
    return (text:gsub("[&<>\"']", { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;", ["'"] = "&#39;" }))
end

local function js(text)
    return "'" .. text:gsub("[\\'\"<>&%c]", function(c) return string.format("\\x%02x", c:byte()) end) .. "'"
end

local PAGE = [[<!doctype html><html><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>{{title}}</title>
<style>body{font:18px/1.5 Georgia,serif;background:#fff;color:#000;max-width:24em;margin:0 auto;padding:32px 20px}
h1{font-size:1.6em;line-height:1.2;margin:0 0 .5em}label{display:block;margin:1em 0 0}
input,button{box-sizing:border-box;width:100%;font:inherit;padding:12px;border:2px solid #000;border-radius:6px;margin-top:4px}
button{background:#000;color:#fff;margin-top:1.5em;min-height:56px}input:focus,button:focus{outline:3px solid #777;outline-offset:2px}
button:disabled{background:#fff;color:#000}
.busy::before{content:"";display:inline-block;width:.8em;height:.8em;margin-right:.6em;border:3px solid #000;
border-top-color:transparent;border-radius:50%;animation:turn 1s linear infinite}
@keyframes turn{to{transform:rotate(360deg)}}@media(prefers-reduced-motion:reduce){.busy::before{animation:none}}
#s:not(:empty){border-left:6px solid #000;padding:4px 0 4px 12px;margin-top:1.5em}
#done{font-size:1.3em}</style>
<h1>{{title}}</h1>
<div id="all"><p>{{intro}}</p>
<form id="f" method="post">
<label>{{user}}<input name="username" autocomplete="username" autocapitalize="none" required></label>
<label>{{password}}<input name="password" type="password" autocomplete="current-password" required></label>
<button id="b">{{title}}</button>
</form></div><p id="s" role="status"></p>
<script>
var f=document.getElementById('f'),b=document.getElementById('b'),s=document.getElementById('s')
function working(label){b.disabled=true;b.className='busy';b.textContent=label}
function stopped(why){b.disabled=false;b.className='';b.textContent={{js_title}};s.textContent=why}
function ask(url,options){var stop=new AbortController(),t=setTimeout(function(){stop.abort()},8000)
return fetch(url,Object.assign({signal:stop.signal,cache:'no-store'},options)).then(function(r){clearTimeout(t)
if(!r.ok)throw 0;return r.json()})}
function wait(ms){return new Promise(function(r){setTimeout(r,ms)})}
f.onsubmit=async function(e){e.preventDefault();s.textContent='';working({{js_sending}})
var base=location.pathname.replace(/\/$/,'')
try{await ask(base,{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded'},
body:new URLSearchParams(new FormData(f)).toString()})
working({{js_checking}})
for(var i=0;i<75;i++){await wait(1000);var now=await ask(base+'/status')
if(now.state==='ok'){var done=document.createElement('p');done.id='done';done.textContent={{js_done}};document.getElementById('all').replaceChildren(done);return}
if(now.state==='error')return stopped(now.message)}
stopped({{js_slow}})}
catch(x){stopped({{js_lost}})}}
</script></html>]]

function Pairing.page()
    local text = {
        title = _("Sign in on the Kindle"),
        intro = _("Sign in with your Send2Ereader account. It goes straight to the Kindle, over your Wi-Fi."),
        user = _("User name or email"),
        password = _("Password"),
        sending = _("Sending to the Kindle…"),
        checking = _("The Kindle got it. Checking the password…"),
        done = _("✓ Kindle connected. The books in your account are loading there. You can close this page."),
        slow = _("It took too long. Try again."),
        lost = _("The Kindle didn't answer. Check that the phone is on the same Wi-Fi and that the QR screen is still open."),
    }
    return (PAGE:gsub("{{([%w_]+)}}", function(key)
        local name = key:match("^js_(.+)$")
        if name then return js(text[name]) end
        return html(text[key])
    end))
end

local function status(state)
    local message = (state.message or ""):gsub('[\\"%c]', " ")
    return string.format('{"state":"%s","message":"%s"}', state.name, message)
end

-- What to answer. Returns status, body and, for a login attempt, the username and password.
function Pairing.route(code, method, path, body, state)
    path = path:lower()
    local root = "/" .. code:lower()
    if method == "GET" and path == root .. "/status" then return "200 OK", status(state or { name = "waiting" }) end
    if path ~= root and path ~= root .. "/" then return "404 Not Found", "" end
    if method == "GET" then return "200 OK", Pairing.page() end
    local username, password = Pairing.form(body or "")
    if method ~= "POST" or not username or username == "" or not password or password == "" then
        return "400 Bad Request", ""
    end
    return "200 OK", nil, username, password
end

local function address()
    local socket = require("socket")
    local udp = socket.udp()
    udp:setpeername("203.0.113.1", 9) -- nothing is sent; it only picks the Wi-Fi address
    local ip = udp:getsockname()
    udp:close()
    if ip and ip ~= "0.0.0.0" then return ip end
end

local function firewall(action)
    if not Device:isKindle() then return end
    os.execute(string.format("iptables -%s INPUT -p tcp --dport %d -m conntrack --ctstate NEW,ESTABLISHED -j ACCEPT", action, PORT))
    os.execute(string.format("iptables -%s OUTPUT -p tcp --sport %d -m conntrack --ctstate ESTABLISHED -j ACCEPT", action, PORT))
end

local function newCode()
    local letters, file = "ABCDEFGHJKMNPQRSTUVWXYZ23456789", io.open("/dev/urandom", "rb")
    local bytes = file and file:read(6) or tostring(os.time()):sub(-6)
    if file then file:close() end
    return (bytes:gsub(".", function(c)
        local i = c:byte() % #letters + 1
        return letters:sub(i, i)
    end))
end

local function reply(client, status_line, body)
    local kind = body:sub(1, 1) == "{" and "application/json" or "text/html"
    client:send("HTTP/1.1 " .. status_line .. "\r\nContent-Type: " .. kind .. "; charset=utf-8\r\nCache-Control: no-store\r\n"
        .. "Connection: close\r\nContent-Length: " .. #body .. "\r\n\r\n" .. body)
end

-- One request. The phone is answered at once; the password is checked afterwards.
local function serve(client, code, state, events)
    client:settimeout(1)
    local method, path = (client:receive("*l") or ""):match("^(%u+) ([^ ?]+)")
    local length = 0
    for _ = 1, 60 do
        local line = client:receive("*l")
        if not line or line == "" then break end
        length = tonumber(line:lower():match("^content%-length:%s*(%d+)")) or length
    end
    if method and length <= 4096 then
        local body = length > 0 and client:receive(length) or ""
        local status_line, page, username, password = Pairing.route(code, method, path, body, state)
        if username then
            reply(client, status_line, status({ name = "checking" }))
            client:close()
            return events.login(username, password)
        end
        reply(client, status_line, page)
        if status_line == "200 OK" then events.seen(method, path:lower():match("/status$") ~= nil) end
    end
    client:close()
end

local Screen = Device.screen

local PairingScreen = InputContainer:extend{ covers_fullscreen = true }

function PairingScreen:init()
    local width, height = Screen:getWidth(), Screen:getHeight()
    local inner = width - Screen:scaleBySize(48)
    local function text(value, size, bold)
        return TextBoxWidget:new{ text = value, width = inner, alignment = "center", bold = bold, face = Font:getFace("cfont", size) }
    end
    local function gap(size) return VerticalSpan:new{ width = Screen:scaleBySize(size) } end
    local qr = math.floor(math.min(width, height) * 0.55)
    local button_w = math.floor((inner - Screen:scaleBySize(12)) / 2)
    self.dimen = Geom:new{ x = 0, y = 0, w = width, h = height }
    self[1] = FrameContainer:new{
        width = width, height = height, margin = 0, padding = 0, bordersize = 0, background = Blitbuffer.COLOR_WHITE,
        CenterContainer:new{
            dimen = Geom:new{ w = width, h = height },
            VerticalGroup:new{
                align = "center",
                text(_("Sign in with your phone"), 26, true),
                gap(24),
                QRWidget:new{ text = self.url, width = qr, height = qr },
                gap(24),
                text(_("Point the camera at the code, or open this in a browser:"), 18),
                gap(8),
                text(self.url, 20, true),
                gap(16),
                text(_("The phone must be on the same Wi-Fi.\nThis screen closes by itself once you sign in."), 16),
                gap(20),
                FrameContainer:new{
                    width = inner, margin = 0, padding = Screen:scaleBySize(10), bordersize = Size.border.thick,
                    radius = Size.radius.window,
                    TextBoxWidget:new{ text = self.status or _("Waiting for the phone…"), width = inner - Screen:scaleBySize(28),
                        alignment = "center", bold = true, face = Font:getFace("cfont", 18) },
                },
                gap(20),
                HorizontalGroup:new{
                    Button:new{ text = _("Type it here"), width = button_w, radius = Size.radius.button,
                        callback = function() self:onClose(); Account.type(self.plugin) end },
                    HorizontalSpan:new{ width = Screen:scaleBySize(12) },
                    Button:new{ text = _("Cancel"), width = button_w, radius = Size.radius.button,
                        callback = function() self:onClose() end },
                },
            },
        },
    }
end

function PairingScreen:setStatus(value)
    if value == self.status then return end
    self.status = value
    self:init()
    UIManager:setDirty(self, "ui")
end

function PairingScreen:onClose()
    UIManager:close(self)
    return true
end

function PairingScreen:onSuspend()
    self:onClose()
end

function PairingScreen:onCloseWidget()
    self.stop()
    UIManager:setDirty(nil, "full")
end

function Pairing.show(plugin)
    local socket = require("socket")
    local ip = address()
    if not ip then return Account.type(plugin, _("No Wi-Fi for the phone. Type it here")) end
    local server = socket.bind("*", PORT)
    if not server then return Account.type(plugin) end
    server:settimeout(0)
    firewall("A")

    local code, screen, running = newCode(), nil, true
    local state = { name = "waiting" }
    local poll, expire, finish
    local function stop()
        if not running then return end
        running = false
        UIManager:unschedule(poll)
        UIManager:unschedule(expire)
        UIManager:unschedule(finish)
        server:close()
        firewall("D")
    end
    function finish()
        screen:onClose()
        UIManager:show(InfoMessage:new{ text = _("Account connected."), timeout = 3 })
        plugin:refreshAccount()
    end
    local events = {
        login = function(username, password)
            if state.name == "checking" or state.name == "ok" then return end
            state = { name = "checking" }
            screen:setStatus(_("Got it from the phone. Checking the password…"))
            Account.signInLater(plugin, username, password, function(ok, why)
                if not running then return end
                if ok then
                    state = { name = "ok" }
                    screen:setStatus(_("✓ Connected."))
                    UIManager:scheduleIn(8, finish) -- at once when the phone has heard
                else
                    state = { name = "error", message = why }
                    screen:setStatus(why .. "\n" .. _("Try again on the phone."))
                end
            end)
        end,
        seen = function(method, asked_status)
            if method == "GET" and not asked_status and state.name == "waiting" then
                screen:setStatus(_("Phone connected. Now sign in there."))
            elseif asked_status and state.name == "ok" then
                UIManager:unschedule(finish)
                UIManager:scheduleIn(0.5, finish)
            end
        end,
    }
    function poll()
        local client = server:accept()
        if client then serve(client, code, state, events) end
        if running then UIManager:scheduleIn(0.3, poll) end
    end
    function expire()
        screen:onClose()
    end
    screen = PairingScreen:new{ url = string.format("http://%s:%d/%s", ip, PORT, code), plugin = plugin, stop = stop }
    UIManager:show(screen)
    UIManager:scheduleIn(0.3, poll)
    UIManager:scheduleIn(LIFETIME, expire)
    return screen
end

return Pairing
