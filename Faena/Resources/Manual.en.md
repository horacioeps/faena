## The basics

### How it works {#start}
Faena reads and writes the tasks in your Obsidian notes. There is no separate copy: a task is a line in a note, and what you change here changes there.

- Tasks use the format of the Tasks plugin: `- [ ] text ⏫ 🛫 2026-10-25 📅 2026-10-31`.
- A change in the app reaches the note at once. A change in Obsidian reaches the app in under a minute.
- Without internet, the app opens the last copy and keeps your changes. It sends them when the connection is back.

### Create a task {#new}
Press Space or ⌘N on the Mac, or the “+” button. If you don’t choose a note, the task goes to today’s daily note and starts today.

- From any app on the Mac, ⌃⌥Space opens a small box to write it.
- On iPhone and iPad, also from the Share button of other apps and from the widget.

### The open task {#task}
Click a task to open it in place, inside the list. The title and dates are on top; the rest is under “Details”.

- The checkbox completes it. Completing a repeating task creates the next one.
- “View context” shows the lines around it in the note.
- ✨ next to the title: it is a sentence by the AI, because the title was hard to understand. Open the task to see the original.

### Codes: TF and SH {#codes}
A short code to name a task (TF-ab12cd) or a session of Hypercoder (SH-k7m2pq). They are under the title when you open the task.

- “Give it a TF code” writes the code in the task. It is the 🆔 of Obsidian’s Tasks plugin. Linking the task to a session writes it too.
- Click the TF to copy it. Click an SH to open that session in Hypercoder (on iPhone and iPad, it is copied).
- Type a code in the search box to find the task.

### Snooze {#snooze}
Press B or ⌘B and choose a day. It changes the start date; the deadline stays the same.

- The numbers 1 to 9 pick an option without the mouse.

## Lists

### Inbox {#inbox}
New tasks with no date of their own: those from the last 7 days and those in the inbox note. It is the place to decide what to do with them.

### Today {#today}
Tasks that start, are scheduled or are due today or earlier. Overdue ones are on top and “This evening” is last.

- The tabs on top group the list by topic, effort, urgency or action. The AI does it, and it stays up to date by itself.

### Day plan {#plan}
Today’s tasks in order, each with a time limit. “Start” takes you through them one by one, with a countdown.

- Add tasks by hand, or use “Suggest with AI” to pick the ones that fit in the hours you have.
- What you didn’t do yesterday comes back with one click.

### Day summary {#summary}
What you did, what is left and what goes to tomorrow. It is in “Day plan”. Tick what is left and move it: its start date becomes tomorrow.

- The AI can put the day into two to four sentences.
- The arrows show previous days. The last 14 are kept.

### Upcoming {#upcoming}
Tasks dated in the future, by day.

### Anytime {#anytime}
What can be done now, with no future date, by project or note.

### Someday {#someday}
Ideas with no rush. They carry a tag, which you choose in Settings, and stay out of the other working lists.

### All tasks {#all}
Every open task, newest first, like email.

- “≈” before a date: the exact day isn’t known, only that the task is from then or later.

### Board {#board}
Tasks in columns, by status. Drag a task to move it to another column.

- Obsidian only knows to do, in progress, done and cancelled. The other columns are kept on the server.
- “Columns” hides them, orders them or adds new ones.

### Projects {#projects}
A project is a note with 3 open tasks or more. They appear by themselves: there is nothing to create.

- Right-click to pin, rename or hide one.
- Inside a project there are four views: List, Tree, Calendar and Board. The tree says what can be done now and what waits for another task.

### Completed {#logbook}
Tasks done or cancelled in the last 14 days. Click the checkbox to reopen one.

## Process

### Daily notes {#daily}
The loose paragraphs in your daily notes that aren’t tasks yet. Turn each one into a task, move it to another note, snooze it or delete it.

### Ideas {#diary}
The blocks of your ideas note. When one becomes a task, it leaves the note and is kept in the “processed” one.

### Bookmarks {#bookmarks}
What you save on X and LinkedIn, with a summary of what each link says. Turn it into a task, move it to a note or delete it.

### Notices {#notices}
Tasks proposed from outside, for example from a meeting. Tick the ones worth keeping and dismiss the rest. Click a proposal to see where it comes from.

### Agents {#agents}
Tasks linked to a Claude Code or Cursor session. On the Mac, also the sessions that are waiting for you.

## More

### What do I do now? {#whatnow}
Say how much energy and time you have, and where you are. The AI chooses 3 tasks and says why.

### Review {#review}
Projects due for a review, those that have stalled and what to bring back from “Someday”.

### Filter {#filters}
Shows only the tasks with a tag, a priority or an EL. The filter applies to every list. Clear it with ⌥0 or at the bottom of the sidebar.

- EL is how likely it is, from 0 to 100 %, that the task isn’t needed. The AI works it out.

### Columns of the list {#columns}
Choose which columns this list shows. Each list remembers its own. Mac only; ⇧⌘L switches between list and columns.

### Fold and unfold {#fold}
Each click folds or unfolds one level. Right-click does everything at once.

### Group with AI {#group}
Groups the tasks of the list by the criterion you choose. The groups are temporary: the notes don’t change and the groups go away when you change list.

### Group tabs {#tabs}
“List” is the normal order. The others group the same tasks by topic, effort, urgency or action, according to the AI.

### Connect Claude (MCP) {#connect}
A Claude Code session can find, create and change your tasks. For example: “what do I have today?” or “create a task for Friday”. It can’t delete them.

- The program is `server/faena_mcp.py`. The top of the file says how to add it to Claude Code.

### New version {#update}
On the Mac, when a newer Faena is installed, a strip appears on top with a “Restart” button. It closes the app and opens it again on the same page.

- Before closing, it saves the open task and waits for your changes to be sent.
- It is also in the menu, Faena → “Restart Faena”.

### Settings {#settings}
Server, tags, text size and what the AI does by itself. On the Mac, ⌘comma.

- “About you” helps the AI make sensible suggestions.
- The cards that appear when the mouse stays still can be turned off there.
