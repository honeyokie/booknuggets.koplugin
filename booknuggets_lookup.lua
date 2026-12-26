--[[--
Looks a book up on Open Library, with Wikipedia as backup. Runs in a subprocess so reading never freezes.
Only the title and author leave the device.

Book Nuggets for KOReader
@author honeyokie (https://github.com/honeyokie)
--]]--

local JSON = require("json")
local logger = require("logger")
local util = require("util")

local Lookup = {
    ol = "https://openlibrary.org",
    wiki = "https://%s.wikipedia.org",
    user_agent = "BookNuggets/1.0 (KOReader plugin)",
}

local function str(v) return type(v) == "string" and v ~= "" and v or nil end
local function num(v) return type(v) == "number" and v or nil end
local function tbl(v) return type(v) == "table" and v or {} end

local function enc(s)
    return (s:gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", c:byte()) end))
end

--- Returns decoded JSON, or nil and whether the site was reached at all.
local function getJSON(url)
    local http = require("socket.http")
    local socket = require("socket")
    local socketutil = require("socketutil")
    local sink = {}
    socketutil:set_timeout(10, 30)
    local code = socket.skip(1, http.request{
        url = url,
        method = "GET",
        headers = { ["User-Agent"] = Lookup.user_agent, ["Accept"] = "application/json" },
        sink = socketutil.table_sink(sink),
    })
    socketutil:reset_timeout()
    if code ~= 200 then
        logger.warn("BookNuggets: no answer", code, url)
        return nil, type(code) == "number"
    end
    local ok, data = pcall(JSON.decode, table.concat(sink))
    if ok and type(data) == "table" then return data, true end
    return nil, true
end

-- Open Library text is Markdown, often followed by source notes.
local function cleanText(v)
    if type(v) == "table" then v = v.value end
    v = str(v)
    if not v then return end
    v = v:gsub("\r", ""):gsub("%(%[[Ss]ource.*$", ""):gsub("\n%-%-%-%-.*$", "")
        :gsub("%[([^%]]+)%]%([^%)]*%)", "%1"):gsub("%[([^%]]+)%]%[%d+%]", "%1")
        :gsub("\n%s*%[%d+%]:[^\n]*", ""):gsub("%*%*", ""):gsub("<[^>]+>", ""):gsub("\n\n\n+", "\n\n")
    v = util.trim(v)
    return v ~= "" and v or nil
end

local function norm(s)
    return (s or ""):lower():gsub("['\226\128\153]", ""):gsub("[%p%s]+", " "):gsub("^the ", ""):gsub("^%s+", ""):gsub("%s+$", "")
end

local function mainTitle(t) return util.trim((t:gsub("%s*[:%(].*$", ""))) end

local function titleMatches(a, b)
    a, b = norm(mainTitle(a)), norm(mainTitle(b))
    if a == "" or b == "" then return false end
    return a == b or (#a > 5 and b:sub(1, #a + 1) == a .. " ") or (#b > 5 and a:sub(1, #b + 1) == b .. " ")
end

--- "Clear, James" -> "James Clear"; keeps only the first of several authors.
function Lookup.firstAuthor(authors)
    local a = str(authors)
    if not a then return end
    a = a:match("^[^\n;&]+") or a
    a = a:gsub("%s+and%s+.*$", "")
    local last, first, more = a:match("^%s*([^,]+),%s*([^,]+)(,?)")
    if last and more == "" and not last:find("%s") then
        a = first .. " " .. last
    elseif last then
        a = last
    end
    a = util.trim(a)
    return a ~= "" and a or nil
end

local function wikiIntro(lang, search, must_have)
    local url = Lookup.wiki:format(lang) .. "/w/api.php?action=query&format=json&generator=search&gsrlimit=1"
        .. "&prop=extracts&exintro=1&explaintext=1&redirects=1&gsrsearch=" .. enc(search)
    local data = getJSON(url)
    for _, page in pairs(tbl(tbl(tbl(data).query).pages)) do
        local title, extract = str(page.title), cleanText(page.extract)
        if title and extract and titleMatches(title, must_have) then return extract end
    end
end

--- Does the last name match any of the authors? Titles like "Switchwords" belong to several books.
local function authorMatches(author, names)
    if not author then return true end
    local last = norm(author):match("(%S+)$")
    if not last then return true end
    for _, name in ipairs(tbl(names)) do
        if (" " .. norm(str(name)) .. " "):find(" " .. last .. " ", 1, true) then return true end
    end
    return false
end

local SEARCH_FIELDS = "key,title,author_name,author_key,first_publish_year,ratings_average,ratings_count,number_of_pages_median"

local function search(title, author, check_author)
    local url = Lookup.ol .. "/search.json?limit=5&fields=" .. SEARCH_FIELDS .. "&title=" .. enc(title)
    if author then url = url .. "&author=" .. enc(author) end
    local data, reached = getJSON(url)
    for _, doc in ipairs(tbl(tbl(data).docs)) do
        if str(doc.title) and str(doc.key) and titleMatches(doc.title, title)
            and authorMatches(check_author or author, doc.author_name) then return doc, true end
    end
    return nil, reached
end

--- Blocking; call it from a subprocess.
-- status: "ok", "notfound" or "offline"
-- story: skip the Wikipedia article on the book, since it can give away the plot
function Lookup.fetch(title, author, lang, story)
    lang = str(lang) and lang:lower():match("^%a%a") or "en"
    local short = mainTitle(title)
    local doc, reached = search(short, author)
    if not doc and reached and author then doc = search(short, nil, author) end
    if not doc and not reached then return { status = "offline" } end

    local info = { check = 2, status = "notfound", title = title, author = author }
    local author_key
    if doc then
        info.status = "ok"
        info.title = doc.title
        info.author = str(tbl(doc.author_name)[1]) or author
        info.year = num(doc.first_publish_year)
        info.rating = num(doc.ratings_average)
        info.ratings_count = num(doc.ratings_count)
        info.pages = num(doc.number_of_pages_median)
        author_key = str(tbl(doc.author_key)[1])
        local work = tbl((getJSON(Lookup.ol .. doc.key .. ".json")))
        info.about = cleanText(work.description)
        info.topics = {}
        for _, s in ipairs(tbl(work.subjects)) do
            if str(s) and #s < 32 and not s:find("[:=]") and #info.topics < 6 then
                table.insert(info.topics, s)
            end
        end
    end
    if not info.about and not story then
        info.about = wikiIntro(lang, short .. " " .. (author or "book"), short)
        if info.about then info.status = "ok" end
    end
    if author_key then
        local a = tbl((getJSON(Lookup.ol .. "/authors/" .. author_key .. ".json")))
        info.author_bio = cleanText(a.bio)
        local more = tbl((getJSON(Lookup.ol .. "/search.json?limit=20&fields=key,title,first_publish_year&sort=editions&q=author_key:"
            .. enc(author_key))))
        info.more = {}
        local seen = { [norm(mainTitle(info.title))] = true }
        for _, d in ipairs(tbl(more.docs)) do
            local t = str(d.title)
            local key = t and norm(mainTitle(t))
            if t and key ~= "" and not seen[key] and #info.more < 8 then
                seen[key] = true
                table.insert(info.more, { title = t, year = num(d.first_publish_year) })
            end
        end
    end
    if not info.author_bio and info.author then
        info.author_bio = wikiIntro(lang, info.author, info.author)
    end
    return info
end

--- Fetches in the background, then calls callback(info). Returns a function that cancels it.
function Lookup.fetchAsync(title, author, lang, story, callback)
    local UIManager = require("ui/uimanager")
    local ffiutil = require("ffi/util")
    local pid, fd = ffiutil.runInSubProcess(function(_, write_fd)
        local ok, info = pcall(Lookup.fetch, title, author, lang, story)
        if not ok then
            logger.warn("BookNuggets: lookup failed:", info)
            info = { status = "offline" }
        end
        ffiutil.writeToFD(write_fd, JSON.encode(info), true)
    end, true)
    if not pid then
        callback({ status = "offline" })
        return function() end
    end
    local cancelled, waited = false, 0
    local poll
    local function reap()
        if not ffiutil.isSubProcessDone(pid) then UIManager:scheduleIn(5, reap) end
    end
    poll = function()
        if cancelled then return end
        waited = waited + 0.5
        local size = ffiutil.getNonBlockingReadSize(fd)
        local done = ffiutil.isSubProcessDone(pid)
        if (size and size > 0) or done then
            local ok, info = pcall(JSON.decode, ffiutil.readAllFromFD(fd))
            if not done then UIManager:scheduleIn(1, reap) end
            callback(ok and type(info) == "table" and info or { status = "offline" })
        elseif waited > 120 then
            ffiutil.terminateSubProcess(pid)
            ffiutil.readAllFromFD(fd)
            UIManager:scheduleIn(1, reap)
            callback({ status = "offline" })
        else
            UIManager:scheduleIn(0.5, poll)
        end
    end
    UIManager:scheduleIn(0.5, poll)
    return function()
        if cancelled then return end
        cancelled = true
        UIManager:unschedule(poll)
        ffiutil.terminateSubProcess(pid)
        ffiutil.readAllFromFD(fd)
        reap()
    end
end

return Lookup
