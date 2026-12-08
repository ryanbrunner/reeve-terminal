# Reeve (terminal)

A native macOS kanban board of Claude Code sessions. Each card is a terminal
running the real `claude`, in a folder. The board fills the window; click a
card and its page takes the board's place, terminal and all. Board, at the
top left of the page, takes you back, with the session still running.

    backlog → design → planning → in_progress → testing → release

Reeve doesn't talk to Claude itself, so the terminal is Claude Code at full
feature parity. What Reeve adds is the board.

- **Write a card on its own page.** ⌘N, or New Card in the header, opens the
  new card page in the board's place: the name, a brief in Markdown (with
  Goal, Context, Done when, Out of scope and Notes sections a click away, and
  a preview), files for Claude to read first, the column it starts in, the
  model and effort, the lane, the repo, and a card to wait on. The bottom bar
  says what Create will do, and the page shows exactly what Claude is told
  first: the name, then the brief, then the files as `@` mentions. ⌘↩
  creates it; Create and Add Another keeps the page open with the same
  settings; Esc puts it away, and the next ⌘N brings back what you'd
  written. A card that waits on another goes in Backlog,
  since it can't start until that one merges.
- **Name a card where it goes.** Each of Backlog, Design, Planning and In Progress
  has a New card field (⌥⌘N opens the one in the top lane's Backlog). Type a
  name and press Return; the field stays open for the next one, and Esc puts
  it away. Expand (⌘↩) takes what you typed, and where, to the new card page. The name is the card's title and the first thing Claude is told.
  Which column you name it in decides what happens:
  - **Backlog**: nothing. The card waits with no worktree and no session
    until you move it. Drag it to Design and it starts with `/design`; to
    Planning and it starts in plan mode; to In Progress and it starts in
    auto mode. Its worktree is made then, from HEAD as it is then. An open
    backlog card has Design it, Plan it and Start building buttons that do
    the same.
  - **Design**: Claude starts in auto mode on `/design <name>`, Claude
    Code's built-in command for Claude Design, which mocks it up as a
    Claude Design project on claude.ai before anything is built. Run
    `/design login` once if Claude says Design isn't connected.
  - **Planning**: Claude starts in plan mode on it straight away.
  - **In Progress**: Claude starts in auto mode on it straight away.

  The chips under the name pick the repo, model and effort. They start as
  your last card's.
- **Swimlanes.** Lanes are rows across the columns, named whatever you like:
  Add swimlane under the board, or ⇧⌘N. Drag a card into another lane's
  cell, or use Move to Lane in its menu. A lane's ⋯ renames it, moves it up
  or down, or deletes it, which moves its cards to the lane above. With one
  lane its name is hidden and the board looks as it always has. VIBES MODE
  shows every card in one set of columns.
- **Reeve can run a lane.** A managed swimlane (◆) has a goal and a steward:
  Add managed swimlane… under the board, ⌥⇧⌘N, or Let Reeve Manage… in a
  lane's ⋯. Give it a goal and either when it's done or that it's ongoing
  ("keep the test suite green"), the repo, and its rules. The steward is a
  `claude` session of its own in the repo, with no worktree, whose only tool
  is `reeve` (`--tools Bash`, `reeve` alone allowed, `dontAsk`, none of your
  settings). It never writes code. It files cards in its lane, orders them
  with `--wait-on`, keeps a plan (`reeve lane plan`) and a log of what it did
  and why (`reeve lane note`), and says when the goal is met (`reeve lane
  done`).
  - **You approve its cards**, by default: they wait in Backlog, dashed,
    with Approve and Dismiss. Approve lets the steward start one when the
    lane has room; Dismiss closes it. Starting one yourself approves it too.
    Or let it start its own cards.
  - **Or let it drive them**, VIBES MODE for the lane with the steward at
    the wheel: Reeve Drives Its Cards in the lane's sheet, or `reeve lane
    edit --drive`. A card's `AskUserQuestion` goes back to Claude, refused,
    telling it to decide or to end its turn with the question; the steward
    hears it, with its options, when the turn ends, along with the end of
    what the card said (all of it is `lastMessage` in `reeve card show
    --json`), and answers or pushes it on with `reeve card reply`. A plan put
    up for approval wakes it at once, to read with `reeve card plan` and
    approve with `reeve card plan --accept`. It resumes a card that isn't
    live with `reeve card run`. A permission prompt wakes it too, but stays
    yours to answer, as does merging. It never types into the card you have
    open, and hears once you leave it. Every turn end wakes it, whatever its
    wake settings. After a relaunch it hears which of its cards are asleep,
    and resumes those with work left, so a driven lane starts its steward
    without being opened. Board-wide VIBES MODE leaves the lane's cards to
    it, and never starts a managed lane's backlog either way. Paused, the
    lane's questions and plans wait for you.
  - **It keeps to its lane.** `reeve` knows a steward by its card
    (`X-Reeve-Caller`, from `REEVE_CARD_ID`) and refuses it anything outside
    its lane, a proposal you haven't approved, more cards in Design, Planning
    or In Progress than the lane's limit, moving a started card (its column
    follows its session), closing, merging, and changing lanes. This keeps a
    steward to its brief; it isn't a security boundary.
  - **Reeve wakes it** with one message starting `[Reeve]` when a card in its
    lane ends a turn (once it's sorted), merges, or anything merges to main
    (if you ask), and when you add, approve, dismiss, move or close one of
    its cards or change its brief. What happens while it's busy or paused
    waits, and arrives as one message. While a lane is managed, its Release
    cards' pull requests are looked at every two minutes, since a merge on
    GitHub fires no hook.
  - **Its header says how it stands**, in the card glows: working (sky),
    waiting on its cards (indigo), needs you (amber: cards to approve, or a
    question), goal met (green), stopped (red, with Retry), or paused. Click
    it to open the steward: its terminal beside the goal, the plan with each
    step's card, what it did, and its rules. Stop Managing ends the steward
    and leaves every card where it is.
- **A card can wait on another.** Wait On in a card's context menu picks
  the card it waits on (or `reeve card edit --wait-on`). While that card
  hasn't merged, a waiting card in Backlog can't start: a drag to Design,
  Planning or In Progress, its start buttons, and `reeve card move` are all
  refused, saying which card it waits on and how far off that one is
  ("Testing", "Release, PR not merged"). Its face says the same in amber.
  Merged means its pull request merged, its branch found on main, or archived.
  Closing the card it waits on lets it go, and a link that would make a loop
  is refused. VIBES MODE never starts a backlog card, waiting or not; one
  already started that waits on another is held (below).
- **Activity is live.** Each card's `claude` starts with hooks layered on
  through `--settings`, which leaves your own settings alone. The hooks post
  to a small server Reeve runs on 127.0.0.1. A prompt or a tool call turns
  the card sky blue (running). A permission prompt, `AskUserQuestion` or
  `ExitPlanMode` turns it amber (waiting on you). The end of a turn turns it
  green (ready for review), even when Claude's last message asks you
  something: only a dialog Claude Code is showing turns a card amber.
- **The column follows the session.** The hooks carry Claude Code's
  permission mode, so a card moves as the session does:
  - plan mode → **Planning**
  - working in any other mode (auto, default, accept edits) → **In Progress**
  - a turn that ends with changed code (an edit, uncommitted changes, or
    commits since the worktree was made) → **Testing**
  - an open, draft or merged pull request for the card's branch (see the
    badge below) → **Release**

  A card in **Design** stays there while Claude designs, whatever mode it
  is in: it leaves when you drag it, when Claude goes into plan mode (tell
  it to start planning) → **Planning**, or when Claude starts changing the
  worktree (tell it to build) → **In Progress**. Files under `.claude/`
  don't count.

  A pull request wins over everything else. A card only moves forward on its
  own: one in Testing stays there while Claude works on it again, and going
  back into plan mode or closing a pull request leaves a card where it got
  to. Moving it back is yours to do (drag it, or Move to… in its menu), and
  it moves on from there. Switching modes with ⇧⇥ fires no hook, so the card
  moves on the next prompt or tool call.
- **The title and summary come from Claude.** When a turn ends, Reeve digests
  the session's transcript and asks `claude -p --model haiku` for structured
  output: a title, a one-line summary, any question Claude left you, and
  whether everything you asked for is done. This
  uses your existing Claude login, with no tools, no session saved and no
  settings loaded.
- **Ask Reeve from the header.** The field at the top of the board (⌘K)
  takes a request in plain words: "add a card to fix the login bug", "what's
  in testing?", "move the icon card to release", "tell the PRs card to rebase".
  Claude carries it out with `reeve` (below) and answers under the header.
  It runs `claude -p` on your Claude login in the repo new cards start in,
  with Bash as its only tool and `reeve` the only command it may run. It can
  close a card you name, but not one that would lose work (see `close`
  below), and `--force` is refused. No session is saved, and none of your
  settings, hooks or MCP servers are loaded.
- **You can still drag.** A card you drag is pinned in its new column until
  your next prompt, so the board never undoes your move behind your back.
- **Cards start in a repo.** Reeve keeps a list of the folders you work in,
  so a new card picks one rather than browsing for it. Add and remove them in
  Settings (⌘,), or with Add Repo… in the new card field, which starts in the
  repo you used last. For now a repo is just its folder.
- **Each card gets its own worktree.** A card started in a git repo works in
  a fresh worktree at `.claude/worktrees/reeve-<id>`, on a new branch
  `reeve/<id>` from the repo folder's HEAD, so cards on one repo never collide.
  Reeve adds the folder to the repo's `.git/info/exclude`. Closing the card
  deletes the worktree, uncommitted changes and all (it asks first if there
  are any). The branch is deleted too unless it has commits, which stay in
  the repo. A folder outside git is used as it is.
- **A card shows its pull request.** Once a pull request is opened from a
  card's branch, the card wears its number as a badge: green when open, grey
  as a draft, violet once merged, red if closed. A card keeps every pull
  request opened from any branch its worktree has been on, and the badge
  shows `+N` for the ones from other branches. Reeve asks your own `gh`
  at launch, when a turn ends and when you open the card. Without `gh` or a
  GitHub remote there is simply no badge.
- **Merge from the card.** A Release card whose open pull request GitHub
  says merges cleanly wears a Merge button. Press it, then Confirm within
  three seconds, and Reeve asks GitHub once more and squash-merges it with
  your `gh`. A draft, a conflict or branch protection leaves it unmerged:
  what gh said shows under the card. `reeve card merge` does the same.
- **Clean up merged cards into the Archive.** The archive button in the
  Release column's header archives every card whose pull requests have merged
  (the one on its current branch is merged and none it opened is still open
  or a draft). It asks first, ends each card's session, deletes its worktree
  and moves the card to the Archive, opened from the button in the header. A
  card whose worktree has uncommitted changes stays on the board. VIBES MODE
  files a card there too once it is done with nothing to ship. The Archive
  lists each card with a link to its pull request, and you can remove entries
  from it.
- **Each open card has six tabs.** Terminal is the session. Plan shows the
  plan Claude wrote in plan mode, read from its file so later edits show,
  with a dot on the tab when a new one arrives. While Claude Code's plan
  dialog is open, **Approve** answers it for you: Reeve reads the dialog off
  the terminal and picks "Yes, and use auto mode", and the tab marks the
  plan Approved, as it does however the plan was approved. When the dialog
  has no auto mode option (a model without it, or with bypass permissions
  on), it takes the first yes that keeps the context and doesn't bypass
  permissions. Changes is everything the card has done in its worktree since
  it started: commits, uncommitted edits and new files, read again as Claude
  works, with a tree of the changed files beside it: click one to jump to it
  (opening it if it was too long to start open), or hide the tree from the
  bar above. Preview is the app the card is building, under review in
  [Gloss](https://github.com/ryanbrunner/gloss) (below). PRs lists every
  pull request the card has opened, newest first, each with its state, its
  checks (passing, running or failing) and its review; it asks GitHub again
  when it shows, and every 30 seconds while a check is running. Design
  shows the Claude Design projects and claude.ai artifacts the session has
  shared, picked out of its tool results and messages (or its transcript),
  with a dot on the tab when a new one arrives. The newest is on show in a
  web view of Reeve's own, and the menu in its bar picks another; a new one
  goes on show as it is published, and one published over reloads. Sign in
  to claude.ai there once and it lasts (Google may refuse an app's web
  view; email works). Open and Copy link take it to your browser. ⌥⌘1–6
  switch between them.
- **Review the changes like a pull request.** Hover a line in Changes and
  click + to comment on it. **Comment now** sends it straight away; **Add to
  review** keeps it as pending until you **Submit review**. Reeve writes the
  comments to a file in its data folder (`reviews/<card>.json`) and types a
  prompt into the session asking Claude to address each one and write its
  reply there. A sleeping session is resumed with that prompt. The replies
  show under your comments as threads you can answer or resolve. A comment
  whose line has since changed moves under its file's header, marked
  Outdated. Claude may read and write those files without asking, through a
  permission rule in the `--settings` Reeve passes. Sending waits while
  Claude is asking you something, and while it is in plan mode.
- **Review the plan the same way.** Hover a heading, paragraph or list item
  in Plan and click + in the margin to comment on it, then send it now or
  as part of a review. The comments go to `reviews/<card>-plan.json`, and
  Claude revises the plan to address them and replies in that file. While
  the plan dialog is open, **Submit review** answers it with "Tell Claude
  what to change" instead of approving. As with approving, Reeve checks the
  selection on screen before it types anything. Plan mode refuses every edit
  except the plan's, whatever the settings allow, so Reeve's `PreToolUse`
  hook answers `allow` for edits to its own review files. A comment on a
  part Claude has since rewritten moves to the top, under "On an earlier
  draft".
- **Gloss runs in the Preview tab.** Each card's `claude` gets `GLOSS_HOST`,
  so a `gloss open <url>` in the card (or the Gloss plugin's `/gloss <url>`)
  shows the page in the card's Preview tab, with Gloss's feedback bar across
  the top, instead of opening a Chromium window. You can also type the URL
  in the tab yourself. Reeve runs `gloss __session --host` in the card's
  folder: Gloss keeps the round and the API that `gloss wait`, `working`
  and `ready` use, and Reeve is the browser, carrying the bar in a WebKit
  content world of its own that the page's scripts can't reach. Comments,
  pins (with their pictures), Submit and Approve all work as in Gloss's
  window. "End review" or `gloss close` ends the session and leaves the page.
  It needs a Gloss with `--host`; without `gloss` on your PATH the tab is a
  plain preview.
- **Gloss reviews designs in the Design tab.** The Design tab hosts a
  second session, `--name design`, so it runs beside the Preview tab's: a
  `gloss open --name design <link>` shows the design there with the bar
  over it, and **Review in Gloss** starts one on the design on show. A card
  started in Design is told, in a system prompt it gets every time it
  starts, to take feedback this way rather than as comments on claude.ai:
  once it has shared a design it opens it in Gloss and loops on `gloss wait
  --name design`, republishing to the same link each round, and runs
  `gloss close --name design` once you approve. That needs a
  Gloss that Reeve can host (0.3.0 or later, as `gloss --version` says when
  Reeve starts); with an older one, or none, the card isn't told. A
  `REEVE_GLOSS` Gloss is named to Claude by its path, so it runs the one
  Reeve checked. On claude.ai the
  design itself sits in a frame of claude.ai's own, and Gloss takes
  comments only from the top of the page, so a pin lands on the frame as a
  whole rather than on an element in the design; general comments work as
  ever. `REEVE_GLOSS` points Reeve at another `gloss`, such as a
  checkout's `bin/gloss.js`.
- **Sessions survive restarts.** A card owns its session id (`--session-id`
  the first time, `--resume` after that). After a restart it sleeps until you
  open it.
- **Pick a model and effort per card.** The new card field passes them as
  `--model` and `--effort`, including on every resume, so a card keeps them
  across restarts. "Default" passes neither, which leaves your own settings
  in charge. The field remembers your last choice.

## VIBES MODE

VIBES MODE takes you out of the loop. Flip the switch in the header (⇧⌘V)
for the whole board, or put one card in it: from its context menu, the
or the switch in its open header. It is off until you turn it on.

For a card in VIBES MODE, Reeve does what you would otherwise have to:

- **Questions answer themselves.** `AskUserQuestion` goes back to Claude
  through its hook, refused, with an instruction to make the call itself and
  say what it chose. A question Claude leaves in its last message gets the
  same answer, typed in.
- **Plans are approved unread.** Interactive Claude Code puts a plan to a
  person whatever a hook says, so Reeve presses Enter on the dialog's first
  option, a yes. With a model that has auto mode, that is auto mode.
- **Turns are pushed on.** When a turn ends and the card has been sorted,
  Reeve types the next step into its terminal: build it while nothing has
  changed, test it once there are changes, then commit, push, open a pull
  request and (with Merge to Main on) merge it.
- **Shipped means landed.** After the ship step, Reeve asks git and GitHub,
  not Claude: the card is done when its commits are on the repo's
  checked-out branch or its pull request merged (or, with Merge to Main off,
  when its pull request is up). Otherwise it is told to ship again. A card
  pushed from the same column three times running is left for you.
- **Done means done.** A card asked for something that never needed a file
  changed ("say hi", a question answered) isn't told to build anything. When
  its turn ends in In Progress or Planning, with nothing changed, and the
  classifier reads everything asked for as done (a closing "anything else?"
  doesn't count against it, a question Claude needs answered does), the
  card is closed into the Archive, summary and all. A bug Claude couldn't
  find or a feature only described isn't done. Each push and each typed
  answer starts by telling Claude that if everything is already done it
  should reply "Nothing left to do." and stop, rather than invent work; that
  reply closes the card too. Only if its worktree has nothing uncommitted,
  unmerged or in an open pull request; otherwise it is left for you. A card
  in Design still goes on to be built, and one with changes still ships.
- **Waiting still means waiting.** A started card waiting on another that
  hasn't merged isn't pushed on when its turn ends, and its chip names the
  card it waits on. Once that card merges, it is picked up. A waiting card in
  Backlog still waits for you to start it.

With the board's switch on, two more things happen that a card in VIBES MODE
on its own never does:

- **Backlog runs on arrival.** Every card in Backlog is started, in the
  column VIBES MODE starts in, including one you name there while the switch
  is on. One waiting on a card that hasn't merged is held until it does. A
  card git can't make a worktree for is left for you.
- **It thinks of what's next.** When the last card in a repo ships, and
  nothing in it is left short of Release, Reeve asks `claude -p` in that repo
  what should follow, with nothing but tools that read. Up to three ideas
  land in Backlog, in that card's lane, and start like any other. Each card
  is asked once: a repo whose ideas came to nothing waits until something
  else in it ships. The scoreboard counts them as "Ideas of its own".

Flipping the board's switch arms it for two seconds before anything is
typed, so flipping it back in that time undoes it. Claude Code's own tool
permissions stay yours: a permission prompt still waits for a person. Reeve never types into the card you have open, since you
may have something half-typed there; it pushes it once you go back to the
board or on to another card. It only drives live sessions. After a relaunch a card sleeps until you
open it, as any card does, and VIBES MODE picks it up from its next turn.

The Vibes menu sets what it skips and whether it merges: Planning skipped,
Testing run and every pull request merged, out of the box. A skipped column
is taped off on the board, and a new card skips planning by starting
straight in auto mode. A card started in Design still designs; once a turn
ends there, VIBES MODE tells Claude to plan it, or to build it when Planning
is skipped. Every number on the scoreboard is counted from when
the switch was flipped and kept with the board.

Under Reduce Motion the colours stay and the movement stops, except that a
card still moves to its new column, quickly. The lights also hold still while
a card is open, so the terminal stays quick.

## Scheduled tasks

Schedules in the header opens work that starts itself. A schedule is a cron
expression, a prompt and a repo (with a lane, model and effort if you like).
Each time it comes due, Reeve makes a card named after it and the time, in
that repo's own worktree, straight into **In Progress** with VIBES MODE on
for that card alone, whatever the board's switch says. The prompt is the
first thing Claude is told.

The cron is the usual five fields, minute hour day-of-month month
day-of-week, in local time: `*`, values, ranges, lists and steps (`*/15`,
`10-30/5`), month and weekday names (`jan`, `mon-fri`), Sunday as `0` or
`7`, and `@hourly`, `@daily`, `@weekly`, `@monthly` and `@yearly`. Given
both a day of month and a day of week, a day matching either runs, as in
cron. A time the clocks skip for daylight saving doesn't run that day, and
an hour they go back through runs once. The editor shows the next three
times, or what is wrong. **Run Now**
makes a card straight away.

Each schedule keeps its last 50 runs:

- **Running**: its card is on the board and hasn't shipped. It shows
  **Needs you** while Claude Code is asking a person something (a
  permission prompt still waits for one), and **Paused** when its session
  isn't running, as after a relaunch: open the card to carry on.
- **Succeeded**: the card shipped, as VIBES MODE counts it (merged, or with
  Merge to Main off, its pull request is up), or its pull request merged
  some other way.
- **Failed**: no card could be made (the repo has gone, or git wouldn't make
  a worktree; there is no asking about the folder, since nobody is there to
  answer), VIBES MODE gave up on it, or it was closed before it shipped. One
  that gave up and later ships after all turns to Succeeded.
- **Skipped**: the last run's card hadn't shipped yet, so no new card was
  made. Run Now doesn't wait.

Reeve has to be running for a schedule to run. Times missed while it was
closed or the Mac asleep come to one run when it is back, marked late. A
changed cron, or a schedule turned back on, counts from then. Deleting a
schedule leaves its cards on the board. Schedules are saved with the board.

## Build

Needs Xcode (26 or newer) and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
script/build            # → build/Build/Products/Debug/Reeve.app
open build/Build/Products/Debug/Reeve.app
```

To work in Xcode, run `xcodegen generate` and open `Reeve.xcodeproj`. Trust
the SwiftTerm plugin when Xcode asks. Pure logic and its tests live in
`ReeveKit` (`cd ReeveKit && swift test`).

The app icon is the Reeve mark on an ink plate, drawn by `script/icon` into
`App/Resources/Assets.xcassets`. Run it again after changing the mark.

SwiftTerm is pinned to 1.11.2. Releases from 1.12 on need Xcode's Metal
toolchain, and 1.99 doesn't compile with the current Swift.

## Release

Reeve can't be sandboxed (each card runs a shell and `claude`), so it can't
go through the App Store or TestFlight. Instead it's signed with Developer ID
and notarized by Apple, using the account Xcode is signed in to:

```sh
script/release          # archive, sign and send to Apple to notarize
script/release fetch    # once Apple is done → build/release/Reeve.zip
```

`fetch` fails while Apple is still processing; run it again a little later.

## Keys

| | |
|---|---|
| ⌘N | New card page (a card put away unmade comes back) |
| ⌥⌘N | New card, named in the top lane's Backlog |
| ⇧⌘N | New swimlane |
| ⌘K | Ask Reeve: the command bar above the board |
| ⌘, | Settings: the repos new cards start in |
| ⌘W | Close card (asks first if its session is live) |
| ⌘1…⌘9 | Open card 1–9, in board order |
| ⇧⌘] / ⇧⌘[ | Next / previous card |
| ⌘↩ | In a card's terminal: a new line in the prompt, rather than sending it |
| ⌘B | Back to the board (the session keeps running) |
| ⌥⌘1 / ⌥⌘2 / ⌥⌘3 / ⌥⌘4 / ⌥⌘5 / ⌥⌘6 | The open card's Terminal / Plan / Changes / Preview / PRs / Design |
| ⇧⌘V | VIBES MODE for the whole board |

Esc also goes back to the board, except where it is wanted: in a live
terminal it goes to Claude Code, where it interrupts a turn, and a field
being typed in or the page in the Preview tab keeps it too. ⌘B, Board in the
card's bar, or its column's name next to it always go back, and the board is
as you left it, with the card you came from ringed for a moment. The arrows
at the right of the bar step to the previous or next card, as ⇧⌘[ and ⇧⌘] do.

Right-click a card, or use the ⋯ in an open card's bar, to move it, have
it wait on another card, rename it, re-sort it now, put it in VIBES MODE,
restart its session or reveal its folder.

## Command line

`reeve` drives the board from a shell, with the same commands as reeve-board's
`reeve` where this app does the same thing. It is built into
`Reeve.app/Contents/Helpers`, and every card's terminal has it first on its
PATH, so Claude in a card can use it too. To use it from your own shell:

```sh
script/install-cli      # links it into ~/.local/bin (or pass a folder)
```

reeve-board's CLI is also called `reeve`; whichever comes first on your PATH
wins (a card's terminal always gets this one).

```
reeve board [--stage S] [--lane L] [--repo PATH]  every card, column by column
reeve card show|plan|diff|worktree|pr [<card>]
reeve card plan <card> --accept             approve the plan Claude Code is asking about
reeve card add [<title…>] [--prompt TEXT] [--mode plan|design|build|backlog] [--lane L] [--cwd DIR] [--model M] [--effort E]
reeve card edit <card> [--title TITLE | --no-title] [--vibes | --no-vibes] [--wait-on CARD | --no-wait-on]
reeve card move <card> [<stage>] [--lane L] [--in-folder]
reeve card run <card> [--restart]
reeve card reply <card> <text…> [--file PATH|-] [--force]
reeve card wait [<card>] [--timeout SECONDS]
reeve card merge <card>
reeve card close <card> [--force]
reeve vibes [on | off]                      the board's VIBES MODE switch
reeve open [<card>] · status · models · doctor
```

- **Naming a card.** A card is named by its id, or its first characters as
  in its branch (`reeve/<id>`), or its title. Left out, it is the card whose
  terminal or worktree you're in.
- **`--json`.** Prints the API's answer and nothing else.
- **`reply`.** Types into the card's terminal when its session is running,
  or starts the session with the message. It refuses while Claude Code shows
  a dialog, unless you pass `--force`.
- **Backlog cards.** `card add --mode backlog` makes one, with `--prompt`
  kept until it starts. `move` to design, planning or in-progress starts it; `run`
  and `reply` refuse it until then. `card edit --wait-on <card>` has it wait
  on another card: `move` refuses to start it (exit 1, naming that card)
  until that one merges. `card show` says what it depends on.
- **`merge`.** Merges a Release card's pull request on GitHub, squashed, as
  the card's Merge button does, once GitHub says it merges cleanly. Branch
  protection still applies: when gh refuses, it says why. Merging a change
  under `.github/workflows/` needs gh's token to have the `workflow` scope,
  which `reeve doctor` checks (`gh auth refresh -h github.com -s workflow`).
- **`close`.** Deletes the worktree, as ⌘W does. It refuses uncommitted
  changes, unmerged commits or an open pull request unless you pass `--force`.

**Exit codes:**

| Code | Meaning |
|---|---|
| 0 | ok |
| 1 | error |
| 2 | bad command line |

`card wait` has its own codes. It keeps waiting while a card waits on its
background work:

| Code | Meaning |
|---|---|
| 0 | ready for review |
| 3 | waiting on you |
| 4 | failed |
| 5 | nothing running |
| 6 | timed out |

A prompt that hasn't reached Claude after 30 seconds puts the card in
"needs input". That happens when something in the terminal is holding it
up, such as trusting a new folder.

**How it reaches the app.** It talks to the app over 127.0.0.1. The app writes
its port and a fresh token to `server.json` in the data folder. Only you can
read that file, and every request must carry the token. Requests from web
pages are refused.

## Data

The board, and the list of repos, are saved to `~/Library/Application Support/Reeve Terminal/board.json`.
Set `REEVE_DATA_DIR` to put it somewhere else. `reeve` reads it too, to find
the same app.

A Reeve on another `REEVE_DATA_DIR` also keeps its preferences (the repo,
model and effort the new card field remembers) apart from yours, in
`com.ryanbrunner.reeve-terminal.other-data`, so a smoke test never changes
where your next card starts.

## Smoke test

This runs the whole loop with nobody at the keyboard. It makes a card, lets
Claude take a turn, waits for the card to be sorted, saves screenshots and the
cards as JSON, then quits:

```sh
REEVE_DATA_DIR=/tmp/reeve-smoke/data REEVE_SMOKE_DIR=/tmp/reeve-smoke/work \
REEVE_SMOKE_OUT=/tmp/reeve-smoke/out REEVE_SMOKE_PROMPT="Plan adding hello.txt; ask before doing it." \
  build/Build/Products/Debug/Reeve.app/Contents/MacOS/Reeve
```

Add `REEVE_SMOKE_VIBES=1` to put the card in VIBES MODE and leave it alone
until it ships (`REEVE_SMOKE_VIBES=board` flips the whole board's switch
instead). `REEVE_SMOKE_START=plan` starts it planning, and
`REEVE_SMOKE_MODEL`/`REEVE_SMOKE_EFFORT` pick its model and effort.
`REEVE_SMOKE_APPROVE=1` (with `REEVE_SMOKE_START=plan`) presses the Plan
tab's Approve once the plan dialog is up and logs the mode it lands in.

`REEVE_SMOKE_MODE=managed` runs a managed lane in `REEVE_SMOKE_DIR` (a git
repo): it waits for its steward (haiku unless `REEVE_SMOKE_MODEL` says) to
propose cards, pictures the board, the open steward and the lane's sheet,
approves one and waits for the steward to start it, then stops managing.
With `REEVE_SMOKE_DRIVE=1` the steward drives its cards, and the smoke also
waits for the started card to stop and the steward to push it on.

`REEVE_SMOKE_MODE=repos` checks repos, backlog cards and swimlanes without
Claude taking a turn: it adds `REEVE_SMOKE_DIR` as a repo, names a card in
Backlog and checks nothing starts, moves it to a new lane and deletes the
lane, has it wait on a second card and checks a loop is refused and a move
to Planning is refused, closes that card, moves it to Planning and checks it starts there in a worktree, checks
that Esc closes it, but not from its terminal while it is live, and that
going back rings it on the board, closes
it, and opens Settings to take the repo off and put it back, with a
picture of each window and a line per check in `timeline.txt`. Run it twice
on one `REEVE_DATA_DIR` to see the list kept.

`REEVE_SMOKE_MODE=commandbar` asks the command bar to add a card in
`REEVE_SMOKE_DIR` (or `REEVE_SMOKE_PROMPT`), then how the board stands, then
for something it may not do, then to close the card by name. It checks the
card started in that repo, that nothing was closed until asked, and that the
named card closed. Claude takes real turns.

`REEVE_SMOKE_MODE=schedules` adds a schedule that runs every minute in
`REEVE_SMOKE_DIR` (on `REEVE_SMOKE_PROMPT`, `REEVE_SMOKE_MODEL` and
`REEVE_SMOKE_EFFORT` if given), and checks its first run makes a card in In
Progress with VIBES MODE on, the next is skipped while that card is going,
Run Now on a schedule whose folder has gone fails, and the first run
succeeds once VIBES MODE ships its card (within `REEVE_SMOKE_SECONDS`, 900
by default). It saves a picture of the Schedules sheet at each step and a
line per check in `timeline.txt`. Claude takes real turns.

`REEVE_SMOKE_MODE=design` does the same in the Design tab, with `--name
design`, then hands Reeve the link in `REEVE_SMOKE_DESIGN` (a claude.ai
artifact, say) as Claude Code's hook would and checks the tab shows it.
Then it presses Review in Gloss, opens the Preview tab's session beside
it in the same folder, and checks Esc in the design page is the page's
while Esc elsewhere closes the card. Both end with the reviewer approving
from the bar.

`REEVE_SMOKE_MODE=designflow` starts a card in Design with Claude taking
real turns (`REEVE_SMOKE_PROMPT` is the brief), so it publishes a private
artifact to your claude.ai account. It waits for Claude to open its design
in the Design tab with Gloss, sends a round from the bar, waits for
Claude's `gloss ready`, approves, and checks the session closed, Claude
never used claude.ai's comments, and the card kept only the design it made.

`REEVE_SMOKE_MODE=preview` checks the Preview tab instead, without Claude
taking a turn. It makes a card with no prompt, then does what the card's
Claude and a reviewer would: `gloss open`, a round from the bar (one comment
pinned), `gloss wait`, `working`, `ready` and `close`. It saves the verdict,
the timeline and a picture of each step. Run any dev server for it to show,
such as Gloss's own (`npm run dev -- --port 4400` in a Gloss checkout):

```sh
REEVE_DATA_DIR=/tmp/reeve-smoke/data REEVE_SMOKE_DIR=/tmp/reeve-smoke/work \
REEVE_SMOKE_OUT=/tmp/reeve-smoke/out REEVE_SMOKE_MODE=preview \
REEVE_SMOKE_URL=http://127.0.0.1:4400/ GLOSS_HOME=/tmp/reeve-smoke/gloss \
  build/Build/Products/Debug/Reeve.app/Contents/MacOS/Reeve
```
