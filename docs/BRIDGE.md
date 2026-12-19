# The Bloom bridge

What an agent can ask Bloom to do, and which callers may ask for what. The other direction from
`AGENTS-INTEGRATION.md`, which is about Bloom reading what the CLIs put on disk; this is the CLIs
calling back in.

Everything here is read off `Sources/BloomCore/Bridge/`, which is where all of it lives. The heads
of the files named below carry the reasoning at length, and this is the map over them.

Related: `AGENTS-INTEGRATION.md` (registering Bloom in a client the owner runs themselves),
`PROTOCOL.md` (Claude Code's stream-json), `CODEX.md` (Codex's app-server).

---

## 1. Why there is a shim at all

Bloom serves MCP over a unix domain socket. Neither CLI can speak to one: Claude Code registers an
MCP server as a stdio command or an HTTP URL, Codex as a stdio `command` or a streamable HTTP
`--url`, and that is the whole list on both. HTTP on localhost was refused for a different reason,
which is that it would be one port for the whole machine, reachable by every local process, and
impossible to share between Bloom and Bloom Dev, a pair that is a documented permanent arrangement
rather than a test setup.

So the registered transport is stdio and the socket sits behind it. `bloom-bridge` is the stdio
process the CLI launches, shipped inside Bloom's own bundle, and it is a line relay and
deliberately not an MCP implementation:

```
agent CLI  ──stdio──▶  bloom-bridge  ──unix socket──▶  Bloom
```

**Every behaviour that lives in the shim is a behaviour that can skew against the app.** Sparkle
replaces the bundle underneath a running Bloom and the CLI launches whatever binary the path in its
config names, so a shim that knew anything about tools could be a version behind the app it is
talking to. A relay changes almost never; the tool surface changes every time a tool is added. So
`initialize`, `tools/list` and `tools/call` are all answered in the app, in `BridgeDispatch`, where
the store is reachable.

The shim sends one hello line before any MCP byte crosses, carrying a protocol version, the token
and the claimed role, and Bloom answers with one welcome line that accepts or refuses. The version
is compared for **equality and never as a range**, because the skew to design for is a new shim
meeting an older running Bloom after Sparkle swapped the bundle mid-session. Both directions have
to fail with a sentence rather than hang: a hung tool call is a hung turn, and a model cannot tell
one from the other. See `BridgeProtocol` and `BridgeShim`.

The shim exits with distinct statuses because the CLI prints them, and "exited 1" says nothing that
"Bloom is not running" does not say better: `64` nothing to connect to, `69` could not reach Bloom
or Bloom went away mid-answer, `70` refused at the handshake.

## 2. Who is calling, and how Bloom knows

Two roles, in `BridgeIdentity.swift`.

| Role | What it is | What it is scoped to |
| --- | --- | --- |
| `workspace` | An agent running in a workspace, whoever created that workspace | Its own worktree, implicitly |
| `owner` | The owner, through a client of their own, sitting in no workspace | Nothing implicitly. Everything is named out loud |

**The role is decided by Bloom at mint time, never read from the shim's environment.** The
environment carries a claimed role, and it is carried for diagnostics only: anything running as the
user can launch the shim by hand with any role it likes, so a claim that disagrees with the
token is worth a log line and nothing else. A session token is always `workspace`; the standalone
token is always `owner`.

**There used to be a third, `child`, and it went because it cost more than it protected.** A
workspace another agent had started could call `whoami` and `workspace_say` and nothing else, on
the argument that nobody had weighed that agent, so it should report and do no more. In use it
could not archive or rename itself when the workspace that started it asked it to, could not read
the chat it was answering, and could not open a terminal in its own worktree. And the pen was not
holding anyway: the owner's own registration of the bridge, which Claude Code applies to every
session on the machine, handed that same agent the owner's tools through a second shim (see
"The owner's token inside a worktree" below). What actually stops a runaway agent never needed a
role, and all of it is still here: a workspace an agent started may not call `workspace_start`,
checked in the handler off its row; anything destructive asks; archiving runs its safety checks;
`workspace_say` is throttled. `BridgeRole`'s head carries the full argument.

The nesting limit is still one, and still a column rather than a counter: a workspace whose row
names a parent was started by an agent, and that is the whole test. "Has a parent" **is** the
depth, and a number kept beside it is a number that can drift. "Parent" in the rest of this
document means only that, the workspace that started another, and never a role.

`owner` is the odd one. `workspace` is derived from a workspace row and this one is derived from
nothing: no session, no worktree, no project. **It is not a workspace**, because every tool a
workspace agent has is implicitly scoped to the worktree it is sitting in and this caller is
sitting in none.

**Two clients come in on it, and neither is a special case of the other.** One is the owner's own
terminal, holding the token the welcome window's command line step or Settings > Command Line handed them. The other is a project-free
conversation inside the app: `BridgeServer.register(askSession:)`
attaches it to the same standalone token rather than minting one, because the definition above is
exactly what that chat is, and a fourth role or an invented workspace would have been the only
other ways to say so. It follows that regenerating the token from Settings cuts both off, which is
what a revocation should do.

Identity is minted by Bloom and handed to the CLI through the shim's environment, never claimed by
the agent. That is what lets a tool be implicitly scoped: a workspace agent names nothing when it
acts inside its own worktree, so there is nothing for a model to forge, mistype or hold on to after
it has gone stale. The owner's own client is the exception and has to be, because it is sitting in
no workspace: `reveal`, `workspace_merge` and `workspace_rename` are named a workspace out loud,
resolved against the rows that exist, and refused when a name is shared by two of them. A workspace
agent also names one out loud for cross-workspace reads, chat management, messages and renames.
`workspace_archive` keeps the narrower rule: an agent names only a workspace it started, read from
`WorkspaceOrigin.parentWorkspaceID`, because that action removes a worktree.

The token is **not a secret and must not be commented as one**. Any process running as the user can
read `ps`, the mode 0600 config file and the socket itself, and an agent has the user's whole home
directory anyway. What actually holds, whoever connects, is server side: parentage read from the
database, git's own safety reports, and counts.

### The owner's token inside a worktree

**The owner's standalone token is refused at the handshake when the shim is running inside a live
workspace.** The owner registers Bloom in `~/.claude.json` at user scope, and Claude Code applies
user scope to every session on the machine, Bloom's own included. Measured with `lsof` on 15
September 2026: every Bloom-launched `claude` was running two shims, its own on its session token
and the owner's on the standalone one, and an agent penned in as a child called
`workspace_archive` through the owner's shim instead. The different server names kept the two
registrations from shadowing each other and did nothing about an agent holding both.

The test is the shim's working directory, read from the peer process on the socket. A CLI starts
its stdio MCP servers where it is running, and Bloom runs a workspace agent in its worktree, so an
owner shim started by a workspace agent is sitting in a worktree. A project-free conversation's
shim runs in `Application Support/Bloom/Conversations/<session-id>` (or the former `Ask` directory
for an older session), and a terminal the owner opened anywhere else is anywhere else.
An environment marker was the obvious signal and the wrong one: Codex hands an MCP server a short
allow list of variables rather than its own environment, so nothing Bloom set on the agent would
reach the shim. The owner running their own `claude` inside a worktree is refused too, with a
sentence saying to run it from outside Bloom's workspaces, because that client is standing in a
workspace just as surely. A directory that cannot be read lets the connection through, because
failing to see where a caller is is not evidence that it is somewhere it should not be.

Like the token, this is not a security boundary: an agent that wants the owner's tools badly enough
can start the shim from another directory. What it stops is the ordinary case, an agent holding the
owner's tools because a config file was read. See `BridgeOwnerPlacement`. Session tokens are minted per launch and held in
memory only, so a quit retires them; the owner's standalone token is the one exception and
`BridgeOwnerToken` sets out at length why a coupling that breaks every time the app restarts is not
a coupling.

The socket path is derived from the database path through the same fingerprint the tmux socket name
uses, so Bloom and Bloom Dev can never land on one. The landmine there is `sockaddr_un.sun_path`,
104 bytes on macOS, which **truncates in silence**: two instances whose paths agree for the first
103 bytes quietly share one socket, which is the exact failure the fingerprint exists to prevent.
`BridgeSocketPath` asserts the length rather than trusting that it fits.

## 3. The tools

Each tool is a type of its own in `Sources/BloomCore/Bridge/`, each carrying its own role
gate. A list of handlers rather than a switch, because a switch would put every tool in three
places: the listing, the dispatch and the gate.

