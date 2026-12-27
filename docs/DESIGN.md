# Agent Huddle: how it works

A floating macOS window that lists every Claude Code session on this Mac and answers their prompts. One `PermissionRequest` hook goes through a small program to a unix socket. The app holds the other end. Everything else is read-only, and so is what it shows of other computers.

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

- Three modes, remembered between launches: **panel** (every session by name), **strip** (one bar of pictures) and **menu bar** (`hidden` in code: only the icon, with a red count while something waits). In the menu bar mode a click on the icon opens the panel under it, and a click elsewhere closes it, except on the pages for pictures and names. A new request never opens it by itself. Opening the app again also opens the panel, for a menu bar that is too full to show the icon. While the control room is open it brings that window forward instead, unless the icon has no room.
- **One display, if you like.** The floating window can be tied to a display. It keeps a place of its own on each one, counted from the corner of that display. Dragged off, it goes back when the button is let go. While its display is away it goes where a free window would, and returns with the display. The panel under the menu bar icon follows the icon instead.
- Red means one thing: a session is waiting for you. No preset colour for a picture reads as red.
- **Glass.** The surfaces are Liquid Glass, and older systems get a material. What has to be read before a click lies on a solid surface: the command, the folder, the warning and the buttons. The window has a clear edge of `Glass.bleed` for the shadow, and `WindowController.frame` makes up for it.
- **The strip is a Dock.** `DockMath` lets the pictures grow near the pointer and keeps the spot under the pointer in place. The bar grows into room that is already set aside, so nothing below it moves and no button locks. `PointerReader` follows the pointer, because the window is neither key nor in the active app. With Reduce Motion the pictures keep their size. Idle sessions that do not fit the display are counted as +N; waiting and working ones are always shown.
- Idle sessions can be hidden. A session that starts to work or to wait comes back by itself.
- The mark is four cards that lean together. `Resources/AppIcon.icon` is the one for the Finder, and `HuddleMark` draws it inside the app and in the menu bar.
- The app takes a name and a picture (`AppLook`). Both show at once, the picture also in the Finder. `scripts/install-app.sh` gives the bundle the same name. The hook path does not contain the name.
- Quit, SIGTERM and a failed start stop the broker first and then call `terminate`. Calling `terminate` straight from the main queue hangs, because it waits for work on that queue.

## Pictures

- **Whose picture shows.** The session's own, then that of the longest folder around its project, then the default picture, then initials. A worktree counts as the project it was made from. `Session.pictureOwner` says what the picture is set on, and is nil when it comes from further up.
- **What a session is.** `--resume` and `--continue` keep the session id, `--fork-session` and `/clear` give a new one. Claude Desktop keeps its own `local_…` id for the room across `/clear`. So a picture is stored under that id when Desktop knows the session, and under the session id otherwise. The Desktop file can be found later than the session, so both are looked up, and a picture that was chosen before moves to the room as soon as the room is known. Entries of sessions that are gone stay, because `--resume` can bring them back.
- **The library is a folder**, `library` next to `config.json`. Its image files are the list, so files can be dropped there in Finder. Removing one moves it to the Trash. A chosen picture is copied into `avatars` under the hash of its content, so a session keeps it whatever happens to the library.
- **Tiles.** A picture is a cut-out when at least a tenth of its pixels are clear. The owner can lay it on a colour, and then one file tells many sessions apart. `Artwork` reads the rest from the pixels each time a file is loaded and nothing of it is stored: clear edges are trimmed, and artwork in one ink is drawn white or near-black, whichever has more contrast. `TileFit` is the one place that decides how large artwork is. Without a colour a picture fills its frame.
- **A tile looks like glass and is drawn.** Tinted system glass turns grey in a window that is not key, which ours never is. The clear kind takes on the wallpaper, and then a session would not keep its colour. `TilePane` draws the same pane on every macOS, in the menu bar and in the Finder.
- **Centred for the eye.** Artwork is placed by its centre of gravity and not only by its bounds, or a mark with a tail such as a J would sit too high.
- **Saving `config.json`.** Every save starts from the file as it is on disk, so what was added by hand stays. What only the owner writes, `controlRoom` and `gateLog`, goes back as it was, also when it makes no sense to the app. A colour that cannot be read costs that colour and nothing else. A file that cannot be read at all is kept as `config-unreadable-<time>.json` before a new one is written.

