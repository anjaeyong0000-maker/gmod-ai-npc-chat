-- gmod-ai-npc-chat: loader (server)
-- lua/ainpc/ is included here and never sent to clients, so prompts and keys stay on the server.
AINPC = AINPC or {}

-- Optional overrides: create lua/ainpc/config.lua (copy examples/config.lua) to change limits.
if file.Exists("ainpc/config.lua", "LUA") then include("ainpc/config.lua") end

include("ainpc/core.lua")
include("ainpc/prompt.lua")
include("ainpc/server.lua")
include("ainpc/redteam.lua")

-- NPC cards: every lua/ainpc/npcs/*.lua of every addon.
local found = file.Find("ainpc/npcs/*.lua", "LUA") or {}
table.sort(found)
for _, f in ipairs(found) do
	local ok, err = pcall(include, "ainpc/npcs/" .. f)
	if not ok then print("[ainpc] could not load NPC card " .. f .. ": " .. tostring(err)) end
end

local ok, why = AINPC.Reload()
print(("[ainpc] %d NPC(s) loaded, AI chat %s"):format(#AINPC.NpcOrder, ok and "on" or ("off: " .. tostring(why))))
