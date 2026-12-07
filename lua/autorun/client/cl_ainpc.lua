-- gmod-ai-npc-chat: client
-- Shows NPC replies in chat. To use your own UI instead, override AINPC_CLIENT.Show, and send
-- messages with AINPC_CLIENT.Ask(npcId, text).
AINPC_CLIENT = AINPC_CLIENT or {}
local CL = AINPC_CLIENT

CL.NameColor = CL.NameColor or Color(120, 200, 255)
CL.TextColor = CL.TextColor or Color(235, 235, 235)

function CL.Show(npcId, name, lines)
	for _, line in ipairs(lines) do
		chat.AddText(CL.NameColor, "[" .. name .. "] ", CL.TextColor, line)
	end
end

function CL.Ask(npcId, text)
	net.Start("ainpc_ask")
	net.WriteString(tostring(npcId))
	net.WriteString(tostring(text))
	net.SendToServer()
end

net.Receive("ainpc_reply", function()
	local id, name = net.ReadString(), net.ReadString()
	local lines = {}
	for i = 1, net.ReadUInt(4) do lines[i] = net.ReadString() end
	CL.Show(id, name, lines)
end)

-- Console: ainpc_talk <npc id> <message>
concommand.Add("ainpc_talk", function(_, _, args)
	if not args[1] then print("usage: ainpc_talk <npc id> <message>") return end
	CL.Ask(args[1], table.concat(args, " ", 2))
end)
