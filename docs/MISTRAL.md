# The Mistral Vibe ACP protocol

Captured from `vibe-acp` 3.2.7 (`mistral-vibe` on PyPI, installed with Mistral's own
`install.sh`) on this machine on 2026-12-19. Everything below was driven by hand over stdio and
recorded line by line, signed out first and then signed in with a Mistral account on the Pro plan,
except where a section says **source read**: that means the code producing the frame in the
installed Python was read and the frame itself was not seen. Bloom's own runner was then driven
against the real binary, and a Bloom Dev build ran chats on it end to end.

`vibe-acp` is a thin ACP front over Vibe's own app server, so the shapes are the
`agent-client-protocol` Python library's, camelCase on the wire.

## How Bloom invokes it

```
vibe-acp
```

No arguments. `vibe-acp --help` lists only `--version` and `--setup`. stdin and stdout must be
pipes, sockets or a character device: a regular file or `/dev/null` is refused before anything
is read ("vibe-acp must be launched by an ACP client"). stdout is JSON-RPC and nothing else;
diagnostics go to stderr and to `$VIBE_HOME/logs/vibe.log`, and each session keeps a journal under
`$VIBE_HOME/logs/session/unified/<session id>/`, which is where Vibe's side of a decision can be
checked.

`vibe-acp --version` prints `vibe-acp 3.2.7`. `vibe-acp --setup` runs the same sign-in wizard as
`vibe --setup` and exits, so one executable covers detection, version, sign-in and the chat, and
`AgentKind.mistral.executableName` is `vibe-acp` rather than `vibe`.

`initialize` answered in 7.3 seconds on the very first start (cold imports, `~/.vibe` created)
and in 1.6 to 2.3 seconds afterwards. `session/new` took about 1.3 seconds signed in.

## Environment

- `MISTRAL_API_KEY`: the API key for the built in `mistral` provider. Looked up in the process
  environment, then `$VIBE_HOME/.env`, then the macOS keychain (service `ai.mistral.vibe`).
- `VIBE_HOME`: moves `~/.vibe` (config, logs, sessions). Account profiles set it and remove
  `MISTRAL_API_KEY`, the way they set `GROK_HOME` and remove `XAI_API_KEY`. Unverified with a
  second account: the browser sign-in's tokens are kept in the keychain, and whether two homes
  really hold two separate sign-ins is not measured.
- `VIBE_AUTH_MECHANISM` (`api_key` or `oidc`) overrides the stored choice for one run. Bloom does
  not set it, nor any other `VIBE_*` setting.
- **No updater or banner to suppress.** The ACP entry point has no update check, so there is no
  equivalent of `GROK_DISABLE_AUTOUPDATER`.

## Handshake

```
>> {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{},"clientInfo":{"name":"Bloom","version":"1.0"}}}
<< {"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,
     "agentCapabilities":{"loadSession":true,
       "promptCapabilities":{"image":true,"audio":false,"embeddedContext":true},
       "mcpCapabilities":{"http":true,"sse":false},
       "sessionCapabilities":{"list":{},"delete":{},"fork":{},"resume":{},"close":{}},
       "auth":{"logout":{}}},
     "authMethods":[{"id":"browser-auth","name":"Sign in through Mistral AI Studio","description":"Sign into Mistral Vibe through your Mistral AI Studio account."}],
     "agentInfo":{"name":"@mistralai/mistral-vibe","title":"Mistral Vibe","version":"3.2.7"}}}
```

Differences from Grok that the adapter respects:

- **No models in `initialize`.** They arrive on the session.
- **No `initialized` notification.** ACP has none, and Bloom does not send Grok's.
- `clientCapabilities` is sent empty, as for Grok. Source read: `fs` or `terminal` would hand file
  and shell work back to Bloom, and `elicitation.form` would switch on the agent's
  `ask_user_question` tool, which is otherwise disabled for a client that cannot answer it.

Signed out, `session/new` and `session/resume` are both refused with ACP's "authentication
required":

```
<< {"jsonrpc":"2.0","id":2,"error":{"code":-32000,"message":"Sign in to Mistral to continue.","data":null}}
```

so a refused resume is the account and not a lost thread, and must not fall back to
`session/new`. The runner turns it into "Mistral Vibe is not signed in" with the sign-in command.

Request params are validated before the session or the account is looked at, which is how the
request shapes were checked before any account existed:

| request | answer, signed out |
| --- | --- |
| `session/new` with Bloom's bridge entry in `mcpServers` | `-32000` (the shape passed validation) |
| `session/set_config_option` with `"value":"devstral-small"` | `-32602 "Session not found: nope"` |
| `session/set_config_option` with Grok's `"value":{"value":"…"}` | `-32602 "Invalid params"`, `string_type` at `value` |
| `session/set_mode`, `session/prompt` on an unknown id | `-32602 "Session not found: nope"` |
| `session/delete` of an unknown id | `{}` |
| `session/cancel` of an unknown id | no reply (a notification); a traceback on stderr |

