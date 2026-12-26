--[[--
Book Nuggets: pulls the useful bits out of non-fiction books by itself.

@module koplugin.BookNuggets

Book Nuggets for KOReader
@author honeyokie (https://github.com/honeyokie)
--]]--

local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local Dispatcher = require("dispatcher")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local Menu = require("ui/widget/menu")
local NetworkMgr = require("ui/network/manager")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")

local Extractor = require("booknuggets_extractor")
local Lookup = require("booknuggets_lookup")
local Names = require("booknuggets_names")
local Update = require("booknuggets_update")
local Screen = require("device").screen
local T = require("ffi/util").template

--- Text window where tapping a point offers to open it in the book.
local NuggetViewer = TextViewer:extend{
    points = nil, -- { { from, to, point }, ... } as character positions
    on_point = nil,
}

function NuggetViewer:init(reinit)
    TextViewer.init(self, reinit)
    -- Renamed in KOReader 2026.07.
    local scroll = self.scroll_widget or self.scroll_text_w
    if not (self.points and scroll and scroll.text_widget) then return end
    local original = scroll.onTapScrollText
    scroll.onTapScrollText = function(this, arg, ges)
        local pos = this.dimen and this.text_widget:getCharPosAtXY(ges.pos.x - this.dimen.x, ges.pos.y - this.dimen.y)
        for _i, p in ipairs(pos and self.points or {}) do
            if pos >= p[1] and pos <= p[2] then
                self.on_point(p[3])
                return true
            end
        end
        return original(this, arg, ges)
    end
end

local BULLET = "\226\128\162 "
local BOLD, BOLD_END = TextBoxWidget.PTF_BOLD_START, TextBoxWidget.PTF_BOLD_END

local function bold(text) return BOLD .. text .. BOLD_END end
local function unbold(text) return (text:gsub(BOLD, ""):gsub(BOLD_END, "")) end

-- Chapters with nothing to learn from.
local SKIP = {
    "^contents", "table of contents", "copyright", "^dedication", "acknowledg", "^index$", "^notes", "endnotes",
    "bibliography", "^references", "about the author", "also by", "title ?page", "^cover", "imprint", "colophon",
    "uncopyright", "praise for", "^further reading", "^credits", "^permissions", "newsletter", "^epigraph",
    "^índice", "agradecimientos", "derechos de autor", "sobre el autor", "sobre la autora", "^notas", "bibliografía",
    "^dedicatoria", "^portada", "créditos", "about the publisher", "^searchable terms", "^index of",
}

-- In a story these come before the tale begins; in non-fiction they're worth reading.
local STORY_SKIP = { "^introduction", "^preface", "^foreword", "^introducción", "^prefacio", "^prólogo del autor", "^maps?$" }

local function isSkipped(title, story)
    local l = title:lower()
    for _i, p in ipairs(SKIP) do if l:find(p) then return true end end
    if story then
        for _i, p in ipairs(STORY_SKIP) do if l:find(p) then return true end end
    end
    return nil
end

local BookNuggets = WidgetContainer:extend{
    name = "booknuggets",
    is_doc_only = true,
}

function BookNuggets:init()
    self.settings = G_reader_settings:readSetting("booknuggets", {})
    if self.settings.chapter_popup == nil then self.settings.chapter_popup = true end
    if self.settings.auto_lookup == nil then self.settings.auto_lookup = true end
    if self.settings.corner == nil then self.settings.corner = true end
    self.cache = {}
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
end

function BookNuggets:onReaderReady()
    self:setupCorner()
    self.auto_task = function() self:autoLookUp() end
    UIManager:scheduleIn(5, self.auto_task)
end

function BookNuggets:onDispatcherRegisterActions()
    Dispatcher:registerAction("booknuggets_open",
        { category = "none", event = "ShowBookNuggets", title = _("Book Nuggets"), reader = true })
end

local TYPES = {
    { "selfhelp", _("Self-help") },
    { "story", _("Story (fantasy, novels)") },
    { "facts", _("Facts (history, science, study)") },
}

--- Buttons for the current type of book: { text, function }.
function BookNuggets:getActions()
    local about = { _("About this book and author"), function() self:showBookCard() end }
    if self:getType() == "story" then
        return {
            { _("Catch me up"), function() self:showCatchUp() end },
            { _("Who's who so far"), function() self:showNames("people") end },
            { _("Places so far"), function() self:showNames("places") end },
            about,
        }
    end
    return {
        { _("This chapter's nuggets"), function() self:showCurrentChapter() end },
        { _("All chapters"), function() self:showChapterList() end },
        { _("Key points from the whole book"), function() self:showWholeBook("points") end },
        self:getType() == "facts" and { _("People in this book so far"), function() self:showNames("people") end }
            or { _("All action steps"), function() self:showWholeBook("actions") end },
        about,
    }
end

function BookNuggets:typeName(id)
    for _i, t in ipairs(TYPES) do if t[1] == id then return t[2] end end
end

function BookNuggets:setType(id)
    self.ui.doc_settings:saveSetting("booknuggets_type", id)
    self.cache = {}
end

--- The type she picked for this book, or a guess from a few pages in the middle of what's been read.
function BookNuggets:getType()
    local picked = self.ui.doc_settings:readSetting("booknuggets_type")
    if picked then return picked end
    if self.guess then return self.guess end
    self.guess = "selfhelp"
    if self:canReadText() then
        local ok, res = pcall(function()
            local doc = self.ui.document
            local count = doc:getPageCount()
            local from = math.max(1, math.floor(count * 0.2))
            local to = math.min(count, from + 40)
            local text = doc:getTextFromXPointers(doc:getPageXPointer(from), doc:getPageXPointer(to))
            return Extractor.guessType(text, (self.ui.doc_props or {}).keywords)
        end)
        if ok then self.guess = res else logger.warn("BookNuggets: could not guess type", res) end
    end
    return self.guess
end

function BookNuggets:getTypeMenu()
    local items = {{
        text_func = function()
            local auto = not self.ui.doc_settings:readSetting("booknuggets_type")
            return auto and T(_("Automatic (now: %1)"), self:typeName(self:getType())) or _("Automatic")
        end,
        checked_func = function() return not self.ui.doc_settings:readSetting("booknuggets_type") end,
        radio = true,
        callback = function() self.ui.doc_settings:delSetting("booknuggets_type") self.cache = {} end,
    }}
    for _i, t in ipairs(TYPES) do
        table.insert(items, {
            text = t[2],
            checked_func = function() return self.ui.doc_settings:readSetting("booknuggets_type") == t[1] end,
            radio = true,
            callback = function() self:setType(t[1]) end,
        })
    end
    return items
end

function BookNuggets:addToMainMenu(menu_items)
    menu_items.booknuggets = {
        text = _("Book Nuggets"),
        sorting_hint = "tools",
        sub_item_table_func = function()
            local items = {}
            if self.return_xp then
                table.insert(items, { text = _("Back to where I was reading"), callback = function() self:goBack() end, separator = true })
            end
            for _i, a in ipairs(self:getActions()) do table.insert(items, { text = a[1], callback = a[2] }) end
            items[#items].separator = true
            table.insert(items, {
                text_func = function() return T(_("Type of book: %1"), self:typeName(self:getType())) end,
                sub_item_table_func = function() return self:getTypeMenu() end,
            })
            local function toggle(text, key)
                table.insert(items, {
                    text = text,
                    checked_func = function() return self.settings[key] end,
                    callback = function() self.settings[key] = not self.settings[key] end,
                })
            end
            toggle(_("Hold bottom right corner to open"), "corner")
            toggle(_("Pop up when I finish a chapter"), "chapter_popup")
            toggle(_("Look up books when Wi-Fi is on"), "auto_lookup")
            items[#items].separator = true
            table.insert(items, {
                text_func = function() return T(_("Check for updates (you have %1)"), Update.installedVersion(self.path)) end,
                callback = function() self:checkForUpdate() end,
            })
            return items
        end,
    }
end

function BookNuggets:onShowBookNuggets()
    local dialog
    local buttons = {}
    local function row(text, func)
        table.insert(buttons, {{ text = text, callback = function() UIManager:close(dialog) func() end }})
    end
    if self.return_xp then row(_("Back to where I was reading"), function() self:goBack() end) end
    for _i, a in ipairs(self:getActions()) do row(a[1], a[2]) end
    row(T(_("Type of book: %1"), self:typeName(self:getType())), function() self:chooseType() end)
    if self.return_xp then
        row(_("Stay on this page"), function() self.return_xp = nil end)
    else
        row(_("Back to my page"), function() end)
    end
    dialog = ButtonDialog:new{ title = _("Book Nuggets"), title_align = "center", buttons = buttons }
    UIManager:show(dialog)
    return true
end

function BookNuggets:chooseType()
    local dialog
    local buttons = {}
    for _i, t in ipairs(TYPES) do
        table.insert(buttons, {{
            text = t[2] .. (t[1] == self:getType() and "  \226\156\147" or ""),
            callback = function() UIManager:close(dialog) self:setType(t[1]) self:onShowBookNuggets() end,
        }})
    end
    dialog = ButtonDialog:new{ title = _("What type of book is this?"), title_align = "center", buttons = buttons }
    UIManager:show(dialog)
end

function BookNuggets:checkForUpdate()
    NetworkMgr:runWhenOnline(function()
        self:withWait(_("Checking for a new version…"), function()
            local mine = Update.installedVersion(self.path)
            local info = Update.check()
            if not info then
                UIManager:show(InfoMessage:new{ text = _("I couldn't reach the Book Nuggets page. Check your Wi-Fi and try again.") })
            elseif not Update.isNewer(info.version, mine) then
                UIManager:show(InfoMessage:new{ text = T(_("You have the newest version (%1)."), mine) })
            else
                local text = T(_("Version %1 is ready. You have %2."), info.version, mine)
                if #info.notes > 0 then
                    text = text .. "\n\n" .. _("What's new:") .. "\n" .. BULLET .. table.concat(info.notes, "\n" .. BULLET)
                end
                UIManager:show(ConfirmBox:new{
                    text = text,
                    ok_text = _("Update"),
                    cancel_text = _("Not now"),
                    ok_callback = function() self:installUpdate(info) end,
                })
            end
        end)
    end)
end

function BookNuggets:installUpdate(info)
    self:withWait(_("Updating Book Nuggets…"), function()
        local ok, why = Update.install(info, self.path)
        if ok then
            UIManager:askForRestart(T(_("Book Nuggets %1 is installed. Restart KOReader to use it."), info.version))
        else
            UIManager:show(InfoMessage:new{
                text = why == "write" and _("I couldn't save the update on this device. Check that there's free space, then try again.")
                    or _("The update didn't download completely, so nothing was changed. Please try again in a few minutes."),
            })
        end
    end)
end

--- Holding the bottom right corner opens the menu, unless that corner already does something else.
function BookNuggets:setupCorner()
    self.ui:registerTouchZones({{
        id = "booknuggets_corner",
        ges = "hold",
        screen_zone = { ratio_x = 7/8, ratio_y = 7/8, ratio_w = 1/8, ratio_h = 1/8 },
        overrides = { "readerhighlight_hold", "hold_bottom_right_corner", "readerfooter_hold" },
        handler = function()
            local g = self.ui.gestures and self.ui.gestures.gestures
            if not self.settings.corner or (g and g.hold_bottom_right_corner) then return false end
            return self:onShowBookNuggets()
        end,
    }})
end

local function charCount(str)
    local _s, n = str:gsub("[^\128-\191]", "")
    return n
end

--- A window floating over the page. The page underneath never moves; tap outside it to close.
-- points: { { text, chapter }, ... } in the order they appear; these can be tapped to open them in the book.
function BookNuggets:popup(title, text, points, hint)
    local viewer
    local ranges
    if points and #points > 0 then
        text = (hint or _("Tap any point to read it in the book.")) .. "\n\n" .. text
        -- Positions are counted without the bold marks, which take no space on screen.
        local plain = unbold(text)
        ranges = {}
        local at, chars = 1, 0
        for _i, p in ipairs(points) do
            local mark = p.head and "\n" or BULLET
            local from, to = plain:find(mark .. p.text .. (p.head and "\n" or ""), at, true)
            if from then
                local first = chars + charCount(plain:sub(at, from - 1)) + 1
                local last = first + charCount(plain:sub(from, to)) - 1
                table.insert(ranges, { first, last, p })
                at, chars = to + 1, last
                if p.head then at, chars = to, last - 1 end
            end
        end
        -- Links stand out in bold.
        local names = {}
        for _i, p in ipairs(points) do
            for _j, l in ipairs(p.links or {}) do names["[" .. l.text .. "]"] = true end
        end
        if next(names) then
            text = text:gsub("[^\n]+", function(line)
                if line:sub(1, #BOLD) == BOLD then return end
                return (line:gsub("%[[^%[%]]+%]", function(word) return names[word] and bold(word) end))
            end)
        end
    end
    if text:find(BOLD, 1, true) then text = TextBoxWidget.PTF_HEADER .. text end
    viewer = NuggetViewer:new{
        title = title,
        title_multilines = true,
        text = text,
        text_type = "lookup",
        width = math.floor(Screen:getWidth() * 0.92),
        height = math.floor(Screen:getHeight() * 0.8),
        points = ranges,
        on_point = function(point) self:askToOpen(point, viewer) end,
    }
    UIManager:show(viewer)
end

function BookNuggets:askToOpen(point, viewer)
    local dialog
    local preview = point.text:gsub("\n.*", "")
    if #preview > 160 then preview = preview:sub(1, 150):gsub("%s+%S*$", "") .. "..." end
    local buttons = {}
    local seen = {}
    for _i, link in ipairs(point.links or {}) do
        local label = not seen[link.href] and self:linkLabel(link)
        if label then
            seen[link.href] = true
            table.insert(buttons, {{ text = label, callback = function()
                UIManager:close(dialog)
                self:followLink(link, viewer)
            end }})
        end
    end
    table.insert(buttons, {{ text = _("Read this part in the book"), callback = function()
        UIManager:close(dialog)
        self:openInBook(point, viewer)
    end }})
    table.insert(buttons, {{ text = _("Cancel"), callback = function() UIManager:close(dialog) end }})
    dialog = ButtonDialog:new{ title = preview, buttons = buttons }
    UIManager:show(dialog)
end

--- "[here] > Rule 1: Protect the first hour", or nil when the link is broken.
function BookNuggets:linkLabel(link)
    local doc = self.ui.document
    local arrow = "[" .. link.text .. "] \226\134\146 "
    if link.href:find("^https?://") then return arrow .. link.href:match("^https?://([^/]+)") end
    if not doc:isXPointerInDocument(link.href) then return end
    local ok, text = pcall(doc.getTextFromXPointer, doc, link.href)
    text = ok and text and util.trim(Extractor.normalize(text):gsub("%s+", " ")) or ""
    if text == "" or #text > 70 then
        local page = doc:getPageFromXPointer(link.href)
        text = self.ui.toc:getTocTitleByPage(page)
        text = (text and text ~= "" and text .. ", " or "") .. T(_("page %1"), page)
    end
    return arrow .. text
end

function BookNuggets:followLink(link, viewer)
    if link.href:find("^https?://") then
        -- KOReader's own window for web links (copy, QR code and so on).
        self.ui.link:onGotoLink({ xpointer = link.href })
        return
    end
    self:jumpTo(link.href, link.href, _("Here it is."), viewer)
end

--- Finds where a point sits in the book. Quotes and dashes may differ, so it searches for plain runs of words.
function BookNuggets:findPoint(point)
    local doc, c = self.ui.document, point.chapter
    local runs = {}
    for line in point.text:gmatch("[^\n]+") do
        for run in line:gmatch("[%w\195-\197\128-\191, ]+") do
            local list = {}
            for w in run:gmatch("%S+") do table.insert(list, w) end
            for from = 1, #list, 6 do
                local part = table.concat(list, " ", from, math.min(#list, from + 6)):gsub("[, ]+$", ""):gsub("^[, ]+", "")
                if #part >= 8 then table.insert(runs, { part, #runs }) end
            end
        end
    end
    table.sort(runs, function(a, b)
        local la, lb = math.min(#a[1], 24), math.min(#b[1], 24)
        return la > lb or (la == lb and a[2] < b[2])
    end)
    for i = 1, math.min(#runs, 6) do
        local ok, hits = pcall(doc.findAllText, doc, runs[i][1], true, 0, 50, false)
        for _j, hit in ipairs(ok and hits or {}) do
            local after_start = doc:compareXPointers(c.xp, hit.start)
            local before_end = not c.end_xp or doc:compareXPointers(hit.start, c.end_xp) == 1
            if after_start and after_start >= 0 and before_end then return hit.start end
        end
    end
end

function BookNuggets:openInBook(point, viewer)
    local xp = self:findPoint(point)
    if not xp and point.stay then
        UIManager:show(InfoMessage:new{ text = _("Sorry, I couldn't find that exact line in the book.") })
        return
    end
    self:jumpTo(xp or point.chapter.xp, xp,
        xp and _("Here it is.") or _("I couldn't find the exact line, so this is the start of its chapter."), viewer)
end

function BookNuggets:jumpTo(xp, marker_xp, message, viewer)
    if viewer then UIManager:close(viewer) end
    if self.chapter_menu then
        UIManager:close(self.chapter_menu)
        self.chapter_menu = nil
    end
    -- Keep the first spot, even after hopping between several points.
    if not self.return_xp then self.return_xp = self.ui.document:getXPointer() end
    self.ui.link:addCurrentLocationToStack()
    self.ui:handleEvent(Event:new("GotoXPointer", xp, marker_xp))
    UIManager:show(InfoMessage:new{
        text = message .. "\n\n" .. (self.settings.corner and _("To go back, hold the bottom right corner and tap \"Back to where I was reading\".")
            or _("To go back, open Book Nuggets and tap \"Back to where I was reading\".")),
        timeout = 6,
    })
end

function BookNuggets:goBack()
    local xp = self.return_xp
    self.return_xp = nil
    if xp then self.ui:handleEvent(Event:new("GotoXPointer", xp)) end
end

-- Chapters ------------------------------------------------------------------

function BookNuggets:canReadText()
    return self.ui.rolling ~= nil and self.ui.document.getTextFromXPointers ~= nil
end

function BookNuggets:refuseIfNoText()
    if self:canReadText() then return false end
    UIManager:show(InfoMessage:new{
        text = _("I can only pull nuggets from EPUB style books, not PDFs.\n\n\"About this book and author\" still works."),
    })
    return true
end

--- Table of contents entries as { title, xp, page, last_page, skip }.
-- Not cached, because page numbers move when the font size changes.
function BookNuggets:getChapters()
    local story = self:getType() == "story"
    self.ui.toc:fillToc()
    local toc = self.ui.toc.toc or {}
    local doc = self.ui.document
    local count = doc:getPageCount()
    local chapters = {}
    for _i, item in ipairs(toc) do
        if (item.depth or 1) <= 2 and item.xpointer then
            table.insert(chapters, {
                title = util.trim((item.title or ""):gsub("%s+", " ")),
                xp = item.xpointer, page = item.page, depth = item.depth or 1,
            })
        end
    end
    -- Many books list every small section at level 2; go by level 1 unless those are just "Part One" dividers.
    local tops = 0
    for _i, c in ipairs(chapters) do
        if c.depth == 1 and not isSkipped(c.title) then tops = tops + 1 end
    end
    if tops >= 6 and #chapters > tops then
        local only = {}
        for _i, c in ipairs(chapters) do if c.depth == 1 then table.insert(only, c) end end
        chapters = only
    else
        -- "Part One" on the same page as its first chapter adds nothing.
        for i = #chapters - 1, 1, -1 do
            if chapters[i + 1].depth > chapters[i].depth and chapters[i + 1].page == chapters[i].page then
                table.remove(chapters, i)
            end
        end
    end
    if #chapters < 2 then
        chapters = {}
        local step = 20
        for p = 1, count, step do
            table.insert(chapters, {
                title = _("Pages") .. " " .. p .. "-" .. math.min(p + step - 1, count),
                xp = doc:getPageXPointer(p), page = p,
            })
        end
    end
    for i, c in ipairs(chapters) do
        local nxt = chapters[i + 1]
        c.end_xp = nxt and nxt.xp
        c.last_page = nxt and math.max(c.page, nxt.page - 1) or count
        if c.title == "" then c.title = _("Untitled") end
        c.skip = isSkipped(c.title, story)
    end
    return chapters
end

function BookNuggets:chapterIndexAt(chapters, page)
    local found
    for i, c in ipairs(chapters) do
        if c.page > page then break end
        found = i
    end
    return found
end

function BookNuggets:getChapterText(chapter)
    local doc = self.ui.document
    local end_xp = chapter.end_xp
    if not end_xp then
        -- Last chapter: read page by page, since there is no next chapter to stop at.
        end_xp = doc:getPageXPointer(doc:getPageCount())
        local text = chapter.page < doc:getPageCount() and doc:getTextFromXPointers(chapter.xp, end_xp) or ""
        local tail = doc:getTextFromXPointer(end_xp)
        return (text or "") .. "\n" .. (tail or "")
    end
    return doc:getTextFromXPointers(chapter.xp, end_xp)
end

function BookNuggets:getChapterHTML(chapter)
    local doc = self.ui.document
    if not doc.getHTMLFromXPointers then return end
    local ok, html = pcall(doc.getHTMLFromXPointers, doc, chapter.xp,
        chapter.end_xp or doc:getPageXPointer(doc:getPageCount()), 0)
    return ok and type(html) == "string" and html or nil
end

function BookNuggets:getNuggets(chapter)
    if self.cache[chapter.xp] then return self.cache[chapter.xp] end
    local ok, res = pcall(function()
        local text = self:getChapterText(chapter)
        local html = self:getChapterHTML(chapter)
        local found = Extractor.extract(text, { html = html })
        if self:getType() == "facts" then
            found.terms, found.dates = Extractor.facts(text)
            found.actions = {}
        end
        -- "read more here" should lead somewhere.
        found.links = {}
        local links = Extractor.links(html)
        for _i, kind in ipairs(#links > 0 and { "summary", "ideas", "heads", "terms", "dates", "actions", "questions" } or {}) do
            for i, point in ipairs(found[kind] or {}) do
                local marked, has = Extractor.markLinks(point, links)
                if #has > 0 then
                    found[kind][i] = marked
                    found.links[marked] = has
                end
            end
        end
        return found
    end)
    if not ok then
        logger.warn("BookNuggets: could not read chapter", chapter.title, res)
        res = { summary = {}, ideas = {}, heads = {}, actions = {}, questions = {} }
    end
    res.empty = #res.summary + #res.ideas + #res.actions + #res.questions
        + #(res.terms or {}) + #(res.dates or {}) == 0
    self.cache[chapter.xp] = res
    return res
end

local function section(out, title, items, keep_case)
    if #items == 0 then return end
    table.insert(out, bold(keep_case and title or title:upper()))
    for _i, item in ipairs(items) do table.insert(out, BULLET .. item) end
    table.insert(out, "")
end

--- The key points in print order: { text, head = true } for the book's own section headings, { text } for points.
local function ideaRows(n)
    local kinds, seen, rows = 0, {}, {}
    for _i, h in ipairs(n.heads or {}) do
        if h ~= "" and not seen[h] then seen[h] = true kinds = kinds + 1 end
    end
    local last
    for i, idea in ipairs(n.ideas) do
        local h = kinds >= 2 and n.heads[i] or ""
        if h ~= last and h ~= "" then table.insert(rows, { text = h, head = true, first = last == nil }) end
        last = h
        -- "Rule 1: ..." is about to be printed as the next heading; don't say it twice.
        if kinds < 2 or n.heads[i + 1] ~= idea then table.insert(rows, { text = idea }) end
    end
    return rows
end

local function keyPoints(out, title, n)
    if #n.ideas == 0 then return end
    table.insert(out, bold(title:upper()))
    for _i, row in ipairs(ideaRows(n)) do
        if row.head then
            if not row.first then table.insert(out, "") end
            table.insert(out, bold(row.text))
        else
            table.insert(out, BULLET .. row.text)
        end
    end
    table.insert(out, "")
end

--- The points of one chapter in the order nuggetText() prints them.
local function pointsOf(n, chapter, kinds)
    local out = {}
    for _i, kind in ipairs(kinds or { "summary", "ideas", "terms", "dates", "actions", "questions" }) do
        local rows = n[kind] or {}
        if kind == "ideas" then rows = ideaRows(n) end
        for _j, row in ipairs(rows) do
            local text = type(row) == "table" and row.text or row
            table.insert(out, {
                text = text, chapter = chapter, links = n.links and n.links[text],
                head = type(row) == "table" and row.head or nil,
            })
        end
    end
    return out
end

function BookNuggets:nuggetText(n, points_only)
    local out = {}
    section(out, _("The author's own recap"), n.summary)
    keyPoints(out, _("Key points"), n)
    section(out, _("Words explained"), n.terms or {})
    section(out, _("Dates"), n.dates or {})
    if not points_only then
        section(out, _("Action steps"), n.actions)
        section(out, _("Ask yourself"), n.questions)
    end
    return util.trim(table.concat(out, "\n"))
end

function BookNuggets:showChapter(chapter, quiet)
    local n = self:getNuggets(chapter)
    if n.empty then
        if not quiet then
            UIManager:show(InfoMessage:new{ text = _("I didn't find any nuggets in this chapter.") .. "\n\n" .. chapter.title })
        end
        return
    end
    self:popup(chapter.title, self:nuggetText(n), pointsOf(n, chapter))
end

function BookNuggets:showCurrentChapter()
    if self:refuseIfNoText() then return end
    local chapters = self:getChapters()
    local idx = self:chapterIndexAt(chapters, self.ui:getCurrentPage()) or 1
    self:showChapter(chapters[idx])
end

function BookNuggets:showChapterList()
    if self:refuseIfNoText() then return end
    local chapters = self:getChapters()
    local current = self:chapterIndexAt(chapters, self.ui:getCurrentPage())
    local items, current_item = {}, nil
    for i, c in ipairs(chapters) do
        if not c.skip then
            table.insert(items, {
                text = c.title, mandatory = c.page, bold = i == current,
                callback = function() self:showChapter(c) end,
            })
            if i == current then current_item = #items end
        end
    end
    local menu
    menu = Menu:new{
        title = _("Tap a chapter for its nuggets"),
        item_table = items,
        is_borderless = true,
        is_popout = false,
        covers_fullscreen = true,
        title_bar_fm_style = true,
        onMenuSelect = function(_menu, item) item.callback() return true end,
        close_callback = function()
            UIManager:close(menu)
            self.chapter_menu = nil
        end,
    }
    self.chapter_menu = menu
    if current_item then menu:switchItemTable(nil, items, current_item) end
    UIManager:show(menu)
end

function BookNuggets:showWholeBook(kind)
    if self:refuseIfNoText() then return end
    local wait = InfoMessage:new{ text = _("Reading the whole book for you…") }
    UIManager:show(wait)
    UIManager:forceRePaint()
    UIManager:nextTick(function()
        local out, points = {}, {}
        for _i, c in ipairs(self:getChapters()) do
            if not c.skip then
                local n = self:getNuggets(c)
                util.arrayAppend(points, pointsOf(n, c, kind == "actions" and { "actions" }
                    or { "summary", "ideas", "terms", "dates" }))
                if kind == "actions" then
                    section(out, c.title, n.actions, true)
                elseif #n.summary + #n.ideas + #(n.terms or {}) + #(n.dates or {}) > 0 then
                    table.insert(out, bold(c.title))
                    table.insert(out, self:nuggetText(n, true))
                    table.insert(out, "")
                end
            end
        end
        UIManager:close(wait)
        local text = util.trim(table.concat(out, "\n"))
        self:popup(kind == "actions" and _("All action steps") or _("Key points from the whole book"),
            text ~= "" and text or _("I didn't find any in this book."), points)
    end)
end

-- Stories: everything here stops at the page being read, so nothing is spoiled ----

--- Text from the first real chapter up to the top of the current page.
function BookNuggets:getTextSoFar(end_xp)
    local doc = self.ui.document
    local chapters = self:getChapters()
    local start = 1
    while chapters[start + 1] and chapters[start].skip do start = start + 1 end
    end_xp = end_xp or doc:getXPointer()
    if doc:compareXPointers(chapters[start].xp, end_xp) ~= 1 then return "" end
    return doc:getTextFromXPointers(chapters[start].xp, end_xp) or ""
end

--- Runs a slow job behind a "please wait" note.
function BookNuggets:withWait(text, job)
    local wait = InfoMessage:new{ text = text }
    UIManager:show(wait)
    UIManager:forceRePaint()
    UIManager:nextTick(function()
        local ok, err = pcall(job)
        UIManager:close(wait)
        if not ok then
            logger.warn("BookNuggets:", err)
            UIManager:show(InfoMessage:new{ text = _("Sorry, something went wrong reading this book.") })
        end
    end)
end

function BookNuggets:showNames(kind)
    if self:refuseIfNoText() then return end
    self:withWait(_("Looking back through what you've read…"), function()
        local list = Names.extract(self:getTextSoFar())[kind]
        self.read_range = { xp = self.ui.document:getPageXPointer(1), end_xp = self.ui.document:getXPointer() }
        if #list == 0 then
            UIManager:show(InfoMessage:new{ text = _("Nobody and nowhere to show yet. Read a little more and try again.") })
            return
        end
        local items = {}
        for i = 1, math.min(#list, 80) do
            local n = list[i]
            table.insert(items, { text = n.name, mandatory = n.count .. "\195\151", callback = function() self:showName(n) end })
        end
        local menu
        menu = Menu:new{
            title = kind == "people" and _("Who's who so far") or _("Places so far"),
            subtitle = _("Only from the pages you've read"),
            item_table = items,
            is_borderless = true,
            is_popout = false,
            covers_fullscreen = true,
            title_bar_fm_style = true,
            onMenuSelect = function(_menu, item) item.callback() return true end,
            close_callback = function()
                UIManager:close(menu)
                self.chapter_menu = nil
            end,
        }
        self.chapter_menu = menu
        UIManager:show(menu)
    end)
end

function BookNuggets:showName(n)
    local out = { T(_("Mentioned %1 times so far"), n.count), "" }
    section(out, _("First time you saw this name"), { n.first })
    if n.last ~= n.first then section(out, _("Most recent"), { n.last }) end
    if n.with and #n.with > 0 then section(out, _("Often seen with"), n.with) end
    -- Both spots are on pages already read, so opening them can't spoil anything.
    local range = self.read_range
    local points = range and { { text = n.first, chapter = range, stay = true } } or {}
    if range and n.last ~= n.first then table.insert(points, { text = n.last, chapter = range, stay = true }) end
    self:popup(n.name, util.trim(table.concat(out, "\n")), points, _("Tap a line from the book to go to it."))
end

--- Who appears between two spots, split into new faces and people already met.
function BookNuggets:whoIsIn(from_xp, to_xp)
    local doc = self.ui.document
    local before = self:getTextSoFar(from_xp)
    local part = doc:getTextFromXPointers(from_xp, to_xp) or ""
    local flat = Extractor.normalize(part)
    local mark = #(Extractor.normalize(before):gsub("\226\128[\147\148]", " - "))
    local new, known = {}, {}
    for _i, p in ipairs(Names.extract(before .. "\n" .. part).people) do
        local short = p.name:match('%("(.-)"%)') or p.name
        local plain = short:gsub("^%a+%.? ", function(t) return t:find("%.") and "" or t end)
        if flat:find(plain, 1, true) then
            table.insert(p.first_pos >= mark and new or known, p.name)
        end
    end
    return new, known, part
end

local function lastLines(text, max)
    local sents = {}
    for line in Extractor.normalize(text):gmatch("[^\n]+") do
        for _i, s in ipairs(Extractor.sentences(line)) do table.insert(sents, s) end
    end
    local out, size = {}, 0
    for i = #sents, 1, -1 do
        size = size + #sents[i]
        if size > max and #out > 0 then break end
        table.insert(out, 1, sents[i])
    end
    return table.concat(out, " ")
end

local function firstN(list, n)
    local out = {}
    for i = 1, math.min(n, #list) do out[i] = list[i] end
    return out
end

function BookNuggets:storyText(from_xp, to_xp, end_title)
    local new, known, part = self:whoIsIn(from_xp, to_xp)
    local out = {}
    section(out, _("New faces"), firstN(new, 10))
    section(out, #new > 0 and _("Also here") or _("Who was here"), firstN(known, 10))
    local tail = lastLines(part, 500)
    if tail ~= "" then
        table.insert(out, bold(end_title:upper()))
        table.insert(out, tail)
    end
    return util.trim(table.concat(out, "\n"))
end

function BookNuggets:showCatchUp()
    if self:refuseIfNoText() then return end
    self:withWait(_("Looking back through what you've read…"), function()
        local doc = self.ui.document
        local chapters = self:getChapters()
        local page = self.ui:getCurrentPage()
        local idx = self:chapterIndexAt(chapters, page) or 1
        local c, here = chapters[idx], doc:getXPointer()
        local out = {}
        local prev = chapters[idx - 1]
        if prev and not prev.skip then
            table.insert(out, bold(T(_("Last chapter: %1"), prev.title)))
            table.insert(out, self:storyText(prev.xp, c.xp, _("How it ended")))
            table.insert(out, "")
        end
        if page > c.page and doc:compareXPointers(c.xp, here) == 1 then
            table.insert(out, bold(T(_("This chapter: %1"), c.title)))
            table.insert(out, self:storyText(c.xp, here, _("Right before this page")))
        end
        local text = util.trim(table.concat(out, "\n"))
        self:popup(_("Catch me up"), text ~= "" and text or _("You're at the very start, so there's nothing to catch up on yet."))
    end)
end

-- Pop-up at the end of a chapter ---------------------------------------------

function BookNuggets:onPageUpdate(page)
    if not page or page == self.last_page then return end
    local prev = self.last_page
    self.last_page = page
    if not self.settings.chapter_popup or not self:canReadText() then return end
    -- Only ordinary page turns count, not jumps.
    if not prev or page ~= prev + 1 then
        self.turns = 0
        return
    end
    self.turns = (self.turns or 0) + 1
    local chapters = self:getChapters()
    local before, now = self:chapterIndexAt(chapters, prev), self:chapterIndexAt(chapters, page)
    if not before or before == now then return end
    local c = chapters[before]
    local needed = math.min(3, c.last_page - c.page)
    local turns = self.turns
    self.turns = 0
    if c.skip or c.last_page == c.page or turns < needed then return end
    local shown = self.ui.doc_settings:readSetting("booknuggets_shown", {})
    if shown[c.xp] then return end
    shown[c.xp] = true
    UIManager:nextTick(function()
        if not self.ui.document then return end
        if self:getType() == "story" then
            local ok, text = pcall(self.storyText, self, c.xp, c.end_xp, _("How it ended"))
            if ok and text ~= "" then self:popup(c.title, text) end
        else
            self:showChapter(c, true)
        end
    end)
end

function BookNuggets:onPosUpdate(_pos, page)
    self:onPageUpdate(page)
end

-- About the book and author ---------------------------------------------------

function BookNuggets:bookQuery()
    local saved = self.ui.doc_settings:readSetting("booknuggets_search")
    if saved then return saved.title, saved.author end
    local props = self.ui.doc_props or {}
    local title = props.title or props.display_title
    if not title or title == "" then return end
    return title, Lookup.firstAuthor(props.authors)
end

function BookNuggets:getSavedInfo()
    local info = self.ui.doc_settings:readSetting("booknuggets_info")
    -- Before check 2, a book with a similar title by someone else could be saved.
    return info and info.status and info.check == 2 and info or nil
end

function BookNuggets:lookUp(callback)
    if self.cancel_lookup then
        if not callback then return end
        self.cancel_lookup()
    end
    local title, author = self:bookQuery()
    if not title then
        if callback then callback({ status = "notfound" }) end
        return
    end
    local lang = (self.ui.doc_props or {}).language
    self.cancel_lookup = Lookup.fetchAsync(title, author, lang, self:getType() == "story", function(info)
        self.cancel_lookup = nil
        if info.status ~= "offline" and self.ui.doc_settings then
            self.ui.doc_settings:saveSetting("booknuggets_info", info)
        end
        if callback then callback(info) end
    end)
end

--- Quietly looks the book up once, only if Wi-Fi is already on.
function BookNuggets:autoLookUp()
    if self.settings.auto_lookup and not self:getSavedInfo() and NetworkMgr:isConnected() then
        self:lookUp()
    end
end

function BookNuggets:onNetworkConnected()
    if not self.auto_task then return end
    UIManager:unschedule(self.auto_task)
    UIManager:scheduleIn(5, self.auto_task)
end

function BookNuggets:onCloseDocument()
    if self.auto_task then UIManager:unschedule(self.auto_task) end
    self.auto_task = nil
    if self.cancel_lookup then self.cancel_lookup() end
    self.cancel_lookup = nil
end

function BookNuggets:showBookCard()
    local info = self:getSavedInfo()
    if info then return self:showInfo(info) end
    NetworkMgr:runWhenOnline(function() self:lookUpAndShow() end)
end

function BookNuggets:lookUpAndShow()
    local wait = InfoMessage:new{ text = _("Looking up this book…"), dismissable = true }
    UIManager:show(wait)
    self:lookUp(function(info)
        UIManager:close(wait)
        if info.status == "offline" then
            UIManager:show(InfoMessage:new{ text = _("I couldn't reach Open Library. Check your Wi-Fi and try again.") })
        else
            self:showInfo(info)
        end
    end)
end

function BookNuggets:infoText(info)
    local out = {}
    local function add(title, body)
        if body and body ~= "" then
            table.insert(out, bold(title:upper()))
            table.insert(out, body)
            table.insert(out, "")
        end
    end
    local facts = {}
    if info.author then table.insert(facts, _("By") .. " " .. info.author) end
    if info.year then table.insert(facts, _("First published") .. " " .. info.year) end
    if info.rating and (info.ratings_count or 0) > 0 then
        table.insert(facts, string.format("%.1f / 5 (%d %s)", info.rating, info.ratings_count, _("ratings on Open Library")))
    end
    if info.pages then table.insert(facts, info.pages .. " " .. _("pages in print")) end
    if #facts > 0 then
        table.insert(out, table.concat(facts, "\n"))
        table.insert(out, "")
    end
    add(_("What it's about"), info.about)
    add(_("About the author"), info.author_bio)
    if info.topics and #info.topics > 0 then add(_("Topics"), table.concat(info.topics, ", ")) end
    if info.more and #info.more > 0 then
        local more = {}
        for _i, b in ipairs(info.more) do
            table.insert(more, BULLET .. b.title .. (b.year and " (" .. b.year .. ")" or ""))
        end
        add(_("More by this author"), table.concat(more, "\n"))
    end
    return util.trim(table.concat(out, "\n"))
end

function BookNuggets:showInfo(info)
    local text
    if info.status == "notfound" then
        text = _("I couldn't find this book online. The title saved inside the file may be messy.\n\nTap \"Wrong book?\" to type the title yourself.")
    else
        text = self:infoText(info)
    end
    local viewer
    if text:find(BOLD, 1, true) then text = TextBoxWidget.PTF_HEADER .. text end
    viewer = TextViewer:new{
        title = info.title or _("About this book"),
        title_multilines = true,
        text = text,
        text_type = "lookup",
        width = math.floor(Screen:getWidth() * 0.92),
        height = math.floor(Screen:getHeight() * 0.8),
        buttons_table = {{
            { text = _("Wrong book?"), callback = function() UIManager:close(viewer) self:editSearch() end },
            { text = _("Close"), callback = function() UIManager:close(viewer) end },
        }},
    }
    UIManager:show(viewer)
end

function BookNuggets:editSearch()
    local title = self:bookQuery()
    local dialog
    dialog = InputDialog:new{
        title = _("What's the book called?"),
        input = title or "",
        input_hint = _("Title"),
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            {
                text = _("Look up"), is_enter_default = true,
                callback = function()
                    local typed = util.trim(dialog:getInputText())
                    UIManager:close(dialog)
                    if typed == "" then return end
                    local _t, author = self:bookQuery()
                    self.ui.doc_settings:saveSetting("booknuggets_search", { title = typed, author = author })
                    self.ui.doc_settings:delSetting("booknuggets_info")
                    NetworkMgr:runWhenOnline(function() self:lookUpAndShow() end)
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

return BookNuggets