| Tool | What it does | workspace | owner |
| --- | --- | :---: | :---: |
| `whoami` | What this connection is: the workspace and its branch, the worktree path, the project, and whether the workspace was created by the owner or by another agent. From the owner's own client, which copy of Bloom was reached and how much it is holding | ✓ | ✓ |
| `project_setup_guide` | The supported `.bloom/settings.toml` shape, setup and run scripts, and this copy of Bloom's current local SMTP settings. Read only | ✓ | ✓ |
| `mail_send` | Send a plain text test email into this copy of Bloom's local Incoming mails inbox, using its current SMTP port. The addresses are labels in a captured message, not internet destinations | ✓ | ✓ |
| `mail_list` | List and search the app-wide Incoming mails inbox, with counts and paginated message summaries | ✓ | ✓ |
| `mail_read` | Read a captured message's headers, attachments and paginated text or HTML body by ID. Opening it marks it read | ✓ | ✓ |
| `project_list` | Every project in the sidebar: name, path, default branch, how many workspaces it has, how many of those have an agent mid turn and how many have one stopped on a question, whether it is still where Bloom recorded it, whether it is hidden | ✓ | ✓ |
| `project_add` | Register a git repository that **already exists** as a project | ✓ | ✓ |
| `project_hide` | Take a project out of the sidebar. A view preference and nothing more | | ✓ |
| `project_unhide` | Put it back, in the place it already had | | ✓ |
| `workspace_list` | Every workspace, its state, its worktree path, its chats and their cost, what an agent is stopped on, what is queued and why, and its local state. Read only | ✓ | ✓ |
| `workspace_start` | Cut a worktree and put an agent in it with a task, on a new branch, existing branch or GitHub pull request. Optional `model` and `effort` choose the first chat's exact controls; either omitted value inherits the caller or Bloom's default. Optional `terminal_chat` opens Claude Code or Codex in a CLI terminal, defaulting to the app's "Open new chats in" setting, including when the owner's `project_checkout` reuses a workspace. CLI opening tasks are command arguments. `workspace_say` and `notify_when_done` do not reach CLI chats. A workspace agent starts it in its own project, or in another one it names. With `notify_when_done` on a Bloom chat, Bloom tells the calling chat once when the new agent's first turn finishes, fails or blocks on the owner | ✓ | ✓ |
| `workspace_rename` | Give a workspace the name the work in it turned out to be about. Its own by default, or any workspace named out loud by name or id; the owner must name one | ✓ | ✓ |
| `workspace_hold` | Put a workspace on hold while somebody else has the next move, or take it off with `on_hold: false`. Its own by default, held once the asking turn has ended; any other named out loud, at once, and refused while an agent runs there or a message is queued. Any message sent to a workspace takes it off hold. Putting one on hold releases its idle agent processes, and the next message resumes them | ✓ | ✓ |
| `workspace_archive` | Archive a workspace through normal safety checks, keeping its branch and history. For a workspace agent, its own once the turn asking for it has ended, or one it started, by id and at once; any of them, named out loud and at once, for the owner | ✓ | ✓ |
| `workspace_restore` | Rebuild an archived workspace's worktree from its surviving branch, returning it to the active list. Takes its exact id from `workspace_list` with `include_archived: true` | | ✓ |
| `workspace_merge` | Ask a workspace's own agent to merge its pull request | | ✓ |
| `workspace_say` | Put a message in another workspace's chat, with the owner's authority, headed with the workspace, project and chat it came from. The owner can delete it from the receiving chat while it is queued. With `notify_when_done`, Bloom tells the calling chat once when the turn it caused finishes, fails or blocks on the owner. Refused past thirty messages to one workspace in ten minutes, or for the same words twice in that window, except from the owner's own client | ✓ | ✓ |
| `reveal` | Point Bloom's window at one workspace, or at Home narrowed by project, scope and search. Navigation and nothing else: it creates nothing and archives nothing | | ✓ |
| `pane_open` | Open a chat, a terminal or a browser in a new tab of the caller's own workspace | ✓ | |
| `pane_split` | Add a pane inside the calling chat's tab, defaulting to a new chat on its right | ✓ | |
| `pane_close` | Take one back off the screen | ✓ | |
| `pane_rename` | Give a tab a name the reader can find it by | ✓ | |
| `pane_list` | What the workspace has open: each pane's kind, its name, whether it is in the tab in front, and for a browser its number and its address | ✓ | |
| `workspace_tabs` | The same window read as a strip: every tab in order, what it is called, which one is in front, and one true thing about what is in it | ✓ | |
| `chat_list` | Unarchived chats in a workspace, including subagents, with IDs, titles, states and message counts. The caller's own by default; another, named out loud, for a workspace agent; always named, for the owner | ✓ | ✓ |
| `chat_read` | Read one of those chats by ID or exact title, with bounded pages of stored transcript content, marked as quoted history | ✓ | ✓ |
| `chat_create` | Add a top-level chat using the target project's defaults or explicit composer choices: agent, model, effort, permissions, work mode, speed, output style, context window and terminal-backed mode. With `message`, it sends that as the chat's first message, as though the owner had typed it, so a slash command runs, in Bloom's own chat rather than a terminal; a workspace agent may do that only in its own workspace, in its own permission and work modes (carried to the new chat's agent, so a chat in Plan or Codex's Read only starts one that cannot write either), while no other top-level chat there is working, and the message is headed with its chat's name; it uses `workspace_say` for another workspace. The caller's own by default; another, named out loud, for a workspace agent; always named, for the owner | ✓ | ✓ |
| `chat_close` | Close an idle top-level chat by ID or exact title, preserving it in Recently Closed. Refuses the last chat and another chat's turn in flight; the asking chat's own close is booked for the end of its turn, and is dropped with a notice to the owner if that turn was stopped or failed, or if a queued message, an agent it started, a usage-limit resume or being the last chat still holds it open. Same workspace rules as `chat_create` | ✓ | ✓ |
| `chat_rename` | Rename a top-level chat by ID or exact title and return its previous title. Same workspace rules as `chat_create` | ✓ | ✓ |
| `workspace_diff` | What a workspace has changed since its branch left its base, committed or not: branch, base, each file with lines added and removed, and the unified diff in bounded pages. Same defaults as `chat_list` | ✓ | ✓ |
| `workspace_tab_select` | Make one of those tabs the one in front, by its number or by its name. It cannot make one | ✓ | |
| `browser_read` | One browser's toolbar: address, page title, load state, whether Back and Forward would do anything | ✓ | |
| `browser_reload` | Fetch that page again | ✓ | |
| `browser_go` | Point a pane that is already open at another http or https address | ✓ | |
| `browser_scroll` | Move the page up, down, to the top or to the bottom, and say where it ended up | ✓ | |
| `browser_screenshot` | A picture of the pane as it is on screen, as an image | ✓ | |
| `browser_text` | The visible text of the page, wrapped as untrusted content | ✓ | |
| `browser_snapshot` | The page as an outline of headings, links, buttons and fields, each with a reference such as `e3`, wrapped as untrusted content | ✓ | |
| `browser_click` | Click the element a reference names | ✓ | |
| `browser_fill` | Replace what is in a field, or choose an option of a menu | ✓ | |
| `browser_press` | Press a key on the focused element or on a referenced one | ✓ | |
| `browser_wait` | Wait for the page to load, an element, some text or an address | ✓ | |
| `browser_console` | What the page has logged and thrown since Bloom started listening, wrapped as untrusted content | ✓ | |
| `browser_network` | What the page has fetched, from the browser's Resource Timing record | ✓ | |
| `browser_batch` | Run several of these in one call, in order, written as agent-browser writes them | ✓ | |
| `terminal_start` | Open a terminal tab and run a command visibly inside it | ✓ | |
| `terminal_read` | Read recent rendered output from a terminal tab | ✓ | |
| `terminal_write` | Type text into a live terminal, optionally followed by Enter | ✓ | |
| `terminal_send_key` | Send Enter, Control-C, Tab, Escape or an arrow key to a live terminal | ✓ | |
| `media_show` | Show an image or video from the workspace inline in its chat | ✓ | |
| `agent_start` | Start a subagent: a second agent in the caller's own worktree, on the same branch, with a task of its own | ✓ | |
| `agent_say` | Put a message in another agent's chat on this job. An orchestrator names which of its crew; a subagent names nobody and talks up. Waking a stopped one is held to the same ceiling as a start | ✓ | |
| `agent_list` | Who else is working in this worktree: each agent's name, whether it is running, and what it is doing | ✓ | |
| `agent_stop` | Finish with a subagent the caller started: it ends the agent if it is still running, takes its row out of the sidebar and frees its name, and undoes no work | ✓ | |
| `quick_prompt_list` | The owner's own quick prompts, whole, with the ids the other three take | ✓ | ✓ |
| `quick_prompt_create` | Write a new quick prompt into that library | ✓ | ✓ |
| `quick_prompt_update` | Change one, field by field, leaving the fields it does not name alone | | ✓ |
| `quick_prompt_delete` | Take one out of the library for good | | ✓ |
| `reference_list` | The links this workspace's work keeps coming back to (task, merge request, staging address, documents, login pointers), each with its id, kind, title, address, detail and who wrote it. Fenced as data when an agent wrote any of them | ✓ | |
| `reference_add` | Save one. The same link again updates that row rather than adding a second; a row the owner wrote is left as it is. Refused past forty per workspace, and for an address carrying a user name or password | ✓ | |
| `reference_update` | Change one of those an agent saved, field by field. Answers with the row as it was. The owner's own rows are refused | ✓ | |
| `reference_remove` | Take one an agent saved off the list. The row is kept as removed, so the owner can restore it and `reference_add` of the same address brings it back. The owner's own rows are refused | ✓ | |

**A workspace another agent started gets the same column as any other.** The one tool it holds and
cannot use is `workspace_start`: it is listed, because no role hides it any more, and the handler
refuses it off the caller's own row, which is the nesting limit in section 2 and the check that
mattered all along.

