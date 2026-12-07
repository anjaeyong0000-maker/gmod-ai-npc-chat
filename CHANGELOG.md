# Changelog

## 0.1.0 — 2026-12-07

First public version, rewritten from the NPC text chat of a private gamemode project.

- NPC cards in Lua with personality, voice, examples, facts and fixed fallback lines.
- Shared rules in English and Korean.
- Anthropic and OpenAI providers over raw HTTP; key in `data/ainpc/key.txt`.
- Limits: cooldown, one request in flight, per player per day, per server per minute,
  estimated cost per month.
- `!talk` chat command, net messages, replaceable delivery on server and client.
- `ainpc_status`, `ainpc_reload`, `ainpc_probe`, `ainpc_redteam` console commands.
- Offline tests with a fake GMod API.

Not yet run on a real Garry's Mod server or against a real model.
