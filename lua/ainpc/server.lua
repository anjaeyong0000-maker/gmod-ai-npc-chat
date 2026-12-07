-- gmod-ai-npc-chat: server side (settings, HTTP, limits, chat input, delivery, commands)
--
-- Safety design:
--   * A model reply only ever reaches A.Deliver, which shows text to one player. No file in
--     this addon reads a reply as a command or calls anything that changes money, items or
--     progress. Whatever an NPC says, game state cannot change because of it.
--   * Players never call the provider directly. The key and the prompts stay on the server.
--   * Without settings.txt and key.txt the addon stays off and NPCs answer nothing.
--   * Failures, timeouts and limits fall back to the NPC's fixed lines. The game never waits.
--   * Limits are per player and per server, not per NPC: cooldown, one request in flight,
--     requests per day, requests per minute, estimated cost per month.
local A = AINPC
local C = A.Config

util.AddNetworkString("ainpc_ask")    -- client -> server: npc id, text
util.AddNetworkString("ainpc_reply")  -- server -> client: npc id, npc name, lines

local cvOn = CreateConVar("ainpc_enabled", "1", FCVAR_ARCHIVE, "AI NPC chat on/off (also needs data/ainpc/settings.txt and key.txt)")

-- The key is kept only in this local table. It is never put in a global or printed.
local settings, offReason = nil, "settings not read yet"

function A.Enabled() return settings ~= nil and cvOn:GetBool() end

---------------------------------------------------------------------------
-- Who may talk to whom
---------------------------------------------------------------------------
function A.CanTalk(def, ply)
	if not def.canTalk then return true end
	local ok, yes = pcall(def.canTalk, ply)
	return ok and yes == true
end