## Other computers

- **Off until the owner switches one on.** The settings page offers the names that `~/.ssh/config` lists one by one, and `hosts` in `config.json` keeps the ones that are on. A name may hold only letters, digits and `._@-`, and no dash in front.
- **One command over the owner's ssh, and it only reads.** `HostPoller` asks for what was added to the transcripts of the sessions that worked or waited at the last look, and for `claude agents --json --all`. It is one connection for both, because some servers turn away whoever opens six within half a minute. Only session ids and offsets are put into the command, and both are checked. Nothing that comes back is run, and no transcript is written to disk. The first look goes back 512 KB, one look brings at most 2 MB, and a computer can add at most 200 sessions.
- **Nothing waits for another computer.** Each has a task of its own: every 10 s while something works or waits there, every 30 s otherwise, and up to every 2 minutes while it does not answer. An `ssh` is killed after 10 s, and at once when the app quits. `ControlMaster=no` keeps it from leaving a shared connection behind that would hold our pipe.
- **A stale "working" is worse than none.** The sessions go 60 s after the last reply.
- **Showing only.** A request comes over the socket of this Mac, so everything that decides about one looks at the sessions of this Mac alone. A session that is listed here and there shows once, as the one here. Claude Desktop keeps its files for sessions over ssh on this Mac too, so they have their title and their link.

## The control room

A window of its own for teams on another computer: a head is a session in the folder of the team, its members are subagents. It is set up by hand while the app is closed, because every name in it is the owner's own:

```json
{
  "controlRoom": {
    "host": "harbor", "root": "~/work",
    "names": { ".": { "head": "Haven" }, "map": { "team": "Compass", "head": "Mira", "picture": "mira" } }
  }
}
```

- **A team is a folder with members.** Every folder up to three levels below `root` with files in `.claude/agents` is one, so a new team shows by itself, under its folder's name until `names` has a nicer one. A git worktree holds a copy of every member and is skipped. `.` is the centre.
- **It comes with the look that is taken anyway.** `TeamScript` is added to the script of `HostPoller`, prints one line per fact and only reads. `TeamReport` is the one place that knows these files. A report without its last line counts as none, because teams would be missing without a word. The list of the sessions is printed first and counts even when the time runs out over the teams, so the floating window never depends on them. After that they are left alone for a minute, and for twice as long each time it happens again.
- **No request waits for it.** The other computer decides how much there is to work out, so the room is put together once per look and away from the broker.
- **Files, not hooks.** `subagents/agent-*.meta.json` names who does what. It marks the end with `finished` or `stoppedByUser`, and inside a workflow `journal.jsonl` does with a `result` or `failed` line. A mark in a journal that nobody wrote into for a day says nothing about work that has moved since. Hooks know no names of tasks, tell nothing when a session dies, and would have to be installed. Work that is interrupted has no mark either, so a record without one counts only while the session behind it works or waits, and only when it moved after that process started. Once its session was seen free it stays over until it moves again, or it would come back to life with the next thing its head does.
- **The last row tells the time, not the file.** Files are copied and written anew, and then work of last month would be news.
- **A week to look back at, a day to tell from.** The records of the last seven days are read. Only those that moved within the last day say what somebody does now, what broke off and whether Claude still writes the marks that we know. The older ones only fill the card of a member. They are nearly all there is to send and hardly ever change, so they come with the first look and then every ten minutes, printed last and with a limit and a pause of their own. What was read stays until then. The two parts overlap by 40 minutes, because work turns a day old meanwhile.
- **What was not read is said to be missing.** Each part ends after 1 MB of records or the newest 4000 files with a line that says so, because a part that is cut off somewhere counts as none. Then, and while the older ones did not arrive, a card says that it found no work, never that there was none.
- **What came of it comes one look later.** A record says who does what, but not how far it is or what came of it. After each report `WorkDetails` picks the work that it knows too little about: everything without an end that moved within a day, and the last thing that every member finished. The next look brings the last three rows that Claude wrote there, from the last megabyte of the transcript, and the last row that handed something over when it is not among them. Of a row of more than 200 KB only the name of the tool comes along. Whatever no look has turned to comes first, so work that moves all the time does not keep a result from its turn. It is asked for again only when the time of its last row has changed. What somebody did is not told when it is more than two looks behind its last sign of life.
- **The details may cost nothing else.** They are printed after the teams and have a limit of their own, so the sessions and the teams count when the time runs out over them. A look asks for twelve at most, for half as many after one with details that took more than 5 s, for twice as many after one under 2.5 s, and for one more after any other. When they take the whole time they are left alone for a minute, and for twice as long each time it happens again. There is one quick second look at the start and never more, because some computers turn away whoever comes too often. `huddlectl teams` looks twice as well, and the second time it asks for everything that fits: the script goes into a pipe before ssh starts, and one that is too long for it would never get that far.
- **Only plain names go into the script.** Project, session and id may hold letters, digits, `_` and `-`. Work with any other name is shown without its details.
- **What counts as the result.** What somebody handed over with `SubagentHandback` or `StructuredOutput`, and the last one when there are several, also when nothing in it can be shown. The parts of an object are told when there is nothing else beside it. Without one it is the last text, as in older versions of Claude. A text after the hand-back is only a reply to something that Claude told it later. What was said last while the work went on is no result. A result is cut at 30000 characters and stays in memory.