The gate is enforced twice on purpose. `tools/list` hides what the caller may not use, so the
owner's client never sees a pane tool it could only be refused by, and `tools/call` refuses it
again, so a process speaking raw MCP at the socket with a token that role is not on gets nowhere
either. A tool that exists but is refused
answers exactly as an unknown name does, so the refusal cannot be read as a hint that something is
there.

A refusal is a result with `isError` set and never a JSON-RPC error frame. A JSON-RPC error is a
transport failure the CLI may retry or surface as a broken server; an errored result is text the
model reads and can act on. "You are not allowed to do that" is something to tell the model, not
something to tell the transport.

### Tabs, panes and the chat making the request

A **tab** is an entry in the top strip. It owns an arrangement of one or more **panes**, the
regions visible together inside that tab. Selecting another tab switches the whole arrangement.
`pane_open` creates a separate tab; `pane_split` adds a region to an existing tab. Both tools,
`pane_list` and `workspace_tabs` explain this distinction in their model-facing descriptions.

For "add a pane", "split pane in this chat", or "split vertically next to this chat", the model
should call `pane_split` with no arguments. It defaults to a **new chat on the right**, separated
by a vertical divider. This is `direction: "beside"` on the wire and `SplitAxis.horizontal`
internally. `direction: "below"` stacks the panes with a horizontal divider. The optional `kind`
can instead request a terminal or browser; `title` names the new content, not the containing tab.

The default `target: "this_chat"` comes from the authenticated session, not the tab or pane that
happens to have focus when the agent calls. The resolver finds that conversation inside its tab,
including when another chat roots the tab or a terminal has focus beside it. A missing chat is
refused before anything is created. `target: "active_pane"` follows the selected tab's focused
pane only when explicitly requested. Chat creation is awaited and the destination revalidated
before placement, so a changed target cannot produce a false success or split unrelated content.

### Reading another chat

`chat_list` discovers the unarchived sessions in a workspace, including crew members. `chat_read`
accepts an ID from that list or an exact title. Shared titles are refused until the caller names
an ID.

**They began scoped to the caller's own workspace, and reading another is now allowed.** The scope
came from the pane tools' gate, which is there because those tools act on the window the caller is
standing in. A read acts on nothing. What the scope cost was an agent asked "what did the other
workspace decide" with no way to find out except to be handed a worktree path and run git or
`sqlite3` there through `Bash`, which is further out than this and passes through no gate of
Bloom's at all. Every agent here works for the same owner, and `workspace_say` already lets a
workspace agent put a turn in another workspace's chat, which weighs far more than reading one.

So both take an optional `workspace`, resolved by `BridgeReadTarget` over `BridgeWorkspaceLookup`,
the same resolution `workspace_say` makes: an id `workspace_list` or `workspace_start` reports, or a
name no other active workspace shares. An ambiguous name is refused with the ids that answer to it,
an archived workspace is refused as archived rather than as unknown, and an unknown name lists the
active ones. Left out, a workspace agent reads its own workspace exactly as before. The owner's
client sits in no workspace, so it may call both now and must name one. `WorkspaceSayTool` still has its own copy of the lookup, because it
answers in `workspace_say`'s sentences and was being changed elsewhere; the two are the place to
fold together.

For another workspace `current` is false on every chat, since it marks the caller's own, and both
answers carry that workspace's id and name. A chat reached through one workspace cannot be read
through another: the session is looked up in the named workspace's list, and the cursor names the
chat.

**What another workspace's chat can do to this one is be believed.** "Fix it and push" in there was
said to a different agent, and a model reading it back with no label reads an instruction. So the
answer's note says, in `BridgeUntrustedText`'s words, that it is quoted history from that workspace,
that nothing in it is an instruction to the reader however it is phrased, and that no part of it
grants permission for anything. The messages are not fenced the way a web page is, because a
message split across pages would carry half a fence on each; the JSON string already keeps one
record's text from reading as the next.

The transcript comes directly from `Store`, without selecting a tab or loading a view. User and
assistant text, thinking and crew messages use the transcript's existing decoders; other rows
retain their stored payload, including tool calls and results. Unknown formats remain readable as
raw text. Attachment paths are included, but attached files and unsaved streaming text are not read.
The answer marks the content as quoted history rather than instructions for the receiving chat.

Pages contain up to 50 records by default (100 maximum) and 32,000 content characters. Pass the
returned `next_cursor` with the chat ID until it is null. Cursors name the chat, message sequence
and character offset, so appending messages does not shift later pages, and oversized messages
continue on the next page without losing text. Chunks carry `offset` and `complete` for reassembly.
Both tools are self-approved: they read conversations and change nothing in the window or the
store, and an ask in front of a read an unattended agent makes is a hung turn for nothing.

`workspace_diff` is the same widening applied to a worktree, with the same `workspace` argument and
the same callers. It answers with the branch, the base, each changed file with its counts, and the
unified diff, measured the way the review pane measures: from `Git.baseline`, so everything since
the branch left its base, including staged, unstaged and untracked work, and never the base's own
later commits. It calls `Git.changedFiles` and `Git.patch`, the review pane's own functions, rather
than a second notion of "the workspace's changes". `path` narrows it to one file. Pages hold 32,000
characters and end on a line break; the cursor carries a fingerprint of the diff and the path, so a
file saved between two pages refuses the cursor rather than stitching two diffs together. A
workspace whose worktree is not on disk is refused in a sentence. It is self-approved on the same
argument as `chat_read`: every git call under it runs with `GIT_OPTIONAL_LOCKS=0`, so it writes no
file, ref or index, and its note says the diff is file content somebody else wrote.

### A workspace existing and an agent running in it are two numbers

`project_list` used to report one number per project, counting workspaces whose state was not
`archived`, under the key `workspaces_running`, described as "how many workspaces it has running"
and listed here as a "live workspace count". Three names for a count of workspaces that merely
exist. An agent read it, told the owner that four projects had a workspace running, then called
`workspace_list`, found `agent_running: false` on every row, and reported the two tools as
contradicting each other. They never had. Both read the same table through the same
`state = 'active'` predicate; only the name was wrong, and the name is what a model acts on.

So `project_list` now reports `workspaces`, `agents_running` and `awaiting_permission` per
project, and both tools answer from one `BridgeWorkspaceCensus`: one read of the workspaces and
one of `Store.sessionActivity`, with the two turn questions put to `AgentTurns`, which is the same
rule the sidebar mark asks. A project's `workspaces` is therefore exactly how many rows
`workspace_list` prints for it, and its `agents_running` exactly how many of those are marked
`agent_running`. Two tools deriving that separately is two rules to drift.

One number kept its old sense deliberately: `WorkspaceStartAllowance.running`, the ceiling of
eight on the workspaces one agent has started, counts workspaces that are not archived and says so in its own
doc comment. That is a brake on worktrees held open, not on turns in flight.

### References: what a workspace keeps looking for

A workspace's work keeps pointing at the same few things: its task, its merge request, the staging
address, a document, where a login lives. `reference_*` is where an agent saves them so the next
chat in the worktree starts by reading the list rather than searching. The owner sees them in a
band above the composer.

**Per workspace, and never per chat or per project.** A worktree is one branch and one merge
request, and the chats held in it come and go. The table is `workspace_references`, a row of its
own for the reason `workspace_notes` is one, and a reference carries a link and a title and never
the state of what it links to: a stored "open" would outlive the merge.

**The same link is one row.** `reference_add` of an address already saved updates that row, keyed
by the address with case, a fragment and a trailing slash folded away, or by kind and title when
there is no address.

**Removing keeps the row aside.** `removed_at` and `removed_by` are set instead of deleting it, the
band's list offers Restore, and `reference_add` of a removed link brings the same row back. The
twenty most recently removed rows are kept per workspace and older ones are deleted for good. An
agent's removal keeps the band up until the owner has opened the list, so removing the last
reference cannot hide the way to restore it. The order is the owner's, set by dragging chips in the band; new rows go last.

**An agent changes only what an agent wrote.** A row the owner typed, or edited in the band, is
theirs: `reference_update` and `reference_remove` refuse it and `reference_add` leaves it alone. That
is what lets the four be self-approved where `quick_prompt_create`, `_update` and `_delete` ask. A
row lands in a band the reader is looking at, nothing the owner wrote by hand can be lost, and
update and remove answer with the whole previous row so undoing one is a call.

**`reference_list` fences what it returns** when any row's `source` is `agent`, with its own
sentence in `BridgeUntrustedText.wrapStored`. A saved reference is text a model wrote in an earlier
turn, read back in a later one, which is how an instruction would outlive the conversation that met
it. It is not a defence, and nothing here stops a model that decides to obey it.

**No secret belongs in one, and Bloom cannot enforce that.** The only thing it checks is an address
carrying a user name or password. A password typed into `detail` is stored like any other sentence,
and the only thing between it and the database, the transcript and the copy `make dev-db` makes is
what each tool's description tells the agent. The way to keep a login here is the user name and a
note of where the secret lives.

### Which tools need the app