## Sessions

`session/new {"cwd","mcpServers"}` answers:

```
{"sessionId":"5dec4e93-…",
 "modes":{"currentModeId":"accept-edits","availableModes":[
   {"id":"ask","name":"Ask","description":"Requires approval for tool executions"},
   {"id":"accept-edits","name":"Accept Edits","description":"Auto-approves file edits only"},
   {"id":"smart-approve","name":"Smart Approve","description":"Classifies each tool call and auto-runs the safe ones, prompting only for risky ones"},
   {"id":"auto-approve","name":"Auto Approve","description":"Auto-approves all tool executions"}]},
 "configOptions":[{"id":"mode",…},
   {"id":"model","category":"model","currentValue":"mistral-5-0-flash","options":[
     {"value":"mistral-large-4-0","name":"Mistral Large 4","description":"mistral-large-4-0","_meta":{"thinking_levels":["low","medium","high"]}}, …]},
   {"id":"thinking","category":"thought_level","currentValue":"high","options":[…]}],
 "_meta":{"workspace_trust":{"status":"untrusted","details":null}}}
```

A `usage_update` arrives just before the reply, and `available_commands_update` and a
`config_option_update` shortly after.

`session/resume {"sessionId","cwd","mcpServers"}` answers with `modes`, `configOptions` and
`_meta` and **no `sessionId`**. It keeps the session's model and thinking level but **not its
mode**: a session put in `ask` came back in `accept-edits`. So Bloom sends the chat's mode on
every open. Measured in Bloom Dev too: after quitting and relaunching the app, a follow-up message
resumed the same Vibe session and the model quoted the conversation's first instruction word for
word.

`session/close` cancels any running prompt and drops the session from the process.
`session/delete` closes a live session and deletes its saved history, which is what model
discovery and the account read use, so nothing they open is left in `vibe --resume`.

**Workspace trust.** A new worktree reports `untrusted`. Source read: that only stops project
level `.vibe/` configuration loading, and tools still run (they did). Bloom never trusts a folder
on the owner's behalf. Whether project `AGENTS.md` instructions are also skipped is unknown.

## Models and thinking

The list is Mistral's remote catalog, fetched with the account's credentials and cached for thirty
days in `$VIBE_HOME/model_catalog_cache.json`. On this Pro account:

| value (the alias Bloom sends) | name | thinking levels |
| --- | --- | --- |
| `mistral-large-4-0` | Mistral Large 4 | low, medium, high |
| `mistral-5-0-flash` | Mistral 5 Flash (Preview), **the default** | low, high, max |
| `mistral-5-0-nano` | Mistral 5 Nano (Preview) | low, high, max |
| `zai-glm-5-3` | GLM 5.3 (Mistral Hosted) | low, high, max |
| `zai-glm-5-3-flash` | GLM 5.3 Flash (Mistral Hosted) | low, high, max |
| `deepseek-v4-1-flash-1017` | DeepSeek V4.1 Flash (Mistral Hosted) | off, low, high, max |

Signed out there is one built in model, `mistral-large-4-0`. The context window reported for Flash
is 400,000 tokens. Only the current model's default thinking level is on the wire (`thinking`'s
`currentValue`, `high` for Flash). The GLM and DeepSeek ids are not Mistral's names, so
`MistralModelRank.recognises` does not claim them; they reach Vibe through the fetched list.

Switching, both session only:

```
session/set_config_option {"sessionId":"…","configId":"model","value":"<alias>"}
session/set_config_option {"sessionId":"…","configId":"thinking","value":"low"}
```

The reply carries the whole `configOptions` list, and a `config_option_update` notification
repeats it. Bloom lists models by starting `vibe-acp`, opening a session in its scratch directory,
reading the `model` option and deleting the session.

## Permission modes

The four modes above are Vibe's approval policies. Set with
`session/set_mode {"sessionId","modeId"}` (answers `{}`), or `set_config_option` with
`configId: "mode"`. Source read: a mode not in `availableModes` is ignored without an error, and
`smart-approve` can be hidden by a rollout flag (it was offered on this account).

