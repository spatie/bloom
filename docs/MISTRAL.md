# The Mistral Vibe ACP protocol

Captured from `vibe-acp` 3.2.7 (`mistral-vibe` on PyPI, installed with Mistral's own
`install.sh`) on this machine on 2026-12-19, by two means. The unauthenticated handshake was
driven by hand over stdio and recorded line by line. Everything past `session/new` needs a signed
in account, and none was available when this was written, so it is read out of the installed
Python source (`vibe/acp/agent.py`, `utils.py`, `session_updates.py`) rather than off the wire.
Each section says which of the two it is. **Source read** means the code that produces the frame
was read; it does not mean the frame was seen.

`vibe-acp` is a thin ACP front over Vibe's own app server (the "Unified Harness"), so the shapes
below are the `agent-client-protocol` Python library's, in camelCase on the wire.

## How Bloom invokes it

```
vibe-acp
```

No arguments. `vibe-acp --help` lists only `--version` and `--setup`. stdin and stdout must be
pipes, sockets or a character device: a regular file or `/dev/null` is refused before anything
is read ("vibe-acp must be launched by an ACP client"). stdout is JSON-RPC and nothing else;
diagnostics go to stderr and to `$VIBE_HOME/logs/vibe.log`. Working directory is the worktree,
and `cwd` on `session/new` says so again.

`vibe-acp --version` prints `vibe-acp 3.2.7`. `vibe-acp --setup` runs the same sign-in wizard as
`vibe --setup` and exits, so one executable covers detection, version, sign-in and the chat, and
Bloom's `AgentKind.mistral.executableName` is `vibe-acp` rather than `vibe`.

The first `initialize` on this machine took 7.3 seconds (cold Python imports and config
bootstrap). Later starts were not timed.

## Environment

- `MISTRAL_API_KEY`: the API key for the built in `mistral` provider. Looked up in the process
  environment, then `$VIBE_HOME/.env`, then the macOS keychain (service `ai.mistral.vibe`).
- `VIBE_HOME`: moves `~/.vibe` (config, logs, sessions, the sealed sign-in tokens). This is the
  account profile override, and `AgentAccountEnvironment` sets it and removes
  `MISTRAL_API_KEY` for a profile, the way it sets `GROK_HOME` and removes `XAI_API_KEY`.
  Caveat, source read: the keychain key that seals the browser sign-in tokens is one entry shared
  by every Vibe home ("Vibe homes share one key"), but the sealed tokens themselves live in each
  home, so two homes are two accounts. An API key stored in the keychain by the wizard is not per
  home, so a profile signed in with a keychain API key is not isolated. Unverified live.
- `VIBE_AUTH_MECHANISM` (`api_key` or `oidc`) overrides the stored choice for one run. Bloom does
  not set it.
- `VIBE_*` in general: the config's environment layer reads any `VIBE_<SETTING>` as a setting.
  Bloom sets none of them.
- **No updater or banner to suppress.** The ACP entry point has no update check code path, so
  there is no equivalent of `GROK_DISABLE_AUTOUPDATER`. `enable_update_checks` in `config.toml`
  is the TUI's.

## Handshake

Measured.

```
>> {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{},"clientInfo":{"name":"bloom","version":"0.0.0"}}}
<< {"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,
     "agentCapabilities":{"loadSession":true,
       "promptCapabilities":{"image":true,"audio":false,"embeddedContext":true},
       "mcpCapabilities":{"http":true,"sse":false},
       "sessionCapabilities":{"list":{},"delete":{},"fork":{},"resume":{},"close":{}},
       "auth":{"logout":{}}},
     "authMethods":[{"id":"browser-auth","name":"Sign in through Mistral AI Studio","description":"Sign into Mistral Vibe through your Mistral AI Studio account."}],
     "agentInfo":{"name":"@mistralai/mistral-vibe","title":"Mistral Vibe","version":"3.2.7"}}}
```

Differences from Grok that the adapter has to respect:

- **No models in `initialize`.** Grok carries `_meta.modelState` here; Vibe does not. Models
  arrive only on a session (below).
- **No `initialized` notification.** ACP has none and Vibe does not expect one, so Bloom does not
  send Grok's.