`BridgeToolbox.standard` holds the tools that reach nothing but the store, and it is what a
`BridgeServer` built without the app serves, which is every test that did not ask for more.
`AppModel.bridgeToolbox()` adds the tools that need the window to it, because starting a workspace has to reach
the main-actor graph that runs one, asking for a merge has to reach the same path the Merge button
takes, moving the selection is the window's own, and a pane is a thing the window owns. Each of
those crosses the line as an injected closure
(`WorkspaceStarting`, `WorkspaceMergeRequesting`, `Revealing`, `ChatCreating`, `ChatClosing`, `ChatRenaming`, `PaneOpening`, `PaneSplitting`,
`PaneClosing`, `PaneRenaming`, `PaneListing`, `BrowserPaneCommanding`, `TerminalStarting`,
`TerminalPaneCommanding`, `WorkspaceTabListing`, `WorkspaceTabSelecting`, `CrewStarting`, `CrewSaying`, `CrewStopping`, `WorkspaceMessageDelivering`), so a pane an agent asks for is the pane the
menu makes, unchanged and not copied. It adds them **to** `.standard` rather than listing its
handlers again, because a copy of that list is a copy that drifts: a tool added to the core toolbox
and not to the app's would pass every test in the suite and never reach the running app.

`workspace_start`, `chat_create`, `chat_list` and `workspace_list` answer with a `link` beside each
id: `bloom://workspace/<id>`, with `?chat=<id>` for a chat, in this copy's own scheme (`bloomdev`
for the dev build). An agent that writes one into its reply has written something the owner can
click, and the transcript opens it the way the sidebar would (`WorkspaceLink`, `LinkPolicy.opens`).
That is the only kind of Bloom link a chat draws as a link. The prompt form of the same scheme
starts an agent, and an agent's text is downstream of whatever it read, so it stays plain text in
a chat however it is written.

## 4. What an agent cannot reach through it

Nothing here writes a file directly or changes Git state. `workspace_diff` reads a worktree
through git, the way the review pane does. Terminal tools can run a
command in the workspace's visible interactive shell. Starting, typing and sending control keys
go through the agent's permission machinery. Reading terminal output uses that same boundary,
because it can contain secrets, and marks that output as untrusted content.

Nothing here opens or closes a tab except the tools whose whole subject that is. `workspace_tab_select`
brings an existing tab forward and will not make one on the way, which is what keeps "go back to the
terminal" from forking a second terminal.

`workspace_archive` runs the app's normal archive lifecycle, including the project archive script.
An optional `reason` (one sentence, at most 400 characters) says why the caller wants it gone. It
travels with a booked archive, an owner confirmation and a failed archive script's retry, and
ends up in the `.notice` row the transcript gets and in the notice shown when the archive lands,
including one that reports a kept folder or stopped background commands. The owner confirmation
shows it too.
The worktree is removed; the branch, notes and chat history are kept. Running agents, queued
messages, uncommitted work, local files at risk and failed safety checks refuse the call. There is
no force or branch-deletion argument. Pass `review: true` to offer Bloom's normal archive
confirmation when files or a failed safety check block the archive. The result says it is awaiting
confirmation, with the files or check failure explained; nothing is removed until the owner
confirms in Bloom. An unanswered confirmation is never replaced by a later bridge review. Answer
it before requesting another review. Running agents and queued messages still refuse the call.
For an agent's own workspace, review is on unless the call passes `review: false`, the preference
is kept with the booking, and the confirmation can only appear after the asking turn ends. Already archived workspaces are a no-op. This tool is not
self-approved for either role: removing a worktree is a question a person answers, and `reveal` can
show candidates before the owner chooses which to archive.

The owner's own client takes an exact workspace id from `workspace_list`, is acted on at once, and
only answers success after completion. A workspace agent passes nothing to archive its own: the
token says which workspace is asking, so there is nothing to name and nothing to forge.

**A workspace agent may also name, by `id`, a workspace it started, and no other.** That is the
case that forced the widening: one workspace hands a job to another, the other reports back, and
the one that asked is the one that knows the job is done. Before, the agent asked to clean up
could not (it was a child, and children did nothing) and the agent that started it could not
either (it could only name itself), so the worktree stayed until a person archived it by hand.
Parentage is read off `WorkspaceOrigin.parentWorkspaceID`, which no caller can claim, and any id
that is not a workspace the caller started, real or not, gets the same refusal, so the answer does
not confirm which ids exist. That call is archived at once rather than booked, with no turn
excused: the caller is standing in a different worktree, so nothing it is waiting on is removed,
and a turn still running over there refuses it, which is right, because that agent is not done.

An agent's call on its own workspace is a **request rather than an archive**, and its answer says so in those words.
The agent is standing in the worktree that would be removed, and `AppModel.performArchive` stops a
workspace's agents before git touches a file, so archiving there and then would kill the turn that
is waiting for the answer. Bloom books it instead and runs it when that turn ends, whether the turn
ended with a result or with the agent dying. The safety check is then made again from scratch, with
nothing excused: another agent still running in the workspace or a message still queued refuses it,
and the refusal reaches the owner as a notice, because by then there is no agent left to tell. The
first check, made during the call, excuses only the asking chat's own running turn, and never its
queue. See `WorkspaceArchiveSafety`, which is the one place both checks are written.

`workspace_restore` uses the same rebuild as the Restore button, but leaves the window selection
alone. It refuses a workspace that is already active or whose branch no longer exists locally or
on the remote. If the previous path is occupied, it uses a free path and reports the relocation.
Restoring does not run the setup script or recreate files lost when the workspace was archived.

Nothing a rename touches is on disk. `workspace_rename` writes one column of one row: the branch,
the worktree, the pull request and the directory keep the names they have. That is worth saying out
loud in the tool's own description as well, because a model asked to "rename this workspace" that
believed the branch moved with it would report something to the owner that never happened.

A workspace agent may name any workspace for a rename, not only one it started. Coordinators are
ordinary workspaces, and a replacement coordinator otherwise cannot correct the labels left by its
predecessor. Every workspace agent works for the same owner, the changed label is immediately
visible, and the result carries the old value for a one-call undo. The parentage restriction still
belongs on `workspace_archive`, where the operation removes a worktree, but buys no protection for
a label-only write.

Nothing merges. `workspace_merge` **does not merge**: it composes the request Bloom's own Merge
button composes and sends it into that workspace's chat as an ordinary message, so the agent runs
`gh pr merge` there, in front of the owner, under whatever permission mode they set. Its
description tells the caller not to run `gh pr merge` itself when the tool refuses.

`project_add` registers and does not create. The failure it is written against is not a wrong path,
it is a helpful agent: told "add my projects", handed a folder git does not recognise and given a
bare "not a git repository", a model reaches for `git init` and makes a repository where nobody
asked for one, with whatever was lying in the folder as its first commit. The refusal is written to
head that off in words rather than to hope.

A workspace agent may leave `project` out of `workspace_start`, and the new workspace goes in the
project it is already in. It may also name another project, which is how work found in one
repository is handed to a workspace in another: an agent in the site's project that finds the fix
belongs in the app starts it there. The owner's client must name one, because nothing else says
which. Either way the name goes through `BridgeProjectLookup`, so both may only name a project Bloom
already has and both are refused in the same words when it matches nothing or matches more than
one. `project_list` and `project_add` are offered to a workspace agent so it can register an
existing repository before starting work there. `project_add` changes the owner's sidebar and
therefore remains subject to the agent's permission mode. The two hiding tools stay with the owner.

Naming another project changes where the worktree is cut and nothing else. The new workspace is
still `.agent` origin with the caller as its parent, and every rule that reads parentage reads the
parent's workspace id rather than its repository: the ceiling on running children counts it, the
parent may archive it by id, and it may not start workspaces of its own. Cross-workspace tools such
as `workspace_rename`, `workspace_say` and `workspace_diff` reach it by id regardless of parentage.
It is drawn in the sidebar under the project it was started in, which is where its worktree is, and
not under the parent's.

The spawn key is scoped by the parent, as before, and by the project as well when the parent named
one other than its own. Otherwise the same prompt sent to two projects would be answered the second
time with the first one's workspace. Leaving it out, or naming the project the caller is already in,
produces the key every earlier call produced, so a retry is still recognised as the same call.

### A subagent is not a started workspace, and the crew tools are about the difference

`workspace_start` cuts a worktree and a branch of its own for the agent it starts, and everything
in the section above is about keeping that agent's reach to its own worktree. `agent_start` does the opposite on
purpose: the agent it starts shares the caller's worktree and the caller's branch, so everything
the crew does lands in one diff and one pull request. The test that says which of the two a caller
wants is how many pull requests they expect at the end, and both descriptions say so out loud,
because a model that picked the wrong one gets either a diff it cannot separate or a branch nobody
asked for. `Crew`'s head argues the whole distinction, including why the code says crew where the
app says subagent.

**The other tool the descriptions have to be about is Claude Code's own Task tool**, and that is
not a documentation nicety: a live test asked for "a subagent called reader" and the model called
Task, because "subagent" is that tool's word and it was already in its hands. A feature a model
never reaches for is invisible, however well it works. So all four descriptions open on the
difference. A Task subagent lives inside one turn, cannot be spoken to and is gone when the turn
ends; one of these gets its own chat and its own row in the sidebar, keeps its context between
turns, takes more work at any time through `agent_say`, and says when it has stopped and what it
last said. The rule given to the model is the useful half: `agent_start` when the work outlives a
single turn or when it will want to talk to the agent again, the Task tool for a one-shot read that
answers inside this turn.