Bloom's rows map as: Auto to `smart-approve` (falling back to `ask` when it is not offered),
Accept edits to `accept-edits`, Bypass permissions to `auto-approve`, Plan to `ask`. Vibe 3.2.7
removed its own plan mode and maps a config that still names it to `ask` ("Plan was read-only:
ask runs no tool without approval, so the fallback grants no permission the user did not have"),
and Bloom follows it.

In `accept-edits`, the default, `ls` ran without asking: Vibe classes some shell commands as read
only.

## A turn

`session/prompt {"sessionId","prompt":[{"type":"text","text":"…"}]}` is held open until the turn
ends, so Bloom treats the reply as an event and never waits on it inside `send`:

```
<< {"jsonrpc":"2.0","id":4,"result":{"stopReason":"end_turn","usage":{"totalTokens":20173,"inputTokens":20128,"outputTokens":45,"cachedReadTokens":11776}}}
```

`usage` is the turn's own total across its model calls. The prompt is not echoed back as
`user_message_chunk`. `session_info_update` carries a title Vibe writes for the session.

The `session/update` kinds seen, in order for a turn that ran `ls`:

```
agent_thought_chunk  {"content":{"text":"The","type":"text"},"messageId":"reasoning-…"}
tool_call            {"toolCallId":"effect-06c6…","title":"bash: ls","kind":"execute","status":"in_progress",
                      "rawInput":{"command":"ls"},"_meta":{"tool_name":"bash","effect_kind":"shell"}}
tool_call_update     {"toolCallId":"effect-06c6…","status":"in_progress",
                      "content":[{"content":{"text":"main.rs\nnotes.txt\n","type":"text"},"type":"content"}]}
tool_call_update     {"toolCallId":"effect-06c6…","status":"completed",
                      "rawOutput":{"stdout":"main.rs\nnotes.txt\n","stderr":"","output":"","truncated":false}}
agent_message_chunk  {"content":{"text":"The","type":"text"},"messageId":"assistant-…"}
usage_update         {"used":10109,"size":400000,"_meta":{"steps":2,"promptTokens":20128,…}}
```

What the translation has to know, each learnt from these frames:

- **A call starts `in_progress`, not `pending`**, and its output arrives as appended `content`
  deltas. The `completed` update for a shell call carries no `content` at all, only `rawOutput`,
  so a call that printed nothing while running is shown from `stdout` and `stderr`.
- **`rawInput` is camelCase.** An edit is `{"filePath":"notes.txt","oldString":…,"newString":…,
  "replaceAll":false}` and a read `{"filePath":"notes.txt","offset":null,"limit":2000}`. The
  source's models are snake_case and are dumped by alias, so reading the source alone got this
  wrong. `filePath` is as the model wrote it, often relative; the absolute path is in
  `locations`, which Bloom prefers for a file tool. One `tool_call` for a read carried a location
  resolved against the process's directory rather than the session's; Bloom starts `vibe-acp` in
  the worktree, so the two agree there.
- **An edit's `content` mixes `diff` blocks with text** ("Edited notes.txt"); a read's text is
  "Read 1 line from notes.txt" with the file in `rawOutput.content`, which is what Bloom shows.
- Tool names, from `_meta.tool_name`: `read_file`, `write_file`, `edit`, `bash`, `grep`,
  `web_search`, `web_fetch`, `todo`, `task`, `skill`. `_meta.effect_kind` classifies them
  (`shell`, `file_read`, `file_edit` and so on) and is the fallback for a renamed tool. Source
  read: MCP tools are named `<server>_<tool>`, so the bridge's arrive as
  `bloom-workspace-bridge_workspace_list` and are renamed to Claude Code's `mcp__…__…`.
- `usage_update` is frequent (twenty in a three turn session) and is resent every sixty seconds
  during a quiet turn as a keepalive. `used` is the context in use and `size` the window.

## Permissions

`session/request_permission` arrives **after** the call's `tool_call` update, with an id of its
own numbering (0, 1, 2 …) and **only the call's id**:

```
<< {"jsonrpc":"2.0","id":0,"method":"session/request_permission","params":{"sessionId":"…",
     "toolCall":{"toolCallId":"effect-d144…"},
     "options":[{"optionId":"allow_once","name":"Allow once","kind":"allow_once"},
       {"optionId":"allow_always","name":"Allow for remainder of this session (commands starting with \"touch\")","kind":"allow_always",
        "_meta":{"required_permissions":[{"scope":"command_pattern","invocation_pattern":"touch created-by-probe.txt","session_pattern":"touch *","label":"touch *"}]}},
       {"optionId":"allow_always_permanent","name":"Always allow (commands starting with \"touch\")","kind":"allow_always",…},
       {"optionId":"reject_once","name":"Deny","kind":"reject_once"}]}}
```

So Bloom builds the question from the call the turn already announced. An edit in `ask` mode
offered `allow_once`, `allow_always` ("edits inside this workspace") and `reject_once`, with no
permanent option. Source read: calls on paths can instead offer `allow_session_exact`,
`allow_session_directory_recursive` and their permanent twins, all with kind `allow_always`.

Two options share the kind `allow_always` and mean very different things: `allow_always` approves
for this session, `allow_always_permanent` writes the approval into the user's own Vibe config.
Bloom matches on `optionId` and only ever sends a session option, keeping its own project grants.
Measured in Bloom Dev: an "Allow for project" click reached Vibe as `approve_for_session` in the
session journal, and `~/.vibe/config.toml` was unchanged.

A deny is `reject_once`, which Vibe answers with the fixed feedback "User rejected the tool call;
provide an alternative plan"; the model then carries on and says it could not run the command.
**A typed reason cannot be delivered**: the ACP answer has no field for it. "Deny and stop the
turn" is therefore `reject_once` followed by Bloom's Stop.

## Cancel

`session/cancel {"sessionId"}` is a notification. **With a permission request still unanswered
it does nothing**: the prompt stayed open for two minutes until the probe gave up. Answering the
request first makes it work at once:

```
>> {"jsonrpc":"2.0","id":0,"result":{"outcome":{"outcome":"cancelled"}}}
>> {"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"…"}}
<< session/update tool_call_update {"status":"failed","content":[…"client interrupt"…],"rawOutput":"client interrupt"}
<< {"jsonrpc":"2.0","id":5,"result":{"stopReason":"cancelled","usage":{…}}}
```

which is the order Bloom's Stop already sends them in, as it does for Grok. Measured with
`MistralRunner` against the real binary: Stop during a question ends the turn `cancelled` with the
question filed as `stopped`, and "Deny and stop the turn" ends it `cancelled` with the question
filed as `deny-stop`; in both the command never ran.

## MCP

`mcpServers` on `session/new` and `session/resume` is the ACP shape, so Bloom sends the same
entry it sends Grok: a stdio server named `bloom-workspace-bridge`, with `env` as an array of
`{name, value}`. The shape passed validation, and Bloom Dev's sessions opened with it. Not
measured: an agent calling a Bloom tool through it. Source read: these servers are added to the
ones in `$VIBE_HOME/config.toml`, HTTP servers are accepted and SSE is refused, and MCP tools ask
for permission unless the user's config says otherwise.

The owner's own client is registered with (flags from `vibe mcp add --help`, not run):

```
vibe mcp add <name> --transport stdio --command <shim> --env KEY=value …
```

## Account facts for Settings

| source | what it holds | shown |
| --- | --- | --- |
| `$VIBE_HOME/auth_mechanism.json` | `{"version":1,"mechanism":"oidc","source":"explicit","ignore_shell_api_key":true}` | the login method, and whether Vibe is signed in at all |
| `$VIBE_HOME/.env` | `MISTRAL_API_KEY=…` when the wizard had no keychain | only whether the key is named |
| `_identity/read {"sessionId"}` | `{"id","email","firstName","lastName","workspace":{…},"organization":{"id","name"}}` | email, organisation |
| `_account/read {"sessionId"}` | `{"status","plan":{"kind","name":"INDIVIDUAL","title":"Pro"},"apiKey":null,"budget":{"usagePercentage":0.0047,"resetAt":"2026-12-23T00:00:00Z","paygEnabled":false},…}` | plan, allowance |

After a browser sign-in there was no `oidc_tokens.sealed.json` in `~/.vibe`: the tokens are in the
keychain, which Bloom does not open. The two extension methods are what Vibe's own `/status`
uses. `usagePercentage` is a percentage of the **monthly** Vibe Code allowance (Vibe prints it
rounded as "N% used, resets on …", and pauses Vibe Code at 100 unless pay-as-you-go is on).
`apiKey` is never read. Settings asks these on a short-lived session, deleted afterwards, only
when the files say Vibe is signed in.

The same `_account/read` answer feeds the usage panel and the menu bar, like Claude Code's and
Codex's: `MistralQuotaSource` asks it on each poll (once a minute, only when the files say Vibe is
signed in), drops `apiKey`, and `MistralQuotaAdapter` turns `budget` into one window, `monthly`,
starred by default, with the plan title beside the name. The menu bar mark is Vibe's own pixel M,
traced from the `icon.json` Vibe ships and drawn on the same 100 point square as the other marks.

Login command: `vibe-acp --setup` (equivalently `vibe --setup`). Sign out: `vibe logout`.

## Unknown

- Whether a second `session/prompt` during a running turn is accepted. `AgentKind.mistral`
  answers no to `acceptsMidTurnMessage`, as Grok does, until it is measured.
- An agent calling one of Bloom's bridge tools through Vibe.
- Whether `VIBE_HOME` isolates two browser sign-ins.
- Whether project instructions load in an untrusted worktree.
