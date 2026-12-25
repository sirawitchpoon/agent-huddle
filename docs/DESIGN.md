# Agent Huddle: how it works

A floating macOS window that lists every Claude Code session on this Mac and answers their prompts. One `PermissionRequest` hook goes through a small program to a unix socket. The app holds the other end. Everything else is read-only.

```
Claude Code ──PermissionRequest──▶ huddle-hook ──unix socket──▶ Broker ──▶ window
                                   (stdin/stdout)               ▲
        claude agents --json · transcripts · Desktop files ─────┘ read only
```

## What Claude Code does

Measured with the real `claude` 2.1.355 and a fake API (`Tests/E2E`):

| Case | Result |
| --- | --- |
| Claude's own card and the hook are both open | They race. The first answer wins, a later one is ignored. |
| The card is answered first and the session stays open | The hook is **not** told. It has to notice by itself. |
| The hook leaves without output | The card keeps working as if there were no hook. |
| `claude -p` with nobody to ask | Claude waits for the hook, so the hook has to leave fast. |
| A subagent asks | The input carries `agent_id` and `agent_type`. |
| A PreToolUse hook gave a reason | Claude's card shows it. The PermissionRequest input does not have it. |
| The hook waits for 11 minutes | The answer still counts, with `timeout: 3600`. |

## Decisions

- **One hook, not many.** The hook runs only when Claude would prompt anyway. Steps, activity and titles are read from files, so they are there from the start, and other hooks are not affected.
- **`huddle-hook` has no logic.** It passes stdin to the app and prints the app's answer. Whatever goes wrong, it prints nothing and exits 0. Without the app it is gone in about 10 ms.
- **A unix socket, no TCP.** The folder is 0700, the socket 0600, and the peer's user id is checked. There is no port and no token.
- **One request is one connection.** An answer is written on the connection its request came in on and nowhere else. The interface has to send back the digest of the request it showed.
- **No "always allow".** The app never sends `updatedPermissions`.
- **The broker has no interface code.** `HuddleBroker` is the whole interface to it. `huddlectl serve` runs it without a window, and a phone client could use it later.

## Life of a request

`RequestMachine.step` is the only place that changes a request. Bytes come only from the first answer while it is `open`.

- **Shown** when a person is being asked: `claude agents` says `waiting`, or it is a background job. A session that Claude Desktop knows is shown at once and checked while it is on screen.
- **Held.** The broker then sends one byte to the hook. A hook that does not get it within 8 s leaves, so an app that hangs cannot hold up an unattended run.
- **Settled elsewhere** when the transcript shows that the tool call went on. The call is found by name and input, in the subagent's own transcript if there is one.
- **Suspect** when the call cannot be found any more. It is still shown, but only Claude can answer it.
- **Let go** after 3570 s, when the app quits, when Claude goes away, and when it is dismissed. Claude's own card stays in charge.

## What guards an answer

- The buttons work only after they have stood still for 600 ms. They lock again when the layout, the window or the state of the request changes, because the next request slides under the pointer after an answer.
- Allow works only while the whole block with the command is in view. The list around it scrolls, and a new request is put in above the rows.
- Text that does not fit has to be scrolled to its end before Allow works. Text over 200 KB cannot be answered here.
- Picking an option only marks it. A send button sends it.
- Characters that a screen hides or that turn text around are written out, as in `⟨U+202E⟩`.
- The folder the command runs in is always shown.
- Tools the app does not know are shown but not answered here.

## The window

- Three modes, remembered between launches: **panel** (every session by name), **strip** (one bar of pictures) and **menu bar** (`hidden` in code: only the icon, with a red count while something waits). In the menu bar mode a click on the icon opens the panel under it, and a click elsewhere closes it, except on the pages for pictures and names. A new request never opens it by itself. Opening the app again also opens the panel, for a menu bar that is too full to show the icon.
- Red means one thing: a session is waiting for you.
- **Glass.** The surfaces are Liquid Glass, and older systems get a material. What has to be read before a click lies on a solid surface: the command, the folder, the warning and the buttons. The window has a clear edge of `Glass.bleed` for the shadow, and `WindowController.frame` makes up for it.
- **The strip is a Dock.** `DockMath` lets the pictures grow near the pointer and keeps the spot under the pointer in place. The bar grows into room that is already set aside, so nothing below it moves and no button locks. `PointerReader` follows the pointer, because the window is neither key nor in the active app. With Reduce Motion the pictures keep their size. Idle sessions that do not fit the display are counted as +N; waiting and working ones are always shown.
- Idle sessions can be hidden. A session that starts to work or to wait comes back by itself.
- A project without a picture shows the default picture, or its initials. A worktree counts as the project it was made from.
- The app takes a name and a picture (`AppLook`). Both show at once, the picture also in the Finder. `scripts/install-app.sh` gives the bundle the same name. The hook path does not contain the name.
- Quit, SIGTERM and a failed start stop the broker first and then call `terminate`. Calling `terminate` straight from the main queue hangs, because it waits for work on that queue.

## Reasons from your own gate hook

If you have a PreToolUse hook that answers `ask` with a reason, the reason is worth seeing before you allow the command. Let the hook write a log before it answers, and name the log in `~/Library/Application Support/AgentHuddle/config.json`:

```json
{
  "byFolder": {},
  "gateLog": { "path": "~/path/to/gate.jsonl", "asked": { "decision": "ask" } }
}
```

Each row is a JSON object with `ts`, `session_id`, `agent_id`, `command` and `reason`. A row counts as a stop when it has all the values under `asked`, which are yours to choose. The gate may write marks such as `<token>` in place of secrets and may keep only the first 300 UTF-16 units of a command. The newest row of a command decides. A row whose command was masked or cut counts when it fits piece by piece and is under a minute old.

## Plan usage

`mod/` is a small Claude Code mod. On `session.measure` it writes the plan limits that Claude Code reports to `usage.json` in the app's folder. Every session reports what its own last response said, so of two readings of the same window within ten minutes the higher one counts, and a window that a session does not name is kept until it resets. The app leaves out windows that have reset since, and says how old the figures are when that is more than half an hour. Neither part reads a login or calls the API.

## Known limits

- A session that ends its turn with a question in plain text shows as idle. Claude Code gives no signal for it.
- Transcripts and Claude Desktop's session files are not documented formats. The code that reads them is kept small, and a change there costs steps, titles or links, not the list or the answers. `huddlectl doctor` tells which source can be read.
- A process of the same user could take the socket path while the app is closed. Such a process could also edit `settings.json`.
- The 600 ms also pass while nobody can see the window, for example behind a locked screen. The command is still on screen when the owner comes back.
- Not tried: several displays with different sizes.

## Tests

- `swift test`: the state machine, the parsers, the broker with the real `huddle-hook`, and real mouse events on the real window.
- `node Tests/E2E/run.mjs`: the real `claude`, in its own `CLAUDE_CONFIG_DIR`, against a fake API. No login, no model, and no session of yours is touched.
- `node --test scripts/*.test.mjs`: the two installers, on stand-in files in temporary folders.