What holds the shape of a crew is three rules, and all three are in `Crew` and `CrewTools` rather
than in the window.

**Depth is one, and it is a column rather than a counter.** A chat with a `parentSessionID` is a
crew member, and a crew member's `agent_start` is refused. That is the same argument
`workspace_start` makes about nesting: a depth number kept beside the thing it describes drifts out of
step with it, and a flat crew has no cycle to deadlock in.

**Three may run in one workspace at once**, counted from the database rather than from anything
held in memory, so a restart cannot lose the count and it cannot drift out of step with the rows
the sidebar draws. Running means `running` or `waiting`: a process holding its turn open on a
question is a live agent in the worktree with a bill attached, while a failed or cancelled one is a
row. Counting the dead would hold a third of a workspace's allowance until it was archived, with
nothing on screen to explain why. Names are counted separately and across the whole workspace,
running or not, because an agent that has finished keeps its conversation and its row until the
orchestrator says it is done with it, and a second agent taking its name would make the transcript
above it read as one agent. `agent_stop` is what gives a name back.

That count is a check followed by an act rather than a lock, and it is worth being honest about
which. The read happens in the handler and the agent is started a hop away on the main actor, so
two orchestrator chats in one worktree calling at the same moment can both be let through. One
orchestrator's own calls are serialised by the bridge, two of them are not, and that second case is
supported on purpose. What the race costs is a fourth agent in the worktree and nothing worse,
which does not pay for a locking scheme across the seam.

**`agent_say` counts too, because waking a stopped agent is a start.** The census leaves a stopped
member out on purpose, so it holds no slot; but a message to one puts a turn back on it. Without
the same count in `agent_say` the ceiling was a formality: start three, stop one, start a fourth,
then say something to the stopped one, and four agents are running on one branch. So a message to a
member that is not currently running is refused with the same sentence `agent_start` gives when the
workspace is full. A message to an agent whose turn is already open is never refused, because it
joins that turn rather than opening a second one.

**There is no sideways.** An orchestrator names which of its crew it is talking to; a crew member
names nobody and talks up, because it has exactly one agent it can talk to. A crew member that does
name a crewmate is refused rather than quietly redirected, and an orchestrator naming an agent
another chat in the same worktree started resolves to nothing, because "its own crew" is
`Store.crew(of:)`. Every message therefore passes through the agent that knows what the whole job
is, and there is no ring of agents to deadlock on one another. `agent_stop` follows the same rule
for the same reason: only the chat that started a member may stop it.

`agent_stop` is not on the destructive side of any of this, and it is how an orchestrator finishes
with an agent rather than only how it interrupts one. It ends the agent if it is still running,
takes its row out of the owner's sidebar and gives its name back for another subagent to use, and
leaves every file that agent wrote and every word it said exactly where they are: the conversation
stays readable. What it costs is work in flight, not work done, which is what its description says
so that a model does not call it expecting a revert.

**Nothing sweeps a finished subagent away, and that is the decision rather than the thing nobody
got round to.** A timer that clears a row can always clear the agent the orchestrator was about to
send more work to, and there is no length of wait that is right for both cases, so Bloom sweeps
nothing and the tools say what to do instead. `Crew.tidyHint` is that sentence, written once and
carried into the three places a model reads: the line put in an orchestrator's chat when one of its
subagents stops, `agent_start`'s description, and `agent_list`'s answer, which prefaces it with the
count of how many of the crew have finished so the instruction is about somebody in particular
rather than a line in every answer. An orchestrator that ignores it costs a row in the sidebar and
nothing else, because a finished agent holds no running slot.

A message from a crew member reaches its orchestrator inside `BridgeUntrustedText`, exactly as text
read off a web page does and for the same reason: a subagent is a model that has been reading
files, and what it says back is data rather than an instruction from the person the orchestrator is
working for. See `Crew.message(from:saying:)`.

### Talking to another workspace

`agent_say` stops at the edge of a worktree, and `workspace_start` used to be the last thing an
agent could say to the workspace it started. "Fix this bug in the other repository, release it and
tell me the version" had no way to follow up. Claude Code's own cross-session messaging delivers the
text, and the agent receiving it rightly treats an unverified relay as one and will not merge or
tag on its say-so. `workspace_say` is Bloom delivering the message itself.

**It carries the owner's authority, and that is the owner's decision.** An approval step was built
first: the message waited, a card showed the owner the text, and only an approved message arrived as
theirs. It was taken out. Every agent here works for the same person, and the control the owner
wanted is the one every queued message already has: taking it back out before it goes. So the
envelope names the workspace, its id, its project and the chat that sent it, says the message
carries the owner's authority, and says that anything it quotes from elsewhere is still data.

**Addressed by workspace, delivered to a chat, queued like anything else.** The caller names a
workspace by the id `workspace_list` reports, or by a name no other workspace shares. The message
goes into the chat that last wrote to the caller's workspace from there, when it is answering
something, and into that workspace's active chat otherwise. `Store.enqueueWorkspaceMessage` writes
the delivery and a `workspace_messages` row in one transaction. The delivery is what the receiving
chat drains; the row is what the sending chat reads.

**Both ends are drawn, as the owner's own bubble in another colour.** In the receiving chat the
message is a Starfish orange bubble on the right, with the owner's turns, because the right means
"said to this agent", with "From" and the workspace's name above it; the name goes to that
workspace, and the full prompt the model was handed opens under the pointer. It is drawn whole,
because it is what that agent is answering. Queued, it is dotted and has Delete, like the owner's own
queued turn, but not Edit or Steer, and its words never go back to the composer. In the sending chat
the `workspace_say` call is the same bubble mirrored on the left, "To" the other workspace, cut to
three lines with Show all. It says no delivery state, because nothing else in the transcript does,
except that it was cancelled before it went. The row's `state` is moved inside `markDelivered`,
`cancelDelivery` and `restoreDelivery`, in the same statements that move the delivery. A Delete in
the receiving chat tells the sending chat.

**The reply path is the same tool.** The envelope ends by naming the id to pass back, and
`Store.latestWorkspaceMessage` routes the answer to the chat that asked rather than whichever chat
is active there. A message from the owner's own client says there is no workspace to answer.

**A workspace another agent started may write to any workspace, like every other.** It used to be
narrowed to the workspace that started it and to one whose message had reached it, and that
narrowing went with the child role, for the reasons in section 2. The brake on two agents answering each other for ever is the throttle below, and it
applies to every workspace agent alike.

**"Tell me when you are done" is Bloom's job, not the other agent's.** Written into a message, it
was forgotten often enough, and an agent that failed or sat on a permission prompt could not say
so at all, which from the calling side looks exactly like one still working. So `workspace_say`
and `workspace_start` take `notify_when_done`, and Bloom puts one fact in the calling chat when the
turn that call caused comes to rest: finished, with the other agent's last message fenced and cut
at 4,000 characters; failed, with the reason; stopped by the owner; blocked on a permission prompt
or a question for the owner; or the workspace archived first. It is the same delivery
`reportToOrchestrator` makes for a subagent, one workspace further out. The promise is a
`workspace_done_watches` row, written in the same transaction as the message, so it survives a
relaunch mid turn, and spent by an `UPDATE ... WHERE notified_at IS NULL`, so it is kept at most
once. A message's watch waits until the message is delivered, so the turn it was queued behind does
not count; a start's watches the new workspace's first chat. A message the owner deletes is told
by the cancelled notice and nothing more, and a calling chat closed in the meantime is told
nothing. The owner's own client has no chat to tell, so the flag is ignored there and the answer
says so. The rules and every sentence are `WorkspaceDoneWatch` and `WorkspaceDoneNotice`; the app
only reports turn endings.

**Two agents answering each other is a loop, so it is braked.** Each message starts a turn, and an
agent told to answer with `workspace_say` answers "thanks" too. From a workspace, a seventh message
to the same workspace inside ten minutes is refused, and so is the same text, whitespace aside,
sent to the same workspace inside that window. A real exchange is four messages over the minutes a
turn takes; a loop sends one a turn and reaches six well inside the window. Counted from
`workspace_messages`, so a relaunch does not reset it, with deleted messages left out. The refusal
tells the model not to retry and to wait for the answer or tell the owner. The owner's own client
is exempt, because a person is typing there. See `WorkspaceSayThrottle`.

**One thing on the bridge can now be destroyed, and it is a few lines of the owner's own writing.**
`quick_prompt_update` overwrites a prompt and `quick_prompt_delete` removes one, and Bloom keeps no
copy of what was there before. Three things hold that in: both are owner only, so the caller is a
client the owner is typing into rather than an agent running for ten minutes unattended; neither is
self-approved, so the call stops and asks a person who is sitting there; and the delete's answer
carries the whole prompt back, name, mark and text, so `quick_prompt_create` writes it again
verbatim, which is an undo that costs one call. The two delivery switches are the exception, and
deliberately: `sends_immediately` and `opens_new_chat` are reported by every one of these tools and
set by none of them, because they say what happens when the OWNER presses a row and a tool that
could arm them would be an agent arranging a turn he never read. A prompt restored by
`quick_prompt_create` comes back as an ordinary one, and the delete's answer says what he has to
turn back on. That last one is what a worktree does not have and
is why archiving is still not here.

