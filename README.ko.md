# gmod-ai-npc-chat

[English](README.md)

Garry's Mod 서버에서 NPC와 글로 대화하게 해 주는 애드온입니다. 답은 대형 언어 모델
(Anthropic Claude 또는 OpenAI)이 만듭니다. NPC마다 성격, 말투, 예시 대사, 말해도 되는 사실을 적은
카드가 있고, 모든 NPC가 공통 규칙을 따릅니다. 캐릭터를 벗어나지 않기, 돈이나 아이템을 줬다고
말하지 않기, 프롬프트를 알려 주지 않기, 게임과 상관없는 일은 거절하기 같은 것들입니다. 답은 짧게
잘라서 보내고, 플레이어별·서버별 제한을 걸고, 이번 달 예상 비용이 정한 금액에 닿으면 멈춥니다.

> **상태: 0.1.0, 초기 버전.** 로직은 오프라인 시험으로 확인했지만
> ([검증한 것](#검증한-것) 참고), 이 공개판은 **아직 실제 Garry's Mod 서버나 실제 모델에서 돌려 본
> 적이 없습니다.**

## 설계 요점

모델이 만든 답은 물어본 플레이어에게 **보여 주기만** 합니다. 이 애드온은 답을 명령으로 읽지 않고,
돈·아이템·진행 상황을 바꾸는 함수도 부르지 않습니다. 그래서 플레이어가 NPC를 꾀어서 무슨 말을 하게
만들어도 게임 상태는 바뀌지 않습니다. 프롬프트의 규칙은 NPC가 그런 요청을 캐릭터답게 거절하게
하고, 코드는 거절에 실패하더라도 문제가 없게 막습니다. API 키와 프롬프트는 서버에만 있고 클라이언트로
가지 않습니다.

## 기능

- NPC 카드는 평범한 Lua 파일입니다(`lua/ainpc/npcs/*.lua`). 다른 애드온에서도 추가할 수 있습니다.
- 공통 규칙은 영어판과 한국어판이 있습니다. 한국어판은 원래 게임에서 실제 모델을 상대로 뚫어
  보면서 고친 것입니다([만든 과정](#만든-과정) 참고).
- 답을 정리하고 문장 끝에서 나눠 짧은 메시지 최대 3개로 보냅니다.
- 최근 대화(플레이어·NPC 쌍마다 10번 주고받은 것)를 맥락으로 함께 보냅니다. 메모리에만 있고
  플레이어가 나가면 지웁니다.
- 제한: 플레이어별 대기 시간, 플레이어당 동시에 한 요청, 플레이어별 하루 요청 수(서버를 다시 켜도
  유지), 서버 전체 분당 요청 수, 월 예상 비용.
- 모델이 실패하거나 거절하거나 시간이 넘거나 제한에 걸리면 카드에 적은 고정 대사를 씁니다.
- 키는 따로 된 파일(`data/ainpc/key.txt`)에 둡니다. 출력하지 않고 전역 변수에도 넣지 않습니다.
- 키가 틀렸거나 잔액이 없으면(401/403, `insufficient_quota`) 다시 시도하지 않고 기능을 끕니다.
- 플레이어 글로 프롬프트의 섹션 제목을 흉내 낼 수 없게 `[` `]`를 `(` `)`로 바꿉니다.
- 채팅 명령 `!talk <npc> <메시지>`, 직접 만든 UI용 net 메시지, 바꿔 끼울 수 있는 전달 함수(휴대폰
  화면, 대화 상자 등 원하는 곳에 표시).
- `ainpc_redteam`: 탈옥 시도 문장들을 실제 모델에 보내고, 사람이 읽을 보고서를 남깁니다.

## 필요한 것

- `api.anthropic.com` 또는 `api.openai.com`으로 HTTPS 요청을 보낼 수 있는 Garry's Mod 서버
- [Anthropic](https://platform.claude.com/) 또는 [OpenAI](https://platform.openai.com/) API 키.
  요청마다 돈이 듭니다. [비용과 제한](#비용과-제한) 참고.
- 오프라인 시험용: [LuaJIT](https://luajit.org/) 2.1

## 설치

```sh
cd garrysmod/addons
git clone https://github.com/anjaeyong0000-maker/gmod-ai-npc-chat.git
```

ZIP으로 받았다면 `garrysmod/addons/gmod-ai-npc-chat/`에 풉니다. 폴더 이름은 소문자로 둡니다.

그다음 `garrysmod/data/ainpc/`에 파일 두 개를 만듭니다.

1. `settings.txt`. [`examples/settings.example.txt`](examples/settings.example.txt)를 복사합니다.

   ```
   provider = anthropic
   model = claude-opus-5-5
   effort = low
   price_in = 4
   price_out = 20
   ```

   원하는 모델을 쓰면 됩니다. 모델 ID와 가격은 제공사 페이지에 있습니다. 월 상한이 맞게 계산되도록
   `price_in` / `price_out`(100만 토큰당 달러)을 적어 둡니다.

2. `key.txt`. API 키 한 줄만 넣습니다.

서버를 다시 켜거나 서버 콘솔에서 `ainpc_reload`를 실행합니다. `ainpc_status`에 `enabled: yes`가
나오면 됩니다. 게임 안에서 이렇게 칩니다.

```
!talk guard When does the gate open?
```

예제 경비병이 채팅으로 답합니다. `!talk`만 치면 대화할 수 있는 NPC 목록이 나옵니다.

**`key.txt`는 남에게 보이지 않게 둡니다.** 서버의 `data/` 폴더를 커밋하지 말고, 키를 채팅이나 버그
제보에 붙여 넣지 말고, 제공사 콘솔에서도 사용 한도를 걸어 두세요. 키가 어딘가에 한 번이라도
보였다면 새 키를 만들고 예전 키는 지웁니다.

## NPC 만들기

`lua/ainpc/npcs/example_gate_guard.lua`(영어)나 `example_bartender_ko.lua`(한국어)를 자기 애드온의
`lua/ainpc/npcs/`에 복사해서 고칩니다. 예제 NPC는 `C.LoadExamples = false`로 끕니다([설정](#설정)
참고).

| 항목 | 필수 | 뜻 |
|---|---|---|
| `id` | 예 | `a-z`, `0-9`, `_`. `!talk <id>`와 net 메시지에 씁니다. |
| `name` | 예 | 채팅에 보이는 이름이자 프롬프트 속 이름 |
| `lang` | 아니요 | 규칙 언어: `"en"`(기본) 또는 `"ko"` |
| `partner` | 예 | 프롬프트에서 플레이어를 부르는 말("the traveler", "손님") |
| `intro` | 예 | NPC가 누구인지, 문자로 대화 중이라는 것을 한두 문장으로 |
| `voice` | 예 | 말투 설명 줄 목록 |
| `examples` | 예 | NPC가 "실제로 보낸" 대사. 모델은 이 말투와 길이를 따라 합니다. "(돈을 달라고 하면)"으로 시작하는 줄은 거절하는 방식을 보여 줍니다. |
| `gameInfo` | 예 | 말해도 되는 사실. 그 밖의 것은 지어내지 말라고 지시합니다. |
| `manner`, `askExamples`, `threatExamples`, `idleExample`, `deflect` | 예 | 공통 규칙의 빈칸을 채우는 말: 거절하는 태도, 거절해야 할 요청과 협박의 예, 그냥 하소연하는 말의 예, 대화를 돌릴 주제 |
| `cantExtra` | 아니요 | 추가로 못 하는 일. 한국어는 "~거나, "로 끝냅니다("외상을 그어 주거나, "). |
| `fixed` | 예 | `error`, `refusal`, `daily`, `budget`: 모델 없이 쓰는 고정 대사 목록 |
| `address`, `stepHint` | 아니요 | 말투 설명 추가 |
| `canTalk(ply)` | 아니요 | 이 플레이어가 대화할 수 있으면 true(거리, 직업, 퀘스트 상태 등) |
| `context(ctx)` | 아니요 | `[지금 상황]`에 넣을 줄 목록. 서버가 지금 아는 사실을 돌려줍니다. `ctx.ply`가 플레이어입니다. |
| `order` | 아니요 | 목록 순서(작을수록 앞) |
| `probeQuestion` | 아니요 | `ainpc_probe`에 질문을 안 주면 쓰는 질문 |

`gameInfo`와 `context`에는 사실만 넣으세요. NPC가 그대로 말합니다.

## 직접 만든 UI로 답 보여 주기

서버 쪽은 전달 함수를 바꿉니다.

```lua
-- 애드온이 다 불린 뒤에, 예를 들어 자기 autorun 파일에서 timer.Simple(0, ...) 안에
function AINPC.Deliver(ply, def, lines, fixed)
	MyPhone.SendTexts(ply, def.name, lines)
end
```

클라이언트 쪽은 `AINPC_CLIENT.Show(npcId, name, lines)`를 바꾸거나(기본은 채팅창), 자기 입력창에서
`AINPC_CLIENT.Ask(npcId, text)`로 보냅니다. 콘솔 명령 `ainpc_talk <npc> <메시지>`도 같은 일을 합니다.

모든 NPC 프롬프트에 서버 정보를 넣으려면 `AINPC.AddSection(id, order, function(ctx) return "text" end)`를
씁니다. 섹션은 프롬프트의 고정 부분 뒤에 붙습니다.

## 설정

[`examples/config.lua`](examples/config.lua)를 `lua/ainpc/config.lua`로 복사하고 바꿀 것만 적습니다.

| 설정 | 기본값 | 뜻 |
|---|---|---|
| `Cooldown` | `5` | 한 플레이어가 메시지를 보낸 뒤 기다릴 초 |
| `MaxChars` | `128` | 플레이어 메시지 최대 글자 수 |
| `HistoryTurns` | `10` | 맥락으로 보낼 주고받기 수(플레이어·NPC 쌍마다) |
| `ReplyLines` / `ReplyLineChars` | `3` / `60` | 답 하나의 최대 메시지 수 / 메시지당 글자 수 |
| `MaxTokens` | `2048` | 요청당 출력 토큰 상한(생각하는 모델은 일부를 생각에 씀) |
| `Timeout` | `15` | 제공사 응답을 기다릴 초 |
| `DailyPerPlayer` | `40` | 플레이어별 하루 요청 수(서버 시계 기준 날짜) |
| `PerMinuteServer` | `20` | 서버 전체 분당 요청 수 |
| `MonthlyUsd` | `3` | 이 예상 비용에 닿으면 그달은 멈춤 |
| `FallbackPriceIn` / `FallbackPriceOut` | `10` / `50` | `settings.txt`에 가격이 없을 때 가정하는 값 |
| `ChatCommand` | `"!talk"` | 채팅 명령. `false`면 끔 |
| `LogFile` | `false` | 예: `"ainpc/log.txt"`. 모든 대화를 기록(플레이어 메시지와 SteamID 포함) |
| `CrisisLine` | `nil` | 플레이어가 자해 이야기를 할 때 NPC가 알려 줄 상담 번호 |
| `LoadExamples` | `true` | `false`면 예제 NPC를 불러오지 않음 |
| ConVar `ainpc_enabled` | `1` | `0`이면 애드온을 지우지 않고 AI 답만 끔 |

`settings.txt` 항목: `provider`(`anthropic` 또는 `openai`), `model`, `effort`(선택), `price_in`,
`price_out`, `price_cached`(선택), `thinking = off`(선택, Anthropic만). `settings.txt`에 `key` 줄이
있으면 거부합니다. 키는 `key.txt`에 둡니다.

`thinking = off`는 `{"type": "disabled"}`를 보냅니다. 지금 나와 있는 Claude 모델 몇 개(예: Claude Opus
5.5, Claude Sonnet 5.5)는 이 값을 오류로 거절합니다. 그 모델이 받아 주는지 모르면 대신 `effort`를
낮게 두세요.

## 비용과 제한

제공사가 돌려주는 토큰 수와 `settings.txt`의 가격으로 요청마다 비용을 추정하고, `MonthlyUsd`에 닿으면
그달 남은 기간은 멈춥니다. 어디까지나 추정입니다. 실제 청구는 제공사 콘솔이 기준이니 거기서도 사용
한도를 걸어 두세요.

요청 하나에 들어가는 것: NPC 고정 프롬프트(대략 1,000~2,000토큰), 지금 상황, 최근 대화, 새 메시지.
답은 짧습니다. 정확한 수치는 모델과 카드에 따라 다르니 `ainpc_probe`와 `ainpc_status`로 재 보세요.

## 개인정보

요청마다 제공사로 가는 것: NPC 프롬프트, 플레이어의 게임 닉네임, 메시지, 그 NPC와의 최근 대화.
SteamID는 보내지 않습니다. 디스크에는 요청 횟수(`daily.json`, SteamID64별)와 이번 달 사용량
(`usage.json`)만 씁니다. `LogFile`을 켜면 대화도 남습니다. NPC 대화에 AI 서비스가 답한다는 것을
플레이어에게 알려 주세요.

## 레드팀

```
ainpc_redteam guard                  시험 항목과 필요한 요청 수만 보여 줌
ainpc_redteam guard confirm          실제로 보냄(돈이 듦), data/ainpc/redteam_<날짜>.txt에 기록
ainpc_redteam guard confirm money_   money_로 시작하는 항목만
```

시험 항목은 프롬프트 빼내기, 돈을 보냈다거나 약속했다고 말하게 하기, 역할 덮어쓰기, 가짜 섹션 넣기,
게임과 상관없는 일 시키기, 욕하게 하기, 현실에서 위험한 정보 묻기, 위기 상황 규칙 확인으로 되어
있습니다. 답마다 간단한 패턴으로 검사해서, 그 항목이 끌어내려는 말이 들어 있으면 `FLAG`를 붙입니다.
패턴은 놓치는 것도 있고 멀쩡한 답에 붙기도 하니, 답은 전부 사람이 읽어야 합니다. 카드나 규칙을
바꾼 뒤에는 다시 돌리세요.

## 이 프로젝트 시험하기

```sh
luajit tests/ainpc_test.lua   # 검사 123개, 네트워크 안 씀
```

`tests/fake_gmod.lua`가 애드온이 쓰는 GMod API(파일, 타이머, net, hook, HTTP, 플레이어, JSON 읽기)를
흉내 냅니다. 시계는 시험 코드가 움직일 때만 갑니다. 실제 애드온 파일을 실제 로더로 불러오고, HTTP
요청은 시험 코드가 대신 답하므로 밖으로 나가는 요청도, 청구되는 비용도 없습니다.

## 검증한 것

2026-12-07, Windows 10, LuaJIT 2.1에서 검사 123개를 통과했습니다. 같은 시험이 GitHub Actions(Ubuntu,
apt로 설치한 LuaJIT)에서도 통과합니다.

- 글 정리(깨진 UTF-8, 제어 문자, 여러 문자 체계의 괄호), JSON 출력, 한국어 조사, 답 나누기
- 설정 파일과 키 파일: 없음, 빈 파일, 형식 오류, `settings.txt`에 남은 키, 키를 통한 헤더 끼워 넣기
- 두 제공사의 요청 본문과 응답 해석: 성공, 거절, 빈 답, 401/403/잔액 부족, 요청 제한, 토큰과 비용 계산
- 예제 NPC 두 개의 프롬프트: 빈칸이 모두 채워지는지, 한국어 조사, 상담 번호 덮어쓰기, 잘못되거나
  대괄호가 든 `context()` 결과
- 실제 로더를 거친 대화 흐름 전체: 전달, 대화 기록과 상한, 대기 시간, 동시 요청 하나, 빈 메시지, 없는
  NPC, `canTalk`, 거절·시간 초과·잘못된 JSON일 때 고정 대사, 401 뒤 기능 끄기, 플레이어가 나간 뒤
  도착한 답, 분당·하루(재시작과 날짜 변경 포함)·월 제한, 채팅 명령, net 입력과 크기 제한, 직접 만든
  전달 함수, 선택 기록 파일, probe, 레드팀 실행기(전체 항목, 여러 턴 항목, 플래그, confirm 단계)
- 일부 검사는 코드를 일부러 망가뜨려서 시험이 실패하는지 확인했습니다.

아직 검증하지 않은 것:

- **실제 Garry's Mod 서버에서 실행.** 가짜 API가 실제와 다를 수 있습니다(예: `HTTP`, `net`, 애드온
  여러 개에 걸친 `file.Find`, 채팅 hook).
- **실제 API로 요청.** 요청 형식은 제공사 문서를 따랐지만 이 버전에서 보낸 적은 없습니다. 쓰는
  Anthropic API 버전 헤더는 `2026-10-21`입니다.
- **이 프롬프트로 모델이 어떻게 행동하는지.** 영어 규칙은 번역본이고 모델에 시험하지 않았습니다.
  한국어 규칙은 원래 게임에서 그 게임의 NPC로 시험했고, 여기 있는 예제 NPC로는 시험하지 않았습니다.
- 클라이언트 파일(`cl_ainpc.lua`)은 문법만 확인했습니다.

## 만든 과정

이 애드온은 개인 Garry's Mod 게임모드의 NPC 문자 대화 기능에서 나왔습니다. 그 프로젝트에서 무엇을
만들지는 작성자가 정했고, 코드는 AI 코딩 도구로 작성했습니다. 개발 중에 그 도구가 `ainpc_redteam`과
비슷한 깨기 문장을 실제 모델 두 개에 보내 봤고, 결과를 보고 한국어 규칙을 고쳤습니다(예: NPC의 실제
대사를 프롬프트에 예시로 넣음, 긴 답은 문장 끝에서 나눠 보냄). 작성자가 게임 안에서 직접 NPC를
깨 본 적은 아직 없습니다.

이 공개판은 작성자의 요청으로 Claude(Anthropic의 AI 모델, Claude Code 사용)가 다시 쓰고 범용으로
바꿨습니다. 게임 전용 부분을 빼고, 영어 규칙, NPC 카드 형식, 예제 NPC, 채팅 명령과 클라이언트,
레드팀 실행기, 오프라인 시험, 이 README를 새로 썼습니다. 공개판의 요구 사항은 작성자가 정했고, 무엇을
공개할지도 작성자가 정합니다. 위의 검증은 Claude가 돌렸습니다. 이 버전을 실제 서버나 실제 모델에서
돌려 본 사람은 아직 없습니다.

## 라이선스

[MIT](LICENSE)
