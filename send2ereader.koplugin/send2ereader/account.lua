-- The person's Send2Ereader account: sign in, sign out, and the books waiting in it.
-- The login is kept as a catalog in KOReader's own OPDS settings, so it is stored once and the
-- account also shows up in the OPDS browser. OPDS keeps passwords in plain text.
local ButtonDialog = require("ui/widget/buttondialog")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local T = require("ffi/util").template

local Account = {}

local function message(text)
    UIManager:show(InfoMessage:new{ text = text })
end

local function find(opds, url)
    for index, server in ipairs(opds.servers) do
        if server.url == url then return server, index end
    end
end

function Account.save(opds, url, username, password)
    local server = find(opds, url)
    if not server then
        server = { title = _("Send2Ereader account"), url = url }
        table.insert(opds.servers, server)
    end
    server.username, server.password = username, password
    opds.updated = true
    opds:onFlushSettings()
end

function Account.forget(opds, url)
    local _, index = find(opds, url)
    if not index then return end
    table.remove(opds.servers, index)
    opds.updated = true
    opds:onFlushSettings()
end

local function store(plugin)
    local opds = plugin.ui and plugin.ui.opds
    if not opds then return nil end
    opds:loadSettings()
    return opds, plugin.server_url .. "/opds"
end

function Account.credentials(plugin)
    local opds, url = store(plugin)
    local server = opds and find(opds, url)
    if server and server.username then return server.username, server.password or "" end
end

-- JSON null decodes to a value Lua counts as true.
function Account.clean(value)
    if type(value) == "function" or type(value) == "userdata" then return nil end
    if type(value) == "table" then
        for key, inner in pairs(value) do value[key] = Account.clean(inner) end
    end
    return value
end

-- Not through the plugin's client: that one writes request bodies, passwords included, to its log.
local function request(url, options)
    local http = url:match("^https:") and require("ssl.https") or require("socket.http")
    local ltn12 = require("ltn12")
    local socketutil = require("socketutil")
    local chunks = {}
    options.url, options.redirect, options.sink = url, false, ltn12.sink.table(chunks)
    options.headers = options.headers or {}
    options.headers["Accept"] = "application/json"
    if options.body then
        options.headers["Content-Type"] = "application/json"
        options.headers["Content-Length"] = tostring(#options.body)
        options.source = ltn12.source.string(options.body)
        options.body = nil
    end
    socketutil:set_timeout(30, 60) -- the server has been seen to take that long
    local ok, code = http.request(options)
    socketutil:reset_timeout()
    if not ok then return nil end
    local decoded, data = pcall(require("rapidjson").decode, table.concat(chunks))
    return code, decoded and Account.clean(data) or nil
end

-- A token, or nil and the server's status (nil when it did not answer).
function Account.login(server, username, password)
    local body = require("rapidjson").encode({ identifier = username, password = password })
    local code, data = request(server .. "/api/v1/accounts/login", { method = "POST", body = body })
    if code == 200 and data and data.accessToken then return data.accessToken end
    return nil, code
end

function Account.library(server, token)
    local code, data = request(server .. "/api/v1/accounts/library",
        { method = "GET", headers = { ["Authorization"] = "Bearer " .. token } })
    if code == 200 and data and type(data.items) == "table" then return data.items end
    return nil, code
end

-- The sign-in is kept while KOReader runs and used again. Signing in for every look at the
-- account gets the server's "too many requests" (429).
local WAIT = 300
local kept, paused_until = {}, 0

-- A token is only ever given back for the server and user it came from.
function Account.remember(server, username, token)
    kept = { server = server, username = username, token = token }
end

function Account.token(server, username)
    if kept.server == server and kept.username == username then return kept.token end
end

function Account.pause(now)
    paused_until = (now or os.time()) + WAIT
end

function Account.paused(now)
    return (now or os.time()) < paused_until
end

-- The account's books. Signs in only without a token, or when the server no longer takes it.
function Account.fetch(server, username, password, token)
    local items, status
    if token then items, status = Account.library(server, token) end
    if not items and (not token or status == 401 or status == 403) then
        token, status = Account.login(server, username, password)
        if not token then return { status = status } end
        items, status = Account.library(server, token)
    end
    return { items = items, status = status, token = token }
end

function Account.refused(status)
    if status == 429 then return _("The server asks you to wait a few minutes: too many attempts.") end
    if status == 400 or status == 401 or status == 403 then return _("Wrong user name or password.") end
    if status then return T(_("The server answered with an error (%1). Try again."), status) end
    return _("The server didn't answer. Try again.")
end

-- Checks the login in a side process, so the screen keeps moving, and keeps it when it works.
function Account.signInLater(plugin, username, password, done)
    local opds, url = store(plugin)
    if not opds then return done(false, _("Enable KOReader's OPDS plugin first.")) end
    local server = plugin.server_url
    require("send2ereader/background")(function()
        local token, status = Account.login(server, username, password)
        return { token = token, status = status }
    end, function(result)
        if not result or not result.token then return done(false, Account.refused(result and result.status)) end
        Account.save(opds, url, username, password)
        Account.remember(server, username, result.token)
        done(true)
    end)
end

function Account.type(plugin, note)
    local MultiInputDialog = require("ui/widget/multiinputdialog")
    local dialog
    dialog = MultiInputDialog:new{
        title = note or _("Sign in to your Send2Ereader account"),
        fields = { { text = "", hint = _("User name or email") }, { text = "", hint = _("Password"), text_type = "password" } },
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Sign in"), callback = function()
                local fields = dialog:getFields()
                if fields[1] == "" or fields[2] == "" then return end
                UIManager:close(dialog)
                local wait = InfoMessage:new{ text = _("Checking the password…") }
                UIManager:show(wait)
                Account.signInLater(plugin, fields[1], fields[2], function(ok, why)
                    UIManager:close(wait)
                    if not ok then return Account.type(plugin, why) end
                    plugin:refreshAccount()
                end)
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- The icon at the top: sign in, or see who is signed in.
function Account.open(plugin)
    local username = Account.credentials(plugin)
    if not username then return require("send2ereader/pairing").show(plugin) end
    local dialog
    dialog = ButtonDialog:new{
        title = T(_("Signed in as %1"), username),
        buttons = {
            { { text = _("Refresh books"), callback = function()
                UIManager:close(dialog)
                plugin:refreshAccount()
            end } },
            { { text = _("Sign out"), callback = function()
                UIManager:close(dialog)
                local opds, url = store(plugin)
                Account.forget(opds, url)
                Account.remember(nil, nil, nil)
                plugin:clearAccount()
                message(_("Signed out."))
            end } },
        },
    }
    UIManager:show(dialog)
end

return Account
