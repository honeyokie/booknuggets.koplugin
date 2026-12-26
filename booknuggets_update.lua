--[[--
Updates Book Nuggets from its own GitHub page. Nothing is replaced until every file has arrived intact.

manifest.txt on the page lists the newest version, what's new, and each file with its SHA-256.

Book Nuggets for KOReader
@author honeyokie (https://github.com/honeyokie)
--]]--

local logger = require("logger")

local Update = {
    base = "https://raw.githubusercontent.com/honeyokie/booknuggets.koplugin/main/",
}

local function get(url)
    local http = require("socket.http")
    local socket = require("socket")
    local socketutil = require("socketutil")
    local sink = {}
    socketutil:set_timeout(10, 30)
    local code = socket.skip(1, http.request{
        url = url,
        headers = { ["User-Agent"] = "BookNuggets (KOReader plugin)", ["Cache-Control"] = "no-cache" },
        sink = socketutil.table_sink(sink),
    })
    socketutil:reset_timeout()
    if code == 200 then return table.concat(sink) end
    logger.warn("BookNuggets: update download failed", code, url)
end

--- True when version a is newer than b ("1.10" is newer than "1.9").
function Update.isNewer(a, b)
    local function parts(v)
        local t = {}
        for n in tostring(v or ""):gmatch("%d+") do t[#t + 1] = tonumber(n) end
        return t
    end
    local x, y = parts(a), parts(b)
    for i = 1, math.max(#x, #y) do
        if (x[i] or 0) ~= (y[i] or 0) then return (x[i] or 0) > (y[i] or 0) end
    end
    return false
end

function Update.installedVersion(path)
    local ok, meta = pcall(dofile, path .. "/_meta.lua")
    return ok and type(meta) == "table" and meta.version or "0"
end

--- Returns { version, notes = {}, files = { { name, sha } } }, or nil when the page can't be reached.
function Update.check()
    local text = get(Update.base .. "manifest.txt")
    if not text then return end
    local info = { notes = {}, files = {} }
    for line in text:gmatch("[^\r\n]+") do
        local kind, rest = line:match("^(%a+) (.+)$")
        if kind == "version" then
            info.version = rest:match("^[%d%.]+$")
        elseif kind == "new" then
            table.insert(info.notes, rest)
        elseif kind == "file" then
            local sha, name = rest:match("^(%x+) ([%w_]+%.lua)$")
            if sha and #sha == 64 then table.insert(info.files, { name = name, sha = sha:lower() }) end
        end
    end
    if info.version and #info.files > 0 then return info end
end

--- Downloads and checks every file, then swaps them in. Returns true, or false and "download" or "write".
function Update.install(info, path)
    local sha256 = require("ffi/sha2").sha256
    local contents = {}
    for i, f in ipairs(info.files) do
        local body = get(Update.base .. f.name)
        if not body or sha256(body) ~= f.sha or not loadstring(body) then
            logger.warn("BookNuggets: update file is missing or damaged", f.name)
            return false, "download"
        end
        contents[i] = body
    end
    local function cleanUp()
        for _, f in ipairs(info.files) do os.remove(path .. "/" .. f.name .. ".new") end
    end
    for i, f in ipairs(info.files) do
        local file = io.open(path .. "/" .. f.name .. ".new", "wb")
        local ok = file and file:write(contents[i])
        if file then ok = file:close() and ok end
        if not ok then
            cleanUp()
            return false, "write"
        end
    end
    -- _meta.lua holds the version, so it goes last: an interrupted update is simply offered again.
    table.sort(info.files, function(a, b) return a.name ~= "_meta.lua" and (b.name == "_meta.lua" or a.name < b.name) end)
    for _, f in ipairs(info.files) do
        if not os.rename(path .. "/" .. f.name .. ".new", path .. "/" .. f.name) then
            cleanUp()
            return false, "write"
        end
    end
    return true
end

return Update