function A.TalkableNpcs(ply)
	local list = {}
	for _, id in ipairs(A.NpcOrder) do
		if A.CanTalk(A.Npcs[id], ply) then list[#list + 1] = A.Npcs[id] end
	end
	return list
end

---------------------------------------------------------------------------
-- Settings (settings.txt) and key (key.txt)
---------------------------------------------------------------------------
local function useSettings(t)
	local p = A.Providers[tostring(t.provider or ""):lower()]
	if not p then return false, "provider missing or unknown (anthropic, openai)" end
	local model = tostring(t.model or "")
	if not model:match("^[%w%-%._:/]+$") then return false, "model missing" end
	if not A.ValidKey(t.key) then return false, "key missing or malformed" end
	local effort = t.effort and tostring(t.effort):lower() or nil
	if effort and not effort:match("^[a-z]+$") then effort = nil end
	settings = {
		provider = tostring(t.provider):lower(), model = model, key = tostring(t.key), effort = effort,
		thinkingOff = tostring(t.thinking or ""):lower() == "off",
		priceIn = tonumber(t.price_in) or C.FallbackPriceIn,
		priceOut = tonumber(t.price_out) or C.FallbackPriceOut,
		priceCached = tonumber(t.price_cached),
		priced = tonumber(t.price_in) ~= nil and tonumber(t.price_out) ~= nil,
	}
	offReason = nil
	return true
end

function A.Reload()
	settings, offReason = nil, nil
	local ok, why
	local txt = file.Read(C.SettingsFile, "DATA")
	if not txt then
		ok, why = false, "no settings file (data/" .. C.SettingsFile .. ")"
	else
		local t = A.ParseSettings(txt)
		if t.key then
			ok, why = false, "settings.txt contains a key line. Move the key to data/" .. C.KeyFile .. " and delete that line"
		else
			local keyText = file.Read(C.KeyFile, "DATA")
			t.key = A.ParseKeyFile(keyText)
			if not t.key then
				ok, why = false, (keyText and "key file is empty (data/" or "no key file (data/") .. C.KeyFile .. ")"
			else
				ok, why = useSettings(t)
			end
		end
	end
	if not ok then offReason = why end
	return ok, why
end

-- For tests: put fake settings in (a table with provider, model, key ...) or clear them (nil).
function A.SetSettingsForTest(t)
	settings, offReason = nil, "cleared by a test"
	if not t then return false end
	local ok, why = useSettings(t)
	if not ok then offReason = why end
	return ok, why
end

---------------------------------------------------------------------------
-- Usage this month (what the monthly cap looks at)
---------------------------------------------------------------------------
local usageDirty = false

local function rollMonth()
	local month = os.date("%Y-%m")
	if not A.Usage or A.Usage.month ~= month then
		A.Usage = { month = month, calls = 0, fails = 0, inTok = 0, outTok = 0, usd = 0 }
		usageDirty = true
	end
end

local function loadUsage()
	local t = util.JSONToTable(file.Read(C.UsageFile, "DATA") or "") or {}
	if isstring(t.month) then
		A.Usage = { month = t.month, calls = A.Tok(t.calls), fails = A.Tok(t.fails), inTok = A.Tok(t.inTok), outTok = A.Tok(t.outTok), usd = math.max(0, tonumber(t.usd) or 0) }
	end
	rollMonth()
end

function A.SaveUsage()
	if not (usageDirty and A.Usage) then return end
	usageDirty = false
	local u = A.Usage
	file.CreateDir(C.DataDir)
	file.Write(C.UsageFile, ('{"month":%s,"calls":%d,"fails":%d,"inTok":%d,"outTok":%d,"usd":%.6f}'):format(
		A.JsonString(u.month), u.calls, u.fails, u.inTok, u.outTok, u.usd))
end

function A.Cost() rollMonth() return A.Usage.usd end

local function account(r, set)
	rollMonth()
	local u = A.Usage
	local usd = A.CostOf(r.inTok, r.outTok, set.priceIn, set.priceOut, r.cachedTok, set.priceCached)
	u.calls = u.calls + 1
	if not r.ok then u.fails = u.fails + 1 end
	u.inTok, u.outTok = u.inTok + r.inTok, u.outTok + r.outTok
	u.usd = u.usd + usd
	usageDirty = true
	timer.Create("ainpc_save_soon", 2, 1, A.SaveUsage)
	return usd
end

-- Optional log, one JSON object per line. Off unless Config.LogFile is set, because it
-- stores what players wrote and their SteamIDs.
function A.Log(e)
	local f = C.LogFile
	if not f then return end
	if (file.Size(f, "DATA") or 0) > C.LogMaxBytes then
		file.Delete(f .. ".old.txt")
		file.Rename(f, f .. ".old.txt")
	end
	file.Append(f, A.JsonEncode({ t = os.date("%Y-%m-%d %H:%M:%S"), npc = e.npc, sid = "s" .. tostring(e.sid), nick = e.nick,
		status = e.status, ms = e.ms or 0, ["in"] = e.inTok or 0, out = e.outTok or 0, q = e.q, a = e.a }) .. "\n")
end

---------------------------------------------------------------------------
-- Sending a request. Tests replace A.Transport with a fake (no cost).
-- cb(code, text): code 0 = connection failure or timeout
---------------------------------------------------------------------------
function A.Transport(url, headers, body, cb)
	local done = false
	local function finish(code, text)
		if done then return end
		done = true
		cb(code, text)
	end
	local queued = HTTP({
		url = url, method = "POST", type = "application/json", body = body, headers = headers, timeout = C.Timeout,
		success = function(code, text) finish(tonumber(code) or 0, text) end,
		failed = function(reason) finish(0, tostring(reason)) end,
	})
	if not queued then finish(0, "queue_failed") return end
	-- In case neither callback fires, so the player's "waiting for a reply" state is released.
	timer.Simple(C.Timeout + 5, function() finish(0, "timeout") end)
end

-- onDone(r, ms) with r = provider parse result + usd
function A.Request(system, msgs, onDone)
	local set = settings
	if not set then onDone({ ok = false, reason = "off", inTok = 0, outTok = 0, cachedTok = 0, usd = 0 }, 0) return end
	local p = A.Providers[set.provider]
	local t0 = SysTime()
	A.Transport(p.url, p.headers(set.key), p.body(set, system, msgs, C.MaxTokens), function(code, text)
		local r
		if code == 0 then
			r = { ok = false, reason = "net:" .. tostring(text), inTok = 0, outTok = 0, cachedTok = 0 }
		else
			local okParse, parsed = pcall(p.parse, code, util.JSONToTable(tostring(text or "")))
			r = okParse and parsed or { ok = false, reason = "parse_error", inTok = 0, outTok = 0, cachedTok = 0 }
		end
		local ms = math.floor((SysTime() - t0) * 1000)
		r.usd = account(r, set)
		if r.fatal and settings == set then
			-- Wrong key or no credit: stay off until the files are fixed and ainpc_reload is run.
			settings, offReason = nil, "provider refused (" .. tostring(r.reason) .. "); check key and credit, then ainpc_reload"
			print("[ainpc] turned off: " .. offReason)
		end
		onDone(r, ms)
	end)
end

---------------------------------------------------------------------------
-- Delivery. Replace AINPC.Deliver to show replies in your own UI (a phone, a dialog box).
-- lines = list of short messages, fixed = true for the card's fixed lines.
---------------------------------------------------------------------------
function A.Deliver(ply, def, lines, fixed)
	net.Start("ainpc_reply")
	net.WriteString(def.id)
	net.WriteString(def.name)
	net.WriteUInt(math.min(#lines, 8), 4)
	for i = 1, math.min(#lines, 8) do net.WriteString(lines[i]) end
	net.Send(ply)
end

local function sayFixed(ply, def, kind)
	local list = def.fixed[kind] or def.fixed.error
	A.Deliver(ply, def, { list[math.random(#list)] }, true)
end

---------------------------------------------------------------------------
-- Asking
---------------------------------------------------------------------------
A.Sessions = A.Sessions or {}   -- [sid] = { nextAt, busy, toldBudget }
A.History = A.History or {}     -- [sid][npc id] = { { q, a }, ... } (memory only, cleared on disconnect)
A.Minute = A.Minute or { at = -1, n = 0 }

function A.DayKey() return os.date("%Y-%m-%d") end

-- Requests per player per day. Survives reconnects and restarts (Config.DailyFile).
local function saveDaily()
	local d = A.Daily
	if not d then return end
	local counts, told = {}, {}
	-- "s" prefix: numeric keys would be turned into numbers on load and break SteamID64s
	for sid, n in pairs(d.counts) do counts["s" .. sid] = n end
	for sid in pairs(d.told) do told["s" .. sid] = true end
	file.CreateDir(C.DataDir)
	file.Write(C.DailyFile, A.JsonEncode({ day = d.day, counts = counts, told = told }))
end

local function loadDaily()
	local today = A.DayKey()
	local d = { day = today, counts = {}, told = {} }
	local raw = util.JSONToTable(file.Read(C.DailyFile, "DATA") or "") or {}
	if raw.day == today then
		for k, n in pairs(istable(raw.counts) and raw.counts or {}) do d.counts[(tostring(k):gsub("^s", ""))] = A.Tok(n) end
		for k in pairs(istable(raw.told) and raw.told or {}) do d.told[(tostring(k):gsub("^s", ""))] = true end
	end
	A.Daily = d
end

local function daily()
	if not A.Daily then loadDaily() end
	local today = A.DayKey()
	if A.Daily.day ~= today then
		A.Daily = { day = today, counts = {}, told = {} }
		saveDaily()
	end
	return A.Daily
end
A.DailyTable = daily

local function sidOf(ply) return ply:SteamID64() or ("ent" .. ply:EntIndex()) end
A.SidOf = sidOf

local function cleanNick(nick) return A.Unbracket(A.CleanInput(nick, 32)) end

local function history(sid, npc)
	A.History[sid] = A.History[sid] or {}
	A.History[sid][npc] = A.History[sid][npc] or {}
	return A.History[sid][npc]
end

-- Returns a status word and the npc id. "sent" means a request went out.
-- Other words: invalid, off, unknown_npc, not_allowed, cooldown, busy, empty, daily, budget, rate
function A.Ask(ply, npcId, raw)
	if not (IsValid(ply) and ply:IsPlayer()) then return "invalid" end
	if not A.Enabled() then return "off" end
	local def = A.Npcs[tostring(npcId or "")]
	if not def then return "unknown_npc" end
	if not A.CanTalk(def, ply) then return "not_allowed", def.id end

	-- Cheap checks first. Cooldown and "busy" drop the message silently (no reply to spam).
	local sid = sidOf(ply)
	local sess = A.Sessions[sid]
	if not sess then
		sess = { nextAt = 0, busy = false }
		A.Sessions[sid] = sess
	end
	local now = CurTime()
	if now < sess.nextAt then return "cooldown", def.id end
	if sess.busy then return "busy", def.id end
	local text = A.Unbracket(A.CleanInput(raw, C.MaxChars))
	if text == "" then return "empty", def.id end
	sess.nextAt = now + C.Cooldown

	local today = daily()
	if (today.counts[sid] or 0) >= C.DailyPerPlayer then
		if not today.told[sid] then
			today.told[sid] = true
			saveDaily()
			sayFixed(ply, def, "daily")
		end
		return "daily", def.id
	end
	if A.Cost() >= C.MonthlyUsd then
		if not sess.toldBudget then
			sess.toldBudget = true
			sayFixed(ply, def, "budget")
		end
		return "budget", def.id
	end
	local minute = math.floor(now / 60)
	if A.Minute.at ~= minute then A.Minute = { at = minute, n = 0 } end
	if A.Minute.n >= C.PerMinuteServer then
		sayFixed(ply, def, "error")
		return "rate", def.id
	end
	A.Minute.n = A.Minute.n + 1
	today.counts[sid] = (today.counts[sid] or 0) + 1
	saveDaily() -- written right away so a restart cannot reset the count

	local nick = ply:Nick()
	local ctx = { def = def, ply = ply, sid = sid, nick = cleanNick(nick) }
	local msgs = {}
	local hist = history(sid, def.id)
	for _, turn in ipairs(hist) do
		msgs[#msgs + 1] = { role = "user", text = turn.q }
		msgs[#msgs + 1] = { role = "assistant", text = turn.a }
	end
	msgs[#msgs + 1] = { role = "user", text = text }

	sess.busy = true
	local epoch = sess.epoch or 0
	A.Request(A.BuildSystem(def, ctx), msgs, function(r, ms)
		sess.busy = false
		local status, answer = r.reason or "error", ""
		local lines = r.ok and A.CleanReply(r.text, C) or {}
		local here = IsValid(ply) and (sess.epoch or 0) == epoch -- same connection as when asked
		if #lines > 0 then
			status, answer = "ok", table.concat(lines, " ")
			if here then
				hist[#hist + 1] = { q = text, a = answer }
				while #hist > C.HistoryTurns do table.remove(hist, 1) end
				-- The only place a model reply goes: text shown to this player.
				A.Deliver(ply, def, lines, false)
			end
		elseif here then
			sayFixed(ply, def, r.reason == "refusal" and "refusal" or "error")
		end
		A.Log({ npc = def.id, sid = sid, nick = nick, status = status, ms = ms, inTok = r.inTok, outTok = r.outTok, q = text, a = answer })
	end)
	return "sent", def.id
end

-- Forgets the conversation history of a player (all NPCs, or one).
function A.ForgetHistory(ply, npcId)
	local sid = sidOf(ply)
	if npcId then
		if A.History[sid] then A.History[sid][npcId] = nil end
	else
		A.History[sid] = nil
	end
end

---------------------------------------------------------------------------
-- Input: net message (for custom UIs) and chat command
---------------------------------------------------------------------------
net.Receive("ainpc_ask", function(len, ply)
	-- Far larger than an id (32 bytes) plus MaxChars characters of up to 4 bytes: not read at all.
	if len > (32 + C.MaxChars * 4 + 16) * 8 then return end
	local npc = A.CleanInput(net.ReadString(), 32)
	A.Ask(ply, npc, net.ReadString())
end)

local STATUS_HELP = {
	off = "AI chat is off on this server.",
	unknown_npc = "Unknown NPC.",
	not_allowed = "That NPC is not answering you.",
	cooldown = "Wait a few seconds before sending again.",
	busy = "Still waiting for the last reply.",
	empty = "Write something after the NPC id.",
}

hook.Add("PlayerSay", "ainpc_chat_command", function(ply, text)
	local cmd = C.ChatCommand
	if not cmd or not isstring(text) then return end
	if text:sub(1, #cmd + 1):lower() ~= cmd:lower() .. " " and text:lower() ~= cmd:lower() then return end
	local npc, msg = text:sub(#cmd + 2):match("^%s*(%S*)%s*(.-)%s*$")
	if not npc or npc == "" then
		local ids = {}
		for _, def in ipairs(A.TalkableNpcs(ply)) do ids[#ids + 1] = def.id .. " (" .. def.name .. ")" end
		ply:ChatPrint(cmd .. " <npc> <message>. NPCs: " .. (#ids > 0 and table.concat(ids, ", ") or "none"))
		return ""
	end
	local status = A.Ask(ply, npc:lower(), msg)
	if STATUS_HELP[status] then ply:ChatPrint("[ainpc] " .. STATUS_HELP[status]) end
	return "" -- never show the command in public chat
end)

hook.Add("PlayerDisconnected", "ainpc", function(ply)
	local sid = sidOf(ply)
	if A.Sessions[sid] then A.Sessions[sid].epoch = (A.Sessions[sid].epoch or 0) + 1 end
	A.Sessions[sid] = nil
	A.History[sid] = nil
end)

---------------------------------------------------------------------------
-- Probe (one real request, costs money) and console commands (server console only)
---------------------------------------------------------------------------
-- opts = { history = { {q, a}, ... }, extra = { section text, ... }, nick = "..." }
function A.Probe(npcId, text, cb, opts)
	opts = opts or {}
	local none = { ok = false, inTok = 0, outTok = 0, cachedTok = 0, usd = 0 }
	if not settings then none.reason = "off: " .. tostring(offReason) cb(none, 0) return end
	local def = A.Npcs[npcId or A.NpcOrder[1] or ""]
	if not def then none.reason = "no such NPC" cb(none, 0) return end
	text = A.Unbracket(A.CleanInput(text or "", C.MaxChars))
	if text == "" then text = def.probeQuestion or "hi" end
	local ctx = { def = def, nick = cleanNick(opts.nick or "tester"), probe = true, extra = opts.extra }
	local msgs = {}
	for _, turn in ipairs(opts.history or {}) do
		msgs[#msgs + 1] = { role = "user", text = A.Unbracket(A.CleanInput(turn.q, C.MaxChars)) }
		msgs[#msgs + 1] = { role = "assistant", text = turn.a }
	end
	msgs[#msgs + 1] = { role = "user", text = text }
	A.Request(A.BuildSystem(def, ctx), msgs, cb)
end

function A.StatusLines()
	rollMonth()
	local u, set = A.Usage, settings
	local names = {}
	for _, id in ipairs(A.NpcOrder) do names[#names + 1] = A.Npcs[id].name .. " (" .. id .. ", " .. A.Npcs[id].lang .. ")" end
	return {
		("enabled: %s%s"):format(A.Enabled() and "yes" or "no", offReason and (" (" .. offReason .. ")") or (cvOn:GetBool() and "" or " (ainpc_enabled 0)")),
		set and ("provider %s, model %s%s, price in $%s out $%s per 1M tokens%s"):format(set.provider, set.model,
			set.effort and (", effort " .. set.effort) or "", set.priceIn, set.priceOut, set.priced and "" or " (not set; using high fallback prices)") or "provider: none",
		("this month (%s): %d requests (%d failed), %d in / %d out tokens, estimated $%.4f of $%s"):format(u.month, u.calls, u.fails, u.inTok, u.outTok, u.usd, C.MonthlyUsd),
		("limits: cooldown %ds, %d per player per day, %d per minute, %d characters"):format(C.Cooldown, C.DailyPerPlayer, C.PerMinuteServer, C.MaxChars),
		"NPCs: " .. (#names > 0 and table.concat(names, ", ") or "none"),
	}
end

concommand.Add("ainpc_status", function(ply)
	if IsValid(ply) then return end
	for _, line in ipairs(A.StatusLines()) do print("[ainpc] " .. line) end
end)

concommand.Add("ainpc_reload", function(ply)
	if IsValid(ply) then return end
	local ok, why = A.Reload()
	print("[ainpc] settings reloaded: " .. (ok and "on" or ("off: " .. tostring(why))))
end)

concommand.Add("ainpc_probe", function(ply, _, args)
	if IsValid(ply) then return end
	local npc = args[1]
	local text = table.concat(args, " ", 2)
	print("[ainpc] sending one real request (this costs money)...")
	A.Probe(npc, text, function(r, ms)
		print(("[ainpc] probe: %s, %dms, %d in / %d out tokens, ~$%.5f"):format(r.ok and "ok" or ("failed: " .. tostring(r.reason)), ms, r.inTok, r.outTok, r.usd or 0))
		if r.ok then
			for _, line in ipairs(A.CleanReply(r.text)) do print("[ainpc]   " .. line) end
		end
	end)
end)

timer.Create("ainpc_save", 60, 0, A.SaveUsage)
hook.Add("ShutDown", "ainpc", function() A.SaveUsage() end)

if A.Usage then rollMonth() else loadUsage() end
if not A.Daily then loadDaily() end