- `clientCapabilities` is sent empty, as for Grok. Source read: advertising `fs` or `terminal`
  would hand file and shell work back to Bloom; advertising `elicitation.form` would enable the
  agent's `ask_user_question` tool, which is otherwise disabled for a client that cannot answer it.
- `_meta: {"terminal-auth": true}` in `clientCapabilities` would add a `vibe-setup` terminal auth
  method. Bloom signs in from Settings instead and does not send it.

Signed out, `session/new` is refused (measured):

```
<< {"jsonrpc":"2.0","id":2,"error":{"code":-32000,"message":"Sign in to Mistral to continue.","data":null}}
```

`-32000` is ACP's "authentication required". `session/resume` is refused the same way, so a
signed out resume is not a missing thread and must not fall back to `session/new`. The runner
turns it into "Mistral Vibe is not signed in" with the sign-in command.

### What a signed out process still answers

Measured. Request params are validated before the session is looked up or the account is checked,
so the shapes Bloom sends can be checked without an account:

| request | answer |
| --- | --- |
| `session/new` with Bloom's bridge entry in `mcpServers` | `-32000` (the shape passed validation) |
| `session/resume {"sessionId":"nope","cwd","mcpServers":[]}` | `-32000` |
| `session/set_config_option` with `"value":"devstral-small"` | `-32602 "Session not found: nope"` |
| `session/set_config_option` with Grok's `"value":{"value":"devstral-small"}` | `-32602 "Invalid params"`, `string_type` at `value` |
| `session/set_mode {"sessionId","modeId":"auto-approve"}` | `-32602 "Session not found: nope"` |
| `session/prompt` with one text block | `-32602 "Session not found: nope"` |
| `session/delete` of an unknown id | `{}` |
| `session/cancel` of an unknown id | no reply (a notification); a traceback on stderr |

A second start took 2.3 seconds to answer `initialize`.

## Sessions

Source read; not seen live.

`session/new` takes `cwd`, `mcpServers` and optionally `additionalDirectories`. The reply:

```
{"sessionId":"…",
 "modes":{"currentModeId":"ask","availableModes":[{"id":"ask","name":"…","description":"…"}, …]},
 "configOptions":[
   {"id":"mode","category":"mode","type":"select","currentValue":"ask","options":[…]},
   {"id":"agent", …},            // only when there is more than one primary agent
   {"id":"model","category":"model","type":"select","currentValue":"<alias>",
    "options":[{"value":"<alias>","name":"<display name>","description":"<api model name>",
                "_meta":{"thinking_levels":["low","medium","high"]}}, …]},
   {"id":"thinking","category":"thought_level","type":"select","currentValue":"high",
    "options":[{"value":"low","name":"Low"}, …]}],
 "_meta":{"workspace_trust":{"status":"trusted|untrusted|session","details":…}}}
```

`session/resume` takes `sessionId`, `cwd` and `mcpServers` and answers with the same `modes`,
`configOptions` and `_meta` but no `sessionId`. An unknown id is an error. `session/load` exists
too and replays the whole history as `session/update` notifications before answering; Bloom has
its own transcript and uses `resume`, the same choice it makes for Grok.

`session/close` cancels any running prompt and drops the session from the process. `session/delete`
closes a live session and deletes its saved history, which is what model discovery uses so that
opening a session to read the model list leaves nothing in `vibe --resume`.

**Workspace trust.** Vibe keeps trusted folders in `$VIBE_HOME/trusted_folders.toml`. An
untrusted `cwd` still runs every tool; what it loses is project level `.vibe/` configuration.
Bloom never trusts a folder on the owner's behalf. Whether project `AGENTS.md` instructions are
also skipped in an untrusted worktree is unknown.

## Models and thinking

Source read; the actual list is unknown.

The model list is Mistral's remote catalog (`<api_base>/model-catalog?surface=vibe-code`), fetched
with the account's credentials and cached for thirty days in `$VIBE_HOME/model_catalog_cache.json`.
Without credentials the only model is the built in default:

| alias | display name | thinking levels | default level | context |
| --- | --- | --- | --- | --- |
| `mistral-large-4-0` | Mistral Large 4 | low, medium, high | high | 1,048,576 |

