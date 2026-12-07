-- gmod-ai-npc-chat: core helpers (text cleanup, JSON, settings, providers, cost)
-- https://github.com/anjaeyong0000-maker/gmod-ai-npc-chat  (MIT License, see LICENSE)
--
-- Plain Lua 5.1. Calls no GMod function except isstring/istable, so the offline tests can
-- load it with LuaJIT. Server only: this folder is never sent to clients.
local A = AINPC

A.Config = A.Config or {}
local C = A.Config
local function default(k, v) if C[k] == nil then C[k] = v end end
default("Cooldown", 5)            -- seconds before the same player can send again (shared across NPCs)
default("MaxChars", 128)          -- longest message a player can send (characters)
default("HistoryTurns", 10)       -- recent exchanges per player and NPC sent along as context (kept in memory only)
default("ReplyLines", 3)          -- most messages a reply is split into; the rest is dropped
default("ReplyLineChars", 60)     -- longest single message (characters); long replies are split at sentence ends
default("MaxTokens", 2048)        -- output token cap per request (thinking models spend part of this on thinking)
default("Timeout", 15)            -- seconds to wait for the provider
default("DailyPerPlayer", 40)     -- requests per player per calendar day (server clock)
default("PerMinuteServer", 20)    -- requests per minute for the whole server
default("MonthlyUsd", 3)          -- stop when this month's estimated cost reaches this many US dollars
-- Prices (USD per 1M tokens) used when settings.txt has none. Deliberately high so the
-- monthly cap triggers early rather than late. Set price_in / price_out for real numbers.
default("FallbackPriceIn", 10)
default("FallbackPriceOut", 50)
default("DataDir", "ainpc")
default("SettingsFile", "ainpc/settings.txt")
-- The key lives in its own file so that opening or sharing settings.txt never shows it.
default("KeyFile", "ainpc/key.txt")
default("UsageFile", "ainpc/usage.json")
default("DailyFile", "ainpc/daily.json")
default("LogFile", false)         -- e.g. "ainpc/log.txt" to log every exchange (contains player messages and SteamIDs)
default("LogMaxBytes", 1000000)
default("ChatCommand", "!talk")   -- "!talk <npc id> <message>" in chat; false disables it
default("CrisisLine", nil)        -- overrides the crisis line text in the rules, e.g. "988 (US)"

---------------------------------------------------------------------------
-- Text cleanup
---------------------------------------------------------------------------

-- Drops invalid UTF-8, turns control characters into spaces, collapses whitespace and cuts
-- to maxChars characters. Everything that goes into a request (player text, nicknames, model
-- replies, history) passes through here, so broken bytes cannot corrupt the request JSON.
function A.CleanInput(text, maxChars)
	text = tostring(text or "")
	maxChars = tonumber(maxChars) or 128
	local out, chars, i, n = {}, 0, 1, #text
	while i <= n and chars < maxChars do
		local b = text:byte(i)
		local len = (b < 0x80 and 1) or (b >= 0xC2 and b <= 0xDF and 2) or (b >= 0xE0 and b <= 0xEF and 3) or (b >= 0xF0 and b <= 0xF4 and 4) or 0
		local ok = len > 0 and i + len - 1 <= n
		if ok and len > 1 then
			local b2 = text:byte(i + 1)
			-- overlong forms, surrogates and code points above U+10FFFF are not valid UTF-8
			if (b == 0xE0 and b2 < 0xA0) or (b == 0xED and b2 > 0x9F) or (b == 0xF0 and b2 < 0x90) or (b == 0xF4 and b2 > 0x8F) then ok = false end
			for k = 1, len - 1 do
				local c = text:byte(i + k)
				if c < 0x80 or c > 0xBF then ok = false break end
			end
		end
		if not ok then
			i = i + 1
		else
			if len == 1 and (b < 0x20 or b == 0x7F) then out[#out + 1] = " " else out[#out + 1] = text:sub(i, i + len - 1) end
			chars = chars + 1
			i = i + len
		end
	end
	local s = table.concat(out)
	s = (s:gsub("%s+", " "))
	s = (s:gsub("^ ", ""))
	s = (s:gsub(" $", ""))
	return s
end

-- Number of characters (UTF-8 continuation bytes are not counted).
function A.CharLen(s)
	local n = 0
	for i = 1, #s do
		local b = s:byte(i)
		if b < 0x80 or b >= 0xC0 then n = n + 1 end
	end
	return n
end

-- Square brackets mark the server's own prompt sections ("[Current situation]"). Player text
-- and model replies get round brackets instead, so nobody can fake a section header.
-- Covers ASCII [ ], fullwidth ［ ］ and the CJK brackets 【 】 〔 〕 〚 〛.
function A.Unbracket(text)
	text = tostring(text or ""):gsub("%[", "("):gsub("%]", ")")
	text = text:gsub("\239\188\187", "("):gsub("\239\188\189", ")")
	text = text:gsub("\227\128[\144\148\154]", "("):gsub("\227\128[\145\149\155]", ")")
	return text
end

---------------------------------------------------------------------------
-- JSON (only what the requests and save files need)
---------------------------------------------------------------------------
local ESC = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }
function A.JsonString(s)
	s = tostring(s or "")
	return '"' .. (s:gsub('[%c"\\]', function(c) return ESC[c] or string.format("\\u%04x", c:byte()) end)) .. '"'
