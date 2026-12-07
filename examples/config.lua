-- Copy this file to lua/ainpc/config.lua (in this addon or your own) to change settings.
-- It is read before the defaults are filled in, so only set what you want to change.
-- Provider, model and prices are not set here: they go in garrysmod/data/ainpc/settings.txt.
AINPC.Config = AINPC.Config or {}
local C = AINPC.Config

C.MonthlyUsd = 5          -- stop at about $5 of estimated cost per month
C.DailyPerPlayer = 30     -- requests per player per day
C.Cooldown = 4            -- seconds between messages of one player
C.ChatCommand = "!talk"   -- set to false to turn off the chat command
-- C.LogFile = "ainpc/log.txt"   -- logs every exchange, including player messages and SteamIDs
-- C.CrisisLine = "988 (US)"     -- number the NPCs give when a player talks about self-harm
-- C.LoadExamples = false        -- do not load the example NPCs that come with the addon