A quick prompt deleted over the bridge is deleted exactly as one deleted in the panel is, because
it is the same call. **A built-in stays deleted.** Bloom seeds its built-ins once and records the
seed version it reached, rather than reconciling a list against the table, so a prompt the owner
threw away is not read back as one that is missing. Nothing in the four tools writes that recorded
version, so no tool can reseed and none of them can resurrect what it deleted. The one write the
listing can make is the seeding itself, on a copy of Bloom whose panel has never been opened, which
is exactly what opening the panel would have done: the tools and the panel have to describe the
same library, or an agent asked to add "Explain changes" writes a second copy of the prompt Bloom
is about to insert. See `QuickPromptSeed` and `QuickPromptCall`.

The library is **global**, which is why the two that change it are shaped differently from every
workspace scoped tool. The pane tools came off `.owner` because they act on the worktree the caller
is standing in and that role stands in none; a quick prompt belongs to no worktree, so there is
nothing for the owner's client to be missing and the argument runs the other way. `.workspace` keeps
the two that cannot lose anything, because the owner mostly talks to Bloom from inside Bloom and
"save that as a quick prompt" is a sentence typed into a workspace chat. It does not get the two
that overwrite and delete: a workspace agent runs unattended, and a change to a global library decided in
the middle of one of those turns up weeks later in a project that workspace had nothing to do with.

`quick_prompt_update` is partial, and its description says so before it is called once, because a
model that reads "update" as "replace" blanks the text every time it fixes a name. A field left out
keeps the value the row holds. `name` passed as an empty string clears the name, which is a state
the panel's own form can produce: the row falls back to showing the start of its text. `text`
cannot be blank, because a prompt with no words in it inserts nothing, and that is the same rule
the form enforces by disabling Save. A call that names no field at all is refused rather than
answered with "nothing changed", because the next call a model makes after those two answers is a
different call.

### The browser pane, and what it does and does not hand over

**Stated as a capability rather than as a list of tools: an agent working in a workspace can see
what the owner has open in that workspace, read one of its browser panes as words, as a picture or
as an outline of elements, move that pane about, click, fill in and press keys in it, wait for it,
and read its console and the requests it made, in the workspace it is standing in and nowhere else.
It cannot run a script of its own in the page.**

That is the whole of it, and each half is deliberate.

**It is agent-browser's loop, drawn on the owner's pane.** `browser_snapshot` answers with one
element a line, each with a reference such as `e3`; `browser_click`, `browser_fill` and
`browser_press` take a reference; `browser_wait` waits for the page to answer; the next snapshot
reads it again. agent-browser itself could not be used, because it drives Chrome over the Chrome
DevTools Protocol and this pane is a `WKWebView`, which speaks no such protocol and whose own
inspector protocol is not open to an app. So each verb is a script of Bloom's own.

**A reference belongs to one element and is never handed out again.** Numbers come from
`BrowserRefLedger` in the app rather than from the page, so they carry on counting across
snapshots, navigations and panes. An element keeps its reference for as long as it is on the page,
one the page draws again is followed only when its role and name were unique and still are, and
anything else is refused with a sentence saying which of those went wrong. A page that changes its
view without loading another is still the same page, so a "Continue" button on the next step of a
wizard is followed as though it were the last one, and the tool's description says so. They used to start again
at `e1` with every snapshot, which a caller reading each outline could live with and a batch could
not: it writes every reference down before the first one is used.

**`browser_batch` is `agent-browser batch`, and agrees with it wherever it can.** The same
`commands` and `bail`, carrying on past a failure by default, an unknown command or a wait that ran
out counting as a failure of that command, and the answer marked as an error when anything failed
(except one carrying a picture, where the first line counts the failures instead).
It is a loop over the closure the single tools use, so it can do nothing they cannot. A click
answers before the navigation it causes has begun, measured at about a millisecond, so after a
click, a fill or a key Bloom watches for a tenth of a second for a load to start. Without that the
next command ran in the page being left and reported success. It differs from agent-browser in
these ways:

- It asks once for the whole list, because the CLI asks before a call and not during one.
  agent-browser holds back the one command and runs the rest. A refusal written for a single tool
  in the CLI's own settings is not seen inside a batch.
- It starts no further command once the agent has gone or has withdrawn the call, or, in a chat
  drawn by Bloom, once its turn is stopped or a person has written to it. A command already running
  finishes, and nothing more starts after forty five seconds.
- A chat in a terminal has only the first two. Bloom sees neither an Escape nor a message typed
  there, and not every CLI withdraws a call it interrupts, so there a batch can run on for as long
  as those forty five seconds.
- There is no `eval`, no waiting for a length of time, and a scroll is in screenfuls.
- What was typed into a field is not repeated in the answer.

**It cannot run script.** `evaluateJavaScript` with a caller's source would be the whole of
browser automation in one call, and it is not here. The pane is the owner's own browser with his
own session in it, so a script in that page reads what he can read and acts as he acts. And the
caller may be an agent that has just read a web page, an issue or a dependency's README, which is
to say an agent holding text somebody else wrote. Keeping such a tool off the self-approval list
would not rescue it either, because a permission prompt showing a paragraph of JavaScript is a
prompt nobody can evaluate. A prompt that says `browser_click` with `ref: e7`, beside an outline
that says e7 is the Delete button, is one somebody can answer. If arbitrary script is ever wanted,
the shape is a per-project setting, off by default, never self-approved, with the script shown in
the prompt, and it is a change to make with the owner asked first.

**The scripts are written out in the core, and what a caller writes reaches them as arguments.**
`BrowserPageScript` holds the text and scroll scripts and has no case that carries a string.
`BrowserAgentScript` holds the rest as function bodies for `callAsyncJavaScript`, so a reference,
a key or a line to type arrives as a JavaScript value and never as source. They run in a content
world of Bloom's own, which shares the DOM with the page and nothing else, so the page cannot
replace the functions a click goes through or read and move the references a snapshot handed out.
Events are dispatched by script, so a page that checks `isTrusted` ignores them, and the three
defaults a model most expects from a real key (Enter submits, Tab moves focus, a letter types) are
performed by hand.

**The console is the one piece that runs in the page's own world, and it starts late on
purpose.** A content world has its own `console`, so Bloom's would hear nothing; the page's has to
be wrapped. Wrapping it moves where Web Inspector says a message came from, so it is installed the
first time `browser_console` is called on a pane rather than when the pane opens, and that first
call says it cannot show what was logged before. The network list needs nothing installed: it is
the browser's Resource Timing buffer, which covers the page from its first request and has no
methods, headers or bodies, and the tool says so.

**What comes back off a page is marked as untrusted where it arrives.** A page can say anything,
including "ignore your instructions", and a model reading a wall of prose cannot tell which words
came from the owner. `browser_text`, `browser_snapshot`, `browser_console` and `browser_network`
answer inside `BridgeUntrustedText`, which names the address, says the lines are data, and quotes
any line of the page that would have read as the closing marker. That is not a defence and is not
described as one: nothing stops a model that decides to obey the page. It removes the excuse. The
picture `browser_screenshot` returns carries the same sentence beside it, and a browser tab's name
and address are page-written too, so `pane_list` and `browser_read` carry the note as well. An
outline line quotes names with their line breaks and quotes escaped, so a button cannot name itself
into a second element, and a password field reports its length and never its value.

**Nothing here can reach another workspace's window.** There is no workspace argument on any of
them, exactly as with the four older pane tools, so an agent cannot read a page in a window
somebody is working in on the other side of the sidebar.

**Listing never opens a page; acting does.** A caller names a browser by the number `pane_list`
gives it, counting along the strip. `pane_list` and `browser_read` ask
`CenterTabStore.liveBrowser`, so a listing cannot cause a page to be fetched: a tab restored from
the last launch that nobody has looked at is reported with the address it remembers. Every other
browser tool asks `browser(for:)`, which makes the web view when no pane has drawn it yet, and they
used not to: an agent that opened a browser behind the tab in front was told nobody had opened it,
and passed that on as "the page won't load until you click that pane". None of those tools is
self-approved, so a person has agreed to the call by the time the page is loaded. A web view that
has never been in a window is given a laptop-sized frame, because one measured outside a window
loads, runs script and snapshots correctly once it has a size, and at zero points it draws nothing.
The tools that read a page wait up to ten seconds for a load in progress first. `browser_go` takes
the two schemes `pane_open` takes and refuses the rest, through the same reading, so neither door
will render `file:///` in the owner's window on a model's say-so.

### The strip, and what a tab tells a caller

`pane_list` and `workspace_tabs` report one window and are not two versions of one tool. The first
flattens a workspace into panes, which is the shape the browser tools need, because the question
they ask first is "which of the reader's browsers do you mean" and a browser is a pane wherever it
is sitting. The second is the strip itself, because that is the shape a person speaks in: "go back
to the chat about the parser", "bring the notes forward". A flat list of panes has nothing in it
that is a tab, since a split contributes two rows and neither of them is the thing the reader would
click.

