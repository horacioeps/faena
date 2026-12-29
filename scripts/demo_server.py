#!/usr/bin/env python3
"""A Faena server with an invented vault, to try the app without touching yours: python3 scripts/demo_server.py

In the app, open Settings and use the address http://127.0.0.1:8799 and the token "demo".
The vault is a temporary folder: it is deleted when you stop the server (Ctrl+C).
"""
import datetime as dt
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

PORT = os.environ.get("FAENA_PORT", "8799")
TODAY = dt.date.today()


def day(n):
    return (TODAY + dt.timedelta(days=n)).isoformat()


# text, note, priority, start, due, then what the AI would add: topic, effort, urgency, action, elimination score, reason
TASKS = [
    ("Prepare the talk for the book club #personal", "Personal/Book club", "⏫", 0, 3, "Reading", "sesion", "ya", "Escribir", 5, "Keep: it is this week"),
    ("Ask for a quote to paint the kitchen #personal", "Personal/Home", "🔼", -2, None, "Home", "rapida", "pronto", "Contactar", 12, "Keep: it blocks the rest of the work"),
    ("Send the monthly invoice to North Workshop #work", "Work/Clients", "🔺", -1, 0, "Clients", "rapida", "ya", "Pagar o comprar", 2, "Keep: due today"),
    ("Review the draft of the paper on old maps #work", "Work/Old maps paper", "⏫", 0, 6, "Papers", "sesion", "pronto", "Revisar", 8, "Keep: it has a date"),
    ("Draw the three figures for the paper #work", "Work/Old maps paper", "🔼", 0, None, "Papers", "dias", "pronto", "Escribir", 10, "Keep: it is part of the paper"),
    ("Test the date filter in the recipes app #coding", "Code/Recipes app", "🔼", -3, None, "Recipes app", "sesion", "sin_prisa", "Programar", 20, "Keep: it is recent"),
    ("Look for a pottery course #personal", "Personal/Ideas", "🔽", -40, None, "Leisure", "rapida", "sin_prisa", "Decidir", 78, "Zombie: weeks without moving"),
    ("Buy tickets for the theatre #personal", "Personal/Ideas", None, 0, 9, "Leisure", "rapida", "pronto", "Pagar o comprar", 6, "Keep: it has a date"),
    ("Update the website dependencies #coding", "Code/Website", "🔽", -12, None, "Website", "sesion", "sin_prisa", "Programar", 41, "Doubtful: nobody is waiting for it"),
    ("Book the train to Valencia #personal", "Personal/Trip to Valencia", "⏫", 1, 12, "Travel", "rapida", "pronto", "Pagar o comprar", 4, "Keep: the price goes up"),
    ("Write the summary of the partners meeting #work", "Work/Clients", None, 2, None, "Clients", "sesion", "pronto", "Escribir", 15, "Keep: it is from this week"),
    ("Sort the summer photos #personal", "Personal/Ideas", None, None, None, "Leisure", "dias", "sin_prisa", "Organizar", 55, "Doubtful: the same for months"),
]
# Finished today, for the summary of the day.
DONE = [("Call the framer about the big map #work", "Work/Old maps paper"), ("Answer the two emails from North Workshop #work", "Work/Clients"),
        ("Fix the search box in the recipes app #coding", "Code/Recipes app"), ("Return the books to the library #personal", "Personal/Book club")]
SUMMARY = ("You answered North Workshop and settled the frame for the big map. The search box of the recipes app works again. "
           "The draft of the paper is still half reviewed.")
# In progress, and the columns of the board that the note does not know about.
DOING = ("Review the draft of the paper on old maps #work", "Test the date filter in the recipes app #coding")
COLUMNS = {"Send the monthly invoice to North Workshop #work": ("next", " "), "Ask for a quote to paint the kitchen #personal": ("waiting", " "),
           "Test the date filter in the recipes app #coding": ("review", "/")}
PLAN = [("Send the monthly invoice to North Workshop #work", 15), ("Review the draft of the paper on old maps #work", 60),
        ("Prepare the talk for the book club #personal", 45), ("Buy tickets for the theatre #personal", 10)]
# A project whose tasks wait for others: 🆔 names a task and ⛔ says which ones go before. {n}: n days from today.
GARDEN = """# Vegetable garden

- [ ] Choose which vegetables to grow this year 🆔 choose 📅 {2}
- [ ] Buy the seeds and the young plants 🆔 seeds ⛔ choose 📅 {8}
- [ ] Ask Emma for permission to use the back yard 🆔 emma 📅 {3}
- [ ] Clear the weeds 🆔 weeds ⛔ emma 📅 {5}
- [ ] Prepare the soil of the new bed 🆔 soil ⛔ weeds 📅 {9}
- [ ] Install the drip watering 🆔 water ⛔ soil
- [ ] Plant the tomatoes ⛔ soil,seeds,water 📅 {13}
- [ ] Repair the watering can
- [ ] Write a page about the garden for the neighbours
"""
DAILY = """An app that tells you which fruit is in season in each region

For the talk: start with the map that had a mistake on purpose
- find the picture in good quality
- ask the archive for permission

Call Emma about Saturday
"""
DIARY = """## Ideas

Compare three free map editors and keep one

## Reading

An article on how coastlines were drawn before GPS
"""
BOOKMARKS = """Three cheap ways to print a map at home: 1. A plotter from the library, by the hour. 2. Four sheets glued on the back. 3. A copy shop, if you take… [X](https://x.com/example/status/1)
…the file as a PDF at real size. The second one is the most fun with children • use thick paper • leave a centimetre to overlap
— Ana (@example) · 2026-12-20

A list of museums with free images of old maps [LinkedIn](https://www.linkedin.com/feed/update/urn:li:activity:1/)
— Paul · 2026-12-18
"""
STRUCTURE = """- Work · 📁 Work
\t- Old maps paper · [[Work/Old maps paper]]
\t- Clients · [[Work/Clients]]
- Personal · 📁 Personal
\t- Trip to Valencia · [[Personal/Trip to Valencia]]
- Code · 📁 Code
"""
# The server's default names are in Spanish; these are the demo's.
NAMES = {"FAENA_DIARY_FILE": "Inbox/Ideas.md", "FAENA_INBOX_FILE": "Inbox/Inbox.md", "FAENA_STRUCTURE_FILE": "Faena/Areas and projects.md",
         "FAENA_BOOKMARKS_DIR": "Faena/Bookmarks"}