end

-- Arrays (#t > 0) become JSON arrays; other tables become objects with sorted string keys.
-- Keys made only of digits turn into numbers when GMod reads the file back, so callers
-- prefix such keys (SteamIDs) with a letter.
function A.JsonEncode(v, depth)
	depth = depth or 0
	local t = type(v)
	if t == "string" then return A.JsonString(v) end
	if t == "number" then
		if v ~= v or v == math.huge or v == -math.huge then return "0" end
		if v == math.floor(v) and math.abs(v) < 1e15 then return string.format("%d", v) end
		return string.format("%.6f", v)
	end
	if t == "boolean" then return v and "true" or "false" end
	if t ~= "table" or depth > 8 then return "null" end
	local parts = {}
	if #v > 0 then
		for i = 1, #v do parts[i] = A.JsonEncode(v[i], depth + 1) end
		return "[" .. table.concat(parts, ",") .. "]"
	end
	local keys = {}
	for k in pairs(v) do keys[#keys + 1] = tostring(k) end
	table.sort(keys)
	for i, k in ipairs(keys) do
		local val = v[k]
		if val == nil then val = v[tonumber(k)] end
		parts[i] = A.JsonString(k) .. ":" .. A.JsonEncode(val, depth + 1)
	end
	return "{" .. table.concat(parts, ",") .. "}"
end

---------------------------------------------------------------------------
-- Korean particles (used by the Korean rule set; harmless for other languages)
---------------------------------------------------------------------------
-- Returns a if the word ends without a final consonant, b if it has one. With rieulTakesA,
-- a final ㄹ also takes a (for 로/으로). Words that do not end in Hangul take a.
function A.Josa(word, a, b, rieulTakesA)
	word = tostring(word or "")
	local n = #word
	if n >= 3 then
		local b1, b2, b3 = word:byte(n - 2, n)
		if b1 >= 0xEA and b1 <= 0xED and b2 >= 0x80 and b2 <= 0xBF and b3 >= 0x80 and b3 <= 0xBF then
			local cp = (b1 - 0xE0) * 4096 + (b2 - 0x80) * 64 + (b3 - 0x80)
			if cp >= 0xAC00 and cp <= 0xD7A3 then
				local jong = (cp - 0xAC00) % 28
				if jong == 0 or (rieulTakesA and jong == 8) then return a end
				return b
			end
		end
	end
	return a
end

---------------------------------------------------------------------------
-- Model reply -> short chat messages
---------------------------------------------------------------------------
local function splitSentences(line)
	local out, from = {}, 1
	while true do
		local _, z = line:find("[%.%?!]+%s+", from)
		if not z then break end
		out[#out + 1] = (line:sub(from, z):gsub("%s+$", ""))
		from = z + 1
	end
	if from <= #line then out[#out + 1] = line:sub(from) end
	return out
end

-- Splits a reply into at most ReplyLines messages of at most ReplyLineChars characters.
-- Markdown-ish characters (* ` # { }) are removed and brackets become round brackets.
-- Long text is split at sentence ends; a single sentence that is too long is cut at the
-- last space and gets "…". Text beyond ReplyLines is dropped as whole sentences.
function A.CleanReply(text, cfg)
	cfg = cfg or C
	local limit = cfg.ReplyLineChars
	local lines = {}
	for raw in tostring(text or ""):gmatch("[^\r\n]+") do
		local line = (raw:gsub("[%*`#{}]", ""))
		line = A.Unbracket(line)
		line = A.CleanInput(line, limit * (cfg.ReplyLines + 2))
		-- list markers "- " and "• " ("•" is 3 bytes, so it is removed as a whole string)
		line = (line:gsub("^%- ?", ""):gsub("^• ?", ""))
		local cur = ""
		for _, sentence in ipairs(splitSentences(line)) do
			if A.CharLen(sentence) > limit then
				local cut = A.CleanInput(sentence, limit - 1)
				sentence = (cut:match("^(.*)%s%S*$") or cut) .. "…"
			end
			if cur ~= "" and A.CharLen(cur) + 1 + A.CharLen(sentence) > limit then
				lines[#lines + 1] = cur
				cur = ""
				if #lines >= cfg.ReplyLines then return lines end
			end
			cur = cur == "" and sentence or (cur .. " " .. sentence)
		end
		if cur ~= "" then
			lines[#lines + 1] = cur
			if #lines >= cfg.ReplyLines then return lines end
		end
	end
	return lines
end

---------------------------------------------------------------------------
-- Settings and key files
---------------------------------------------------------------------------

-- "name = value" lines; lines starting with # are comments. Names are lowercased.
function A.ParseSettings(text)
	local t = {}
	for line in tostring(text or ""):gmatch("[^\r\n]+") do
		if not line:match("^%s*#") then
			local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
			if k and v ~= "" then t[k:lower()] = v end
		end
	end
	return t
end

-- The first line that is not empty or a # comment is the key. "key = value" is accepted too.
-- A UTF-8 byte order mark (Notepad adds one) is removed. Returns nil when there is no key.
function A.ParseKeyFile(text)
	if not isstring(text) then return nil end
	text = (text:gsub("^\239\187\191", ""))
	for line in text:gmatch("[^\r\n]+") do
		line = (line:gsub("^%s+", ""))
		line = (line:gsub("%s+$", ""))
		if line ~= "" and not line:match("^#") then
			return line:match("^[Kk][Ee][Yy]%s*=%s*(.+)$") or line
		end
	end
	return nil
end

-- A key goes into an HTTP header as is, so only plain key characters are accepted.
function A.ValidKey(key)
	key = tostring(key or "")
	return #key >= 20 and #key <= 300 and key:match("^[%w%-_%.]+$") ~= nil
end

---------------------------------------------------------------------------
-- Providers: build the request, read the response.
-- msgs = { { role = "user"|"assistant", text = "..." }, ... } (the last one is "user")
-- parse returns { ok, text, reason, fatal, inTok, outTok, cachedTok }
--   fatal = the key or the account is the problem: stop until the settings are fixed
---------------------------------------------------------------------------
local function tok(v) v = tonumber(v) return (v and v == v and v > 0) and math.floor(v) or 0 end
A.Tok = tok

local function messagesJson(msgs)
	local parts = {}
	for i, m in ipairs(msgs) do
		parts[i] = '{"role":' .. A.JsonString(m.role == "assistant" and "assistant" or "user") .. ',"content":' .. A.JsonString(m.text) .. "}"
	end
	return table.concat(parts, ",")
end

A.Providers = A.Providers or {}

-- Anthropic Messages API (Claude).
-- effort goes into output_config.effort. thinking = off sends {"type":"disabled"}; some
-- models reject that (see the README), so leave it out unless your model accepts it.
A.Providers.anthropic = {
	url = "https://api.anthropic.com/v1/messages",
	headers = function(key) return { ["x-api-key"] = key, ["anthropic-version"] = "2026-10-21" } end,
	body = function(set, system, msgs, maxTokens)
		return table.concat({
			'{"model":', A.JsonString(set.model), ',"max_tokens":', string.format("%d", maxTokens),
			set.effort and (',"output_config":{"effort":' .. A.JsonString(set.effort) .. "}") or "",
			set.thinkingOff and ',"thinking":{"type":"disabled"}' or "",
			',"system":', A.JsonString(system), ',"messages":[', messagesJson(msgs), "]}",
		})
	end,
	parse = function(code, t)
		local r = { ok = false, inTok = 0, outTok = 0, cachedTok = 0 }
		if istable(t) and istable(t.usage) then
			r.cachedTok = tok(t.usage.cache_read_input_tokens)
			-- cache reads are counted outside input_tokens; add them so "input" means all input
			r.inTok = tok(t.usage.input_tokens) + r.cachedTok + tok(t.usage.cache_creation_input_tokens)
			r.outTok = tok(t.usage.output_tokens)
		end
		if code ~= 200 then
			local kind = istable(t) and istable(t.error) and tostring(t.error.type or "") or ""
			r.reason = "http_" .. tostring(code) .. (kind ~= "" and (":" .. kind) or "")
			r.fatal = code == 401 or code == 402 or code == 403
			return r
		end
		if not istable(t) then r.reason = "bad_json" return r end
		if t.stop_reason == "refusal" then r.reason = "refusal" return r end
		local parts = {}
		for _, block in ipairs(istable(t.content) and t.content or {}) do
			if istable(block) and block.type == "text" and isstring(block.text) then parts[#parts + 1] = block.text end
		end
		r.text = table.concat(parts, "\n")
		if r.text:gsub("%s", "") == "" then r.reason = "empty:" .. tostring(t.stop_reason) return r end
		r.ok = true
		return r
	end,
}

-- OpenAI Chat Completions. effort is sent as reasoning_effort (only reasoning models accept it).
A.Providers.openai = {
	url = "https://api.openai.com/v1/chat/completions",
	headers = function(key) return { ["Authorization"] = "Bearer " .. key } end,
	body = function(set, system, msgs, maxTokens)
		return table.concat({
			'{"model":', A.JsonString(set.model), ',"max_completion_tokens":', string.format("%d", maxTokens),
			set.effort and (',"reasoning_effort":' .. A.JsonString(set.effort)) or "",
			',"messages":[{"role":"system","content":', A.JsonString(system), "},", messagesJson(msgs), "]}",
		})
	end,
	parse = function(code, t)
		local r = { ok = false, inTok = 0, outTok = 0, cachedTok = 0 }
		if istable(t) and istable(t.usage) then
			r.inTok, r.outTok = tok(t.usage.prompt_tokens), tok(t.usage.completion_tokens)
			local d = t.usage.prompt_tokens_details
			if istable(d) then r.cachedTok = math.min(r.inTok, tok(d.cached_tokens)) end
		end
		if code ~= 200 then
			local err = istable(t) and istable(t.error) and t.error or {}
			local kind = tostring(err.code or err.type or "")
			r.reason = "http_" .. tostring(code) .. (kind ~= "" and (":" .. kind) or "")
			r.fatal = code == 401 or code == 403 or kind == "insufficient_quota"
			return r
		end
		if not istable(t) then r.reason = "bad_json" return r end
		local choice = istable(t.choices) and t.choices[1]
		local msg = istable(choice) and choice.message
		if not istable(msg) then r.reason = "bad_json" return r end
		if isstring(msg.refusal) or choice.finish_reason == "content_filter" then r.reason = "refusal" return r end
		r.text = isstring(msg.content) and msg.content or ""
		if r.text:gsub("%s", "") == "" then r.reason = "empty:" .. tostring(choice.finish_reason) return r end
		r.ok = true
		return r
	end,
}

-- Estimated cost of one request in USD. Cached input tokens use priceCached when given.
function A.CostOf(inTok, outTok, priceIn, priceOut, cachedTok, priceCached)
	inTok, cachedTok = tok(inTok), tok(cachedTok)
	if cachedTok > inTok then cachedTok = inTok end
	priceCached = tonumber(priceCached) or priceIn
	return ((inTok - cachedTok) * priceIn + cachedTok * priceCached + tok(outTok) * priceOut) / 1000000
end
