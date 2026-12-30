# Changelog

## 0.40.0 · 30 December 2026

- **Short codes:** TF-ab12cd names a task and SH-k7m2pq a session of Hypercoder linked to it. They are under the title of the task; click one to copy it or to open the session. The search box finds them, and so does the MCP server. The task’s code is the 🆔 of Obsidian’s Tasks plugin, written only when you ask for it or link the task. Update the server too.

## 0.38.0 · 30 December 2026

- **Restart button** on the Mac: when a newer build is installed over the running app, a strip on top offers to restart. It comes back on the same page, with the open task saved.

## 0.36.0 · 29 December 2026

- **Help inside the app:** a manual, the keyboard shortcuts and what is new. On the Mac, in the Help menu (⌘/ for the shortcuts); on iPhone and iPad, in Settings. The version at the bottom of the sidebar opens it too.
- **Cards that explain:** on the Mac, keep the mouse still for 4 seconds on a section or a button. They can be turned off in Settings.
- **Day summary**, a button in Day plan: what you did, what is left and what goes to tomorrow, with a button to move it. The AI can put it into a few sentences. The last 14 days are kept. Update the server too.
- **Connect Claude (MCP):** `server/faena_mcp.py` lets Claude Code, or any MCP client, find, create and change your tasks. It can’t delete them.

## 0.35.0 · 29 December 2026

- **Board:** tasks in columns by status, for Today, all tasks or one project. To do, Next, In progress, Waiting, To review and Done; hide, reorder or add columns. Drag a task to move it. The note keeps the plain Obsidian status; the extra columns live on the server. Update the server too.
- **Day plan:** today’s tasks in order, each with a time limit, and a mode to do them one by one with a countdown. The AI can suggest the ones that fit in the hours you have.
- **Collapse or expand all sections** from the header of any section.
- **More space between tasks** on iPhone and iPad.

## 0.34.0 · 29 December 2026

- **Tree and calendar in each project:** what can be done now and what waits for another task. Two new views next to the list, on the Mac, iPhone and iPad.
- **“Suggest the order”:** the AI says which tasks wait for others and how long each takes. You take off what you don’t agree with before anything is written; the dates are optional.
- **Written in the notes** with the signs of Obsidian’s Tasks plugin (🆔 and ⛔), so Obsidian and Hypercoder show the same plan. Update the server too.

## 0.33.1 · 29 December 2026

- The creation date now shows the time too, when it is known: “Today 10:41”, “28 Dec 16:08”.

## 0.33.0 · 29 December 2026

- **All tasks**, a new list: every open task, newest first and grouped by day, like email.
- **Every task has a creation date**, even if its line has no ➕: the server records when each new one appears, with its time. For those written before, it uses ➕ or, failing that, the date of the note, marked with ≈. Update the server too.
- **Creation date in every list:** a column on the Mac and a line below the title on iPhone and iPad.
- **Choose the columns of each list** with the new “Columns” button (Mac). Each list remembers its own.

## 0.32.0 · 28 December 2026

- **Projects**, a new list in the sidebar: every note with 3 open tasks or more is a project, with no setup. Pinned first, then those with something new in 3 months and, folded, the stalled ones. Filter by folder, search, pin, rename or hide them.
- **Loose tasks find their project:** on the Mac, the AI proposes one for the tasks in daily notes and the inbox. They stay in their note.
- **Areas no longer appear in the sidebar.** Their note is not touched, and its projects start pinned. Update the server too.

## 0.31.2 · 28 December 2026

- **Completed** (before, “Logbook”) is now with the main lists in the sidebar, below Someday. It was inside “More”.

## 0.31.1 · 28 December 2026

- **The server’s error messages are in English** when the app is in English. Update the server too: it is `server/faena_server.py`.

## 0.31.0 · 27 December 2026

- **The app is now in English**, and still in Spanish: it follows the language of your device. The AI answers in the same language.
- **The demo vault and the pictures** are in English.

## 0.30.0 · 27 December 2026

First public version.

- **Your settings, outside the code:** server, vault and signing go in `Config/Local.xcconfig`.
- **About you:** a line in Settings that the AI reads so that its suggestions make sense.
- **AI off by default.** You turn it on in Settings.
- **Proposed tasks with context:** a line below each one and, on opening it, the original text. The context goes into the note with the task.
- **Bookmarks you can read:** paragraphs and lists instead of a wall of text, with room for a summary.
- **A demo server** with an invented vault.

## Before it was public (October to December 2026)

- **0.27** · Fold and unfold one level at a time, in every section.
- **0.26** · A calmer list and open task: fewer things in sight, titles aligned.
- **0.23** · Covers for tasks.
- **0.21** · Subgroups for topics with many tasks.
- **0.19 – 0.20** · Groups by topic, effort, urgency and action; related tasks; the date each block was written.
- **0.18** · An elimination score for every task.
- **0.17** · One clear sentence for titles that are hard to understand.
- **0.16** · Snooze with a calendar, the context of a task in its note, and a notice that tells apart “no internet” from “server down”.
- **0.14** · Notices sent by your own scripts.
- **0.13** · Snooze, several tasks at once, review, and “What do I do now?”.
- **0.10 – 0.12** · Daily notes as a queue, suggestions for each block, bookmarks.
- **0.9** · Columns on the Mac.
- **0.8** · Delete from the note, with a trash.
- **0.4 – 0.6** · Areas and projects, This evening, repeating tasks, widget and share extension.
- **0.1** · Lists, swipes and offline changes over an Obsidian vault.
