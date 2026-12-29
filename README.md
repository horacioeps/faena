# Faena

**Your Obsidian tasks in a native app for Mac, iPhone and iPad.** Today, Upcoming, areas and projects, in the spirit of Things, but every task stays where you wrote it: a line in a note of your vault, in the emoji format of the [Tasks](https://github.com/obsidian-tasks-group/obsidian-tasks) plugin.

![Faena on the Mac: today's tasks with their note, tags and dates](docs/today.png)

<sub>The tasks in the pictures are invented. `scripts/demo_server.py` makes that vault, so you can try the app without touching yours.</sub>

> **Before you start:** Faena needs a small server next to a synced copy of your vault. It is a personal project shared as it is, made for people comfortable with a terminal.

## How it works

```
Faena (Mac, iPhone, iPad) ⇄ HTTPS + token ⇄ faena_server.py ⇄ your vault's .md files ⇄ Obsidian Sync ⇄ Obsidian
```

- **No database of tasks.** The notes are the only source. Complete a task in Faena and the line changes in the note; edit the note in Obsidian and Faena shows it.
- **It never rewrites a line.** The server changes only the piece that needs it (a date, a tag, the checkbox) and saves a copy of the note first.
- **What isn't in your notes stays outside them:** scores, classes and covers live in the server's data folder.

## What it does

- **Lists:** Inbox, Today (with overdue on top and This evening), Upcoming by day, Anytime, Someday, by note, and a log of what you finished.
- **Projects with no setup:** every note with 3 open tasks or more is a project. Pin, rename or hide them.
- **A tree and a calendar in each project:** what can be done now and what waits for another task. It is written in the note with the signs of Obsidian's Tasks plugin (🆔 and ⛔), and [Hypercoder](https://github.com/horacioeps/hypercoder) shows the same plan.
- **A board:** To do, Next, In progress, Waiting, To review and Done, for today, for everything or for one project. Hide, reorder or add columns.
- **A plan for the day:** tasks in order, each with a time limit, and a mode to do them one by one with a countdown.
- **A summary of the day:** what you did, what is left and what goes to tomorrow, with a button to move it.
- **All tasks, newest first**, with the date each one was created.
- **Quick to move through:** keyboard shortcuts on the Mac, swipes on iPhone and iPad, several tasks at once, and a snooze sheet with a calendar.
- **List or columns** on the Mac, with the columns you choose. Groups fold and unfold one level at a time.
- **Filters** by tag, priority and elimination score, the same in every list.
- **Daily notes as a queue:** each loose paragraph of your last 14 daily notes becomes a row that you can turn into a task, move to another note, snooze or delete. The same goes for one long “ideas” note.
- **A trash** that puts a deleted line back in its note.
- **Help inside the app:** a manual, the shortcuts and what is new. On the Mac, keep the mouse still on a button and a card explains it.
- **Works offline:** it opens with the last copy and sends your changes when the network is back.
- **Widget, share extension and reminders** on iPhone and iPad.
- **Tasks from recordings and other sources:** a script of yours can send the tasks it finds in a recording, a meeting or an email, with what was said around them, and you choose which ones enter your notes.
- **In English and Spanish**, following the language of your device.
- **Bookmarks:** posts that a script of yours leaves in a note, shown with their paragraphs and, if the script sends it, a summary on top.

![Today, grouped by topic](docs/task.png)

![A project as a tree: what can be done now, and what waits for another task](docs/tree.png)

![The same project as a calendar, one task after another](docs/calendar.png)

![The board: today's tasks in columns, by status](docs/board.png)

![The plan for the day: the task you are doing now, with its countdown, and the ones that follow](docs/plan.png)

![The summary of the day: what was done, what is left, ready to move to tomorrow, and what tomorrow has](docs/summary.png)

![Daily notes: every loose paragraph is a row waiting for a decision](docs/daily.png)

![Two tasks proposed from a meeting; the first one is open and shows what was said](docs/notices.png)

![Bookmarks: the summary on top, the original text one click away](docs/bookmarks.png)

![The manual inside the app, open at Day plan](docs/help.png)

![Every keyboard shortcut in one list](docs/shortcuts.png)

<img src="docs/iphone.png" width="320" alt="Today on the iPhone">

### With AI, if you want it

Off until you turn it on in Settings. On the Mac it uses [Claude Code](https://claude.com/claude-code) with your own account; on iPhone and iPad, Apple's on-device model.

- **Groups for Today** by topic, effort, urgency or kind of action, with related and repeated tasks.
- **The order of a project:** which tasks wait for others and how long each takes. You take off what you don't agree with.
- **The plan for the day:** which tasks of Today fit in the hours you have, and in what order.
- **Elimination score:** how likely it is that a task no longer matters, and why.
- **Suggestions** for each block of your daily notes, and “What do I do now?” for the time and energy you have.

Nothing changes in your notes until you click. With it on, the text of your tasks goes to Claude from your Mac.

## Try it in two minutes

You need a Mac with macOS 26. Download the app from [Releases](https://github.com/horacioeps/faena/releases/latest) (signed and notarized by Apple), move it to Applications and start the demo server:

```bash
git clone https://github.com/horacioeps/faena.git
cd faena
python3 scripts/demo_server.py
```

Open Faena, go to Settings and write the address `http://127.0.0.1:8799` and the token `demo`.

To build the app yourself, with Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen): `./scripts/build-mac.sh --install`.

## Use it with your vault

**1. The server.** Any machine that is always on and has a synced copy of the vault, for example a Linux server with [Obsidian Headless](https://help.obsidian.md/) (`ob sync --continuous`). It is one Python file with no dependencies:

```bash
FAENA_VAULT=/path/to/vault FAENA_TOKEN=a-long-random-token python3 server/faena_server.py
```

It listens on 127.0.0.1:8770: put it behind HTTPS before using it from outside. For Debian or Ubuntu with Apache and PM2, `server/desplegar.sh` does it all: copy `server/local.env.example` to `server/local.env`, fill it in and run it. The variables are explained at the top of `server/faena_server.py`.

**Try first with a copy of your vault.** The server writes in your notes.

**2. The apps.** For iPhone and iPad you sign them yourself: copy `Config/Local.example.xcconfig` to `Config/Local.xcconfig`, put your Apple team and an identifier of your own, run `xcodegen generate` and build the Faena scheme from Xcode.

## Connect Claude

`server/faena_mcp.py` is an MCP server: one Python file (3.10 or later) with no dependencies. With it, a Claude Code session, or any MCP client, can find, create and change your tasks. It can't delete them.

```bash
claude mcp add --scope user faena -e FAENA_SERVER=https://faena.example.com -e FAENA_TOKEN=your-token -- python3 /path/to/faena/server/faena_mcp.py
```

## Privacy

- The apps only talk to your server, with a token kept in the Keychain. There are no accounts, analytics or third-party libraries.
- The server keeps a copy of each note before changing it and a log of the changes, in `FAENA_DATA`.
- AI, covers and the MCP connection are the only things that send text elsewhere, and all are optional.

## Tests

```bash
cd server && python3 -m unittest -q test_faena_server
```

## Thanks

To [Things](https://culturedcode.com/things/) for the way of working, to the [Tasks](https://github.com/obsidian-tasks-group/obsidian-tasks) plugin for the format, and to [Remindian](https://github.com/Santofer/Remindian) (MIT), whose way of finding and editing lines the server follows. Faena has no connection with Obsidian, Cultured Code or Anthropic.

## License

[PolyForm Noncommercial 1.0.0](LICENSE): free for any noncommercial use. For commercial use, write to horacio@validabits.com.
