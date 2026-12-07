-- A small fake of the Garry's Mod server API, enough to load gmod-ai-npc-chat with LuaJIT.
-- Time only moves when a test calls fake.advance(seconds). HTTP never leaves the process:
-- requests are queued in fake.http and answered by the test.
local fake = {}

fake.now = 1000.0
fake.date = { year = 2026, month = 12, day = 7, hour = 12, min = 0, sec = 0 }
fake.data, fake.lua = {}, {}
fake.printed, fake.commands, fake.hooks, fake.receivers = {}, {}, {}, {}
fake.timers, fake.simple = {}, {}
fake.convars, fake.netStrings = {}, {}
fake.sent = {}    -- net messages sent to players: { ply, name, values }
fake.http = {}    -- pending HTTP requests

function isstring(v) return type(v) == "string" end
function istable(v) return type(v) == "table" end
function SysTime() return fake.now end
function CurTime() return fake.now end

local realos = os
os = setmetatable({
	date = function(fmt, t)
		if t then return realos.date(fmt, t) end
		return realos.date(fmt, realos.time(fake.date))
	end,
	time = function(t) return realos.time(t or fake.date) end,
}, { __index = realos })

local realPrint = print
function print(...)
	local parts = {}
	for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
	fake.printed[#fake.printed + 1] = table.concat(parts, "\t")
	if os.getenv("AINPC_ECHO") == "1" then realPrint(...) end
end

local seed = 1
math.random = function(n) seed = seed % 7 + 1 return n and ((seed - 1) % n) + 1 or 0.5 end

file = {
	CreateDir = function() end,
	Exists = function(p, where)
		if where == "LUA" then return fake.lua[p] ~= nil end
		return fake.data[p] ~= nil
	end,
	Read = function(p) return fake.data[p] end,
	Write = function(p, s) fake.data[p] = s end,
	Append = function(p, s) fake.data[p] = (fake.data[p] or "") .. s end,
	Delete = function(p) fake.data[p] = nil end,
	Rename = function(a, b) fake.data[b] = fake.data[a] fake.data[a] = nil end,
	Size = function(p) return fake.data[p] and #fake.data[p] or nil end,
	Find = function(pattern, where)
		local dir, mask = string.match(pattern, "^(.*)/([^/]*)$")
		local lpat = "^" .. string.gsub(string.gsub(mask, "%.", "%%."), "%*", ".*") .. "$"
		local out = {}
		for p in pairs(where == "LUA" and fake.lua or fake.data) do
			local d, f = string.match(p, "^(.*)/([^/]*)$")
			if d == dir and string.find(f, lpat) then out[#out + 1] = f end
		end
		table.sort(out)
		return out, {}
	end,
}

function include(p)
	local src = fake.lua[p]
	if not src then error("include: no such Lua file " .. p, 2) end
	local chunk, err
	if type(src) == "table" then chunk, err = loadstring(src.source, "@" .. p) else chunk, err = loadfile(src) end
	if not chunk then error(err, 2) end
	return chunk()
end

timer = {
	Create = function(name, delay, reps, fn) fake.timers[name] = { delay = delay, fn = fn, due = fake.now + delay, reps = reps } end,
	Simple = function(delay, fn) fake.simple[#fake.simple + 1] = { due = fake.now + delay, fn = fn } end,
}
function fake.advance(sec)
	local steps = math.max(1, math.floor(sec / 0.25 + 0.5))
	for _ = 1, steps do
		fake.now = fake.now + 0.25
		local due = {}
		for i = #fake.simple, 1, -1 do
			if fake.simple[i].due <= fake.now then due[#due + 1] = table.remove(fake.simple, i) end
		end
		table.sort(due, function(a, b) return a.due < b.due end)
		for _, t in ipairs(due) do t.fn() end
		for name, t in pairs(fake.timers) do
			if t.due <= fake.now then
				t.fn()
				if t.reps == 1 then fake.timers[name] = nil else t.due = fake.now + t.delay end
			end
		end
	end
end

FCVAR_ARCHIVE = 128
function CreateConVar(name, default)
	if fake.convars[name] == nil then fake.convars[name] = default end
	return { GetBool = function() return tonumber(fake.convars[name]) == 1 end }
end

concommand = { Add = function(name, fn) fake.commands[name] = fn end }
hook = {
	Add = function(event, id, fn) fake.hooks[event] = fake.hooks[event] or {} fake.hooks[event][id] = fn end,
	Run = function(event, ...)
		for _, fn in pairs(fake.hooks[event] or {}) do
			local r = fn(...)
			if r ~= nil then return r end
		end
	end,
}

function IsValid(x)
	if x == nil then return false end
	if type(x) == "table" and x.valid ~= nil then return x.valid end
	return true
end

-- net: writes are collected per message; reads replay values set by fake.netIn
local outgoing
net = {
	Start = function(name) outgoing = { name = name, values = {} } end,
	WriteString = function(s) table.insert(outgoing.values, s) end,
	WriteUInt = function(n) table.insert(outgoing.values, n) end,
	Send = function(ply) fake.sent[#fake.sent + 1] = { ply = ply, name = outgoing.name, values = outgoing.values } end,
	Receive = function(name, fn) fake.receivers[name] = fn end,
	ReadString = function() return table.remove(fake.netIn, 1) end,
}
function fake.netSend(name, ply, values, bits)
	fake.netIn = values
	fake.receivers[name](bits or 64, ply)
end

util = {
	AddNetworkString = function(s) fake.netStrings[s] = true end,
}

---------------------------------------------------------------------------
-- JSON reader standing in for util.JSONToTable (numeric-looking keys become numbers, like GMod)
---------------------------------------------------------------------------
local function utf8char(cp)
	if cp < 0x80 then return string.char(cp) end
	if cp < 0x800 then return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64) end
	return string.char(0xE0 + math.floor(cp / 4096), 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
end
function fake.jsonDecode(s)
	local i = 1
	local function ws() i = s:find("%S", i) or #s + 1 end
	local value
	local function str()
		local out = {}
		i = i + 1
		while true do
			local c = s:sub(i, i)
			if c == "" then error("unterminated string") end
			if c == '"' then i = i + 1 return table.concat(out) end
			if c == "\\" then
				local e = s:sub(i + 1, i + 1)
				if e == "u" then out[#out + 1] = utf8char(tonumber(s:sub(i + 2, i + 5), 16)) i = i + 6
				else out[#out + 1] = ({ n = "\n", r = "\r", t = "\t", b = "\b", f = "\f" })[e] or e i = i + 2 end
			else out[#out + 1] = c i = i + 1 end
		end
	end
	function value()
		ws()
		local c = s:sub(i, i)
		if c == "{" then
			local t = {}
			i = i + 1 ws()
			if s:sub(i, i) == "}" then i = i + 1 return t end
			while true do
				ws() local k = str() ws()
				assert(s:sub(i, i) == ":", "expected :") i = i + 1
				t[tonumber(k) or k] = value() ws()
				local d = s:sub(i, i) i = i + 1
				if d == "}" then return t end
				assert(d == ",", "expected ,")
			end
		elseif c == "[" then
			local t = {}
			i = i + 1 ws()
			if s:sub(i, i) == "]" then i = i + 1 return t end
			while true do
				t[#t + 1] = value() ws()
				local d = s:sub(i, i) i = i + 1
				if d == "]" then return t end
				assert(d == ",", "expected ,")
			end
		elseif c == '"' then return str()
		elseif s:sub(i, i + 3) == "true" then i = i + 4 return true
		elseif s:sub(i, i + 4) == "false" then i = i + 5 return false
		elseif s:sub(i, i + 3) == "null" then i = i + 4 return nil
		else
			local num = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", i)
			if not num or num == "" then error("bad json at " .. i) end
			i = i + #num
			return tonumber(num)
		end
	end
	local ok, v = pcall(value)
	if ok then return v end
	return nil
end
util.JSONToTable = fake.jsonDecode

---------------------------------------------------------------------------
-- HTTP: queued; the test answers with fake.answer(code, body)
---------------------------------------------------------------------------
function HTTP(req)
	fake.http[#fake.http + 1] = req
	return true
end
function fake.answer(code, body, idx)
	local req = table.remove(fake.http, idx or 1)
	assert(req, "no pending HTTP request")
	if code == 0 then req.failed(body) else req.success(code, body, {}) end
	return req
end

---------------------------------------------------------------------------
-- Players
---------------------------------------------------------------------------
fake.players = {}
local nextIndex = 1
function fake.newPlayer(nick, sid)
	local ply = { valid = true, nick = nick, sid = sid, chat = {}, hp = 100, idx = nextIndex }
	nextIndex = nextIndex + 1
	function ply:Nick() return self.nick end
	function ply:SteamID64() return self.sid end
	function ply:IsPlayer() return true end
	function ply:EntIndex() return self.idx end
	function ply:Health() return self.hp end
	function ply:ChatPrint(s) self.chat[#self.chat + 1] = s end
	fake.players[#fake.players + 1] = ply
	return ply
end
function fake.disconnect(ply)
	hook.Run("PlayerDisconnected", ply)
	ply.valid = false
end
player = { GetAll = function() return fake.players end }

-- Replies delivered to a player through the default net message.
function fake.replies(ply)
	local out = {}
	for _, m in ipairs(fake.sent) do
		if m.ply == ply and m.name == "ainpc_reply" then
			local v = m.values
			for k = 4, 3 + v[3] do out[#out + 1] = v[2] .. ": " .. v[k] end
		end
	end
	return out
end

return fake