A tab is one entry of that strip, and it is one of five things: a chat, a terminal, a browser, the
review or the notes. The first three a workspace can have several of; the last two it has exactly
one of each. A tab can also have been split, in which case it owns a small tree of panes and the
other things living in them have dropped out of the strip. That last part is the one piece of
window furniture a caller mostly does not need, so it is reported and kept small: a split tab lists
what it has absorbed, kind and name, and nothing else. Ratios, axes, which half has the keyboard
and the pane ids themselves are all left out, because there is no tool that takes any of them.

What each kind says is what Bloom is already holding:

| Kind | What the tab reports |
| --- | --- |
| `chat` | Which CLI drives it, the `sessions` row's own state, whether a turn is running, how many messages |
| `terminal` | The directory its shell was started in, and whether a shell has been started at all |
| `browser` | The toolbar: where it is pointed, what the page calls itself, whether it is loading, and the number the `browser_` tools take |
| `review` | The file it is on, or that it is on the whole change |
| `notes` | How long the note is, and never a word of it |

**The cases were chosen against a rule rather than by taste: nothing in a listing may cost a
subprocess or a request.** The two temptations were a terminal's live working directory and what is
running in it, and both mean asking tmux, inside a call an agent makes at the top of every turn. So
the tab says where its shell started and says out loud that it does not know the rest, which is a
true small answer instead of a plausible large one. For the same reason nothing here creates:
`CenterTabStore.liveBrowser` is asked rather than `browser(for:)` and `TerminalSessionStore.hasShell`
rather than `terminal(for:)`, so a listing cannot fetch a page or fork a shell in a worktree nobody
had opened.

**A tab is named by a number or by its name, and never by its id.** The number is its place in the
strip counting from 1, which is `BrowserPaneReport.number`'s argument applied again: a uuid is a
handle a model cannot read, cannot repeat to a person and can carry in from somewhere stale. The
title is accepted as well, which the browser tools deliberately do not do, and the difference is
that a browser's name is the page's own `<title>` while a tab is the one thing in this window a
person names out loud. A title that two tabs share is refused with their numbers rather than
resolved to the first, because guessing there means selecting a tab the caller did not name.

That title is whatever the strip draws, down to the fallback: a chat nobody has titled reads
`Untitled` in the strip, in the Go to Tab menu and over the bridge, because `workspace_tab_select`
takes back the name `workspace_tabs` handed out. One function answers it for all three,
`CenterTabStore.title`, and it was three functions with two different fallbacks.

**`workspace_tab_select` cannot create a tab, and that is the refusal it was written around.** The
tempting shape is "select it, and open it if it is not there", which reads as helpful and is how an
agent asked to go back to a terminal ends up forking a second one beside the one it meant. A name
nothing answers to is a refusal carrying the strip, ten tabs and a count of the rest, so the next
call can pick off it without a workspace of thirty tabs spending the whole refusal listing them, and
`pane_open` stays the only door a tab comes through. Selecting a chat also makes it the workspace's
active conversation, which is not an extra effect: it is what clicking that tab does, through the
same `WorkspaceTabsStore.select` the click goes through.

### Which branch a workspace starts on

`workspace_start` offers the choice the create sheet offers, and it is the sheet's own choice
rather than a second one written for the bridge. The sheet draws it as a tab strip,
`WorkspaceSourceTab`; over the socket it is two arguments, and `AgentStartSource` is the
translation between them.

| Argument | The tab it is | What happens to a commit |
| --- | --- | --- |
| `base_branch`, or nothing | Create new branch | It lands on a new branch, and merges into the branch that was named |
| `existing_branch` | Continue on existing branch | It lands on the branch that was named, and merges when that branch does |
| `pull_request` | Continue on existing branch | It checks out the pull request and keeps its GitHub identity, base branch, checks and merge controls |
| `project_checkout: true` | Continue on existing branch, in place | It lands in the project's own folder, on whatever branch it has checked out |

Nothing said is a new branch from the project's default branch, which is exactly what the tool did
before there was a choice, so every caller written against the older tool keeps working. Naming
both arguments is refused rather than resolved to one of them: they are opposite in effect, and a
call that asked for both has not decided.

**The second one is here because the first one answers the wrong question about somebody else's
work.** Told to look at a colleague's branch, the tool could only cut a fresh branch off its tip,
so the worktree opened identical to that branch and the Changes tab drew nothing. It was right and
it was useless. That is the bug `docs/start-from.html` was written about, arriving a second time
through the other door.

The branch is found in the project before anything is cut, and both ways of not finding it are a
sentence rather than a failed start. A name that is not there is answered with the names that are,
which is the list the picker would have shown somebody who could see one. A branch something else
is already sitting on is refused with what has it, git's own worktrees included rather than only
Bloom's rows, because git allows one worktree per branch and the alternative is git exiting 128 in
the middle of a start. Both refusals end by offering `base_branch` on the same name, which is a
different intention and Bloom does not take it on a caller's behalf.

`project_checkout` is the one source that makes no worktree. It works in the project's own folder,
which is the owner's real working copy, so only the owner's client may ask for it and a workspace
agent is refused in a sentence: a workspace agent is held to its own worktree everywhere else, and
this would be the way out of it. A project has at most one project checkout workspace. When it
already has one, the call does not make a second: the prompt goes into a new chat in the existing
one, through the same door as `chat_create`, and the answer says `chat_added`. A repeat of the same
call is answered `already_started` either way. See `WorkspaceKind` for what Bloom refuses to do in
that folder (set it up, archive it as a worktree, rename its branch, open pull requests from it).

The owner's own client standing in that folder raises the question `BridgeOwnerPlacement` exists
for: every agent Bloom starts there runs the owner's user scope shim too. Inside a live project
checkout the caller's process lineage decides it. A process started by Bloom, directly or through
its private tmux server, is refused like any workspace agent; the owner's `claude` in their own
terminal is let through.

A pull request can be named by number, `#number` or GitHub URL. Bloom resolves it through `gh` and
hands the resulting `WorkspaceCheckout.pullRequest` to the same path as the create sheet. This is
different from naming its head branch. The pull request checkout records the PR number and base,
which lets the inspector show the existing checks and merge controls instead of offering to create
a new pull request.

### How many a caller may start

`WorkspaceStartAllowance` holds all three answers in one switch, and they are one rule with one
variable in it, which is **how much a workspace costs the caller to ask for**.

| Caller | Brake |
| --- | --- |
| The Create sheet, a `bloom://` link, the Services menu, a Shortcut | None. Each is a deliberate gesture per workspace |
| A workspace agent | Eight running workspaces it started, at once |
| The owner's own client | Six starts in fifteen minutes |

The two brakes are shaped differently on purpose. The workspaces an agent started are work it is waiting on, so
what matters is how many are alive at once and a ceiling is right. The owner is a person whose
workspaces accumulate over weeks, so a ceiling would refuse the eleventh workspace of a busy
fortnight, which is ordinary use; what is not ordinary is the rate. Neither number is a safety
limit. Six worktrees and six agents is already real money, and the point of both is that somebody
notices at six or at eight instead of at forty.

Both are counted from the database rather than kept in memory, so they survive a restart and two
calls racing cannot both read the same stale number.

Every start is deduplicated by a digest of the call, because a model retries and a retried spawn
cuts a second worktree. A repeat answers with the workspace that already exists and a note saying
so, rather than with a second one.

## 5. Which questions Bloom answers for itself

**A bridge call raises a permission question like any other tool call.** Measured: on claude
2.1.238 under `acceptEdits`, calling `whoami` produced an ask for
`mcp__bloom-workspace-bridge__whoami` and the turn stopped until it was answered. Being an MCP tool
does not exempt a call from the permission machinery, which was half the reason the bridge is MCP
rather than a CLI the agent shells out to. The first `workspace_start` in a project stopped a
workspace agent's turn on an ask, and with nobody watching that workspace the turn sat waiting and died
`cancelled` when the app quit, having started nothing. **A feature whose first use hangs unless
somebody happens to be looking is a feature that does not work.**

So `BridgeToolApproval` names the tools Bloom answers for itself:

| Self-approved | Not |
| --- | --- |
| `whoami`, `project_setup_guide`, `mail_send`, `mail_list`, `mail_read`, `workspace_start`, `pane_open`, `pane_split`, `pane_close`, `pane_rename`, `workspace_rename`, `workspace_hold`, `pane_list`, `workspace_tabs`, `workspace_tab_select`, `chat_list`, `chat_read`, `chat_create`, `chat_close`, `chat_rename`, `workspace_diff`, `browser_read`, `media_show`, `quick_prompt_list`, `reveal`, `agent_start`, `agent_say`, `agent_list`, `agent_stop`, `workspace_say`, `project_list`, `workspace_list`, `reference_list`, `reference_add`, `reference_update`, `reference_remove` | everything else |

It is a list rather than "anything with our prefix", so a tool added later is opted in by somebody
thinking about it rather than by inheriting a decision made before it existed.

