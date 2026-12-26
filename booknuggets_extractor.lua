--[[--
Finds the most useful sentences in a chapter using plain rules. No network, no AI.
Pure Lua: takes text, returns { summary = {}, ideas = {}, actions = {}, questions = {} }.

Book Nuggets for KOReader
@author honeyokie (https://github.com/honeyokie)
--]]--

local Extractor = {}

local function set(str)
    local t = {}
    for w in str:gmatch("%S+") do t[w] = true end
    return t
end

local STOP = set[[
a about above after again all also am an and any are as at be because been before being below between both
but by can could did do does doing down during each even every few first for from further get gets go going got had has
have having he her here hers him his how i if in into is it its just know let like ll made make makes many may me
might more most much must my need never no nor not now of off on once one only or other our out over own people
put really same say says see she should so some something such take than that the their them then there these
they thing things think this those through time to too two under until up us use ve very want was way we well
were what when where which while who why will with without would you your yours yourself don didn doesn isn
re s t d m said chapter
de la el los las un una unos unas y o que en con por para es son ser fue su sus se lo le les del al como
más mas pero no si sí ya muy tu tus te mi mis me nos este esta esto ese esa eso cuando donde qué porque
]]

-- Phrases authors use when they are about to make their point.
local SIGNALS = {
    {"the key ", 3}, {"key is ", 3}, {"the secret ", 3}, {"the point is", 3}, {"the lesson", 3},
    {"the most important", 3.5}, {"most important thing", 1}, {"the truth is", 3}, {"in other words", 3},
    {"in short", 3}, {"the bottom line", 3.5}, {"the goal is", 3}, {"the problem is", 2},
    {"the real ", 1.5}, {"what matters", 3}, {"this means", 2}, {"that's why", 2}, {"the reason ", 1.5},
    {"remember", 2.5}, {"the first step", 2.5}, {"the best way", 2.5}, {"the difference between", 2.5},
    {" rule ", 1.5}, {"principle", 2}, {"the more you", 2.5}, {"the only way", 2.5}, {"in order to", 1},
    {"research shows", 2}, {"studies show", 2}, {"instead of", 1.5}, {"rather than", 1.5},
    {" is not ", 0.8}, {" isn't ", 0.8}, {" always ", 0.8}, {" never ", 0.8}, {"when you ", 1.5},
    {"if you ", 1.5}, {"if you want", 1.5}, {" is the ", 0.8}, {" leads to ", 1.5}, {" becomes ", 1},
    -- Spanish
    {"la clave", 3}, {"el secreto", 3}, {"lo más importante", 3.5}, {"la verdad es", 3}, {"en otras palabras", 3},
    {"en resumen", 3}, {"el objetivo", 2.5}, {"recuerda", 2.5}, {"la mejor manera", 2.5}, {"la diferencia entre", 2.5},
    {"por eso", 1.5}, {"en lugar de", 1.5}, {"en vez de", 1.5}, {"si quieres", 2}, {"cuando ", 0.8}, {" siempre ", 0.8},
    {" nunca ", 0.8}, {"principio", 1.5},
}

-- Openings that lean on the sentence before, so they make no sense alone.
local WEAK_START = set[[
he she they his her their it him this that these those but and so or yet then there however also still
él ella ellos ellas esto eso pero y entonces
]]

local ACTION = set[[
write list ask set choose pick start stop try practice practise schedule identify notice spend create commit
replace reduce remove decide plan track review reflect imagine consider focus breathe pause begin find
break build give keep say tell learn read put turn take make think look avoid do don't join design
repeat celebrate share forgive let eliminate block limit prepare define measure visit call accept
escribe haz elige empieza deja intenta practica identifica piensa pregunta pregúntate busca anota dedica evita
]]
-- These also open plenty of ordinary sentences, so they need a "you/your" to count.
local ACTION_SOFT = set[[
make take think look let do keep say tell give put turn find learn read break build consider call focus plan
review start stop limit share block design track notice piensa deja busca haz
]]

local SUMMARY_HEAD = {
    "^key takeaways?$", "^takeaways?$", "^the takeaways?$", "^chapter summary$", "^summary$", "^in summary$",
    "^key points?$", "^key ideas?$", "^recap$", "^chapter recap$", "^in a nutshell$", "^the bottom line$",
    "^main points?$", "^points to remember$", "^things to remember$", "^what you learned.*$",
    "^resumen$", "^resumen del capítulo$", "^ideas clave$", "^puntos clave$",
}
local ACTION_HEAD = {
    "^action steps?$", "^action items?$", "^action plan$", "^take action$", "^exercises?$", "^try this.*$",
    "^your turn$", "^next steps$", "^homework$", "^to do$", "^put it into practice$", "^practice$",
    "^ejercicios?$", "^pasos a seguir$", "^practica$",
}
local QUESTION_HEAD = {
    "^reflection$", "^reflection questions?$", "^questions?$", "^questions to ask yourself$",
    "^journal prompts?$", "^discussion questions?$", "^questions for reflection$", "^preguntas$", "^reflexión$",
}

local function matchesAny(line, patterns)
    local l = line:lower():gsub("[%s:%.]+$", ""):gsub("^%s+", "")
    for _, p in ipairs(patterns) do
        if l:find(p) then return true end
    end
    return false
end

-- British style 'speech' becomes "speech". A closing mark follows punctuation, which tells it from an apostrophe.
local function singleToDouble(line)
    line = line:gsub("\226\128\152(.-[,%.!%?])\226\128\153", '"%1"')
    line = (" " .. line .. " "):gsub("([%s%(])'(%u.-[,%.!%?])'([%s%)])", '%1"%2"%3')
    return line:sub(2, -2)
end

local function normalize(text)
    text = text:gsub("\r\n?", "\n")
        :gsub("\194\173", "")            -- soft hyphen
        :gsub("\194\160", " ")           -- no-break space
        :gsub("\226\128[\139\141\142\143]", "")
        :gsub("\226\129\160", "")        -- word joiner
        :gsub("\239\187\191", "")
        :gsub("\226\128\137", " "):gsub("\226\128\138", " "):gsub("\226\128\175", " ")
        :gsub("\226\128\166", "...")
        :gsub("[^\n]+", singleToDouble)
        :gsub("\226\128[\152\153]", "'")
        :gsub("\226\128[\156\157]", '"')
        :gsub("\226\128\166", "...")
    return text
end

Extractor.normalize = normalize

local ABBREV = set[[mr mrs ms dr st jr sr vs etc prof e.g i.e vol fig inc ph.d sra dra]]

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

--- Splits a paragraph into sentences.
function Extractor.sentences(par)
    local out, start, pos = {}, 1, 1
    while true do
        local s, e = par:find("[%.%!%?]+[\"'%)]*%s+", pos)
        if not s then break end
        local before = par:sub(start, s - 1):match("([%w%.]+)$") or ""
        local nextc = par:sub(e + 1, e + 1)
        local punct = par:sub(s, s)
        local is_abbrev = punct == "." and (ABBREV[before:lower()] or before:match("^%u$") or before:match("%.%u$"))
        if not is_abbrev and not nextc:match("%l") then
            out[#out + 1] = trim(par:sub(start, e))
            start = e + 1
        end
        pos = e + 1
    end
    local tail = trim(par:sub(start))
    if tail ~= "" then out[#out + 1] = tail end
    return out
end

local function words(s)
    local t = {}
    for w in s:lower():gmatch("[%a\128-\255'][%w\128-\255'%-]*") do
        w = w:gsub("^'+", ""):gsub("'s$", ""):gsub("'+$", "")
        if w ~= "" then t[#t + 1] = w end
    end
    return t
end

--- For each sentence of a paragraph, is it mostly something a person says out loud?
local function spokenSentences(line, sents)
    local spans, at = {}, 1
    while true do
        local a = line:find('"', at, true)
        if not a then break end
        local b = line:find('"', a + 1, true) or #line + 1
        local inside = line:sub(a + 1, b - 1)
        -- "Scare quotes" have no punctuation inside; speech does.
        if (b > #line or inside:find("[,%.!%?%-]$")) and #words(inside) >= 3 then spans[#spans + 1] = { a, b } end
        at = b + 1
    end
    local out = {}
    if #spans == 0 then return out end
    local pos = 1
    for i, s in ipairs(sents) do
        local a, b = line:find(s, pos, true)
        if a then
            pos = b + 1
            local covered = 0
            for _, sp in ipairs(spans) do
                covered = covered + math.max(0, math.min(b, sp[2]) - math.max(a, sp[1]) + 1)
            end
            out[i] = covered > (b - a + 1) * 0.4
        end
    end
    return out
end

-- "[12]" and "word.12" style note markers.
local function cleanSentence(s)
    s = s:gsub("%[%d+%]", ""):gsub("(%l%l%l)%d%d?%f[^%w]", "%1"):gsub("([%a%)][%.%!%?\"',;])%d+%f[^%d]", "%1"):gsub("%s+", " ")
    s = trim(s):gsub("^\226\128\162%s*", ""):gsub("^[%-%*]%s+", "")
    -- Drop a quote mark that lost its partner when the text was cut into sentences.
    local _, quotes = s:gsub('"', "")
    if quotes % 2 == 1 then
        if s:sub(1, 1) == '"' then s = s:sub(2)
        elseif s:sub(-1) == '"' then s = s:sub(1, -2) end
    end
    return trim(s)
end

local function endsSentence(s) return s:find("[%.%!%?:;,][\"'%)]*%d*$") ~= nil end

local function firstWord(s)
    return (s:lower():match("^[\"'%(]*([%a\128-\255][%a\128-\255']*)")) or ""
end

local function hasYou(l)
    return l:find("%f[%a]you%f[%A]") or l:find("%f[%a]your%f[%A]") or l:find("%f[%a]yourself%f[%A]")
        or l:find("%f[%a]tus?%f[%A]") or l:find("%f[%a]te%f[%A]")
end

-- Advice that doesn't open with the doing word itself.
local ADVICE = {
    "you should ", "you could try ", "you might try ", "you can start by ", "i suggest ", "i'd suggest ", "i would suggest ",
    "i recommend ", "i'd recommend ", "i would recommend ", "i encourage you to ", "i invite you to ", "i want you to ",
    "i'd like you to ", "a good exercise is", "the exercise is", "your task is", "your job is to ", "your assignment is",
    "make sure to ", "make sure you ", "be sure to ", "it helps to ", "it's a good idea to ", "commit to ",
    "te sugiero ", "te recomiendo ", "te invito a ", "deberías ", "asegúrate de ", "quiero que ",
}
-- "You should know that..." explains; it doesn't ask for anything.
local NOT_ADVICE = { "you should know", "you should be able", "you should have ", "you should now", "you should not be surprised",
    "you should feel", "you should see", "you should understand", "you should realize", "why you should", "that you should",
    "what you should", "think you should", "if you should", "whether you should", "how you should" }
local LEAD_IN = set[[first second third next then now finally today tonight tomorrow instead every each when if before after
once start whenever for in on at as during primero luego después ahora hoy cada cuando si antes]]

local function opensWithAction(s)
    local fw = firstWord(s)
    if not ACTION[fw] then return false end
    -- "Focus is a decision", "practice makes perfect": a thing, not an instruction.
    local nextw = s:lower():match("^%a+%s+([%a']+)")
    if nextw == "is" or nextw == "are" or nextw == "was" or nextw == "can" or nextw == "will" or nextw == "makes"
        or nextw == "has" or nextw == "and" and ACTION_SOFT[fw] then return false end
    if ACTION_SOFT[fw] and not hasYou(s:lower()) then return false end
    return true
end

--- Returns false, or how sure we are: 2 for a plain instruction, 1 for softer advice.
local function isAction(s, wcount)
    if wcount < 4 or wcount > 36 or s:find("%?") or s:find('^["\']') then return false end
    local l = s:lower()
    -- "Say you are..." / "Take the case of..." introduce stories, not steps.
    if l:find("^take the case") or l:find("^take, for") or l:find("^say you") or l:find("^let me")
        or l:find("^let's ") or l:find("^in other words") or l:find("^think back to when") or l:find("for example") then
        return false
    end
    if opensWithAction(s) then return 2 end
    -- "Every morning, write..." / "Next, choose..." / "Then take your..."
    if LEAD_IN[firstWord(s)] then
        local rest = s:match("^[^,]+,%s*(.+)$") or s:match("^%a+%s+(.+)$")
        if rest and opensWithAction(rest) then return 2 end
    end
    for _, n in ipairs(NOT_ADVICE) do if l:find(n, 1, true) then return false end end
    for _, a in ipairs(ADVICE) do if l:find(a, 1, true) then return 1 end end
    return false
end

--- Picks the n best items without near-duplicates, then puts them back in book order.
local function pick(cands, n)
    table.sort(cands, function(a, b)
        if a.score ~= b.score then return a.score > b.score end
        return a.pos < b.pos
    end)
    local chosen = {}
    for _, c in ipairs(cands) do
        if #chosen >= n then break end
        local dup = false
        for _, o in ipairs(chosen) do
            local shared, total = 0, 0
            for w in pairs(c.set) do
                total = total + 1
                if o.set[w] then shared = shared + 1 end
            end
            if c.text == o.text or (total > 0 and shared / total > 0.6) then dup = true break end
        end
        if not dup then chosen[#chosen + 1] = c end
    end
    table.sort(chosen, function(a, b) return a.pos < b.pos end)
    local out, heads = {}, {}
    for i, c in ipairs(chosen) do out[i], heads[i] = c.text, c.head or "" end
    return out, heads
end

local function contentSet(ws)
    local s = {}
    for _, w in ipairs(ws) do
        if not STOP[w] and #w > 2 then s[w] = true end
    end
    return s
end

local STEP_HEAD = set[[step rule habit principle law lesson tip secret key strategy number myth mistake truth phase
stage pillar paso regla hábito principio ley lección consejo secreto clave estrategia error verdad]]

-- "Step 2: Clear the desk", "Rule #4 Rest first", "3. Protect your mornings"
local function isNumberedPoint(line, ws)
    if #ws < 3 or #ws > 22 then return false end
    local w, rest = line:lower():match("^([%a\128-\255]+)%s*#?%d+(.*)")
    if w and STEP_HEAD[w] and rest:find("%a%a") then return true end
    return line:find("^%d%d?[%.%):]%s+%u") ~= nil
end

local function key(s) return (s:lower():gsub("[^%w\128-\255]+", " "):gsub("^%s+", ""):gsub("%s+$", "")) end

--- Sentences the author put in bold, from the chapter's HTML.
local function boldPassages(html)
    local out = {}
    if not html then return out end
    -- Bold inside headings is just styling.
    html = html:gsub("<h%d.-</h%d>", "")
    for _, tag in ipairs{ "b", "strong" } do
        for body in html:gmatch("<" .. tag .. "%f[%s>][^>]*>(.-)</" .. tag .. ">") do
            local t = normalize(body:gsub("<[^>]+>", ""):gsub("&amp;", "&"):gsub("&quot;", '"'):gsub("&#39;", "'"))
            local k = key(t)
            if select(2, k:gsub("%S+", "")) >= 4 then out[#out + 1] = k end
        end
    end
    return out
end

local function plain(html)
    local t = html:gsub("<[^>]+>", ""):gsub("&amp;", "&"):gsub("&quot;", '"'):gsub("&#39;", "'"):gsub("&nbsp;", " ")
        :gsub("&#160;", " "):gsub("&#x[aA]0;", " "):gsub("&#8217;", "'"):gsub("&apos;", "'")
    return normalize(t)
end

--- Links in a chapter's HTML: { text, before, href }, where before is the text leading up to the link.
function Extractor.links(html)
    local out = {}
    if not html then return out end
    for from, attrs, body in html:gmatch("()<a%f[%s]([^>]*)>(.-)</a>") do
        local href = attrs:match('href="([^"]+)"')
        local text = plain(body):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
        if href and #text > 0 and #text < 80 then
            -- Only look back to the start of the paragraph.
            local back = html:sub(math.max(1, from - 600), from - 1)
            back = back:gsub("^[^<]*>", ""):gsub(".*</?[ph]%d?%f[%s>][^>]*>", ""):gsub(".*</?li%f[%s>][^>]*>", ""):gsub(".*</?div%f[%s>][^>]*>", "")
            local before = key(plain(back))
            local letters = text:find("%a%a") or text:find("[\195-\197]")
            -- Bare numbers are nearly always footnotes, unless they follow "page".
            if letters or (text:find("^%d+$") and before:find("page$")) then
                local rest = html:sub(select(2, html:find("</a>", from, true)) + 1)
                rest = rest:sub(1, 400):gsub("</p>.*", ""):gsub("</li>.*", ""):gsub("</div>.*", ""):gsub("<[^>]*$", "")
                out[#out + 1] = { text = text, before = before:sub(-24), after = key(plain(rest)):sub(1, 24), href = (href:gsub("&amp;", "&")) }
            end
        end
    end
    return out
end

--- Puts [brackets] around the links inside a point. Returns the new text and the links it holds, in order.
function Extractor.markLinks(text, links)
    local found, at, out = {}, 1, ""
    for _, l in ipairs(links) do
        local from = at
        while true do
            local a, b = text:find(l.text, from, true)
            if not a then break end
            -- The words on both sides must agree, as far as the point and the paragraph both reach.
            local before, after = key(text:sub(1, a - 1)), key(text:sub(b + 1))
            local n = math.min(#before, #l.before)
            local m = math.min(#after, #l.after)
            local same = (n == 0 or before:sub(-n) == l.before:sub(-n)) and (m == 0 or after:sub(1, m) == l.after:sub(1, m))
            -- No words to compare on either side is fine only when the point is the whole paragraph.
            if same and (n + m > 0 or #before + #after == 0) and not text:sub(b + 1, b + 1):find("%w")
                and not text:sub(a - 1, a - 1):find("%w") then
                out = out .. text:sub(at, a - 1) .. "[" .. l.text .. "]"
                at = b + 1
                found[#found + 1] = l
                break
            end
            from = b + 1
        end
    end
    return out .. text:sub(at), found
end

--- opts.html: the chapter's HTML, used to spot bold text.
function Extractor.extract(text, opts)
    opts = opts or {}
    local result = { summary = {}, ideas = {}, heads = {}, actions = {}, questions = {} }
    if not text or text == "" then return result end
    text = normalize(text)

    local lines = {}
    for line in text:gmatch("[^\n]+") do
        line = cleanSentence(line)
        if line ~= "" then lines[#lines + 1] = line end
    end

    local ideas, actions, questions = {}, {}, {}
    local bold = boldPassages(opts.html)
    local head, total_words, skip_until = nil, 0, 0
    local tf, all = {}, {}
    local pos, mode, mode_count = 0, nil, 0
    local total_lines = #lines

    for i, line in ipairs(lines) do
        local ws = words(line)
        total_words = total_words + #ws
        local is_head = #ws <= 9 and not endsSentence((line:gsub(":$", "")))
        local new_mode = #ws <= 6 and (
            (matchesAny(line, SUMMARY_HEAD) and "summary") or
            (matchesAny(line, ACTION_HEAD) and "actions") or
            (matchesAny(line, QUESTION_HEAD) and "questions"))
        local next_words = lines[i + 1] and #words(lines[i + 1]) or 0
        if not new_mode and not mode and i > 2 and is_head and next_words >= 12 then head = line end
        if i <= skip_until then
            line = nil -- already used as part of a list
        elseif new_mode then
            mode, mode_count = new_mode, 0
        else
            if mode then
                -- The author's own recap ends at the next long passage or after a dozen points.
                mode_count = mode_count + 1
                if #ws > 60 or mode_count > 12 or (is_head and #ws <= 5 and mode_count > 2
                        and lines[i + 1] and #words(lines[i + 1]) > 30) then
                    mode = nil
                end
            end
            if mode and #ws >= 3 then
                pos = pos + 1
                local list = mode == "summary" and result.summary or mode == "actions" and actions or questions
                if mode == "summary" then
                    list[#list + 1] = line
                else
                    list[#list + 1] = { text = line, pos = pos, score = 10, set = contentSet(ws) }
                end
            elseif not mode and isNumberedPoint(line, ws) then
                pos = pos + 1
                ideas[#ideas + 1] = { text = line, pos = pos, score = 9, set = contentSet(ws), head = head ~= line and head or nil }
            elseif not is_head or line:find(":$") then
                -- "There are three things you need:" followed by short lines is one key point.
                if line:find(":$") then
                    local intro, items = Extractor.sentences(line), {}
                    intro = cleanSentence(intro[#intro])
                    for k = i + 1, math.min(i + 10, total_lines) do
                        local n = #words(lines[k])
                        if n == 0 or n > 22 or matchesAny(lines[k], SUMMARY_HEAD) or matchesAny(lines[k], ACTION_HEAD)
                            or matchesAny(lines[k], QUESTION_HEAD) then break end
                        -- A short line right before a long passage is the next heading, not a list item.
                        if n <= 9 and not endsSentence(lines[k]) and lines[k + 1] and #words(lines[k + 1]) > 22 then break end
                        items[#items + 1] = lines[k]
                    end
                    if #items >= 2 and #words(intro) >= 3 then
                        pos = pos + 1
                        ideas[#ideas + 1] = {
                            text = intro .. "\n    - " .. table.concat(items, "\n    - "), pos = pos, score = 8,
                            set = contentSet(words(intro .. " " .. table.concat(items, " "))), head = head,
                        }
                        skip_until = i + #items
                    end
                end
                local sents = Extractor.sentences(line)
                local spoken = spokenSentences(line, sents)
                for j, s in ipairs(sents) do
                    s = cleanSentence(s)
                    pos = pos + 1
                    local sw = words(s)
                    local cs = contentSet(sw)
                    for w in pairs(cs) do tf[w] = (tf[w] or 0) + 1 end
                    all[#all + 1] = {
                        text = s, pos = pos, words = sw, set = cs, first = j == 1, last = j == #sents, head = head, spoken = spoken[j],
                        edge = i <= 3 or i >= total_lines - 3,
                    }
                end
            end
        end
    end

    local max_tf = 1
    for _, n in pairs(tf) do if n > max_tf then max_tf = n end end

    for _, c in ipairs(all) do
        local s, n = c.text, #c.words
        local l = " " .. s:lower() .. " "
        local complete = s:find("[%.%!%?][\"'%)]*$")
        if c.spoken then -- luacheck: ignore
            -- Somebody in a story is talking, not the author.
        elseif s:find("%?[\"'%)]*$") then
            if n >= 4 and n <= 28 and hasYou(l) and not s:find('^"') then
                local fw = firstWord(s)
                c.score = 1 + (c.last and 0.5 or 0)
                    + ((fw == "what" or fw == "how" or fw == "which" or fw == "are" or fw == "do" or fw == "qué") and 1 or 0)
                    - (l:find("you know") and 1 or 0) - ((fw == "and" or fw == "but" or fw == "so") and 1 or 0)
                questions[#questions + 1] = c
            end
        elseif complete and isAction(s, n) then
            c.score = isAction(s, n) + (c.first and 0.5 or 0) + (hasYou(l) and 1 or 0) + (ACTION_SOFT[firstWord(s)] and 0 or 1)
                + (l:find("every day") and 0.5 or 0) + (l:find("minutes") and 0.5 or 0)
            actions[#actions + 1] = c
        elseif complete and n >= 7 and n <= 38 and not s:find("https?:") and not s:find("www%.") then
            local score, count = 0, 0
            for w in pairs(c.set) do
                score = score + (tf[w] > 1 and tf[w] / max_tf or 0)
                count = count + 1
            end
            score = count > 0 and math.min(1.5, 3 * score / (count ^ 0.6)) or 0
            for _, sig in ipairs(SIGNALS) do
                if l:find(sig[1], 1, true) then score = score + sig[2] end
            end
            if hasYou(l) then score = score + 0.7 end
            -- General statements ("X is Y", "you must") carry ideas; plain narration doesn't.
            if l:find(" is ") or l:find(" are ") or l:find(" es ") or l:find(" son ") then score = score + 0.8 end
            if l:find(" must ") or l:find(" should ") or l:find(" need to ") or l:find(" debes ") then score = score + 1 end
            if c.first or c.last then score = score + 0.6 end
            if c.edge then score = score + 0.7 end
            if n >= 10 and n <= 26 then score = score + 0.7 end
            local fw = firstWord(s)
            if WEAK_START[fw] then score = score - 2.5 end
            -- Stories: "I remember when I was...", "she said".
            if l:find(" i ") or l:find(" my ") or l:find(" i'") then score = score - 1.5 end
            if l:find(" he ") or l:find(" she ") or l:find(" said ") or l:find(" told ") then score = score - 2 end
            if l:find(" was ") or l:find(" were ") or l:find(" had ") then score = score - 1 end
            if s:find('^"') then score = score - 1 end
            if l:find(" chapter") or l:find("this book") then score = score - 1.5 end
            local k = key(s)
            for _, b in ipairs(bold) do
                if b:find(k, 1, true) or (k:find(b, 1, true) and #b > #k * 0.4) then score = score + 6 break end
            end
            c.score = score
            if score > 2.4 then ideas[#ideas + 1] = c end
        end
    end

    -- Longer chapters hold more, so the limit grows with them: about one point per 150 words.
    local room = math.max(10, math.min(40, math.ceil(total_words / 150)))
    local heads
    result.ideas, heads = pick(ideas, room)
    result.heads = heads
    result.actions = pick(actions, math.max(6, math.min(20, math.ceil(room / 2))))
    result.questions = pick(questions, math.max(5, math.min(12, math.ceil(room / 3))))
    return result
end

--- Guesses the type of book from a sample: "selfhelp", "story" or "facts".
function Extractor.guessType(text, keywords)
    local k = (keywords or ""):lower()
    local nonfic = k:find("non%-?%s?fiction") or k:find("self%-help") or k:find("autoayuda") or k:find("personal growth")
    if not nonfic and (k:find("fiction") or k:find("fantasy") or k:find("novel") or k:find("romance")
        or k:find("fantasía") or k:find("ficción")) then return "story" end
    if k:find("self%-help") or k:find("autoayuda") or k:find("personal growth") then return "selfhelp" end
    text = normalize(text or "")
    local lines, talk, total, you, he, years = 0, 0, 0, 0, 0, 0
    local plain = text:gsub('"[^"\n]*"', function(q) return #q < 1500 and " " or q end)
    for line in text:gmatch("[^\n]+") do
        lines = lines + 1
        if line:find('^%s*"') or line:find("^%s*\226\128\148") or line:find('[,%?!]" ') then talk = talk + 1 end
    end
    -- Count pronouns outside of dialogue, where the narrator is talking.
    for w in plain:lower():gmatch("[%a\128-\255']+") do
        total = total + 1
        if w == "you" or w == "your" or w == "yourself" or w == "tu" or w == "tus" or w == "te" then you = you + 1
        elseif w == "he" or w == "she" or w == "his" or w == "her" or w == "him" or w == "él" or w == "ella" then he = he + 1 end
    end
    for _ in text:gmatch("%f[%d]1[4-9]%d%d%f[%D]") do years = years + 1 end
    if total == 0 then return "selfhelp" end
    local t, y, h = talk / math.max(1, lines), you / total, he / total
    if not nonfic and (t > 0.25 and y < 0.02 or t > 0.1 and h > 0.03 and y < 0.01) then return "story" end
    if y > 0.008 then return "selfhelp" end
    if not nonfic and h > 0.045 and years / total < 0.0005 then return "story" end
    return "facts"
end

--- For history, science and textbooks: terms being explained, and sentences with dates.
function Extractor.facts(text)
    local terms, dates, seen = {}, {}, {}
    for line in normalize(text or ""):gmatch("[^\n]+") do
        for _, s in ipairs(Extractor.sentences(line)) do
            s = cleanSentence(s)
            local n, l = #words(s), " " .. s:lower() .. " "
            if n >= 5 and n <= 40 and s:find("[%.!][\"'%)]*$") and not seen[s] then
                if l:find(" is called ") or l:find(" are called ") or l:find(" is known as ") or l:find(" are known as ")
                    or l:find(" is defined as ") or l:find(" refers to ") or l:find(" is the term ") or l:find(" means that ") == nil
                    and l:find("^ %S+ means ") or l:find(" se llama ") or l:find(" se define como ") or l:find(" se refiere a ") then
                    seen[s] = true
                    if #terms < 15 then terms[#terms + 1] = s end
                elseif s:find("%f[%d]1[0-9]%d%d%f[%D]") or s:find("%f[%d]20[0-4]%d%f[%D]") then
                    seen[s] = true
                    if #dates < 15 then dates[#dates + 1] = s end
                end
            end
        end
    end
    return terms, dates
end

return Extractor