| State | When |
| --- | --- |
| at work | no mark, its session waits for it, and it wrote something in the last 10 minutes |
| quiet | the same, but it wrote nothing for longer |
| broken | failed or stopped, or no mark and its session is gone or free. Without a mark not in the first 20 s, because it can come a little late |
| done | finished less than an hour ago |
| idle | everything else |
| not known | three or more records must be over and none of that kind has a mark: Claude changed how it marks them |

- **Whose work it is.** A session can run in a folder below its team, so the records of every folder below `root` are read, and the deepest team around the folder the session was opened in has it, also when the session has gone into a folder below it since. Claude names the folder of a project after its path with a dash for every sign that is no letter or digit, so two teams can share one, and the path decides there too. A project that was moved leaves a copy of its history behind. It counts once, as the copy that went on further, of two that went equally far as the one that ended, and of two that are the same as the one that a team of today has. After `/clear` the work goes on in a file that begins in the middle, so the earliest start of all copies counts.
- **Every session below `root` counts**, also one in no team, so nobody who waits is left out. A background session that has ended is left out after an hour, but never one that waits, even when Claude has stopped its process. The chart shows one head for each team and counts the others under its name. Claude can list a session twice, when it is open in two places or was opened again after its background job had ended. A row with a process counts before one without, and then the one that waits or works.
- **How long somebody has waited** is counted from the look that first saw it, because a head writes nothing while a member asks. When nobody saw it begin, because it waited already at the first look or this Mac slept or the computer was away and something was written meanwhile, the page says "at least".
- **Prompts are answered in Claude.** What a member asks shows at its head, which is where Claude reports it.
- **Rest can hide a question.** A session that ended its turn within the hour is listed under what waits, and "nothing waits" is said only when there is none.
- **One failed look makes everything past.** All of it is then told as "at that time", with the age of the news and without a button to open anything. The same goes when nothing was heard for a while, as after this Mac has slept, and when the newest records no longer have the shape that we know. While the window can be seen the computer is read every 10 s and tried again after 15 s.
- **Light and shape tell the state, nothing moves for show.** `StarChart` works out the places from the number of teams and members. As long as there is room for everybody, nobody moves when somebody starts to work. No name lies on another: when it gets tight those who rest are counted instead of drawn. Beyond four teams the ones with news are drawn, each in its own place as far as that is free, and the others get a line.
- **It is an ordinary window**, so the app has a Dock icon while it is open. Closing it hides the app, which gives the keyboard back to whoever had it. The floating window cannot be hidden that way.
- **A click on somebody leads to the page of the team**, never straight into Claude: a member with that member selected, a head, the name of a team or its line below the chart with the head selected, and work that broke off with whoever had it. The session of a head opens from the button on its card. Only the cards of what waits and the list of ended turns still open Claude from the first page. The page that comes up takes no clicks for as long as a double click can take on this Mac, one second at most, because the second click of a double click would land on whoever stands there. The keyboard and a screen reader are not held up.
- **Where the owner is lives in the store**, as a team and a person. News does not move it. Somebody who is gone leads to the head, a team that is gone leads home, and closing the window leads home as well, because what waits has to be the first thing seen. Esc and the button in the bar go back.
- **The page of a team** has the head in the middle and the members around it, each with picture, name, role, state and task. A role can be a whole description, so it has one line and loses its end. Whoever rests has it beside the state, where a task would be. `TeamRing` works out the places: 14 people in the window as it opens, 10 in the smallest. A larger team gets a grid that scrolls, and it opens where the selected one stands.
- **On the right is what waits in this team**, and below it the card of whoever is selected, the helpers without a name of their own, and the other open sessions. Only the lower part scrolls, so what waits stays in sight. It never gets lower than 340 points. When more waits than fits, the upper part scrolls by itself. Every click on somebody leads to the top of the card, also on whoever is selected already.
- **A text that is read stays where it is on the screen.** When something above it comes, goes or changes its height, `Reading` scrolls by the same distance. Where there is nothing to scroll, at the top and in a short column, it moves all the same. An unfolded result also stays when a newer one comes or when its work is gone from the room. A line above it leads to the newer one. A folded one is always the newest.
- **The words of a card are a plain struct**, `PersonCard`, so tests read them without a window. Every time in the room comes from `RoomTime`: one without a day is always one of today, also when the computer was last heard yesterday. Ages stop at the last look. Whoever asked is looked for in the sessions of the whole room, because Claude can list a session in another folder than the one that keeps its work. A room is called closed only when the work no longer goes on. When not all of the week was read, or a member has more work than the card tells, the card says so without a number, because nobody knows it.
- **A result is text that another computer wrote.** `ResultText` reads its Markdown line by line and keeps only words, bold, italics and code. A link is left as its words. A fence of code opens only on a line without another backtick after its marks, and closes only on one with at least as many. An entity can stand for a hidden character, so the text is checked again after it was read. Each text is read once and away from the main thread. Eight lines show at first, and the rest is laid out in blocks of up to 3000 signs as it comes into sight, because a long result would hold up the floating window too. A short line counts as 40 signs, and a line longer than a block is split at a space.
- **Pictures** are looked for as `people/<name>.png` in the app's folder. They are neither copied nor sent anywhere. Without one a constellation is drawn from the name.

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
- The control room tells what goes on from the work of the last 24 hours and looks back seven days. Somebody whose command has run for longer than that without a word shows as idle. When the path of `root` itself has an emoji in it or is longer than 200 characters, no work is found, only the sessions.
- What somebody does now is missing when its last call lies more than a megabyte back in its transcript. Of a call of more than 200 KB only the tool is named, and a result as long as that is missing. Tables in a result show as they were written, with their bars. In a very long result a selection ends where a block ends, and a line of more than 3000 signs is broken there.
- Transcripts, the records of subagents and Claude Desktop's session files are not documented formats. The code that reads them is kept small, and a change there costs steps, titles, links or the state of a member, not the list or the answers. `huddlectl doctor` tells which source can be read.
- A process of the same user could take the socket path while the app is closed. Such a process could also edit `settings.json`.
- The 600 ms also pass while nobody can see the window, for example behind a locked screen. The command is still on screen when the owner comes back.
- Sessions of other computers are only shown. A plan made more than 512 KB before the first look at one appears when Claude next writes the whole plan. Names in files that `~/.ssh/config` includes are not offered, but can be added to `hosts` by hand while the app is closed.

## Tests

- `swift test`: the state machine, the parsers, the broker with the real `huddle-hook`, other computers behind a fake `ssh`, and real mouse events on the real window.
  Its windows are nearly clear and lie behind all others, and so do those of `--render`, which also go to the last display. When that is narrower than the control room, the picture is taken in two parts and joined. Somebody is working on this Mac meanwhile.
- `node Tests/E2E/run.mjs`: the real `claude`, in its own `CLAUDE_CONFIG_DIR`, against a fake API. No login, no model, and no session of yours is touched.
- `node --test scripts/*.test.mjs`: the two installers, on stand-in files in temporary folders.