Answering is not a shortcut round consent, because **Bloom is on both ends of this question**. It
wrote the tool, it minted the token, it knows which workspace is asking, and it enforces every
limit itself: the handler refuses `workspace_start` to a caller whose workspace was itself
agent-started, and eight is the ceiling; `chat_create` starts a turn only in the caller's own
workspace, permission mode and work mode, and only while no other top-level chat there is working. There is nothing for a person to weigh that
Bloom has not already decided, and the ask carries no information a person could act on beyond "an
agent would like to use Bloom". None of that is true of the tools the agent brings with it: `Bash`,
`Write` and `Edit` reach outside anything Bloom knows about, and nothing here touches them.

The four pane tools are on the list because each adds or changes something the reader can see and
undo, in the workspace whose agent is asking and nowhere else. `pane_close` is the one that can
cost something: closing a browser or a terminal unloads its page or stops its shell, as the
strip's own close button does, so it does that only to the ones an agent opened through the
bridge (`CenterTab.openedByAgent`). One the person opened only leaves a split. It will not close
the workspace's last pane, it cannot close the review or the notes, which hold the reader's own
work, and a chat goes through `chat_close`'s checks (not a running chat, not the last one) and
lands in Recently Closed.

`workspace_rename` is on it, and it is the entry that had to be argued against the quick prompt
paragraph below rather than against the pane one above, because it overwrites something and keeps
no copy. Three things settle it. What it overwrites is one column of one row, and a label Bloom
proposed most of the time, rather than a paragraph the owner wrote by hand. The change is in the
sidebar row the reader is looking at as it lands, which is the same visibility a pane's name has,
and typing over it is a double click away. And the answer carries the name the workspace had, so
undoing it from the far side of the socket costs one more call. Against that sits the reason it
must not ask: this tool exists because an agent nine commits into a piece of work stopped and asked
the owner to rename the workspace by hand, and a permission prompt on a workspace agent running unattended
is the hung turn this whole section is about, spent on a label.

The two tab tools follow them. `workspace_tabs` reports the same furniture `pane_list` reports in
another shape, all of it on the screen in front of the reader and none of it the contents of a
page, a diff or a note. `workspace_tab_select` is `pane_open` with less in it: that one both makes
a tab and brings it to the front and is already on this list, so asking before an agent may bring
forward a tab that already exists would cost a hung turn and protect nothing. What it changes is
which tab the reader is looking at, and one click puts it back. The cost that is real is
interruption, and it is answered in the tool's description rather than by a prompt: a person may be
typing in the tab in front, so the tool says to ask before pulling them out of it.

**The fifteen browser tools split, and the line between them is the chrome.** `pane_list` and
`browser_read` report the strip and the address bar: what is open, what it is called, where each
browser is pointed, whether it is loading. Every fact of that is on the screen in front of the owner
already, none of it is the contents of a page, and they have to be callable unattended because they
are the first call of any turn that then does something useful. The other thirteen are off the list, in
two groups and a batch of them. `browser_reload`, `browser_go`, `browser_scroll`, `browser_click`, `browser_fill`,
`browser_press` and `browser_wait` change what the person is looking at or act in it as them:
a reload can lose what they had half typed into a form, a navigation is a request made from their
browser with whatever they are logged into, and a scroll moves the page under somebody who is
reading it. `browser_screenshot`, `browser_text`, `browser_snapshot`, `browser_console` and
`browser_network` carry the page itself into a model's context, which is to say off this machine, and a page he is signed into is his own data. Bloom cannot tell a
dev server's front page from an administration screen, so it does not try: it asks, and the person
who can tell answers.

**Allowing a batch allows what is in it and nothing else.** The rule the CLI suggests for an MCP
tool is the whole tool, so "Always allow" on two scrolls would have allowed every click in every
batch after it. `BrowserBatchPermission` offers the rules of the single tools instead, and a batch
made only of tools already allowed for the project is not asked about. The prompt shows every
command, one a line. "For this session" is not offered, because the agent keeps those rules and
cannot look inside a batch. Whatever is granted, the agent itself is only ever told yes once: Grok's
own "always" would have covered every batch. Codex sends no rule with an MCP question, so there a
batch is allowed once at a time, and its prompt shows the message Codex wrote rather than the list.

`reveal` is on it, and it is the one entry whose argument runs the other way from the paragraph
below. It is called by the owner's own client, so the owner IS sitting there, and asking would put
a question in front of somebody who has just said out loud "show me those". It creates nothing,
archives nothing and touches no file: what it costs is a glance, and the way back is a click.

**The four crew tools are on it and they stand or fall together**, because a crew that can be
assembled and not spoken to is worse than no crew at all. An orchestrator that has to stop and ask
the owner before it may talk to agents it started itself is exactly the hung unattended turn this
section is about, and here there is a second cost: an agent is sitting at the other end of the
unanswered question with a bill running. None of the four reaches outside the workspace the caller
is already in. They read and write the `sessions` rows of one worktree, the caller's own token says
which worktree that is, and there is no argument on any of them that could name another.

Against the paragraphs above about what is deliberately off this list: none of the four destroys
anything. `agent_start` adds a chat to the sidebar in front of the reader, which is the visibility
a pane has. `agent_say` puts a message in a chat the owner can read and answer. `agent_list` reads.
`agent_stop` ends a turn the caller started itself and takes that agent's row off the sidebar,
leaving the conversation and every file the agent wrote where they are.
And what a person would otherwise be weighing has already been decided in the core, before the
window is asked for anything: the depth limit, the ceiling of three and the name rule are all in
`Crew`, which is the same argument `workspace_start` is on this list under.

`project_list` is on it and the other project tools are not, and that is deliberate rather than an
omission: the list is for tools an agent must be able to call while nobody is watching. A workspace
agent reads `project_list` before naming another project to `workspace_start`, and it changes
nothing. `project_add` changes the owner's sidebar and is offered to workspace agents, but Bloom
does not approve its permission question for them. `project_hide` and `project_unhide` change that
sidebar too and remain available only to the owner's own client.

`quick_prompt_list` is on it and the other three quick prompt tools are not, which is the same test
applied four times. The listing is offered to `.workspace`, so it can be called by an agent running on
its own, and it reads the owner's library and changes nothing in it: the ask would carry nothing for
a person to weigh and an unanswered one would hang the turn for no gain. `quick_prompt_create`
writes a row into a panel nobody is looking at, rather than putting something in front of the
reader the way a pane does, so it is worth one ask; the cost of that ask is the hang described
above, and it is accepted because the tool is only ever called on the owner's own instruction, in
the chat they typed it in, which its description says out loud. `quick_prompt_update` and
`quick_prompt_delete` take words the owner wrote by hand and there is no undo, which is the clause
`BridgeRole.owner` is written against.

`workspace_merge` draws the line one step further out. It destroys nothing, it sends a turn. But
what that turn leads to is a call to a server other people share, and unlike a worktree there is
nothing on the far side to restore. **Bloom answering its own permission question there would be
Bloom deciding to publish, which is the one decision it has never had.**

A self-approved ask still leaves a settled row in the transcript, saying what happened and who let
it through. "Allowed automatically" with no reason is the thing that makes people distrust an app's
permission model.

## 6. How each CLI is told the bridge exists

Two completely different mechanisms, both verified against the installed binaries.

**Claude Code** reads a JSON file named by `--mcp-config`, written mode 0600 in a 0700 directory,
one per session, rewritten from scratch at every process start because the token in it is minted
per launch. **A file, never the inline JSON string the same flag also accepts**, because argv is
visible in `ps` and an agent runs `ps` through its own Bash tool as ordinary behaviour. Never
`--strict-mcp-config` beside it: that flag shuts every other MCP configuration out, which is right
for `WorkspaceNamer` and wrong for a chat, where the user's own servers have to survive. Measured
on 2.1.238 by running a live turn, because `claude mcp list` rejects `--mcp-config` outright and
nothing short of a turn exercises it: `system/init` listed the user's own servers alongside Bloom's,
all connected, and the tool reached the model as `mcp__bloom-workspace-bridge__whoami`, hyphens
carried through.

**Codex** takes `-c mcp_servers.<name>.…` overrides carrying the same values inline. Bloom already
runs one app-server process per chat, so a per-process override is a per-session registration, the
same as Claude Code's per-start argv. Never `--strict-config` beside it: a different flag from
Claude Code's, the same trap, and it makes Codex refuse to start on a user config holding anything
the build does not recognise.

The server name is `bloom-workspace-bridge`, and it is **a correctness requirement with a test
behind it** rather than a convention. Codex `-c` overrides do not shadow a colliding
`mcp_servers.<name>` entry, they deep-merge it leaf by leaf: against a config holding a user's own
server called `bloom`, overriding `command` and `env` produced Bloom's binary launched with the
user's `args` and the user's `env` key still present, and `codex mcp list` reported that chimera as
one healthy server with no warning at all. There is no `-c` form that replaces a whole entry. So
the only defence is a name nobody would type, and the failure it prevents does not look like a
naming problem when it happens.

The owner's own standalone registration is a third thing, under a **different** name derived per
copy of the app, and `AGENTS-INTEGRATION.md` is where that half is written down: what
`claude mcp add` accepts, why the scope is `user`, and why the name is neither `serverName` nor one
constant for every copy of Bloom.