Older ids still recognised by the config migration: `mistral-medium-3.5` (renamed from
`devstral-2`), `devstral-small`. **Whether Mistral 5 Flash or Mistral 5 Nano appear, and under
which ids, is unknown**: neither name occurs anywhere in the 3.2.7 source, and the catalog could
not be fetched signed out.

The wire values are the catalog's aliases. A model whose catalog entry carries `requires` (an
upsell) is left out of the ACP list, because a turn on it would be refused.

Thinking levels are per model (`_meta.thinking_levels` on each model option). The level names are
`off`, `low`, `medium`, `high`, `xhigh` and `max`, plus whatever a provider declares.

Switching, both session only (the saved default and other sessions keep theirs):

```
session/set_config_option {"sessionId":"…","configId":"model","value":"<alias>"}
session/set_config_option {"sessionId":"…","configId":"thinking","value":"<level>"}
```

`value` is a plain string. Grok's `{"value": "<id>"}` object is refused as invalid params
(measured, above). The reply
carries the whole `configOptions` list again. An unknown model is an error.

Bloom lists models by starting `vibe-acp`, opening a session in its scratch directory, reading the
`model` option and deleting the session.

## Permission modes

Source read.

The ACP modes are Vibe's approval policies:

| mode id | Vibe's name | what it does |
| --- | --- | --- |
| `ask` | Ask | every tool that is not read only asks |
| `accept-edits` | Accept Edits | file edits run, other tools ask |
| `smart-approve` | Smart Approve | a classifier runs the safe calls and asks about the risky ones |
| `auto-approve` | Auto Approve | everything runs |

`smart-approve` can be hidden by a rollout flag; only modes in `availableModes` can be set, and an
unlisted mode is silently ignored rather than refused. Set with `session/set_mode {"sessionId",
"modeId"}` or `session/set_config_option` with `configId: "mode"`.

Bloom's rows map as: Auto to `smart-approve` (falling back to `ask` when it is not offered),
Accept edits to `accept-edits`, Bypass permissions to `auto-approve`, Plan to `ask`. Vibe 3.2.7
removed its own plan mode and maps a config that still names it to `ask`, with the comment "Plan
was read-only: ask runs no tool without approval, so the fallback grants no permission the user
did not have". Bloom follows that.

## A turn

Source read.

`session/prompt {"sessionId","prompt":[{"type":"text","text":"…"}]}` is held open until the turn
ends, as on Grok, so Bloom treats the reply as an event and never waits on it inside `send`. The
reply:

```
{"stopReason":"end_turn|cancelled|max_tokens|refusal|max_turn_requests",
 "usage":{"inputTokens":…,"outputTokens":…,"totalTokens":…,"cachedReadTokens":…},
 "_meta":{"show_feedback_prompt":true}}        // sometimes
```

`usage` is the turn's own delta. The user's prompt is not echoed back as `user_message_chunk`
(that echo is only for Mistral's VS Code extension).

`session/update` kinds Vibe sends:

- `agent_message_chunk`, `agent_thought_chunk`: text deltas, with a `messageId`
- `tool_call`: `toolCallId`, `title`, `kind` (`read`, `edit`, `execute`, `search`, `fetch`,
  `think`, `other`), `status` (`pending`, `in_progress`, `completed`, `failed`), `rawInput`,
  `rawOutput`, `content`, `locations`, and `_meta.tool_name` / `_meta.effect_kind`
- `tool_call_update`: the same fields as deltas; streaming shell output arrives as appended
  `content` text
- `usage_update`: `used` (context tokens), `size` (context window), `cost`, and in `_meta` the
  session's running token counts. Also resent every sixty seconds during a quiet turn as a
  keepalive.
- `plan`: the todo list
- `session_info_update`: the title
- `available_commands_update`, `config_option_update`: ignored by Bloom
- extension notifications `_session/retrying` and `_config/changed`: ignored

Vibe's tool names, from `_meta.tool_name`: `read_file`, `write_file`, `edit`, `bash`, `grep`,
`web_search`, `web_fetch`, `todo`, `task`, `skill`, `ask_user_question`. `rawInput` already uses
Claude Code's keys for most of them (`file_path`, `old_string`, `new_string`, `command`,
`pattern`, `path`, `query`, `url`), which is why Bloom's presenters draw them without a mapping
table of their own. MCP tools are named `<server>_<tool>`, so the bridge's arrive as
`bloom-workspace-bridge_workspace_list` and are renamed to Claude Code's `mcp__…__…` form.