def call(path, body=None, method=None):
    r = urllib.request.Request(f"http://127.0.0.1:{PORT}{path}", json.dumps(body).encode() if body is not None else None,
                               {"Authorization": "Bearer demo", "Content-Type": "application/json"}, method=method)
    return json.load(urllib.request.urlopen(r, timeout=10))


def write_vault(root):
    notes = {}
    for text, note, prio, start, due, *_ in TASKS:
        line = f"- [{'/' if text in DOING else ' '}] {text}" + (f" {prio}" if prio else "") + f" ➕ {day(min(start or 0, 0) - 1)}"
        line += (f" 🛫 {day(start)}" if start is not None else "") + (f" 📅 {day(due)}" if due is not None else "")
        notes.setdefault(note, []).append(line)
    for text, note in DONE:
        notes.setdefault(note, []).append(f"- [x] {text} ➕ {day(-2)} ✅ {day(0)}")
    files = {f"{n}.md": f"# {n.split('/')[-1]}\n\n" + "\n".join(ls) + "\n" for n, ls in notes.items()}
    files["Personal/Vegetable garden.md"] = re.sub(r"{(\d+)}", lambda m: day(int(m.group(1))), GARDEN)
    files[f"Daily_Notes/{day(0)}.md"] = DAILY
    files[NAMES["FAENA_DIARY_FILE"]] = DIARY
    files[NAMES["FAENA_STRUCTURE_FILE"]] = STRUCTURE
    files[NAMES["FAENA_BOOKMARKS_DIR"] + "/X.md"] = BOOKMARKS
    for name, text in files.items():
        p = root / name
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(text, encoding="utf-8")


def fill():
    """What scripts and the AI send to the server; none of it is in the notes."""
    ids = {t["text"]: t["id"] for t in call("/tasks?status=open")["tasks"]}
    rows = [(ids[r[0]], r) for r in TASKS if r[0] in ids]
    call("/tasks/el", {"scores": {i: {"el": r[9], "why": r[10]} for i, r in rows}, "by": "demo"})
    call("/tasks/class", {"items": {i: dict(zip(("topic", "effort", "urgency", "action"), r[5:9])) for i, r in rows}, "by": "demo"})
    call("/notifications", {"id": "demo-1", "topic": "Meetings", "title": "Partners meeting", "date": day(-1), "source": "Meetings",
                            "tag": "work", "items": [{"t": "Send the January calendar to the partners", "h": "10:20", "g": "Clients"},
                                                     {"t": "Ask two printers for a quote", "h": "10:45", "g": "Clients"}]})
    call("/notifications/context", {"id": "demo-1", "items": {
        "0": {"c": "Emma asked for it: the partners want to see the January dates before booking the room.",
              "x": "[10:18] So, when do we meet in January?\n[10:20] Send them the calendar and let them choose, the room fills up fast.\n"
                   "[10:21] OK, I will send it this afternoon."},
        "1": {"c": "For the spring leaflet; the usual printer has raised the price.", "x": "[10:45] Get at least two prices."}}})
    first = next(b for n in call("/bookmarks")["notes"] for b in n["blocks"])
    call("/daily/digest", {"items": {first["id"]: {"title": "Three cheap ways to print a map at home",
         "text": "- Use a library plotter by the hour.\n- Print four sheets and glue them on the back.\n"
                 "- Take the PDF at real size to a copy shop."}}})

    call("/tasks/board", {"items": {ids[t]: {"column": c, "status": s} for t, (c, s) in COLUMNS.items()}})
    plan = [{"ref": {"id": ids[t], "match": "", "title": re.sub(r" #\w+", "", t)}, "minutes": m} for t, m in PLAN]
    call("/docs/day", {"data": {"date": day(0), "items": plan, "running": {"id": plan[0]["ref"]["id"], "ends": time.time() + 760}}, "rev": 0}, "PUT")
    call("/docs/summary", {"data": {"days": {day(0): {"text": SUMMARY, "work": [], "workAt": 0}}}, "rev": 0}, "PUT")


def main():
    with tempfile.TemporaryDirectory(prefix="faena-demo-") as tmp:
        root = Path(tmp) / "vault"
        write_vault(root)
        env = dict(os.environ, FAENA_VAULT=str(root), FAENA_TOKEN="demo", FAENA_PORT=PORT, FAENA_DATA=f"{tmp}/data",
                   FAENA_SYNC_DB="/nonexistent", **NAMES)
        server = Path(__file__).resolve().parent.parent / "server/faena_server.py"
        p = subprocess.Popen([sys.executable, str(server)], env=env)
        signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
        try:
            for _ in range(50):
                try:
                    urllib.request.urlopen(f"http://127.0.0.1:{PORT}/health", timeout=1)
                    break
                except OSError:
                    time.sleep(0.2)
            fill()
            print(f"Faena demo: address http://127.0.0.1:{PORT} · token demo · Ctrl+C to stop", flush=True)
            p.wait()
        except KeyboardInterrupt:
            pass
        finally:
            p.terminate()
            p.wait()


if __name__ == "__main__":
    main()
