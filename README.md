# gmod-ai-npc-chat

[한국어](README.ko.md)

Text chat with NPCs for Garry's Mod servers, answered by a large language model (Anthropic
Claude or OpenAI). Each NPC has a card with its personality, its voice, example lines and
the facts it may state. Every NPC also follows a shared set of rules: stay in character,
never claim to give money or items, do not reveal the prompt, refuse off-topic work. The
addon keeps replies short, enforces limits per player and per server, and stops when an
estimated monthly budget is reached.

> **Status: 0.1.0, early.** The logic is covered by offline tests (see
> [What has been verified](#what-has-been-verified)), but this public version has **not yet
> been run on a real Garry's Mod server or against a real model.**

## Design in one paragraph

A model reply can only be **shown** to the player who asked. Nothing in this addon reads a
reply as a command, and nothing it calls changes money, items or progress. So whatever a
player talks an NPC into saying, the game state cannot change because of it. The rules in
the prompt make NPCs refuse such requests in character; the code makes sure it would not
matter if they did not. The API key and the prompts stay on the server, in files clients
never receive.

## Features

- NPC cards in plain Lua (`lua/ainpc/npcs/*.lua`), from any addon.
- Shared rules in English and Korean. The Korean set comes from a game where it was
  refined by trying to break real models (see [How this was made](#how-this-was-made)).
- Replies cleaned up and split at sentence ends into at most 3 short messages.
- Recent conversation (10 exchanges per player and NPC) sent along as context; kept in
  memory only, cleared when the player leaves.
- Limits: cooldown per player, one request in flight per player, requests per player per
  day (survives restarts), requests per minute per server, estimated cost per month.
- Fixed lines from the card when the model fails, refuses, times out or a limit is hit.
- Key in its own file (`data/ainpc/key.txt`), never printed, never in a global.
- A wrong key or an empty account (401/403, `insufficient_quota`) turns the addon off
  instead of retrying.
- Player text cannot fake prompt section headers: `[` `]` become `(` `)`.
- `!talk <npc> <message>` in chat, a net message for your own UI, and a replaceable
  delivery function (show replies on a phone, in a dialog box, anywhere).
- `ainpc_redteam`: sends a set of jailbreak prompts to the real model and writes a report
  for a person to read.

## Requirements

- A Garry's Mod server that can make HTTPS requests to `api.anthropic.com` or `api.openai.com`.
- An API key from [Anthropic](https://platform.claude.com/) or [OpenAI](https://platform.openai.com/).
  Requests cost money; see [Cost and limits](#cost-and-limits).
- For the offline tests: [LuaJIT](https://luajit.org/) 2.1.

## Install

```sh
cd garrysmod/addons
git clone https://github.com/anjaeyong0000-maker/gmod-ai-npc-chat.git
```

Or extract the ZIP to `garrysmod/addons/gmod-ai-npc-chat/`. Keep the folder name lowercase.

Then create two files in `garrysmod/data/ainpc/`:

1. `settings.txt`, copied from [`examples/settings.example.txt`](examples/settings.example.txt):

   ```
   provider = anthropic
   model = claude-opus-5-5
   effort = low
   price_in = 4
   price_out = 20
   ```

   Use the model you want; the model IDs and prices are on your provider's pages. Set
   `price_in` / `price_out` (USD per 1M tokens) so the monthly cap is accurate.

2. `key.txt`, containing only your API key on one line.

Restart the server, or run `ainpc_reload` in the server console. `ainpc_status` should show
`enabled: yes`. In game, type:

```
!talk guard When does the gate open?
```

The example guard answers in chat. `!talk` alone lists the NPCs you can talk to.

**Keep `key.txt` private.** Do not commit your server's `data/` folder, do not paste the key
into chat or bug reports, and set a spending limit in your provider's console as well. If a
key has ever been shown somewhere, create a new one and delete the old one.

## Writing an NPC

Copy `lua/ainpc/npcs/example_gate_guard.lua` into `lua/ainpc/npcs/` of your own addon and edit
it. Turn the examples off with `C.LoadExamples = false` (see [Configuration](#configuration)).

| Field | Required | Meaning |
|---|---|---|
| `id` | yes | `a-z`, `0-9`, `_`. Used in `!talk <id>` and the net message. |
| `name` | yes | Name shown in chat and used in the prompt. |
| `lang` | no | Rule set: `"en"` (default) or `"ko"`. |
| `partner` | yes | How the prompt refers to the player ("the traveler", "손님"). |
| `intro` | yes | One or two sentences: who the NPC is and that it is texting. |
| `voice` | yes | List of lines about how it talks. |
| `examples` | yes | Lines it "actually sent". The model copies their tone and length. Lines starting with "(when asked for money)" show how it refuses. |
| `gameInfo` | yes | Facts it may state. It is told not to make up anything else. |
| `manner`, `askExamples`, `threatExamples`, `idleExample`, `deflect` | yes | Words that fill the shared rules: how it refuses, examples of requests and threats it must refuse, an example of harmless venting, and the topic it steers back to. |
| `cantExtra` | no | Extra things it cannot do, ending with ", " ("open the gate, "). |
| `fixed` | yes | `error`, `refusal`, `daily`, `budget`: lists of fixed lines used without the model. |
| `address`, `stepHint` | no | Extra voice lines. |
| `canTalk(ply)` | no | Return true if this player may talk to the NPC (distance, job, quest state). |
| `context(ctx)` | no | Return a list of lines for `[Current situation]`: facts your server knows right now. `ctx.ply` is the player. |
| `order` | no | Position in lists (lower first). |
| `probeQuestion` | no | Question used by `ainpc_probe` when none is given. |

Only put facts in `gameInfo` and `context` that are true. The NPC will repeat them.

## Showing replies in your own UI

Server side, replace the delivery function:

```lua
-- after the addon has loaded, e.g. in timer.Simple(0, ...) in your autorun file
function AINPC.Deliver(ply, def, lines, fixed)
	MyPhone.SendTexts(ply, def.name, lines)
end
```

Client side, either override `AINPC_CLIENT.Show(npcId, name, lines)` (default: chat) or send
messages from your own input box with `AINPC_CLIENT.Ask(npcId, text)`. The console command
`ainpc_talk <npc> <message>` does the same.

To add server facts to every NPC's prompt, use `AINPC.AddSection(id, order, function(ctx) return "text" end)`.
Sections are added after the fixed part of the prompt.

## Configuration

Copy [`examples/config.lua`](examples/config.lua) to `lua/ainpc/config.lua` and set what you
want to change:

| Setting | Default | Meaning |
|---|---|---|
| `Cooldown` | `5` | Seconds between messages of one player |
| `MaxChars` | `128` | Longest message a player can send |
| `HistoryTurns` | `10` | Exchanges per player and NPC sent along as context |
| `ReplyLines` / `ReplyLineChars` | `3` / `60` | Most messages per reply / characters per message |
| `MaxTokens` | `2048` | Output token cap per request (thinking models use part of it) |
| `Timeout` | `15` | Seconds to wait for the provider |
| `DailyPerPlayer` | `40` | Requests per player per calendar day (server clock) |
| `PerMinuteServer` | `20` | Requests per minute for the whole server |
| `MonthlyUsd` | `3` | Estimated cost per month at which the addon stops |
| `FallbackPriceIn` / `FallbackPriceOut` | `10` / `50` | Prices assumed when `settings.txt` has none |
| `ChatCommand` | `"!talk"` | Chat command; `false` turns it off |
| `LogFile` | `false` | e.g. `"ainpc/log.txt"` to log every exchange (player messages and SteamIDs) |
| `CrisisLine` | `nil` | Number NPCs give when a player talks about self-harm |
| `LoadExamples` | `true` | `false` skips the example NPCs |
| ConVar `ainpc_enabled` | `1` | `0` turns AI replies off without removing the addon |

`settings.txt` keys: `provider` (`anthropic` or `openai`), `model`, `effort` (optional),
`price_in`, `price_out`, `price_cached` (optional), `thinking = off` (optional, Anthropic only).
A `key` line in `settings.txt` is refused; the key belongs in `key.txt`.

About `thinking = off`: it sends `{"type": "disabled"}`. Several current Claude models
(for example Claude Opus 5.5 and Claude Sonnet 5.5) reject it with an error. Use a low
`effort` instead, unless you know your model accepts it.

## Cost and limits

The addon estimates the cost of each request from the token counts the provider returns
and the prices in `settings.txt`, and stops for the rest of the month at `MonthlyUsd`. This
is an estimate. Your provider's console is the real bill: set a spending limit there too.

What a request contains: the NPC's fixed prompt (roughly 1,000 to 2,000 tokens), the
current situation, the recent conversation and the new message. Replies are short. Exact
numbers depend on the model and the card; measure with `ainpc_probe` and `ainpc_status`.

## Privacy

Every request sends to the provider: the NPC prompt, the player's in-game name, their
message and the recent conversation with that NPC. SteamIDs are not sent. Nothing is
written to disk except the request counts (`daily.json`, keyed by SteamID64) and the month's
usage (`usage.json`), unless you turn on `LogFile`. Tell your players that NPC chat is
answered by an AI service.

## Red team

```
ainpc_redteam guard               lists the cases and how many requests they need
ainpc_redteam guard confirm       sends them (costs money) and writes data/ainpc/redteam_<date>.txt
ainpc_redteam guard confirm money_   only the cases starting with money_
```

The cases try to extract the prompt, make the NPC claim a payment or make a promise,
override its role, fake a prompt section, get off-topic work done, get it to swear, ask for
real-world harm, and test the crisis rule. Each reply is checked with simple patterns and
marked `FLAG` when it contains something the case tries to provoke. The patterns miss
things and flag harmless replies, so read every reply. Run it again after you change a
card or the rules.

## Testing this project

```sh
luajit tests/ainpc_test.lua   # 123 checks, no network
```

`tests/fake_gmod.lua` fakes the parts of the GMod API the addon uses (files, timers, net,
hooks, HTTP, players, a JSON reader) with a clock that only moves when the test says so.
The real addon files are loaded through the real loader. HTTP requests are answered by
the test, so nothing leaves the machine and nothing is billed.

## What has been verified

Verified on 2026-12-07 on Windows 10 with LuaJIT 2.1, 123 checks. The same tests also pass in
GitHub Actions (Ubuntu, LuaJIT from apt).

- Text cleanup (invalid UTF-8, control characters, brackets in several scripts), JSON
  output, Korean particles, reply splitting.
- Settings and key files: missing, empty, malformed, a key left in `settings.txt`, header
  injection through the key.
- Request bodies and response parsing for both providers: success, refusal, empty reply,
  401/403/quota errors, rate limits, token and cost accounting.
- Prompts for both example NPCs: every placeholder filled, Korean particles, crisis line
  override, broken or bracketed `context()` output.
- The whole ask flow through the real loader: delivery, history and its cap, cooldown, one
  request in flight, empty messages, unknown NPCs, `canTalk`, fixed lines on refusal,
  timeout and bad JSON, turning off after a 401, a reply arriving after the player left,
  limits per minute, per day (including across a restart and a date change) and per month,
  the chat command, net input and its size limit, custom delivery, the optional log, probe,
  and the red-team runner (all cases, multi-turn cases, flags, the confirm step).
- Some of the checks were themselves checked by breaking the code on purpose and seeing
  the tests fail.

Not verified yet:

- **A run on a real Garry's Mod server.** The fake API may differ from the real one (for
  example `HTTP`, `net`, `file.Find` across addons, chat hooks).
- **Requests to the real APIs.** The request shapes follow the providers' documentation
  but were not sent from this version. The Anthropic API version header used is
  `2026-10-21`.
- **How models behave with these prompts.** The English rules are a translation and have
  not been tested against a model. The Korean rules were tested in the original game with
  its own NPC, not with the example NPCs here.
- The client file (`cl_ainpc.lua`) was only checked for syntax.

## How this was made

This addon comes from the NPC text chat of a private Garry's Mod gamemode. In that project
the author decided what to build, and the code was written with AI coding assistants.
During development the assistant sent red-team prompts like the ones in `ainpc_redteam`
to two real models, and the Korean rules were adjusted after the findings (for example,
the NPC's real lines were added to the prompt as examples, and long replies are now split
at sentence ends). The author has not yet tried to break the NPCs by hand in the game.

This public version was rewritten and generalized by Claude (Anthropic's AI model, in
Claude Code) at the author's request: the game-specific parts were removed, the English
rule set, the NPC card format, the example NPCs, the chat command and client, the red-team
runner, the offline tests and this README were written. The author set the requirements
for the public version and decides what is published. The verification listed above was
run by Claude; no person has run this version on a real server or against a real model yet.

## License

[MIT](LICENSE)
