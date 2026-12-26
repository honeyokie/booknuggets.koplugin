--[[--
Finds the people and places in a stretch of text by how their names are used. No network, no AI.
Pure Lua: Names.extract(text) returns { people = {...}, places = {...} }, most mentioned first.
Each entry: { name, count, first_pos, first, last, with = { names } }.

Book Nuggets for KOReader
@author honeyokie (https://github.com/honeyokie)
--]]--

local Extractor = require("booknuggets_extractor")

local Names = {}

local function set(str)
    local t = {}
    for w in str:gmatch("%S+") do t[w] = true end
    return t
end

local TITLES = set[[Mr Mrs Ms Miss Dr Sir Lady Lord King Queen Prince Princess Captain Colonel General Professor Aunt Uncle
Father Mother Brother Sister Master Madame Madam Duke Duchess Count Countess Baron Emperor Empress Saint St Major Sergeant
Señor Señora Señorita Don Doña Rey Reina]]

local NEVER = set[[
I I'm I'll I've I'd O Oh Ah Yes No Not The A An And But Or So If It He She They We You His Her Their My Our Your This That
These Those There Then When Where What Who Why How Which Now Here Well Monday Tuesday Wednesday Thursday Friday Saturday
Sunday January February March April May June July August September October November December Christmas Easter Chapter Book
Part Volume God Lord Heaven Hell English French German Latin Greek Spanish American British Italian Russian European
Mr Mrs Ms Miss Dr Sir Lady Madam Madame Earth Sun Moon North South East West Majesty Highness Honour Honor Lordship Ladyship Internet TV OK Okay
El La Los Las Un Una Y Pero Dios Lunes Martes Miércoles Jueves Viernes Sábado Domingo
]]

local SPEECH = set[[said says asked asks replied cried whispered shouted answered muttered murmured laughed smiled nodded
sighed added continued called exclaimed told thought felt knew looked turned stood sat walked went came took saw heard
wondered shook grinned frowned shrugged stared gasped growled hissed yelled began wanted
dijo preguntó respondió gritó susurró pensó miró contestó]]
local PERSON_NEXT = set[[who whose had was is would could did has will]]
local PLACE_PREV = set[[in near into through across throughout within outside leaving reached reach entered toward towards
from en hacia desde]]
local PLACE_WORDS = set[[City Town Village Castle Forest River Mountain Mountains Hill Hills Lake Sea Island Isle Valley
Kingdom Street Road House Hall Park Tower Palace Inn Bridge Land Woods Wood Desert Bay Harbor Harbour Empire Realm
Ciudad Castillo Bosque Río Montaña Isla Reino]]

local function isCap(w)
    if w:find("^%u") then return true end
    local b1, b2 = w:byte(1, 2)
    return b1 == 195 and b2 and b2 >= 128 and b2 <= 158
end

local function strip(w) return (w:gsub("'s$", ""):gsub("'$", ""):gsub("^'", "")) end

--- Yields tokens of a line as { w, s, e, start = begins a sentence, gap = text before it }.
local function tokens(line)
    local out, prev_e = {}, 0
    for s, w, e in line:gmatch("()([%a\128-\255][%w\128-\255'%-]*)()") do
        local gap = line:sub(prev_e + 1, s - 1)
        local prev = out[#out]
        local start = not prev or (gap:find('[%.!%?:"%[%(]') ~= nil and not (TITLES[prev.raw] and gap:find("^%. ?$"))
            or gap:find("[%-]") ~= nil)
        out[#out + 1] = { raw = w, w = strip(w), s = s, e = e - 1, start = start and true or false, gap = gap }
        prev_e = e - 1
    end
    return out
end

local function sentenceAt(line, pos)
    local at = 1
    for _, s in ipairs(Extractor.sentences(line)) do
        local from, to = line:find(s, at, true)
        if from then
            if pos <= to then return s end
            at = to + 1
        end
    end
    return line
end

local function shorten(s)
    if #s <= 260 then return s end
    return (s:sub(1, 250):gsub("%s+%S*$", "")) .. "..."
end

function Names.extract(text)
    text = Extractor.normalize(text or ""):gsub("\226\128[\147\148]", " - ")
    local lines, offset = {}, 0
    local lower, mid = {}, {}
    for line in text:gmatch("[^\n]+") do
        local toks = tokens(line)
        lines[#lines + 1] = { text = line, toks = toks, offset = offset }
        offset = offset + #line + 1
        -- Headings are all capitals or Title Case; don't learn from them.
        local caps = 0
        for _, t in ipairs(toks) do if isCap(t.w) then caps = caps + 1 end end
        lines[#lines].heading = #toks > 1 and #toks < 14 and caps > #toks * 0.4 and not line:find("[%.!%?\",]%s*$")
        if not lines[#lines].heading then
            for _, t in ipairs(toks) do
                if not isCap(t.w) then
                    lower[t.w] = (lower[t.w] or 0) + 1
                elseif not t.start then
                    mid[t.w] = (mid[t.w] or 0) + 1
                end
            end
        end
    end

    local function nameish(w)
        if NEVER[w] or #w < 2 or w:find("^%u+$") and #w > 1 and not mid[w] then return false end
        local m = mid[w] or 0
        return m > 0 and m > (lower[w:lower()] or 0) * 0.5
    end

    local found = {}
    for li, line in ipairs(lines) do
        local toks, i = line.toks, 1
        while not line.heading and i <= #toks do
            local t = toks[i]
            local title
            local j = i
            if TITLES[t.w] and toks[i + 1] and toks[i + 1].gap:find("^%.? $") and isCap(toks[i + 1].w)
                and not NEVER[toks[i + 1].w] then
                title, j = t.w, i + 1
            end
            if isCap(toks[j].w) and (title or nameish(toks[j].w)) then
                local parts, k = { toks[j].w }, j
                while #parts < 5 and toks[k + 1] do
                    local n, n2 = toks[k + 1], toks[k + 2]
                    if toks[k].raw ~= toks[k].w then break end -- "Frodo's Ring" is two things
                    if n.gap == " " and isCap(n.w) and nameish(n.w) then
                        parts[#parts + 1] = n.w
                        k = k + 1
                    elseif n.gap == " " and n.w == "of" and n2 and n2.gap == " " and isCap(n2.w) and nameish(n2.w)
                        and PLACE_WORDS[toks[k].w] then
                        parts[#parts + 1] = "of"
                        parts[#parts + 1] = n2.w
                        k = k + 2
                    else
                        break
                    end
                end
                local base = table.concat(parts, " ")
                local name = title and (title .. ((title == "Mr" or title == "Mrs" or title == "Ms" or title == "Dr") and ". " or " ") .. base) or base
                local f = found[name]
                if not f then
                    f = { name = name, parts = parts, title = title, count = 0, person = 0, place = 0, hits = {} }
                    found[name] = f
                end
                f.count = f.count + 1
                f.hits[#f.hits + 1] = { li, toks[i].s }
                local before, after = toks[i - 1], toks[k + 1]
                if title then f.person = f.person + 2 end
                if after and SPEECH[after.w] and after.gap == " " then f.person = f.person + 2 end
                if after and PERSON_NEXT[after.w] and after.gap:find("^,? $") then f.person = f.person + 0.3 end
                if before and SPEECH[before.w] and toks[i].gap == " " then f.person = f.person + 1 end
                -- "asked the Scarecrow"
                if before and before.w == "the" and toks[i - 2] and SPEECH[toks[i - 2].w] then f.person = f.person + 1 end
                if before and PLACE_PREV[before.w:lower()] and toks[i].gap == " " then f.place = f.place + 1 end
                if PLACE_WORDS[parts[#parts]] or PLACE_WORDS[parts[1]] then f.place = f.place + 3 end
                i = k + 1
            else
                i = i + 1
            end
        end
    end

    -- "Elizabeth" and "Elizabeth Bennet" are one person when only one longer name fits.
    local alias = {}
    for name, f in pairs(found) do
        if #f.parts == 1 and not f.title then
            local match, many
            for other, o in pairs(found) do
                if other ~= name and (#o.parts > 1 or o.title) then
                    local fits = o.parts[1] == f.parts[1] or o.parts[#o.parts] == f.parts[1]
                    if fits and o.count >= 2 and not PLACE_WORDS[o.parts[#o.parts]] then
                        if match then many = true end
                        match = other
                    end
                end
            end
            if match and not many then alias[name] = match end
        end
    end
    for name, target in pairs(alias) do
        local f, o = found[name], found[target]
        o.count = o.count + f.count
        o.person, o.place = o.person + f.person, o.place + f.place
        for _, h in ipairs(f.hits) do o.hits[#o.hits + 1] = h end
        -- Use the name people actually call them, with the full one alongside.
        if f.count > (o.count - f.count) * 2 and not o.title then o.label = target .. " (\"" .. name .. "\")" end
        found[name] = nil
    end

    local people, places, by_line = {}, {}, {}
    for _, f in pairs(found) do
        local enough = f.count >= 3 or (f.title and f.count >= 2) or (#f.parts > 1 and f.count >= 2 and f.person > 0)
        if enough then
            local kind
            if f.place > f.person and f.place >= math.max(2, f.count * 0.15) then kind = "place"
            elseif f.person >= 1 and f.person >= f.count * 0.04 then kind = "person" end
            if kind then
                table.sort(f.hits, function(a, b) return a[1] < b[1] or (a[1] == b[1] and a[2] < b[2]) end)
                local a, z = f.hits[1], f.hits[#f.hits]
                f.kind = kind
                f.first_pos = lines[a[1]].offset + a[2]
                f.first = shorten(sentenceAt(lines[a[1]].text, a[2]))
                f.last = shorten(sentenceAt(lines[z[1]].text, z[2]))
                table.insert(kind == "place" and places or people, f)
                if kind == "person" then
                    for _, h in ipairs(f.hits) do
                        by_line[h[1]] = by_line[h[1]] or {}
                        by_line[h[1]][f] = true
                    end
                end
            end
        end
    end
    for _, p in ipairs(people) do
        local near = {}
        for _, h in ipairs(p.hits) do
            for l = h[1] - 1, h[1] + 1 do
                for o in pairs(by_line[l] or {}) do
                    if o ~= p then near[o] = (near[o] or 0) + 1 end
                end
            end
        end
        local list = {}
        for o, n in pairs(near) do if n >= 2 then list[#list + 1] = { o, n } end end
        table.sort(list, function(a, b) return a[2] > b[2] or (a[2] == b[2] and a[1].name < b[1].name) end)
        p.with = {}
        for i = 1, math.min(3, #list) do p.with[i] = list[i][1].name end
    end
    local function order(a, b) return a.count > b.count or (a.count == b.count and a.name < b.name) end
    table.sort(people, order)
    table.sort(places, order)
    for _, list in ipairs{ people, places } do
        for _, f in ipairs(list) do
            f.name = f.label or f.name
            f.hits, f.parts, f.person, f.place = nil, nil, nil, nil
        end
    end
    return { people = people, places = places }
end

return Names