## Cancel

Source read. `session/cancel {"sessionId"}` is a notification. The open `session/prompt` then
answers `stopReason: "cancelled"` with the usage so far. A permission request still open is closed
by Vibe at the same time; Bloom answers it as `cancelled` first anyway, as it does for Grok.

## Permissions

Source read.

`session/request_permission` is a server to client request with `sessionId`, `toolCall`
(`toolCallId` and, for a subagent's call, the whole call) and `options`. Without path scopes:

| optionId | kind | Vibe's decision |
| --- | --- | --- |
| `allow_once` | `allow_once` | approve |
| `allow_always` | `allow_always` | approve for this session |
| `allow_always_permanent` | `allow_always` | approve **and write it to the user's Vibe config** |
| `reject_once` | `reject_once` | deny, and tell the model "User rejected the tool call; provide an alternative plan" |

For a call on paths the session and permanent options split into `allow_session_exact`,
`allow_session_directory_recursive`, `allow_permanent_exact` and
`allow_permanent_directory_recursive`, all with kind `allow_always`. Options the policy does not
allow are left out. There is no `reject_always`.

Two of those share a kind and mean very different things, so Bloom matches on `optionId`, not
`kind`: a Bloom session or project grant is sent as `allow_always` (or `allow_session_exact`),
and never as a permanent option, because that would edit the owner's own Vibe configuration
without the owner knowing. Bloom keeps its own project grants. A `cancelled` outcome is a deny with no
message to the model.

## MCP

Source read, and the shape measured to pass validation. `mcpServers` on `session/new` and
`session/resume` is the ACP shape, so Bloom sends
the same entry it sends Grok: a stdio server named `bloom-workspace-bridge`, with `env` as an
array of `{name, value}`. HTTP servers are accepted too; SSE is refused. These are added to the
servers in `$VIBE_HOME/config.toml`. Unverified live: that a Bloom tool call reaches the shim.

MCP tools ask for permission unless the user's config says otherwise.

The owner's own client is registered with:

```
vibe mcp add <name> --transport stdio --command <shim> --env KEY=value …
```

which writes `[[mcp_servers]]` into `~/.vibe/config.toml` (measured: the flags, from
`vibe mcp add --help`; not run).

## Account facts for Settings

Source read.

| file | what it holds | shown |
| --- | --- | --- |
| `$VIBE_HOME/auth_mechanism.json` | `{"version":1,"mechanism":"api_key"\|"oidc","source":…}` | the login method |
| `$VIBE_HOME/oidc_tokens.sealed.json` | browser sign-in tokens, encrypted with a keychain key | only whether it exists |
| `$VIBE_HOME/.env` | `MISTRAL_API_KEY=…` when the wizard had no keychain | only whether the key is named, never the value |
| `$VIBE_HOME/config.toml` | settings, providers, MCP servers | offered for opening |

The account's email or organisation is not in any readable file: it is inside the sealed tokens,
and Bloom does not read the keychain. Vibe exposes it on a live session as the extension methods
`_identity/read` and `_account/read`, which Bloom does not call. So Settings shows the login
method and "unknown" for the account.

Login command: `vibe-acp --setup` (equivalently `vibe --setup`). Sign out: `vibe logout`.

## Unknown

- The model list after sign-in, and whether Mistral 5 Flash or Nano are in it.
- Every frame after `session/new`, live. The shapes above are the source's.
- Whether a second `session/prompt` during a running turn is accepted. `AgentKind.mistral`
  answers no to `acceptsMidTurnMessage`, as Grok does, until it is measured.
- Whether project instructions load in an untrusted worktree.
- Whether `session/new` in a new worktree is slow enough to matter (the catalog fetch is capped at
  five seconds).
