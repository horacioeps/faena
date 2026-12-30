#!/usr/bin/env python3
"""Faena: minimal API over the tasks in the Obsidian vault (the Tasks plugin's emoji format).

Runs on the VPS alongside `ob sync --continuous`: it reads and writes the vault's .md files and
sync carries them to Obsidian on every device. Standard library only.

Environment variables:
  FAENA_VAULT        vault path (required)
  FAENA_TOKEN        Bearer token (required unless FAENA_INSECURE=1 for local testing)
  FAENA_HOST/PORT    default 127.0.0.1:8770
  FAENA_DATA         folder for backups and logs (default ~/.faena)
  FAENA_EXCLUDE      excluded folders, comma-separated (besides those starting with ".")
  FAENA_DAILY_DIR    daily notes folder (default Daily_Notes)
  FAENA_BOOKMARKS_DIR folder for X and LinkedIn bookmarks (default @Sistema/Apps/Marcadores)
  FAENA_DIARY_FILE   «Investigación diaria» note, which Faena shows block by block; the tasks that come out
                     of them go to «… · procesadas.md», next to it (default Inbox/Investigación diaria.md)
  FAENA_INBOX_FILE   note where new tasks go if today's daily note doesn't exist
  FAENA_SYNC_DB      `ob sync` state.db (default: whichever is in
                     ~/.config/obsidian-headless/sync/*/state.db), to know which copy of a
                     duplicated note (NFC/NFD) is the one that syncs
  FAENA_STRUCTURE_FILE  note with the areas, projects and subprojects
                     (default «@Sistema/Apps/Faena/Áreas y proyectos.md»)

The logic for locating and editing lines follows Remindian's (MIT, Santofer/Remindian):
a line is never rebuilt, only the part that changes is touched.
"""

from __future__ import annotations

import base64
import copy
import datetime as dt
import difflib
import gzip
import hashlib
import hmac
import json
import os
import re
import secrets
import shutil
import sys
import time
import threading
import unicodedata
from dataclasses import dataclass, field, asdict
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, unquote, urlparse

VS = "️?"  # optional variation selector after the emoji

TASK_RE = re.compile(r"^(\s*)([-*+]|\d+[.)]) \[(.)\] (.*)$")
HEADING_RE = re.compile(r"^(#{1,6})\s+(.*?)\s*#*\s*$")
DATE = r"(\d{4}-\d{2}-\d{2})"

DATE_FIELDS = {
    "due": "📅",
    "scheduled": "⏳",
    "start": "🛫",
    "created": "➕",
    "done": "✅",
    "cancelled": "❌",
}
PRIORITIES = {"highest": "🔺", "high": "⏫", "medium": "🔼", "low": "🔽", "lowest": "⏬"}
PRIORITY_BY_EMOJI = {v: k for k, v in PRIORITIES.items()}

# Emojis that open a metadata field; used to know where the description ends.
SIGNIFIERS = list(DATE_FIELDS.values()) + list(PRIORITIES.values()) + ["🔁", "🆔", "⛔", "🏁", "⏰"]
SIGNIFIER_RE = re.compile("|".join(re.escape(s) + VS for s in SIGNIFIERS))
TAG_RE = re.compile(r"(?:^|\s)#([\w/-]+)", re.UNICODE)
BLOCK_ID_RE = re.compile(r"\s\^[A-Za-z0-9-]+\s*$")
RECURRENCE_RE = re.compile("🔁" + VS + r"\s*([^" + "".join(SIGNIFIERS) + r"#^]+)")

# Reminder with time, in the format of Obsidian's Reminder plugin: «⏰ 2026-11-02 09:30».
REMINDER_RE = re.compile("⏰" + VS + r"\s*(\d{4}-\d{2}-\d{2}(?: \d{2}:\d{2})?)")
# Dependencies, in the format of the Tasks plugin: «🆔 ab12cd» names a task; «⛔ ab12cd,ef34gh», the ones it waits for.
UID = r"[A-Za-z0-9_-]+"
UID_RE = re.compile("🆔" + VS + r"\s*(" + UID + ")")
DEPENDS_RE = re.compile("⛔" + VS + r"\s*(" + UID + r"(?:\s*,\s*" + UID + ")*)")
# Link to the session of an agent: «[▶ SH-k7m2pq: Garden](hypercoder://session/<id>)», or the older «[▶ Claude: …](cursor://…)».
SESSION_LINK_RE = re.compile(r"\[▶ [^\]]*\]\((?:hypercoder://session/|(?:cursor|vscode)://anthropic\.claude-code/open\?session=)([0-9a-f-]+)\)")
RULE_RE = re.compile(r"every( \d+)? (day|week|month|year)s?( when done)?", re.IGNORECASE)

OPEN_STATUSES = {" ", "/"}
DONE_STATUSES = {"x", "X"}
CANCELLED_STATUSES = {"-"}

DEFAULT_EXCLUDE = [
    "Adjuntos", "Readwise_24", "Readwise", "generado", "Claude code", "smart-chats",
    "smart-chats-20240518", "chats", "TEMP", "Clippings", "Zotero", "~Archivo",
]
# What the apps write lives in the vault's @Sistema/Apps (reorganization of 2026-11-15).
DEFAULT_STRUCTURE_FILE = "@Sistema/Apps/Faena/Áreas y proyectos.md"
DEFAULT_BOOKMARKS_DIR = "@Sistema/Apps/Marcadores"
DEFAULT_DIARY_FILE = "Inbox/Investigación diaria.md"

# The language of the request being answered (each one has its own thread). The app sends it in X-Faena-Language.
LANGUAGE = threading.local()


def say(es: str, en: str) -> str:
    """A message for the person who uses the app: in English if the app is in English; if not, in Spanish."""
    return en if getattr(LANGUAGE, "english", False) else es


# ---------------------------------------------------------------- model and parsing

@dataclass
class Task:
    id: str
    path: str
    line: int
    raw: str
    status: str
    text: str
    tags: list[str]
    priority: str | None
    due: str | None
    scheduled: str | None
    start: str | None
    created: str | None
    done: str | None
    cancelled: str | None
    recurrence: str | None
    indent: int
    heading: str | None
    note: str
    parent: str | None = None
    children: list[str] = field(default_factory=list)
    reminder: str | None = None
    notes: str = ""
    note_created: str | None = None   # note creation date in Obsidian (YYYY-MM-DD)
    uid: str | None = None            # 🆔
    depends_on: list[str] = field(default_factory=list)   # ⛔: the 🆔 of the tasks that go before


EL_RE = re.compile(r"\s*\(EL=\d{1,3}%\)")


def date_of(body: str, emoji: str) -> str | None:
    m = re.search(re.escape(emoji) + VS + r"\s*" + DATE, body)
    return m.group(1) if m else None


def priority_of(body: str) -> str | None:
    for emoji, name in PRIORITY_BY_EMOJI.items():
        if re.search(re.escape(emoji) + VS, body):
            return name
    return None


def uid_of(body: str) -> str | None:
    m = UID_RE.search(body)
    return m.group(1) if m else None


def depends_of(body: str) -> list[str]:
    m = DEPENDS_RE.search(body)
    return list(dict.fromkeys(re.split(r"\s*,\s*", m.group(1)))) if m else []


def description_of(body: str) -> str:
    """Task text without metadata or block id (tags stay)."""
    m = SIGNIFIER_RE.search(body)
    text = body[: m.start()] if m else body
    text = BLOCK_ID_RE.sub("", " " + text)
    return re.sub(r"\s+", " ", text).strip()


def identity_body(line: str) -> str:
    m = TASK_RE.match(line)
    return description_of(m.group(4)) if m else ""


def task_id(path: str, body: str, occurrence: int) -> str:
    return hashlib.sha1(f"{path}\n{body}\n{occurrence}".encode()).hexdigest()[:16]


def indent_width(line: str) -> int:
    return len(line) - len(line.lstrip(" \t")) if line.strip() else 0


def note_range(lines: list[str], idx: int) -> tuple[int, int]:
    """Note lines of task `idx`: the following lines with deeper indentation that aren't tasks,
    up to the first subtask, blank line or line with less indentation. Returns [start, end)."""
    k = len(lines[idx].expandtabs(4)) - len(lines[idx].expandtabs(4).lstrip())
    j = idx + 1
    while j < len(lines):
        l = lines[j]
        if not l.strip() or TASK_RE.match(l) or l.lstrip().startswith("```"):
            break
        if len(l.expandtabs(4)) - len(l.expandtabs(4).lstrip()) <= k:
            break
        j += 1
    return idx + 1, j


def notes_text(lines: list[str]) -> str:
    if not lines:
        return ""
    exp = [l.expandtabs(4) for l in lines]
    cut = min(len(l) - len(l.lstrip()) for l in exp)
    return "\n".join(l[cut:].rstrip() for l in exp)


def block_end(lines: list[str], idx: int) -> int:
    """End of the task's block: the task, its notes and its subtasks (everything indented further)."""
    k = len(lines[idx].expandtabs(4)) - len(lines[idx].expandtabs(4).lstrip())
    j = idx + 1
    while j < len(lines) and lines[j].strip() and len(lines[j].expandtabs(4)) - len(lines[j].expandtabs(4).lstrip()) > k:
        j += 1
    return j


def parse_file(rel_path: str, content: str) -> list[Task]:
    tasks: list[Task] = []
    heading = None
    seen: dict[str, int] = {}
    stack: list[Task] = []  # open tasks by indentation, to link subtasks
    note = Path(rel_path).stem
    in_code = False
    all_lines = content.splitlines()
    for n, line in enumerate(all_lines, start=1):
        if line.lstrip().startswith("```"):
            in_code = not in_code
            continue
        if in_code:
            continue
        h = HEADING_RE.match(line)
        if h:
            heading = h.group(2)
            stack.clear()
            continue
        m = TASK_RE.match(line)
        if not m:
            if line.strip() == "":
                continue
            if not line.startswith((" ", "\t")):
                stack.clear()
            continue
        indent_str, _, status, body = m.groups()
        indent = len(indent_str.expandtabs(4))
        text = description_of(body)
        occ = seen.get(text, 0)
        seen[text] = occ + 1
        rec = RECURRENCE_RE.search(body)
        task = Task(
            id=task_id(rel_path, text, occ),
            path=rel_path,
            line=n,
            raw=line,
            status=status,
            text=text,
            tags=sorted(set(TAG_RE.findall(body))),
            priority=priority_of(body),
            due=date_of(body, "📅"),
            scheduled=date_of(body, "⏳"),
            start=date_of(body, "🛫"),
            created=date_of(body, "➕"),
            done=date_of(body, "✅"),
            cancelled=date_of(body, "❌"),
            recurrence=rec.group(1).strip() if rec else None,
            indent=indent,
            heading=heading,
            note=note,
            reminder=(REMINDER_RE.search(body).group(1) if REMINDER_RE.search(body) else None),
            notes=notes_text(all_lines[slice(*note_range(all_lines, n - 1))]),
            uid=uid_of(body),
            depends_on=depends_of(body),
        )
        while stack and stack[-1].indent >= indent:
            stack.pop()
        if stack:
            task.parent = stack[-1].id
            stack[-1].children.append(task.id)
        stack.append(task)
        tasks.append(task)
    return tasks


# ---------------------------------------------------------------- surgical editing

def _strip_field(line: str, emoji: str, with_date: bool) -> str:
    pattern = r"\s*" + re.escape(emoji) + VS + (r"\s*" + DATE if with_date else "")
    return re.sub(pattern, "", line)


def _append_meta(line: str, token: str) -> str:
    """Appends a field at the end of the line, before the block id if there is one."""
    m = BLOCK_ID_RE.search(line)
    if m:
        return line[: m.start()].rstrip() + " " + token + line[m.start():]
    return line.rstrip() + " " + token


def set_date(line: str, name: str, value: str | None) -> str:
    emoji = DATE_FIELDS[name]
    if value is not None and not re.fullmatch(r"\d{4}-\d{2}-\d{2}", value):
        raise ValueError(say(f"fecha no válida: {value}", f"invalid date: {value}"))
    if re.search(re.escape(emoji) + VS + r"\s*" + DATE, line):
        if value is None:
            return _strip_field(line, emoji, with_date=True)
        return re.sub(re.escape(emoji) + "(" + VS + r")\s*" + DATE, lambda m: f"{emoji}{m.group(1)} {value}", line, count=1)
    return line if value is None else _append_meta(line, f"{emoji} {value}")


def set_priority(line: str, name: str | None) -> str:
    if name is not None and name not in PRIORITIES:
        raise ValueError(say(f"prioridad no válida: {name}", f"invalid priority: {name}"))
    for emoji in PRIORITIES.values():
        line = _strip_field(line, emoji, with_date=False)
    return line if name is None else _append_meta(line, PRIORITIES[name])


def set_status(line: str, status: str, today: str) -> str:
    m = TASK_RE.match(line)
    if not m:
        raise ValueError(say("no es una tarea", "this is not a task"))
    if m.group(3) == status:
        return line
    start = m.start(3)
    line = line[:start] + status + line[start + 1:]
    line = set_date(line, "done", today if status in DONE_STATUSES else None)
    line = set_date(line, "cancelled", today if status in CANCELLED_STATUSES else None)
    return line


def set_text(line: str, new_text: str) -> str:
    m = TASK_RE.match(line)
    if not m:
        raise ValueError(say("no es una tarea", "this is not a task"))
    new_text = new_text.replace("\n", " ").strip()
    if not new_text:
        raise ValueError(say("texto vacío", "the text is empty"))
    body = m.group(4)
    sig = SIGNIFIER_RE.search(body)
    if sig:
        rest = body[sig.start():]
    else:
        bid = BLOCK_ID_RE.search(" " + body)
        rest = body[bid.start():].lstrip() if bid else ""
    return line[: m.start(4)] + new_text + (" " + rest if rest else "")


def set_reminder(line: str, value: str | None) -> str:
    if value is not None and not re.fullmatch(r"\d{4}-\d{2}-\d{2}( \d{2}:\d{2})?", value):
        raise ValueError(say(f"recordatorio no válido: {value}", f"invalid reminder: {value}"))
    line = REMINDER_RE.sub("", line)
    line = re.sub(r"\s*⏰" + VS + r"\s*(?=$|\s)", "", line)
    return line if value is None else _append_meta(line, f"⏰ {value}")


def set_recurrence(line: str, rule: str | None) -> str:
    if rule is not None:
        rule = re.sub(r"\s+", " ", rule).strip()
        if not re.fullmatch(r"every [A-Za-z0-9 ,]+", rule):
            raise ValueError(say(f"regla de repetición no válida: {rule}", f"invalid repeat rule: {rule}"))
    line = re.sub(r"\s*🔁" + VS + r"\s*[^" + "".join(SIGNIFIERS) + r"#^]*", " ", line).rstrip()
    return line if rule is None else _append_meta(line, f"🔁 {rule}")


def set_uid(line: str, uid: str | None) -> str:
    line = re.sub(r"\s*" + UID_RE.pattern, "", line)
    return line if uid is None else _append_meta(line, f"🆔 {uid}")


def fresh_uid(used: set[str]) -> str:
    while (u := "".join(secrets.choice("abcdefghijklmnopqrstuvwxyz0123456789") for _ in range(6))) in used:
        pass
    used.add(u)
    return u


def set_depends(line: str, uids: list[str]) -> str:
    """Only the ⛔ field changes, in its place if it was already there."""
    for u in uids:
        if not re.fullmatch(UID, u):
            raise ValueError(say(f"identificador no válido: {u}", f"invalid id: {u}"))
    if not uids:
        return re.sub(r"\s*" + DEPENDS_RE.pattern, "", line)
    token = "⛔ " + ",".join(uids)
    return DEPENDS_RE.sub(lambda _: token, line, count=1) if DEPENDS_RE.search(line) else _append_meta(line, token)


def waits_for_itself(name: str, graph: dict[str, list[str]]) -> bool:
    todo, seen = list(graph.get(name, [])), set()
    while todo:
        u = todo.pop()
        if u == name:
            return True
        if u not in seen:
            seen.add(u)
            todo += graph.get(u, [])
    return False


def _add_months(d: dt.date, months: int) -> dt.date:
    y, m = divmod(d.month - 1 + months, 12)
    y, m = d.year + y, m + 1
    last = (dt.date(y + (m == 12), m % 12 + 1, 1) - dt.timedelta(days=1)).day
    return dt.date(y, m, min(d.day, last))


def next_occurrence(line: str, today: str) -> str | None:
    """Line for the next recurrence (as the Tasks plugin does it), or None if the rule
    is one we can't compute (for example "every monday")."""
    m = TASK_RE.match(line)
    rec = RECURRENCE_RE.search(line)
    if not m or not rec:
        return None
    rule = RULE_RE.fullmatch(rec.group(1).strip())
    if not rule:
        return None
    n = int(rule.group(1) or 1)
    unit = rule.group(2).lower()
    when_done = bool(rule.group(3))
    body = m.group(4)
    dates = {k: date_of(body, DATE_FIELDS[k]) for k in ("due", "scheduled", "start")}
    ref = dates["due"] or dates["scheduled"] or dates["start"]
    if not ref:
        return None
    ref_d = dt.date.fromisoformat(ref)
    base = dt.date.fromisoformat(today) if when_done else ref_d

    def step(d: dt.date) -> dt.date:
        if unit == "day":
            return d + dt.timedelta(days=n)
        if unit == "week":
            return d + dt.timedelta(weeks=n)
        return _add_months(d, n * (12 if unit == "year" else 1))

    shift = step(base) - ref_d
    new = line[: m.start(3)] + " " + line[m.start(3) + 1:]
    for k, v in dates.items():
        if v:
            new = set_date(new, k, (dt.date.fromisoformat(v) + shift).isoformat())
    new = set_date(new, "done", None)
    new = set_date(new, "cancelled", None)
    if date_of(body, "➕"):
        new = set_date(new, "created", today)
    new = set_depends(set_uid(new, None), [])   # two tasks can't share a 🆔; the Tasks plugin does the same
    return re.sub(r"(?<=\S) {2,}", " ", new).rstrip()


TAG_NAME_RE = re.compile(r"[\w/-]+", re.UNICODE)


def set_tags(line: str, add: list[str], remove: list[str]) -> str:
    """Removes tags from anywhere in the line and adds the new ones at the end of the text,
    before the metadata. No duplicates (case-insensitive)."""
    m = TASK_RE.match(line)
    if not m:
        raise ValueError(say("no es una tarea", "this is not a task"))
    for tag in [*add, *remove]:
        if not TAG_NAME_RE.fullmatch(tag) or tag.isdigit():
            raise ValueError(say(f"etiqueta no válida: {tag}", f"invalid tag: {tag}"))
    head, body = line[: m.start(4)], m.group(4)
    for tag in remove:
        body = re.sub(r"(^|\s)#" + re.escape(tag) + r"(?![\w/-])", r"\1", body, flags=re.IGNORECASE)
    present = {t.lower() for t in TAG_RE.findall(body)}
    new = [t for t in dict.fromkeys(add) if t.lower() not in present]
    if new:
        token = " ".join("#" + t for t in new)
        sig = SIGNIFIER_RE.search(body)
        bid = BLOCK_ID_RE.search(body)
        cut = sig.start() if sig else (bid.start() if bid else len(body))
        body = body[:cut].rstrip() + " " + token + (" " + body[cut:].lstrip() if body[cut:].strip() else "")
    body = re.sub(r"(?<=\S) {2,}", " ", body).strip()
    return head + body


def resolve_line(lines: list[str], line_no: int, original: str, want_done: bool) -> tuple[int | None, bool]:
    """Returns (index, already_in_desired_state). Same search order as Remindian."""
    expected = original.strip()
    idx = line_no - 1
    if 0 <= idx < len(lines) and lines[idx].strip() == expected:
        return idx, False
    for i, l in enumerate(lines):
        if l.strip() == expected:
            return i, False
    body = identity_body(original)
    if not body:
        return None, False
    matches = [i for i, l in enumerate(lines) if identity_body(l) == body]
    if not matches:
        return None, False

    def is_done(i: int) -> bool:
        m = TASK_RE.match(lines[i])
        return bool(m) and m.group(3) not in OPEN_STATUSES

    for i in matches:
        if is_done(i) == want_done:
            return i, False
    return matches[0], True


def apply_changes(line: str, changes: dict, today: str) -> str:
    if "text" in changes:
        line = set_text(line, changes["text"])
    if "tags" in changes:
        tags = changes["tags"] or {}
        line = set_tags(line, list(tags.get("add") or []), list(tags.get("remove") or []))
    for name in ("due", "scheduled", "start"):
        if name in changes:
            line = set_date(line, name, changes[name])
    if "priority" in changes:
        line = set_priority(line, changes["priority"])
    if "reminder" in changes:
        line = set_reminder(line, changes["reminder"])
    if "recurrence" in changes:
        line = set_recurrence(line, changes["recurrence"])
    if "status" in changes:
        line = set_status(line, changes["status"], today)
    return re.sub(r"(?<=\S) {2,}", " ", line).rstrip()


# ---------------------------------------------------------------- areas and projects
#
# The structure lives in a regular vault note, hand-editable in Obsidian:
#
#   - Work · [[Work/Clases]]
#   	- Curso · [[Proyectos/Curso de otoño]]
#   		- Memoria · [[Curso memoria]]
#   - Personal · 📁 Personal
#
# No indentation = area; indented = project; further indented = subproject. After « · » comes the note ([[enlace]],
# which Obsidian updates if you rename it) or the folder (📁 ruta).

STRUCTURE_HEADER = """# Áreas y proyectos

Faena lee y escribe esta nota. Cada línea es un área (sin sangría), un proyecto (una sangría) o un subproyecto (más sangría). Tras « · » va la nota de Obsidian (`[[nota]]`) o la carpeta (`📁 carpeta`) cuyas tareas son las de esa área o proyecto. Puedes editarla aquí a mano.

"""
STRUCT_LINE_RE = re.compile(r"^(\s*)[-*+] (?!\[.\] )(.+?)\s*$")
WIKILINK_RE = re.compile(r"^\[\[([^\]|#]+)(?:#[^\]|]*)?(?:\|([^\]]+))?\]\]$")


def _parse_link(text: str) -> dict | None:
    text = text.strip()
    m = WIKILINK_RE.match(text)
    if m:
        return {"type": "note", "target": m.group(1).strip()}
    if text.startswith("📁"):
        target = text[len("📁"):].strip().strip("/")
        return {"type": "folder", "target": target} if target else None
    return None


# Structure note: 📅 due date, ✅ completed, 🔎 next review (until then the project is hidden from lists) and ⏸ project on
# hold, «en revisión».
STRUCT_DATES = (("deadline", "📅"), ("completed", "✅"), ("review", "🔎"))
PAUSED = "⏸"


def parse_structure(content: str) -> list[dict]:
    roots: list[dict] = []
    stack: list[tuple[int, dict]] = []
    in_code = False
    for line in content.splitlines():
        if line.lstrip().startswith("```"):
            in_code = not in_code
            continue
        m = STRUCT_LINE_RE.match(line)
        if in_code or not m:
            continue
        indent = len(m.group(1).expandtabs(4))
        body = m.group(2)
        meta = {}
        for key, emoji in STRUCT_DATES:
            mm = re.search(r"\s*" + emoji + VS + r"\s*" + DATE, body)
            if mm:
                meta[key] = mm.group(1)
                body = (body[: mm.start()] + body[mm.end():]).strip()
        mm = re.search(r"\s*" + PAUSED + VS + r"(?=\s|$)", body)
        if mm:
            meta["paused"] = True
            body = (body[: mm.start()] + body[mm.end():]).strip()
        name, link = body, None
        if " · " in body:
            name, rest = body.split(" · ", 1)
            link = _parse_link(rest)
        else:
            only = _parse_link(body)
            if only and only["type"] == "note":
                wl = WIKILINK_RE.match(body.strip())
                name, link = (wl.group(2) or Path(only["target"]).name), only
        node = {"name": name.strip(), "link": link, "children": [], **meta}
        while stack and stack[-1][0] >= indent:
            stack.pop()
        (stack[-1][1]["children"] if stack else roots).append(node)
        stack.append((indent, node))
    return roots


def render_structure(items: list[dict]) -> str:
    out: list[str] = []

    def walk(nodes: list[dict], depth: int) -> None:
        for n in nodes:
            name = re.sub(r"\s+", " ", str(n.get("name", ""))).replace(" · ", " - ").strip()
            if not name:
                raise ValueError(say("un área o proyecto no tiene nombre", "an area or project has no name"))
            line = "\t" * depth + "- " + name
            link = n.get("link")
            if link:
                target = str(link.get("target", "")).strip().strip("/")
                if target.endswith(".md"):
                    target = target[:-3]
                if target and any(c in target for c in "[]|#\n"):
                    raise ValueError(say(f"enlace no válido: {target}", f"invalid link: {target}"))
                if target and link.get("type") == "folder":
                    line += " · 📁 " + target
                elif target:
                    line += " · [[" + target + "]]"
            for key, emoji in STRUCT_DATES:
                v = n.get(key)
                if v:
                    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", str(v)):
                        raise ValueError(say(f"fecha no válida: {v}", f"invalid date: {v}"))
                    line += f" {emoji} {v}"
            if n.get("paused"):
                line += " " + PAUSED
            out.append(line)
            walk(n.get("children") or [], depth + 1)
        if depth > 8:
            raise ValueError(say("demasiados niveles", "too many levels"))

    walk(items, 0)
    return STRUCTURE_HEADER + "\n".join(out) + ("\n" if out else "")


# ---------------------------------------------------------------- NFC / NFD copies
#
# The VPS has duplicate notes: the same name with accents stored in two ways (NFC and NFD). To Linux they're two files;
# to `ob sync`, a single note. `ob sync` reads and writes only one of the two (the «live» one); the other is a leftover
# that never reaches Obsidian. The live one is the one matching what `ob sync` has recorded in its state.db
# (modification time and size). Faena reads the live one and, on write, writes the same text to all copies, so it
# doesn't matter which one `ob sync` follows.


# ---------------------------------------------------------------- daily notes: blocks

DATE_NAME_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
LATEST_DAILY = "@ultima-diaria"   # special path in POST /tasks
HEADING_RE = re.compile(r"^(#{1,6})\s+(.*?)\s*#*\s*$")


def split_blocks(lines: list[str]) -> list[tuple[int, int]]:
    """Blocks of a note: chunks separated by blank lines, without the tasks (each task, with
    its notes and subtasks, already shows up in Faena as a task) and without the frontmatter. A code
    block (```) isn't split even if it has blank lines. Returns [start, end) ranges."""
    out: list[tuple[int, int]] = []
    i, n = 0, len(lines)
    if n and lines[0].strip() == "---":
        j = 1
        while j < n and lines[j].strip() != "---":
            j += 1
        i = j + 1 if j < n else 0
    start = None
    fence = False
    while i < n:
        l = lines[i]
        if not fence and TASK_RE.match(l):
            if start is not None:
                out.append((start, i))
                start = None
            i = block_end(lines, i)
            continue
        if l.lstrip().startswith("```"):
            fence = not fence
        if not l.strip() and not fence:
            if start is not None:
                out.append((start, i))
                start = None
        elif start is None:
            start = i
        i += 1
    if start is not None:
        out.append((start, n))
    return out


SOMEDAY_TAG = os.environ.get("FAENA_SOMEDAY_TAG", "someday")


def default_start(line: str, today: str) -> str:
    """Every new task starts today (🛫), unless it already has a start or scheduled date,
    or goes to Someday (#someday)."""
    if "🛫" in line or "⏳" in line or re.search(rf"(?:^|\s)#{re.escape(SOMEDAY_TAG)}\b", line):
        return line
    return set_date(line, "start", today)


POSTED_RE = re.compile(r"^\s*(?:- )?—.*·\s*publicado (?:el|hacia el)\s+(\d{4}-\d{2}-\d{2})|^\s*(?:- )?—.*·\s*(\d{4}-\d{2}-\d{2})\s*$")


def posted_date(rel: str, block: list[str], bookmarks_dir: str) -> dict:
    """Bookmarks: the day the post was published ("— author · 2026-12-19" or "· publicado el …"),
    at exactly 12:00 UTC (only the day is known)."""
    if not rel.startswith(bookmarks_dir + "/"):
        return {}
    for l in reversed(block):
        if m := POSTED_RE.match(l):
            day = m.group(1) or m.group(2)
            return {"added": int(dt.datetime.fromisoformat(day + "T12:00:00+00:00").timestamp()), "posted": True}
    return {}


def block_title(block: list[str]) -> str:
    """First line with text, without "#", bullets or markup."""
    for l in block:
        t = re.sub(r"^\s*(#{1,6}\s+|[-*+]\s+|\d+[.)]\s+|>\s*)", "", l).strip()
        if t:
            return t
    return ""


def find_block(lines: list[str], line_no: int, block: list[str]) -> int:
    """Where the block is now (the same exact lines), as close to `line_no` as possible."""
    n = len(block)
    if not n:
        raise NotFoundError(say("bloque vacío", "the block is empty"))
    cands = [i for i in range(len(lines) - n + 1) if lines[i:i + n] == block]
    if not cands:
        raise NotFoundError(say("no encuentro ese bloque en la nota (¿lo cambiaste en Obsidian?)", "can’t find that block in the note (did you change it in Obsidian?)"))
    return min(cands, key=lambda i: abs(i - (line_no - 1)))


def cut_block(lines: list[str], idx: int, n: int) -> list[str]:
    """Removes the block and one of the surrounding blank lines (so no double gaps are left)."""
    rest = lines[:idx] + lines[idx + n:]
    if idx < len(rest) and not rest[idx].strip() and (idx == 0 or not rest[idx - 1].strip()):
        del rest[idx]
    elif idx > 0 and idx == len(rest) and not rest[idx - 1].strip():
        del rest[idx - 1]
    return rest


def note_file_name(title: str) -> str:
    """Valid Obsidian note name from the block title."""
    t = re.sub(r"\[\[([^\]|]+)(?:\|([^\]]+))?\]\]", lambda m: m.group(2) or m.group(1), title)
    t = re.sub(r'[\\/:*?"<>|#^\[\]]', " ", t)
    t = re.sub(r"\s+", " ", t).strip(" .")
    if len(t) > 80:
        t = t[:80].rsplit(" ", 1)[0].strip(" .")
    return t or say("Nota sin título", "Untitled note")


def insert_at_heading_start(target: list[str], block: list[str], heading: str) -> int | None:
    """Inserts `block` right below the heading (the first one that is named `heading` or starts that way,
    ignoring case), with a blank line before and another after. None if it isn't there."""
    want = heading.strip().casefold()
    found = [(i, m.group(2).strip().casefold()) for i, l in enumerate(target) if (m := HEADING_RE.match(l))]
    h = next((i for i, t in found if t == want), None)
    if h is None:
        h = next((i for i, t in found if t.startswith(want)), None)
    if h is None:
        return None
    at = h + 1
    while at < len(target) and not target[at].strip():
        at += 1
    target[h + 1:at] = [""] + block + [""]   # at the end of the file, that "" leaves the line break
    return h + 2


def insert_lines(target: list[str], block: list[str], where: str, heading: str | None) -> int:
    """Inserts `block` into `target` (at the top, at the bottom or at the end of the `heading` section),
    separated by a blank line. Returns the line (0-based) where it ends up."""
    if where == "start":
        at = 0
        if target and target[0].strip() == "---":
            j = 1
            while j < len(target) and target[j].strip() != "---":
                j += 1
            if j < len(target):
                at = j + 1
        if at < len(target) and target[at].startswith("# "):
            at += 1
        while at < len(target) and not target[at].strip():
            at += 1
        pre = [""] if at > 0 and target[at - 1].strip() else []
        target[at:at] = pre + block + ([""] if at < len(target) else [])
        return at + len(pre)
    if where == "heading":
        want = (heading or "").strip()
        h = next((i for i, l in enumerate(target) if (m := HEADING_RE.match(l)) and m.group(2).strip() == want), None)
        if h is None:
            raise NotFoundError(say(f"no encuentro el encabezado «{want}» en la nota", f"can’t find the heading “{want}” in the note"))
        level = len(HEADING_RE.match(target[h]).group(1))
        end = next((i for i in range(h + 1, len(target))
                    if (m := HEADING_RE.match(target[i])) and len(m.group(1)) <= level), len(target))
        at = end
        while at > h + 1 and not target[at - 1].strip():
            at -= 1
        target[at:at] = [""] + block + ([""] if at < len(target) and target[at].strip() else [])
        return at + 1
    at = len(target)
    while at > 0 and not target[at - 1].strip():
        at -= 1
    del target[at:]
    pre = [""] if at > 0 else []
    target[at:at] = pre + block
    return at + len(pre)


class LineDates:
    """When each line of «Investigación diaria» and of the daily notes first appeared, in
    fechas.json: note → {"seen": last check, "lines": line → [first time, last time it was there]}
    (seconds; a third value 1 = all that's known is "that day or earlier"). The past comes from the Obsidian Sync
    history (fechas_historial.py); from then on, the server checks the notes every minute. Doesn't touch the vault."""

    KEEP = 60 * 86400      # a removed line is remembered for 60 days: if it returns, it keeps its date
    CROSS_MIN = 25         # a line this long keeps its date even if it moves to another note

    def __init__(self, path: Path):
        self.path = path
        self.lock = threading.RLock()
        self._cache: tuple = (None, {})

    @staticmethod
    def key(line: str) -> str:
        """The line without bullet, checkbox, strikethrough or extra spaces."""
        l = re.sub(r"^\s*(?:(?:#{1,6}|[-*+>]|\d+[.)])\s+)*(?:\[.\]\s+)?", "", line)
        l = " ".join(l.replace("~~", "").split()).lower()
        return l if re.search(r"\w", l) else ""

    def load(self) -> dict:
        """The dates. A broken file raises an error, so it doesn't get overwritten."""
        try:
            sig = self.path.stat().st_mtime_ns
        except OSError:
            self._cache = (None, {})
            return {}
        if self._cache[0] != sig:
            try:
                self._cache = (sig, json.loads(self.path.read_text(encoding="utf-8"))["notes"])
            except (OSError, ValueError, KeyError):
                raise ValueError(say(f"{self.path.name} no se puede leer", f"{self.path.name} can’t be read"))
        return self._cache[1]

    def save(self, notes: dict) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        tmp = self.path.with_suffix(".tmp")
        tmp.write_text(json.dumps({"notes": notes}, ensure_ascii=False), encoding="utf-8")
        tmp.replace(self.path)
        self._cache = (self.path.stat().st_mtime_ns, notes)

    @classmethod
    def apply(cls, notes: dict, rel: str, text: str, at: int) -> None:
        """Records a version of the note (versions go from oldest to newest)."""
        n = notes.setdefault(rel, {"seen": at, "lines": {}})
        rows, before = n["lines"], n["seen"]
        keys = list(dict.fromkeys(k for l in text.splitlines() if (k := cls.key(l))))
        new = [k for k in keys if k not in rows]
        # Lines from the previous version that are gone: a new one resembling them is the same one, corrected.
        now = set(keys)
        gone = [k for k, v in rows.items() if v[1] == before and k not in now] if new else []
        for k in new:
            old = cls.same(k, gone)
            rows[k] = [at, at]
            if old is not None:
                gone.remove(old)
                rows[k] = list(rows[old])
            elif len(k) >= cls.CROSS_MIN and not DATE_NAME_RE.match(Path(rel).stem):   # daily notes repeat the template
                rows[k] = list(min([rows[k]] + [o["lines"][k] for r, o in notes.items() if r != rel and k in o["lines"]]))
        for k in keys:
            rows[k][1] = at
        n["seen"] = at

    @staticmethod
    def same(k: str, gone: list[str]) -> str | None:
        best, score = None, 0.6
        for g in gone:
            if len(g) >= 8 and k.startswith(g):
                return g
            m = difflib.SequenceMatcher(None, g, k, autojunk=False)
            if m.real_quick_ratio() > score and m.quick_ratio() > score and (r := m.ratio()) > score:
                best, score = g, r
        return best

    @classmethod
    def prune(cls, n: dict) -> None:
        n["lines"] = {k: v for k, v in n["lines"].items() if v[1] >= n["seen"] - cls.KEEP}

    def watch(self, files: dict[str, Path]) -> None:
        """Checks whether those notes have changed since last time and records their new lines."""
        with self.lock:
            notes, changed = None, False
            for rel, p in files.items():
                try:
                    at = int(p.stat().st_mtime)
                    if notes is None:
                        notes = copy.deepcopy(self.load())
                    if rel in notes and at <= notes[rel]["seen"]:
                        continue
                    text = p.read_text(encoding="utf-8", errors="replace")
                except OSError:
                    continue
                self.apply(notes, rel, text, at)
                self.prune(notes[rel])
                changed = True
            if changed:
                self.save(notes)

    def of(self, notes: dict, rel: str, block: list[str]) -> dict:
        """`added`: when the block's first line appeared; `addedBefore`: it was written
        that day or earlier; `grown`: when something was last added to it, if on another day."""
        n = notes.get(rel)
        rows = [n["lines"][k] for l in block if (k := self.key(l)) and k in n["lines"]] if n else []
        if not rows or self.key(next((l for l in block if self.key(l)), "")) not in n["lines"]:
            return {}
        added = rows[0][0]
        out: dict = {"added": added}
        if len(rows[0]) > 2:
            out["addedBefore"] = True
        last = max(r[0] for r in rows)
        if last - added >= 86400:
            out["grown"] = last
        return out


class TaskStoreFile:
    """Task data that doesn't go in the note (EL, classes): a JSON file in the data folder, id → row.
    A task is recognized by its id; if that changed, by note and text; if it moved to another note, by the text
    (only if it's long and not repeated)."""

    TEXT_MIN = 25

    def __init__(self, path: Path):
        self.path = path
        self.lock = threading.RLock()
        self._cache: tuple = (None, {}, {}, {})

    @staticmethod
    def text(t: Task) -> str:
        return " ".join(EL_RE.sub("", t.text).split()).lower()

    def _load(self) -> dict:
        """The rows. A broken file raises an error instead of counting as empty: the next write would overwrite it."""
        try:
            sig = self.path.stat().st_mtime_ns
        except OSError:
            self._cache = (None, {}, {}, {})
            return {}
        if self._cache[0] != sig:
            try:
                items = json.loads(self.path.read_text(encoding="utf-8"))["items"]
            except (OSError, ValueError, KeyError):
                raise ValueError(say(f"{self.path.name} no se puede leer", f"{self.path.name} can’t be read"))
            by_text: dict[str, str | None] = {}
            for k, v in items.items():
                by_text[v["text"]] = None if v["text"] in by_text else k
            self._cache = (sig, items, {(v["note"], v["text"]): k for k, v in items.items()}, by_text)
        return self._cache[1]

    def _save(self, items: dict) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        tmp = self.path.with_suffix(".tmp")
        tmp.write_text(json.dumps({"items": items}, ensure_ascii=False, indent=1), encoding="utf-8")
        tmp.replace(self.path)
        self._cache = (None, {}, {}, {})

    def get(self, t: Task) -> dict | None:
        with self.lock:
            try:
                items = self._load()
            except ValueError:
                return None
            if not items or t.id in items:
                return items.get(t.id)
            text = self.text(t)
            k = self._cache[2].get((t.note, text)) or (self._cache[3].get(text) if len(text) >= self.TEXT_MIN else None)
            return items[k] if k else None

    def put(self, rows: list[tuple[Task, dict]], by: str) -> None:
        with self.lock:
            items = dict(self._load())
            at = dt.datetime.now().isoformat(timespec="seconds")
            for t, v in rows:
                items[t.id] = {**v, "note": t.note, "text": self.text(t), "by": by, "at": at}
            if rows:
                self._save(items)

    def carry(self, old_id: str, t: Task) -> None:
        with self.lock:
            try:
                items = dict(self._load())
            except ValueError:
                return   # the task was already changed correctly: a broken file is no reason to return an error
            if old_id == t.id or old_id not in items or t.id in items:
                return
            items[t.id] = {**items.pop(old_id), "note": t.note, "text": self.text(t)}
            self._save(items)


class AddedDates:
    """When each task was written, in creadas.json, even if its line has no ➕: id → {note, text, at, src}.
    `src`: "time" = exact; "day" = only the day is known (at 12:00 UTC); "note" = not known: it is the date of its note
    and the task may be later. The first run dates what already existed; from then on, each new task gets its time.
    Doesn't touch the vault."""

    KEEP = 60          # days a task that disappears is remembered: if it returns, it keeps its date
    TEXT_MIN = 25      # a text this long keeps its date even if it moves to another note

    def __init__(self, path: Path):
        self.path = path
        self.lock = threading.RLock()
        self._cache: tuple = (None, {}, set())

    def _load(self) -> tuple[dict, set]:
        """Rows and known notes. A broken file raises an error, so that it isn't overwritten."""
        try:
            sig = self.path.stat().st_mtime_ns
        except OSError:
            return {}, set()
        if self._cache[0] != sig:
            try:
                d = json.loads(self.path.read_text(encoding="utf-8"))
                self._cache = (sig, d["items"], set(d["notes"]))
            except (OSError, ValueError, KeyError, TypeError):
                raise ValueError(say(f"{self.path.name} no se puede leer", f"{self.path.name} can’t be read"))
        return self._cache[1], self._cache[2]

    def _save(self, rows: dict, notes: set) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        tmp = self.path.with_suffix(".tmp")
        tmp.write_text(json.dumps({"items": rows, "notes": sorted(notes)}, ensure_ascii=False), encoding="utf-8")
        tmp.replace(self.path)
        self._cache = (self.path.stat().st_mtime_ns, rows, notes)

    @staticmethod
    def noon(day: str) -> int:
        return int(dt.datetime.fromisoformat(day + "T12:00:00+00:00").timestamp())

    @staticmethod
    def day_of(at: int) -> str:
        return dt.date.fromtimestamp(at).isoformat()

    def update(self, tasks: list[Task], files: dict[str, float], today: str, lines: dict | None = None) -> None:
        """Dates the new tasks. `files`: note → last change; `lines`: dates of the lines already known (`LineDates`)."""
        with self.lock:
            first = not self.path.exists()
            rows, known = self._load()
            rows, now = dict(rows), int(time.time())
            present = {t.id for t in tasks}
            new = [t for t in tasks if t.status in OPEN_STATUSES and t.id not in rows]
            changed = first or bool(new) or not known.issuperset(files)
            just: set[str] = set()      # those that disappear right now
            for k in [k for k, r in rows.items() if (k in present) == ("gone" in r)]:
                changed = True
                r = rows[k] = dict(rows[k])
                if r.pop("gone", None) is None:
                    r["gone"] = today
                    just.add(k)
            if not changed:
                return
            lost = {k: r for k, r in rows.items() if "gone" in r}
            for t in new:
                text = TaskStoreFile.text(t)
                old = self._same(t.note, text, lost, just)
                if old:
                    row = {k: v for k, v in rows.pop(old).items() if k != "gone"}
                    lost.pop(old)
                else:
                    row = self._date(t, first, known, files, today, now, lines or {})
                rows[t.id] = {**row, "note": t.note, "text": text}
            limit = (dt.date.fromisoformat(today) - dt.timedelta(days=self.KEEP)).isoformat()
            self._save({k: r for k, r in rows.items() if r.get("gone", today) >= limit}, known | set(files))

    @classmethod
    def _same(cls, note: str, text: str, lost: dict, just: set) -> str | None:
        """The task that disappeared and is now this one: moved to another note or with its text corrected (only if it
        disappeared in this same change: days later, a similar text is another task)."""
        here = {r["text"]: k for k, r in lost.items() if r["note"] == note}
        if text in here:
            return here[text]
        if len(text) >= cls.TEXT_MIN and (k := next((k for k, r in lost.items() if r["text"] == text), None)):
            return k
        near = [x for x, k in here.items() if k in just]
        best = LineDates.same(text, near) if near else None
        return here[best] if best is not None else None

    def _date(self, t: Task, first: bool, known: set, files: dict, today: str, now: int, lines: dict) -> dict:
        if first:
            v = ((lines.get(t.path) or {}).get("lines") or {}).get(LineDates.key(t.raw))
            if v:
                src = "note" if len(v) > 2 else "day" if v[0] % 86400 == 43200 else "time"
                return {"at": v[0], "src": src}
        elif t.path in known or t.note_created in (None, today):
            changed = int(files.get(t.path, now))      # the save that brought the task
            return {"at": changed if now - 7 * 86400 < changed <= now else now, "src": "time"}
        # A note never seen before with an old date (renamed, restored…): its tasks are not from now.
        return {"at": self.noon(t.note_created or today), "src": "note"}

    def carry(self, old_id: str, t: Task) -> None:
        with self.lock:
            try:
                rows, notes = self._load()
            except ValueError:
                return
            if old_id != t.id and old_id in rows and t.id not in rows:
                rows = dict(rows)
                rows[t.id] = {**rows.pop(old_id), "note": t.note, "text": TaskStoreFile.text(t)}
                self._save(rows, notes)

    def of(self, t: Task) -> tuple[int | None, str | None]:
        """The date in the note (➕) always wins; the time is added if it was that day."""
        with self.lock:
            try:
                r = self._load()[0].get(t.id)
            except ValueError:
                r = None
        if t.created:
            try:
                if r and r["src"] == "time" and self.day_of(r["at"]) == t.created:
                    return r["at"], "time"
                return self.noon(t.created), "day"
            except ValueError:      # an impossible date, such as 2026-02-31
                pass
        if r:
            return r["at"], r["src"]
        return (self.noon(t.note_created), "note") if t.note_created else (None, None)


class SyncState:
    def __init__(self, path: Path | None):
        self.path = path
        self.stamp = None
        self.files: dict[str, tuple[int, int]] = {}
        self.ctimes: dict[str, int] = {}   # NFC path → creation in Obsidian (ms), from server_files
        self.server: set[str] = set()      # NFC paths of the notes Obsidian Sync has (non-deleted server_files)

    @staticmethod
    def find() -> Path | None:
        env = os.environ.get("FAENA_SYNC_DB")
        if env:
            return Path(env)
        found = sorted((Path.home() / ".config/obsidian-headless/sync").glob("*/state.db"))
        return found[0] if found else None

    def get(self, rel_nfc: str) -> tuple[int, int] | None:
        self._load()
        return self.files.get(rel_nfc)

    def orphan(self, rel_nfc: str, paths: list[Path], grace: float = 600) -> bool:
        """A file Obsidian no longer has: it's neither in Obsidian Sync nor recent. This happens when a note
        is moved, renamed or deleted on the Mac and an old copy stays on the VPS (the NFC/NFD twin)
        that `ob sync` doesn't track. It isn't shown (opening it would fail) but it isn't deleted either. Files
        newer than `grace` seconds are shown: `ob sync` hasn't uploaded them yet.
        `server_files` (what Obsidian Sync has) is authoritative. `local_files` keeps the rows of notes
        already deleted, so it's only used if there's no `server_files`."""
        self._load()
        known = self.server or self.files
        if not known or rel_nfc in known:
            return False
        try:
            return all(time.time() - p.stat().st_mtime > grace for p in paths)
        except OSError:
            return False

    def ctime(self, rel_nfc: str) -> int | None:
        """When the note was created in Obsidian (ms). Comes from `server_files` (what Obsidian
        Sync stores): on the VPS the files were created at sync time, so their date is useless."""
        self._load()
        return self.ctimes.get(rel_nfc)

    def _load(self) -> None:
        if not self.path or not self.path.exists():
            return
        wal = self.path.with_name(self.path.name + "-wal")
        stamp = (self.path.stat().st_mtime, wal.stat().st_mtime if wal.exists() else 0)
        if stamp != self.stamp:
            try:
                import sqlite3
                c = sqlite3.connect(f"file:{self.path}?mode=ro", uri=True, timeout=2)
                files = {}
                for path, data in c.execute("select path, data from local_files"):
                    d = json.loads(data)
                    if not d.get("folder"):
                        files[unicodedata.normalize("NFC", path)] = (int(d.get("mtime", 0)), int(d.get("size", -1)))
                ctimes, server = {}, set()
                try:
                    for path, data in c.execute("select path, data from server_files"):
                        d = json.loads(data)
                        if d.get("folder"):
                            continue
                        nfc = unicodedata.normalize("NFC", path)
                        if not d.get("deleted"):
                            server.add(nfc)
                        if d.get("ctime"):
                            ctimes[nfc] = int(d["ctime"])
                except Exception:  # noqa: BLE001 — sin server_files: sin fecha de creación y manda local_files
                    server = set()
                c.close()
                self.files, self.ctimes, self.server, self.stamp = files, ctimes, server, stamp
            except Exception:  # noqa: BLE001 — si no se puede leer, se usa la copia más reciente
                pass


def pick_live(paths: list[Path], recorded: tuple[int, int] | None) -> Path:
    """The copy `ob sync` tracks; if unknown, the most recently modified one."""
    if len(paths) == 1:
        return paths[0]
    stats = {p: p.stat() for p in paths if p.exists()}
    if recorded:
        match = [p for p, st in stats.items() if round(st.st_mtime * 1000) == recorded[0] and st.st_size == recorded[1]]
        if match:
            return max(match, key=lambda p: stats[p].st_mtime)
    return max(stats, key=lambda p: stats[p].st_mtime) if stats else paths[0]


# ---------------------------------------------------------------- vault

class Vault:
    def __init__(self, root: Path, data_dir: Path, exclude: list[str], daily_dir: str, inbox_file: str,
                 structure_file: str = DEFAULT_STRUCTURE_FILE, bookmarks_dir: str = DEFAULT_BOOKMARKS_DIR,
                 diary_file: str = DEFAULT_DIARY_FILE):
        self.root = root
        self.diary_file = unicodedata.normalize("NFC", diary_file)
        self.diary_done = self.diary_file.removesuffix(".md") + " · procesadas.md"
        self.bookmarks_dir = bookmarks_dir
        self.structure_file = structure_file
        self.data_dir = data_dir
        self.exclude = set(exclude)
        self.daily_dir = daily_dir
        self.inbox_file = inbox_file
        self.cache: dict[str, tuple[float, int, list[Task]]] = {}
        self.twins: dict[str, list[Path]] = {}   # NFC path → actual files (one or several copies)
        self.sync = SyncState(SyncState.find())
        self.lock = threading.RLock()
        (data_dir / "copias").mkdir(parents=True, exist_ok=True)
        self.el = TaskStoreFile(data_dir / "el.json")
        self.classes = TaskStoreFile(data_dir / "clases.json")
        self.dates = LineDates(data_dir / "fechas.json")
        self.covers = TaskStoreFile(data_dir / "caratulas.json")
        self.added = AddedDates(data_dir / "creadas.json")
        self.task_projects = TaskStoreFile(data_dir / "proyectos-tareas.json")
        self.columns = TaskStoreFile(data_dir / "estados.json")

    def today(self) -> str:
        return dt.date.today().isoformat()

    def _walk(self):
        stack = [self.root]
        while stack:
            d = stack.pop()
            try:
                entries = list(os.scandir(d))
            except OSError:
                continue
            for e in entries:
                if e.name.startswith("."):
                    continue
                if e.is_dir(follow_symlinks=False):
                    rel = unicodedata.normalize("NFC", os.path.relpath(e.path, self.root))
                    name = unicodedata.normalize("NFC", e.name)
                    if rel not in self.exclude and name not in self.exclude:
                        stack.append(Path(e.path))
                elif e.name.endswith(".md"):
                    yield e

    def scan(self) -> list[Task]:
        with self.lock:
            twins: dict[str, list[Path]] = {}
            for e in self._walk():
                rel = unicodedata.normalize("NFC", os.path.relpath(e.path, self.root))
                twins.setdefault(rel, []).append(Path(e.path))
            self.twins = twins
            fresh: dict[str, tuple[float, int, list[Task]]] = {}
            for rel, paths in twins.items():
                if self.sync.orphan(rel, paths):
                    continue
                live = pick_live(paths, self.sync.get(rel) if len(paths) > 1 else None)
                try:
                    st = live.stat()
                except OSError:
                    continue
                cached = self.cache.get(rel)
                if cached and cached[0] == st.st_mtime and cached[1] == st.st_size:
                    fresh[rel] = cached
                    continue
                try:
                    content = live.read_text(encoding="utf-8", errors="replace")
                except OSError:
                    continue
                fresh[rel] = (st.st_mtime, st.st_size, parse_file(rel, content))
            self.cache = fresh
            for rel, (_, _, ts) in fresh.items():
                created = self.note_created(rel)
                for t in ts:
                    t.note_created = created
            return [t for _, _, ts in fresh.values() for t in ts]

    def track(self) -> list[Task]:
        """The tasks, after recording when the new ones were written."""
        with self.lock:
            tasks = self.scan()
            files = {rel: c[0] for rel, c in self.cache.items()}
            try:
                self.added.update(tasks, files, self.today(), None if self.added.path.exists() else self.dates.load())
            except (ValueError, OSError) as e:      # a problem with the dates must not leave the app without tasks
                print(f"added: {e}", flush=True)
            return tasks

    def note_created(self, rel: str) -> str | None:
        """Note creation date: the one from Obsidian Sync; failing that, the date in the name
        (daily notes «2026-10-22.md»); failing that too, the file's creation date."""
        ms = self.sync.ctime(rel)
        if ms:
            return dt.datetime.fromtimestamp(ms / 1000).date().isoformat()
        m = re.search(r"(\d{4}-\d{2}-\d{2})", Path(rel).stem)
        if m:
            return m.group(1)
        paths = self.twins.get(rel)
        if paths:
            try:
                st = paths[0].stat()
                return dt.date.fromtimestamp(getattr(st, "st_birthtime", st.st_mtime)).isoformat()
            except OSError:
                return None
        return None

    def safe_path(self, rel: str) -> Path:
        """The note's real file: the live copy if there are several; if it doesn't exist, the NFC path."""
        rel = unicodedata.normalize("NFC", rel)
        p = (self.root / rel).resolve()
        if self.root.resolve() not in p.parents or p.suffix != ".md":
            raise PermissionError(say("ruta fuera del vault", "the path is outside the vault"))
        if any(part.startswith(".") for part in Path(rel).parts):
            raise PermissionError(say("ruta oculta", "the path is hidden"))
        if rel not in self.twins:
            self.scan()
        paths = self.twins.get(rel)
        if not paths:
            return self.root / rel
        return pick_live(paths, self.sync.get(rel) if len(paths) > 1 else None)

    def _backup(self, rel: str, p: Path) -> None:
        stamp = dt.datetime.now().strftime("%Y-%m-%d/%H%M%S-%f")
        dest = self.data_dir / "copias" / stamp / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(p, dest)

    def _log(self, entry: dict) -> None:
        entry["at"] = dt.datetime.now().isoformat(timespec="seconds")
        with open(self.data_dir / "registro.jsonl", "a", encoding="utf-8") as f:
            f.write(json.dumps(entry, ensure_ascii=False) + "\n")

    def _write(self, p: Path, text: str, mtime_before: float) -> None:
        if p.exists() and p.stat().st_mtime != mtime_before:
            raise ConflictError(say("la nota cambió mientras se editaba; vuelve a intentarlo", "the note changed while it was being edited; try again"))
        rel = unicodedata.normalize("NFC", os.path.relpath(p, self.root))
        targets = [p] + [q for q in self.twins.get(rel, []) if q != p]
        for q in targets:  # the live one first; then the other copies with the same text
            tmp = q.with_name("." + q.name + ".faena-tmp")  # Obsidian ignores dot files
            tmp.write_text(text, encoding="utf-8")
            if q.exists():
                shutil.copymode(q, tmp)
            os.replace(tmp, q)

    def update(self, rel: str, line_no: int, original: str, changes: dict) -> Task:
        p = self.safe_path(rel)
        with self.lock:
            st = p.stat()
            content = p.read_text(encoding="utf-8")
            newline = "\r\n" if "\r\n" in content else "\n"
            trailing = content.endswith(("\n", "\r\n"))
            lines = content.splitlines()
            want_done = changes.get("status") in OPEN_STATUSES
            idx, already = resolve_line(lines, line_no, original, want_done)
            if idx is None:
                raise NotFoundError(say("no encuentro la tarea en la nota (¿la editaste en Obsidian?)", "can’t find the task in the note (did you edit it in Obsidian?)"))
            current = lines[idx]
            nxt = None
            completing = "status" in changes and changes["status"] in DONE_STATUSES and not already
            if completing and RECURRENCE_RE.search(current):
                nxt = next_occurrence(current, self.today())
                if nxt is None:
                    raise UnprocessableError(say("tarea recurrente con una regla que Faena no sabe repetir: complétala en Obsidian", "this task repeats with a rule that Faena can’t follow: complete it in Obsidian"))
            line_changes = {k: v for k, v in changes.items() if k not in ("notes", "uid")}
            new = current if already and set(line_changes) <= {"status"} else apply_changes(current, line_changes, self.today())
            # Its short code (🆔) is given when someone asks for it, or when the task is linked to a session.
            linked = set(SESSION_LINK_RE.findall(new)) - set(SESSION_LINK_RE.findall(current))
            if (changes.get("uid") is True or linked) and not uid_of(new):
                tasks = self.scan()
                new = set_uid(new, fresh_uid({u for t in tasks for u in [t.uid, *t.depends_on] if u}))
            old_lines = list(lines)
            lines[idx] = new
            if "notes" in changes:
                a, b = note_range(lines, idx)
                ind = re.match(r"^\s*", new).group(0) + "    "
                text = str(changes["notes"] or "")
                lines[a:b] = [ind + l.rstrip() for l in text.splitlines() if l.strip()]
            if nxt:
                lines.insert(idx, nxt)  # like the Tasks plugin: the new one goes above the completed one
                idx += 1
            if lines != old_lines:
                self._backup(rel, p)
                self._write(p, newline.join(lines) + (newline if trailing else ""), st.st_mtime)
                self._log({"op": "update", "path": rel, "line": idx + 1, "old": current, "new": new, "next": nxt})
        tasks = parse_file(rel, newline.join(lines))
        return next(t for t in tasks if t.line == idx + 1)

    def plan(self, items: list[dict]) -> list[Task]:
        """What goes before what, and dates. Each item is a task (`path`, `line`, `raw`) with `add` (tasks it will wait
        for, given the same way), `remove` (🆔 it no longer waits for) and, if they change, `start` and `due`.
        Everything is checked before the first line is written; the tasks waited for get a 🆔 if they had none."""
        with self.lock:
            tasks = self.scan()
            by_place = {(t.path, t.line): t for t in tasks}
            by_raw: dict[tuple[str, str], list[Task]] = {}
            for t in tasks:
                by_raw.setdefault((t.path, t.raw.strip()), []).append(t)

            def find(ref: dict) -> Task:
                rel, raw = unicodedata.normalize("NFC", ref["path"]), ref["raw"].strip()
                t = by_place.get((rel, int(ref["line"])))
                if t and t.raw.strip() == raw:
                    return t
                same = by_raw.get((rel, raw), [])
                if len(same) != 1:
                    raise NotFoundError(say("una tarea del plan cambió en la nota; vuelve a cargar", "a task of the plan changed in its note; load again"))
                return same[0]

            used = {u for t in tasks for u in [t.uid, *t.depends_on] if u}
            new_uid: dict[tuple[str, int], str] = {}
            waits: dict[tuple[str, int], list[str]] = {}
            dates: dict[tuple[str, int], dict] = {}

            def uid(t: Task) -> str:
                key = (t.path, t.line)
                if t.uid or key in new_uid:
                    return t.uid or new_uid[key]
                new_uid[key] = fresh_uid(used)
                return new_uid[key]

            for it in items:
                t = find(it)
                key = (t.path, t.line)
                gone = set(it.get("remove") or [])
                now = [u for u in waits.get(key, t.depends_on) if u not in gone]
                for ref in it.get("add") or []:
                    before = find(ref)
                    if (before.path, before.line) == key:
                        raise ValueError(say("una tarea no puede esperar a sí misma", "a task can’t wait for itself"))
                    if uid(before) not in now:
                        now.append(uid(before))
                if now != t.depends_on or key in waits:
                    waits[key] = now
                for name in ("start", "due"):
                    if name in it:
                        set_date("- [ ] x", name, it[name])   # says no to a wrong date before anything is written
                        dates.setdefault(key, {})[name] = it[name]

            graph: dict[str, list[str]] = {}
            for t in tasks:
                key = (t.path, t.line)
                name = t.uid or new_uid.get(key)
                if name and t.status in OPEN_STATUSES:
                    graph.setdefault(name, []).extend(waits.get(key, t.depends_on))
            names = [by_place[key].uid or new_uid.get(key) for key in waits]   # an old loop elsewhere is not our business
            if any(n and waits_for_itself(n, graph) for n in names):
                raise ValueError(say("así una tarea acabaría esperando a sí misma", "that way a task would end up waiting for itself"))

            changed: dict[str, dict[int, str]] = {}
            for key in {*new_uid, *waits, *dates}:
                line = by_place[key].raw
                if key in new_uid:
                    line = set_uid(line, new_uid[key])
                if key in waits:
                    line = set_depends(line, waits[key])
                for name, value in dates.get(key, {}).items():
                    line = set_date(line, name, value)
                if line != by_place[key].raw:
                    changed.setdefault(key[0], {})[key[1]] = line
            ready = []
            for rel, new_lines in changed.items():
                p = self.safe_path(rel)
                before = p.stat().st_mtime
                content = p.read_text(encoding="utf-8")
                newline = "\r\n" if "\r\n" in content else "\n"
                lines = content.splitlines()
                for n, line in new_lines.items():
                    if n > len(lines) or lines[n - 1] != by_place[(rel, n)].raw:
                        raise ConflictError(say("la nota cambió mientras se editaba; vuelve a intentarlo", "the note changed while it was being edited; try again"))
                    lines[n - 1] = line
                ready.append((rel, p, newline.join(lines) + (newline if content.endswith("\n") else ""), before, new_lines))
            for rel, p, text, before, new_lines in ready:
                self._backup(rel, p)
                self._write(p, text, before)
                for n, line in new_lines.items():
                    self._log({"op": "plan", "path": rel, "line": n, "old": by_place[(rel, n)].raw, "new": line})
            touched = {(rel, n) for rel, ls in changed.items() for n in ls}
            return [t for t in self.scan() if (t.path, t.line) in touched]

    def move(self, rel: str, line_no: int, original: str, dest: str, before: dict | None) -> Task:
        """Moves the task (with its notes and subtasks) to another note or elsewhere in the same one.
        With `before`, places it right above that task; without it, at the end of the note."""
        src_p, dest_p = self.safe_path(rel), self.safe_path(dest)
        with self.lock:
            st = src_p.stat()
            content = src_p.read_text(encoding="utf-8")
            nl = "\r\n" if "\r\n" in content else "\n"
            lines = content.splitlines()
            idx, _ = resolve_line(lines, line_no, original, False)
            if idx is None:
                raise NotFoundError(say("no encuentro la tarea en la nota (¿la editaste en Obsidian?)", "can’t find the task in the note (did you edit it in Obsidian?)"))
            end = block_end(lines, idx)
            block = lines[idx:end]
            base_indent = re.match(r"^\s*", block[0]).group(0)
            rest = lines[:idx] + lines[end:]
            same = unicodedata.normalize("NFC", dest) == unicodedata.normalize("NFC", rel)
            if same:
                target_lines, dmtime, dtrailing = rest, st.st_mtime, content.endswith(("\n", "\r\n"))
            elif dest_p.exists():
                dst = dest_p.stat()
                dcontent = dest_p.read_text(encoding="utf-8")
                target_lines, dmtime, dtrailing = dcontent.splitlines(), dst.st_mtime, True
            else:
                target_lines, dmtime, dtrailing = [], 0, True
            at = len(target_lines)
            new_indent = ""
            if before:
                bidx, _ = resolve_line(target_lines, int(before.get("line", 0)), before.get("raw", ""), False)
                if bidx is not None:
                    at = bidx
                    new_indent = re.match(r"^\s*", target_lines[bidx]).group(0)
            else:
                while at > 0 and not target_lines[at - 1].strip():
                    at -= 1
            moved = [new_indent + l[len(base_indent):] if l.startswith(base_indent) else l for l in block]
            target_lines[at:at] = moved
            if same:
                self._backup(rel, src_p)
                self._write(src_p, nl.join(target_lines) + (nl if dtrailing else ""), st.st_mtime)
            else:
                self._backup(rel, src_p)
                if dest_p.exists():
                    self._backup(dest, dest_p)
                else:
                    dest_p.parent.mkdir(parents=True, exist_ok=True)
                self._write(dest_p, "\n".join(target_lines) + "\n", dmtime)
                self._write(src_p, nl.join(rest) + (nl if content.endswith(("\n", "\r\n")) else ""), st.st_mtime)
            self._log({"op": "move", "path": rel, "dest": dest, "lines": block})
        tasks = parse_file(dest, "\n".join(target_lines))
        return next(t for t in tasks if t.line == at + 1)

    # ------------------------------------------------ delete and trash

    @property
    def trash_file(self) -> Path:
        return self.data_dir / "papelera.jsonl"

    def delete(self, rel: str, line_no: int, original: str, subtasks: bool = False) -> dict:
        """Removes from the note the task line and its indented notes (and its subtasks, if
        `subtasks`). What's removed goes to the server's trash (not to the vault) so it can be restored.
        Only deletes if it finds the exact line: if it changed in Obsidian, returns 409 and the app reloads."""
        p = self.safe_path(rel)
        with self.lock:
            st = p.stat()
            content = p.read_text(encoding="utf-8")
            nl = "\r\n" if "\r\n" in content else "\n"
            trailing = content.endswith(("\n", "\r\n"))
            lines = content.splitlines()
            expected = original.strip()
            exact = [i for i, l in enumerate(lines) if l.strip() == expected and TASK_RE.match(l)]
            if not exact:
                raise NotFoundError(say("no encuentro la tarea en la nota (¿la editaste en Obsidian?)", "can’t find the task in the note (did you edit it in Obsidian?)"))
            idx = min(exact, key=lambda i: abs(i - (line_no - 1)))
            end = block_end(lines, idx)
            block = lines[idx:end]
            n_sub = sum(1 for l in block[1:] if TASK_RE.match(l))
            if n_sub and not subtasks:
                raise SubtasksError(say(f"la tarea tiene {n_sub} subtareas: confirma que las borras también", f"the task has {n_sub} subtasks: confirm that you want to delete them too"))
            rest = lines[:idx] + lines[end:]
            self._backup(rel, p)
            self._write(p, nl.join(rest) + (nl if trailing and rest else ""), st.st_mtime)
            at = dt.datetime.now().isoformat(timespec="seconds")
            entry = {
                "id": hashlib.sha1(f"{at}\n{rel}\n{idx}\n{block}".encode()).hexdigest()[:12],
                "at": at, "path": rel, "line": idx + 1, "lines": block,
                "before": lines[idx - 1] if idx > 0 else None,
                "after": lines[end] if end < len(lines) else None,
            }
            with open(self.trash_file, "a", encoding="utf-8") as f:
                f.write(json.dumps(entry, ensure_ascii=False) + "\n")
            self._log({"op": "delete", "path": rel, "line": idx + 1, "lines": block})
        return entry

    def trash(self, limit: int = 200) -> list[dict]:
        """Items deleted from Faena that haven't been restored yet, most recent first."""
        if not self.trash_file.exists():
            return []
        entries: dict[str, dict] = {}
        for raw in self.trash_file.read_text(encoding="utf-8").splitlines():
            try:
                e = json.loads(raw)
            except json.JSONDecodeError:
                continue
            if e.get("restored"):
                entries.pop(e["restored"], None)
            elif e.get("id"):
                entries[e["id"]] = e
        return sorted(entries.values(), key=lambda e: e["at"], reverse=True)[:limit]

    def restore(self, entry_id: str) -> Task | None:
        """Puts what was deleted back in its note, below the line that was above it (if still there)."""
        entry = next((e for e in self.trash(limit=10_000) if e["id"] == entry_id), None)
        if entry is None:
            raise NotFoundError(say("eso ya no está en la papelera", "that is no longer in the trash"))
        rel, block = entry["path"], entry["lines"]
        p = self.safe_path(rel)
        with self.lock:
            if p.exists():
                st = p.stat()
                content = p.read_text(encoding="utf-8")
                nl = "\r\n" if "\r\n" in content else "\n"
                lines, mtime, trailing = content.splitlines(), st.st_mtime, content.endswith(("\n", "\r\n")) or not content
                self._backup(rel, p)
            else:
                p.parent.mkdir(parents=True, exist_ok=True)
                nl, lines, mtime, trailing = "\n", [], 0, True
            # Position: below the line that was above it; if that line is repeated, where the line that was below it
            # also still follows; if tied, closest to the original line.
            before, after, want = entry.get("before"), entry.get("after"), entry["line"] - 1
            if before is None:
                at = 0
            else:
                cands = [i + 1 for i, l in enumerate(lines) if l == before]
                fits = lambda k: (lines[k] if k < len(lines) else None) == after
                at = min(cands, key=lambda k: (not fits(k), abs(k - want))) if cands else min(want, len(lines))
            lines[at:at] = block
            self._write(p, nl.join(lines) + (nl if trailing else ""), mtime)
            with open(self.trash_file, "a", encoding="utf-8") as f:
                f.write(json.dumps({"restored": entry_id, "at": dt.datetime.now().isoformat(timespec="seconds")}) + "\n")
            self._log({"op": "restore", "path": rel, "line": at + 1, "lines": block})
        tasks = parse_file(rel, nl.join(lines))
        return next((t for t in tasks if t.line == at + 1), None)   # None: it was a text block, not a task

    # ------------------------------------------------ daily notes: blocks

    def daily_notes(self, days: int = 14) -> list[dict]:
        """The last `days` daily notes, each with its blocks (without the tasks)."""
        self.scan()
        names = sorted((rel for rel in self.cache
                        if rel.startswith(self.daily_dir + "/") and rel.count("/") == self.daily_dir.count("/") + 1
                        and DATE_NAME_RE.match(Path(rel).stem)), reverse=True)[:days]
        # A postponed block comes back when due, even if its note is already older than the window: only that block is
        # taken from that note.
        today, only = self.today(), {}
        for bid, e in self._block_state()["snoozed"].items():
            if e["until"] <= today and e["path"] not in names and e["path"].startswith(self.daily_dir + "/"):
                only.setdefault(e["path"], set()).add(bid)
        return self.block_notes(sorted(set(names) | set(only), reverse=True), only)

    def bookmark_notes(self) -> list[dict]:
        """The notes in the bookmarks folder (one per network: X, LinkedIn…), with their blocks."""
        self.scan()
        d = self.bookmarks_dir
        names = sorted(rel for rel in self.cache if rel.startswith(d + "/") and rel.count("/") == d.count("/") + 1)
        return self.block_notes(names)

    def diary_notes(self) -> list[dict]:
        """The «Investigación diaria» note with its blocks, in order (new ones go in at the top). Headings
        and standalone rules aren't blocks; the heading goes in `heading`."""
        self.scan()
        if self.diary_file not in self.cache:
            return []
        notes = self.block_notes([self.diary_file])
        for n in notes:
            lines = self.safe_path(n["path"]).read_text(encoding="utf-8", errors="replace").splitlines()
            heads = [(i + 1, m.group(2).strip()) for i, l in enumerate(lines) if (m := HEADING_RE.match(l))]
            rows = []
            for b in n["blocks"]:
                if all(not l.strip() or HEADING_RE.match(l) or re.fullmatch(r"\s*([-*_]\s*){3,}", l) for l in b["lines"]):
                    continue
                b["heading"] = next((h for i, h in reversed(heads) if i < b["line"]), None)
                rows.append(b)
            n["blocks"] = rows
        return notes

    # Block state (kept outside the vault so the notes stay clean): snoozed blocks and EL scores.

    def _block_state(self) -> dict:
        try:
            d = json.loads((self.data_dir / "bloques.json").read_text(encoding="utf-8"))
        except (OSError, ValueError):
            d = {}
        d.setdefault("snoozed", {})
        d.setdefault("scores", {})
        d.setdefault("classes", {})
        d.setdefault("digests", {})
        return d

    def _save_block_state(self, d: dict) -> None:
        p = self.data_dir / "bloques.json"
        tmp = p.with_suffix(".tmp")
        tmp.write_text(json.dumps(d, ensure_ascii=False), encoding="utf-8")
        tmp.replace(p)

    # Notifications: alerts from the scripts that used to arrive by email. They live outside the
    # vault, in notificaciones.json; only the tasks the user picks go into the vault.

    NOTIF_KEEP_DAYS = 30
    CONTEXT_MAX = 600     # what a proposed task is about
    EXCERPT_MAX = 6000    # the original text around it

    def _notif_state(self) -> dict:
        try:
            d = json.loads((self.data_dir / "notificaciones.json").read_text(encoding="utf-8"))
        except (OSError, ValueError):
            d = {}
        d.setdefault("items", {})
        return d

    def _save_notif_state(self, d: dict) -> None:
        self.data_dir.mkdir(parents=True, exist_ok=True)
        p = self.data_dir / "notificaciones.json"
        tmp = p.with_suffix(".tmp")
        tmp.write_text(json.dumps(d, ensure_ascii=False), encoding="utf-8")
        tmp.replace(p)

    def save_notification(self, n: dict) -> dict:
        """Saves (or updates) a notification. Fields: id, topic, title, date, source, tag,
        dest {path, heading} and items [{t, h, g, s}]. If already reviewed, it doesn't reopen."""
        nid = str(n.get("id") or "").strip()
        topic = str(n.get("topic") or "").strip()
        if not nid or not topic:
            raise ValueError(say("faltan id o topic", "id or topic is missing"))
        items = []
        for i, it in enumerate(n.get("items") or []):
            t = " ".join(str(it.get("t") or "").split())
            if t:
                items.append({"i": i, "t": t[:500], "h": str(it.get("h") or "")[:5],
                              "g": str(it.get("g") or "")[:120], "s": str(it.get("s") or "")[:120],
                              "c": " ".join(str(it.get("c") or "").split())[:self.CONTEXT_MAX]})
        dest = n.get("dest") or {}
        rec = {"id": nid, "topic": topic, "title": str(n.get("title") or topic)[:200],
               "date": str(n.get("date") or self.today())[:10], "source": str(n.get("source") or topic)[:60],
               "tag": str(n.get("tag") or "").lstrip("#")[:60], "items": items,
               "dest": {"path": str(dest.get("path") or self.inbox_file), "heading": str(dest.get("heading") or ""),
                        "where": "start" if dest.get("where") == "start" else ""},
               "received": dt.datetime.now().isoformat(timespec="seconds")}
        with self.lock:
            d = self._notif_state()
            old = d["items"].get(nid)
            if old and old.get("done"):
                return old
            d["items"][nid] = rec
            self._save_notif_state(d)
        self._log({"op": "notification", "id": nid, "topic": topic, "items": len(items)})
        return rec

    def notifications(self) -> list[dict]:
        """Unreviewed notifications, most recent first. Deletes those reviewed more than 30 days ago."""
        limit = (dt.date.fromisoformat(self.today()) - dt.timedelta(days=self.NOTIF_KEEP_DAYS)).isoformat()
        with self.lock:
            d = self._notif_state()
            old = [k for k, v in d["items"].items() if v.get("done") and v["done"].get("at", "")[:10] < limit]
            for k in old:
                del d["items"][k]
                self._context_file(k).unlink(missing_ok=True)
            if old:
                self._save_notif_state(d)
        return sorted((v for v in d["items"].values() if not v.get("done")),
                      key=lambda v: (v["date"], v["received"]), reverse=True)

    # Context of the proposed tasks: a sentence (`c`, in the notification itself) and the original text around it, which
    # is long and only read when a task is opened: one file per notification, in contextos/.

    def _context_file(self, nid: str) -> Path:
        return self.data_dir / "contextos" / (hashlib.sha1(nid.encode()).hexdigest()[:16] + ".json")

    def notification_context(self, nid: str) -> dict:
        """The original text of each proposed task: {i: text}."""
        try:
            return json.loads(self._context_file(nid).read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return {}

    def save_notification_context(self, nid: str, items: dict) -> dict:
        """Adds context to the tasks of a saved notification: i → {c: sentence, x: original text}."""
        with self.lock:
            d = self._notif_state()
            n = d["items"].get(nid)
            if not n or n.get("done"):
                raise NotFoundError(say("no existe esa notificación", "that notice doesn’t exist"))
            texts, saved = self.notification_context(nid), 0
            for it in n["items"]:
                v = items.get(str(it["i"]))
                if not isinstance(v, dict):
                    continue
                saved += 1
                if v.get("c"):
                    it["c"] = " ".join(str(v["c"]).split())[:self.CONTEXT_MAX]
                if v.get("x"):
                    texts[str(it["i"])] = str(v["x"])[:self.EXCERPT_MAX]
            p = self._context_file(nid)
            p.parent.mkdir(parents=True, exist_ok=True)
            tmp = p.with_suffix(".tmp")
            tmp.write_text(json.dumps(texts, ensure_ascii=False), encoding="utf-8")
            tmp.replace(p)
            self._save_notif_state(d)
        self._log({"op": "notification-context", "id": nid, "saved": saved})
        return {"saved": saved}

    def group_notification(self, nid: str, subs: dict) -> dict:
        """Assigns a subgroup (`s`) to proposed tasks that lack one: {i: subgroup}. Within each group,
        tasks in the same subgroup are kept together."""
        with self.lock:
            d = self._notif_state()
            n = d["items"].get(nid)
            if not n or n.get("done"):
                raise NotFoundError(say("no existe esa notificación", "that notice doesn’t exist"))
            for it in n["items"]:
                if not it["s"] and subs.get(str(it["i"])):
                    it["s"] = " ".join(str(subs[str(it["i"])]).split())[:120]
            out, done = [], set()
            for k, it in enumerate(n["items"]):
                if k in done:
                    continue
                # The consecutive ones from the same group (a group can show up in two places).
                run = [k]
                while run[-1] + 1 < len(n["items"]) and n["items"][run[-1] + 1]["g"] == it["g"]:
                    run.append(run[-1] + 1)
                order = list(dict.fromkeys(n["items"][j]["s"] for j in run))
                out += sorted((n["items"][j] for j in run), key=lambda x: order.index(x["s"]))
                done.update(run)
            n["items"] = out
            self._save_notif_state(d)
        return n

    def resolve_notification(self, nid: str, tasks: list[str], notes: list[str] | None = None) -> dict:
        """Creates the chosen tasks (in the given order) at the top of the destination section and marks
        the notification as reviewed. With empty `tasks` it just dismisses it. `notes`: one per task, goes below it."""
        with self.lock:
            n = self._notif_state()["items"].get(nid)
        if not n:
            raise NotFoundError(say("no existe esa notificación", "that notice doesn’t exist"))
        if n.get("done"):
            return {"created": [], "done": n["done"]}
        notes = [str(x or "") for x in notes or []] + [""] * len(tasks)
        rows = [(" ".join(str(t).split()), x) for t, x in zip(tasks, notes) if str(t).strip()]
        texts = [t for t, _ in rows]
        fields = {"heading": n["dest"].get("heading"), "where": n["dest"].get("where")}
        created = self.create(texts, fields, n["dest"]["path"], [x for _, x in rows]) if texts else []
        done = {"at": dt.datetime.now().isoformat(timespec="seconds"), "made": len(texts),
                "dropped": max(0, len(n["items"]) - len(texts))}
        with self.lock:
            d = self._notif_state()
            if nid in d["items"]:
                d["items"][nid]["done"] = done
                self._save_notif_state(d)
        self._log({"op": "notification-done", "id": nid, **done})
        return {"created": [task_json(t) for t in created], "done": done}

    # Task summaries: a one-line "what needs doing" shown under titles that are hard to understand. They live outside
    # the vault, in resumenes.json: the note doesn't change. Removing one leaves it in "removed", so it can be restored.

    SUMMARY_MAX = 400

    def _summary_state(self) -> dict:
        try:
            d = json.loads((self.data_dir / "resumenes.json").read_text(encoding="utf-8"))
        except (OSError, ValueError):
            d = {}
        d.setdefault("items", {})
        d.setdefault("removed", {})
        return d

    def _save_summary_state(self, d: dict) -> None:
        self.data_dir.mkdir(parents=True, exist_ok=True)
        p = self.data_dir / "resumenes.json"
        tmp = p.with_suffix(".tmp")
        tmp.write_text(json.dumps(d, ensure_ascii=False, indent=1), encoding="utf-8")
        tmp.replace(p)

    def summaries(self) -> dict:
        """Current summaries: task id → {text, path, match, by, at}."""
        with self.lock:
            return self._summary_state()["items"]

    def save_summary(self, s: dict) -> dict:
        """Sets (or changes) a task's summary. `match` (path + text without EL, lowercased)
        lets the app find it if the task id changes (e.g. when its EL changes)."""
        sid = str(s.get("id") or "").strip()
        text = " ".join(str(s.get("text") or "").split())
        if not sid or not text:
            raise ValueError(say("faltan id o texto", "id or text is missing"))
        if len(text) > self.SUMMARY_MAX:
            raise ValueError(say("resumen demasiado largo", "the summary is too long"))
        rec = {"text": text, "path": str(s.get("path") or ""), "match": str(s.get("match") or ""),
               "by": str(s.get("by") or ""), "at": dt.datetime.now().isoformat(timespec="seconds")}
        with self.lock:
            d = self._summary_state()
            d["items"][sid] = rec
            d["removed"].pop(sid, None)
            self._save_summary_state(d)
        self._log({"op": "summary", "id": sid, "path": rec["path"], "text": text})
        return rec

    def remove_summary(self, sid: str) -> dict:
        """Removes the summary (the task shows only its title again). Can be undone."""
        with self.lock:
            d = self._summary_state()
            rec = d["items"].pop(sid, None)
            if rec is None:
                raise NotFoundError(say("esa tarea no tiene resumen", "that task has no summary"))
            rec["removed_at"] = dt.datetime.now().isoformat(timespec="seconds")
            d["removed"][sid] = rec
            self._save_summary_state(d)
        self._log({"op": "summary-remove", "id": sid})
        return rec

    def restore_summary(self, sid: str) -> dict:
        """Restores a removed summary."""
        with self.lock:
            d = self._summary_state()
            rec = d["removed"].pop(sid, None)
            if rec is None:
                raise NotFoundError(say("no hay un resumen quitado para esa tarea", "that task has no removed summary"))
            rec.pop("removed_at", None)
            d["items"][sid] = rec
            self._save_summary_state(d)
        self._log({"op": "summary-restore", "id": sid})
        return rec

    # Task EL (elimination score, 0-100) stored outside the vault, in el.json. The one in the note title, «(EL=NN%)»,
    # always wins; this covers tasks that don't have it.

    def el_of(self, t: Task) -> tuple[int | None, str | None]:
        if t.status not in OPEN_STATUSES or EL_RE.search(t.text):
            return None, None
        r = self.el.get(t)
        return (r["el"], r["why"] or None) if r else (None, None)

    def save_el(self, scores: dict, by: str = "") -> dict:
        """Saves the EL of several tasks: id → {el, why}. Skips those that no longer exist and those
        that have the EL in the note. Doesn't touch the vault."""
        tasks = {t.id: t for t in self.scan() if t.status in OPEN_STATUSES and not EL_RE.search(t.text)}
        rows = {tid: {"el": max(0, min(100, int(v["el"]))), "why": " ".join(str(v.get("why") or "").split())[:300]}
                for tid, v in scores.items() if tid in tasks}
        self.el.put([(tasks[k], v) for k, v in rows.items()], by)
        self._log({"op": "el", "saved": len(rows), "skipped": len(scores) - len(rows), "by": by})
        return {"saved": len(rows), "skipped": [k for k in scores if k not in rows]}

    # Task classes for the Hoy tabs (topic, effort, urgency, action), in clases.json.

    CLASS_FIELDS = ("topic", "sub", "sub2", "effort", "urgency", "action")

    def class_of(self, t: Task) -> dict | None:
        r = self.classes.get(t) if t.status in OPEN_STATUSES else None
        return {k: r[k] for k in (*self.CLASS_FIELDS, "related") if r.get(k)} if r else None

    def clean_class(self, v: dict) -> dict | None:
        row = {k: " ".join(str(v.get(k) or "").split())[:60] for k in self.CLASS_FIELDS}
        rel = [{"id": str(x["id"]), **({"dup": True} if x.get("dup") else {})}
               for x in (v.get("related") or [])[:5] if isinstance(x, dict) and x.get("id")]
        if rel:
            row["related"] = rel
        return row if any(row.values()) else None

    def save_classes(self, items: dict, by: str = "") -> dict:
        """Saves the classes of several tasks: id → {topic, effort, urgency, action,
        related: [{id, dup}]} (the tasks related to it). Doesn't touch the vault."""
        tasks = {t.id: t for t in self.scan() if t.status in OPEN_STATUSES}
        rows = {tid: row for tid, v in items.items() if tid in tasks and (row := self.clean_class(v))}
        self.classes.put([(tasks[k], v) for k, v in rows.items()], by)
        self._log({"op": "class", "saved": len(rows), "skipped": len(items) - len(rows), "by": by})
        return {"saved": len(rows), "skipped": [k for k in items if k not in rows]}

    def carry(self, old_id: str, t: Task) -> None:
        """Changing a task's text changes its id: what was saved moves to the new one."""
        self.el.carry(old_id, t)
        self.classes.carry(old_id, t)
        self.covers.carry(old_id, t)
        self.added.carry(old_id, t)
        self.task_projects.carry(old_id, t)
        self.columns.carry(old_id, t)

    # Board: the note only knows open, in progress, done and cancelled. The finer column («waiting»…) is kept in
    # estados.json with the status it was chosen for: if the status changes in Obsidian, the column no longer counts.

    def column_of(self, t: Task) -> str | None:
        r = self.columns.get(t)
        return r["column"] if r and r["status"] == t.status.lower() else None

    def save_columns(self, items: dict) -> dict:
        """Task id → {column, status}."""
        tasks = {t.id: t for t in self.scan()}
        rows = [(tasks[k], {"column": str(v["column"])[:40], "status": str(v["status"])[:1].lower()})
                for k, v in items.items() if k in tasks and isinstance(v, dict) and v.get("column") and v.get("status")]
        self.columns.put(rows, "")
        self._log({"op": "task-column", "saved": len(rows), "skipped": len(items) - len(rows)})
        return {"saved": len(rows)}

    # Small documents that every device shares and only the app understands, outside the vault.
    DOCS = {"board": "tablero.json", "day": "plan-dia.json", "review": "repaso.json", "learned": "aprendido.json", "summary": "resumen-dia.json"}

    def doc(self, name: str) -> dict:
        """{data, rev}. `data` is null and `rev` 0 if it was never saved."""
        if name not in self.DOCS:
            raise ValueError(say("no existe ese documento", "there is no such document"))
        p = self.data_dir / self.DOCS[name]
        with self.lock:
            if not p.exists():
                return {"data": None, "rev": 0}
            try:
                d = json.loads(p.read_text(encoding="utf-8"))
                return {"data": d["data"], "rev": int(d["rev"])}
            except (OSError, ValueError, KeyError, TypeError):   # broken: an error, so that nothing overwrites it
                raise ValueError(say(f"{p.name} no se puede leer", f"{p.name} can’t be read"))

    def save_doc(self, name: str, data, rev) -> dict:
        """`rev` is the one the device read: if another has saved since, it's refused and the device reads again."""
        with self.lock:
            now = self.doc(name)["rev"]
            if rev != now:
                raise ConflictError(say("otro aparato lo ha cambiado antes", "another device changed it first"))
            if not isinstance(data, (dict, list)):
                raise ValueError(say("faltan los datos", "the data is missing"))
            p = self.data_dir / self.DOCS[name]
            tmp = p.with_suffix(".tmp")
            tmp.write_text(json.dumps({"rev": now + 1, "data": data}, ensure_ascii=False, indent=1), encoding="utf-8")
            tmp.replace(p)
            return {"rev": now + 1}

    # Projects: a note with several open tasks. The app works them out; here are only what the user decides about them
    # (pinned, hidden, name), in proyectos.json, and the project of each loose task, in proyectos-tareas.json. The vault
    # isn't touched.

    @property
    def projects_path(self) -> Path:
        return self.data_dir / "proyectos.json"

    def projects(self) -> dict:
        """The first time, the projects of the areas and projects note are pinned, with their names."""
        with self.lock:
            if self.projects_path.exists():
                try:
                    d = json.loads(self.projects_path.read_text(encoding="utf-8"))
                    return {"pinned": list(d["pinned"]), "hidden": list(d["hidden"]), "names": dict(d["names"])}
                except (OSError, ValueError, KeyError, TypeError):   # broken: an error, so that nothing overwrites it
                    raise ValueError(say("proyectos.json no se puede leer", "proyectos.json can’t be read"))
        names: dict[str, str] = {}

        def walk(nodes: list[dict], depth: int) -> None:
            for n in nodes:
                if n.get("completed"):
                    continue
                if depth and n.get("path") and n["link"]["type"] == "note":
                    names.setdefault(n["path"], n["name"])
                walk(n["children"], depth + 1)

        walk(self.structure()["items"], 0)
        return {"pinned": list(names), "hidden": [], "names": names}

    def save_project(self, b: dict) -> dict:
        """Changes one project: {path, pinned?, hidden?, name?}. An empty name goes back to the note's."""
        path = unicodedata.normalize("NFC", str(b.get("path") or ""))
        if not path.endswith(".md"):
            raise ValueError(say("falta la nota del proyecto", "the project’s note is missing"))
        with self.lock:
            d = self.projects()
            for key in ("pinned", "hidden"):
                if key in b:
                    d[key] = [p for p in d[key] if p != path] + ([path] if b[key] else [])
            if "name" in b:
                name = " ".join(str(b["name"] or "").split())[:80]
                d["names"].pop(path, None)
                if name:
                    d["names"][path] = name
            tmp = self.projects_path.with_suffix(".tmp")
            tmp.write_text(json.dumps(d, ensure_ascii=False, indent=1), encoding="utf-8")
            tmp.replace(self.projects_path)
        self._log({"op": "project", **{k: b[k] for k in ("path", "pinned", "hidden", "name") if k in b}})
        return d

    def project_of(self, t: Task) -> str | None:
        """Note of the project of a loose task; "" = looked at and none fits; None = not looked at yet."""
        r = self.task_projects.get(t) if t.status in OPEN_STATUSES else None
        return r["project"] if r else None

    def save_task_projects(self, items: dict, by: str = "") -> dict:
        """Task id → note of its project ("" = none)."""
        tasks = {t.id: t for t in self.scan() if t.status in OPEN_STATUSES}
        rows = {k: unicodedata.normalize("NFC", str(v or "")) for k, v in items.items() if k in tasks}
        self.task_projects.put([(tasks[k], {"project": v}) for k, v in rows.items()], by)
        self._log({"op": "task-project", "saved": len(rows), "skipped": len(items) - len(rows), "by": by})
        return {"saved": len(rows), "skipped": [k for k in items if k not in rows]}

    # Task covers: one image per task, in caratulas/ (outside the vault); the table, in caratulas.json. Removing them
    # leaves them in "removed" (no image is deleted).

    @property
    def covers_dir(self) -> Path:
        return self.data_dir / "caratulas"

    def cover_of(self, t: Task) -> str | None:
        r = self.covers.get(t)
        return r["file"] if r and not r.get("removed") else None

    def save_cover(self, tid: str, image: bytes, concept: str, by: str) -> dict:
        """Saves a task's cover image (JPEG). The file name is its hash."""
        if not image.startswith(b"\xff\xd8"):
            raise ValueError(say("la imagen no es JPEG", "the image is not a JPEG"))
        t = next((t for t in self.scan() if t.id == tid), None)
        if t is None:
            raise NotFoundError(say("no existe esa tarea", "that task doesn’t exist"))
        name = hashlib.sha1(image).hexdigest()[:16] + ".jpg"
        self.covers_dir.mkdir(parents=True, exist_ok=True)
        (self.covers_dir / name).write_bytes(image)
        self.covers.put([(t, {"file": name, "concept": " ".join(concept.split())[:600]})], by)
        self._log({"op": "cover", "id": tid, "file": name, "by": by})
        return {"file": name}

    def cover_file(self, name: str) -> Path:
        if not re.fullmatch(r"[0-9a-f]{16}\.jpg", name):
            raise NotFoundError(say("no existe esa carátula", "that cover doesn’t exist"))
        p = self.covers_dir / name
        if not p.exists():
            raise NotFoundError(say("no existe esa carátula", "that cover doesn’t exist"))
        return p

    def remove_covers(self, restore: bool = False) -> dict:
        """Removes (or restores) all cover images. The images stay on disk."""
        with self.covers.lock:
            try:
                items = dict(self.covers._load())
            except ValueError:
                raise ValueError(say("caratulas.json no se puede leer", "caratulas.json can’t be read"))
            for v in items.values():
                if restore:
                    v.pop("removed", None)
                else:
                    v["removed"] = True
            self.covers._save(items)
        self._log({"op": "covers-restore" if restore else "covers-remove", "n": len(items)})
        return {"changed": len(items)}

    def snooze_block(self, b: dict) -> dict:
        """Hides the block until `until` (or undoes that, with op = unsnooze). Doesn't touch the note."""
        with self.lock:
            d = self._block_state()
            if b["op"] == "unsnooze":
                d["snoozed"].pop(b["id"], None)
            else:
                if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", str(b.get("until", ""))):
                    raise ValueError(say("fecha no válida", "invalid date"))
                d["snoozed"][b["id"]] = {"path": b["path"], "until": b["until"], "title": block_title(list(b["lines"]))}
            self._save_block_state(d)
            self._log({"op": "block-" + b["op"], "id": b["id"], "until": b.get("until")})
        return {"op": b["op"]}

    def forget_block(self, bid: str | None) -> None:
        """The block has been processed: drop its snooze, its score and its classes."""
        if not bid:
            return
        with self.lock:
            d = self._block_state()
            if any([d[k].pop(bid, None) is not None for k in ("snoozed", "scores", "classes", "digests")]):
                self._save_block_state(d)

    def carry_block(self, old: str | None, rel: str, line: int) -> None:
        """Rewriting a block changes its id: its score and classes move to the new one."""
        with self.lock:
            notes = self.block_notes([unicodedata.normalize("NFC", rel)])
            new = next((b["id"] for n in notes for b in n["blocks"] if b["line"] == line), None)
            d = self._block_state()
            if not old or not new or old == new:
                return
            for k in ("scores", "classes", "digests"):
                if old in d[k]:
                    d[k][new] = d[k].pop(old)
            self._save_block_state(d)

    def save_block_classes(self, items: dict) -> dict:
        """Block classes: id → {topic, effort, urgency, action, related}. Doesn't touch the vault."""
        rows = {str(k): row for k, v in items.items() if (row := self.clean_class(v))}
        with self.lock:
            d = self._block_state()
            d["classes"].update(rows)
            self._save_block_state(d)
        self._log({"op": "block-class", "saved": len(rows)})
        return {"saved": len(rows)}

    def save_digests(self, items: dict) -> dict:
        """What a block is about (bookmarks): id → {title, text, link}. `link`: what was read to write it, besides the
        block itself. An empty title and text removes it. Doesn't touch the vault."""
        with self.lock:
            d = self._block_state()
            for k, v in items.items():
                row = {"title": " ".join(str(v.get("title") or "").split())[:200], "text": str(v.get("text") or "").strip()[:2000],
                       "link": str(v.get("link") or "")[:500]}
                if row["title"] or row["text"]:
                    d["digests"][str(k)] = row
                else:
                    d["digests"].pop(str(k), None)
            self._save_block_state(d)
        self._log({"op": "block-digest", "saved": len(items)})
        return {"saved": len(items)}

    def watched_notes(self) -> dict[str, Path]:
        """The notes whose lines get dated: «Investigación diaria» and the last 14 daily notes."""
        with self.lock:
            self.scan()
            names = sorted((r for r in self.cache if r.startswith(self.daily_dir + "/") and DATE_NAME_RE.match(Path(r).stem)), reverse=True)[:14]
            return {r: self.safe_path(r) for r in [*reversed(names), self.diary_file] if r in self.cache}

    def save_scores(self, scores: dict) -> int:
        with self.lock:
            d = self._block_state()
            for bid, v in scores.items():
                d["scores"][str(bid)] = {"el": max(0, min(100, int(v["el"]))), "why": str(v.get("why", ""))[:200]}
            self._save_block_state(d)
        return len(scores)

    def snoozed_blocks(self, folder: str) -> list[dict]:
        """The blocks in that folder that are still snoozed, from the soonest to return to the latest."""
        today = self.today()
        rows = [{"id": k, **e} for k, e in self._block_state()["snoozed"].items()
                if e["until"] > today and (e["path"] == folder or e["path"].startswith(folder + "/"))]
        return sorted(rows, key=lambda r: r["until"])

    def block_notes(self, names: list[str], only: dict[str, set[str]] | None = None) -> list[dict]:
        state, today = self._block_state(), self.today()
        try:
            dates = self.dates.load()
        except ValueError:
            dates = {}        # no dates, but the list still comes out
        out = []
        for rel in names:
            p = self.safe_path(rel)
            try:
                lines = p.read_text(encoding="utf-8", errors="replace").splitlines()
            except OSError:
                continue
            blocks = []
            seen: dict[str, int] = {}
            for a, b in split_blocks(lines):
                block = lines[a:b]
                key = "\n".join(block)
                k = seen.get(key, 0)
                seen[key] = k + 1
                # stable id: doesn't depend on the line (doesn't change when other blocks are removed from the note)
                bid = hashlib.sha1(f"{rel}\n{k}\n{key}".encode()).hexdigest()[:12]
                pending = state["snoozed"].get(bid)
                if (pending and pending["until"] > today) or (only and rel in only and bid not in only[rel]):
                    continue
                row = {"id": bid, "path": rel, "line": a + 1, "lines": block, "title": block_title(block)}
                score = state["scores"].get(bid)
                if score:
                    row.update(el=score["el"], elReason=score["why"])
                if bid in state["classes"]:
                    row["cls"] = {k: v for k, v in state["classes"][bid].items() if v}
                if bid in state["digests"]:
                    row["digest"] = {k: v for k, v in state["digests"][bid].items() if v}
                row.update(self.dates.of(dates, rel, block) or posted_date(rel, block, self.bookmarks_dir))
                blocks.append(row)
            if blocks or not (only and rel in only):
                out.append({"path": rel, "date": Path(rel).stem, "blocks": blocks})
        return out

    def read_note(self, rel: str) -> dict:
        """Full text of a note and its mtime (to save later without overwriting changes)."""
        p = self.safe_path(rel)
        if not p.exists():
            return {"path": rel, "text": "", "mtime": 0}
        return {"path": rel, "text": p.read_text(encoding="utf-8", errors="replace"), "mtime": p.stat().st_mtime}

    def save_note(self, rel: str, text: str, mtime) -> dict:
        """Replaces a note's entire text (iPad note editor 2). If the note changed
        since the mtime the client read, ConflictError; before writing, makes a backup."""
        p = self.safe_path(rel)
        with self.lock:
            if p.exists():
                before = p.stat().st_mtime
                if mtime is not None and abs(before - float(mtime)) > 1e-3:
                    raise ConflictError(say("la nota cambió en otro sitio", "the note was changed somewhere else"))
                self._backup(rel, p)
            else:
                before = 0
                p.parent.mkdir(parents=True, exist_ok=True)
            self._write(p, text, before if p.exists() else 0)
            self._log({"op": "save-note", "path": rel, "chars": len(text)})
            return {"path": rel, "mtime": p.stat().st_mtime}

    def append_blocks(self, rel: str, blocks: list[str], where: str = "end") -> int:
        """Appends text blocks to a note (creating it if missing), separated by a blank line.
        Each block is stripped of inner blank lines, so it remains a single block."""
        clean = []
        for b in blocks:
            lines = [l.rstrip() for l in str(b).splitlines() if l.strip()]
            if lines:
                clean.append(lines)
        if not clean:
            return 0
        chunk = []
        for i, lines in enumerate(clean):
            chunk += ([""] if i else []) + lines
        p = self.safe_path(rel)
        with self.lock:
            if p.exists():
                lines, mtime, nl, trailing = self._read(p)
                self._backup(rel, p)
            else:
                lines, mtime, nl, trailing = [], 0, "\n", True
                p.parent.mkdir(parents=True, exist_ok=True)
            insert_lines(lines, chunk, "start" if where == "start" else "end", None)
            self._write(p, nl.join(lines) + nl, mtime)
            self._log({"op": "append", "path": rel, "blocks": len(clean), "where": where})
        return len(clean)

    def headings(self, rel: str) -> list[dict]:
        p = self.safe_path(rel)
        if not p.exists():
            return []
        out = []
        for l in p.read_text(encoding="utf-8", errors="replace").splitlines():
            m = HEADING_RE.match(l)
            if m:
                out.append({"level": len(m.group(1)), "text": m.group(2).strip()})
        return out

    def _read(self, p: Path) -> tuple[list[str], float, str, bool]:
        st = p.stat()
        content = p.read_text(encoding="utf-8")
        nl = "\r\n" if "\r\n" in content else "\n"
        return content.splitlines(), st.st_mtime, nl, content.endswith(("\n", "\r\n")) or not content

    def block_op(self, b: dict) -> dict:
        """Changes a block of a daily note:
        - edit: rewrites it with `text` (empty = delete it);
        - task: turns it into a task in place (the first line is the task; the rest, its notes).
          Those from «Investigación diaria» leave it: the task goes to the top of «… · procesadas»;
        - delete: removes it and saves it in Faena's trash;
        - move: takes it to another note (`dest`, `where` = start | end | heading, `heading`)
          or to a new note in a folder (`folder`, `name`)."""
        rel, line_no, block, op = b["path"], int(b["line"]), list(b["lines"]), b["op"]
        p = self.safe_path(rel)
        with self.lock:
            lines, mtime, nl, trailing = self._read(p)
            idx = find_block(lines, line_no, block)
            n = len(block)
            result: dict = {"op": op}
            if op == "edit":
                new = str(b.get("text", "")).splitlines()
                while new and not new[-1].strip():
                    new.pop()
                if new:
                    lines[idx:idx + n] = new
                    rest = lines
                    result["line"] = idx + 1
                else:
                    rest = cut_block(lines, idx, n)
                self._backup(rel, p)
                self._write(p, nl.join(rest) + (nl if trailing else ""), mtime)
                self._log({"op": "block-edit", "path": rel, "line": idx + 1, "old": block, "new": new})
            elif op == "task":
                first = re.sub(r"^\s*(#{1,6}\s+|[-*+]\s+|\d+[.)]\s+|>\s*)", "", block[0]).strip()
                if not first:
                    raise ValueError(say("la primera línea del bloque está vacía", "the first line of the block is empty"))
                line = default_start(set_date("- [ ] " + first, "created", self.today()), self.today())
                extra = [l for l in block[1:]]
                cut = min((len(l.expandtabs(4)) - len(l.expandtabs(4).lstrip()) for l in extra if l.strip()), default=0)
                notes = ["    " + l.expandtabs(4)[cut:] if l.strip() else "" for l in extra]
                self._backup(rel, p)
                if unicodedata.normalize("NFC", rel) == self.diary_file:
                    dest = self.diary_done
                    dest_p = self.safe_path(dest)
                    target, dmtime = [], 0
                    if dest_p.exists():
                        target, dmtime, _, _ = self._read(dest_p)
                        self._backup(dest, dest_p)
                    at = insert_lines(target, [line] + notes, "start", None)
                    dest_p.parent.mkdir(parents=True, exist_ok=True)
                    # Destination first: if something fails between the two, the block ends up duplicated, not lost.
                    self._write(dest_p, "\n".join(target) + "\n", dmtime)
                    rest = cut_block(lines, idx, n)
                    self._write(p, nl.join(rest) + (nl if trailing and rest else ""), mtime)
                    self._log({"op": "block-task", "path": rel, "line": idx + 1, "old": block, "new": line, "dest": dest})
                    tasks = parse_file(dest, "\n".join(target))
                    result["dest"] = dest
                else:
                    at = idx
                    lines[idx:idx + n] = [line] + notes
                    self._write(p, nl.join(lines) + (nl if trailing else ""), mtime)
                    self._log({"op": "block-task", "path": rel, "line": idx + 1, "old": block, "new": line})
                    tasks = parse_file(rel, nl.join(lines))
                result["task"] = next((asdict(t) for t in tasks if t.line == at + 1), None)
            elif op == "delete":
                rest = cut_block(lines, idx, n)
                self._backup(rel, p)
                self._write(p, nl.join(rest) + (nl if trailing and rest else ""), mtime)
                at = dt.datetime.now().isoformat(timespec="seconds")
                entry = {
                    "id": hashlib.sha1(f"{at}\n{rel}\n{idx}\n{block}".encode()).hexdigest()[:12],
                    "at": at, "path": rel, "line": idx + 1, "lines": block,
                    "before": lines[idx - 1] if idx > 0 else None,
                    "after": lines[idx + n] if idx + n < len(lines) else None,
                }
                with open(self.trash_file, "a", encoding="utf-8") as f:
                    f.write(json.dumps(entry, ensure_ascii=False) + "\n")
                self._log({"op": "block-delete", "path": rel, "line": idx + 1, "lines": block})
                result["trash"] = entry
            elif op == "move":
                if b.get("folder") is not None:
                    folder = unicodedata.normalize("NFC", str(b["folder"])).strip().strip("/")
                    base = note_file_name(str(b.get("name") or block_title(block)))
                    dest = f"{folder}/{base}.md" if folder else f"{base}.md"
                    k = 2
                    while self.safe_path(dest).exists():
                        dest = f"{folder}/{base} {k}.md" if folder else f"{base} {k}.md"
                        k += 1
                    body = block[1:]   # the first line is the note name
                    # without the common indentation (the bullets under the title become the first level)
                    cut = min((len(l) - len(l.lstrip("\t ")) for l in body if l.strip()), default=0)
                    body = [l[cut:] if l.strip() else "" for l in body]
                    target, dmtime, where = [], 0, "end"
                    moved = body if any(l.strip() for l in body) else []
                else:
                    dest = unicodedata.normalize("NFC", str(b["dest"]))
                    if not dest.endswith(".md"):
                        dest += ".md"
                    if dest == unicodedata.normalize("NFC", rel):
                        raise ValueError(say("el bloque ya está en esa nota", "the block is already in that note"))
                    where = b.get("where", "end")
                    moved = block
                dest_p = self.safe_path(dest)
                if b.get("folder") is None:
                    if dest_p.exists():
                        target, dmtime, _, _ = self._read(dest_p)
                    else:
                        target, dmtime = [], 0
                    insert_lines(target, moved, where, b.get("heading"))
                else:
                    target = moved
                rest = cut_block(lines, idx, n)
                self._backup(rel, p)
                if dest_p.exists():
                    self._backup(dest, dest_p)
                else:
                    dest_p.parent.mkdir(parents=True, exist_ok=True)
                self._write(dest_p, "\n".join(target) + "\n" if target else "", dmtime)
                self._write(p, nl.join(rest) + (nl if trailing and rest else ""), mtime)
                self._log({"op": "block-move", "path": rel, "dest": dest, "where": b.get("where"), "lines": block})
                result["dest"] = dest
            else:
                raise ValueError(say(f"operación desconocida: {op}", f"unknown operation: {op}"))
        return result

    # ------------------------------------------------ areas and projects

    def notes(self) -> list[str]:
        """Paths (in NFC) of all the notes Faena reads (those not excluded)."""
        self.scan()
        return sorted(self.cache)

    def resolve_link(self, link: dict | None, notes: set[str], by_name: dict[str, str]) -> str | None:
        if not link:
            return None
        target = unicodedata.normalize("NFC", link.get("target", "")).strip().strip("/")
        if link.get("type") == "folder":
            # the folder may exist only under its NFD name: it counts if any note hangs from it
            return target if (self.root / target).is_dir() or any(k.startswith(target + "/") for k in notes) else None
        if target.endswith(".md"):
            target = target[:-3]
        if target + ".md" in notes:
            return target + ".md"
        return by_name.get(Path(target).name.lower())

    def structure(self) -> dict:
        tasks = self.scan()
        notes = set(self.cache)
        by_name: dict[str, str] = {}
        for rel in sorted(notes, key=lambda r: (r.count("/"), r)):  # the shortest one wins, like Obsidian
            by_name.setdefault(Path(rel).stem.lower(), rel)
        p = self.safe_path(self.structure_file)
        mtime, items = None, []
        if p.exists():
            mtime = p.stat().st_mtime
            items = parse_structure(p.read_text(encoding="utf-8", errors="replace"))

        def annotate(nodes: list[dict]) -> None:
            for n in nodes:
                path = self.resolve_link(n.get("link"), notes, by_name)
                n["path"] = path
                if path:
                    folder = n["link"]["type"] == "folder"
                    mine = [t for t in tasks if (t.path.startswith(path + "/") if folder else t.path == path)]
                    n["open"] = sum(t.status in OPEN_STATUSES for t in mine)
                    n["done"] = sum(t.status in DONE_STATUSES for t in mine)
                else:
                    n["open"] = n["done"] = 0
                annotate(n["children"])

        annotate(items)
        return {"file": self.structure_file, "mtime": mtime, "items": items}

    def save_structure(self, items: list[dict], mtime: float | None) -> dict:
        text = render_structure(items)
        p = self.safe_path(self.structure_file)
        with self.lock:
            if p.exists():
                if mtime is None or p.stat().st_mtime != mtime:
                    raise ConflictError(say("la nota de áreas y proyectos cambió en Obsidian; vuelve a intentarlo", "the note with your areas and projects changed in Obsidian; try again"))
                self._backup(self.structure_file, p)
                self._write(p, text, p.stat().st_mtime)
            else:
                p.parent.mkdir(parents=True, exist_ok=True)
                self._write(p, text, 0)
            self._log({"op": "structure", "path": self.structure_file})
        return self.structure()

    def latest_daily(self) -> str | None:
        """The most recent daily note that isn't in the future."""
        self.scan()
        today = self.today()
        names = sorted(rel for rel in self.cache
                       if rel.startswith(self.daily_dir + "/") and rel.count("/") == self.daily_dir.count("/") + 1
                       and DATE_NAME_RE.match(Path(rel).stem) and Path(rel).stem <= today)
        return names[-1] if names else None

    def create(self, text: str | list[str], fields: dict, rel: str | None, notes: str | list[str] = "") -> Task:
        """New task at the end of the note. `rel`: None = today's daily note (or the Entrada);
        LATEST_DAILY = the last daily note. `notes`: context lines below the task
        (with several tasks, a list: one for each).
        `fields["heading"]`: puts it at the top of that section (heading that starts like this);
        if the section isn't there, at the end of the note."""
        today = self.today()
        if rel == LATEST_DAILY:
            rel = self.latest_daily() or self.inbox_file
        if rel is None:
            daily = f"{self.daily_dir}/{today}.md"
            rel = daily if (self.root / daily).exists() else self.inbox_file
        p = self.safe_path(rel)
        texts = text if isinstance(text, list) else [text]
        if not texts or any(not t.strip() for t in texts):
            raise ValueError(say("texto vacío", "the text is empty"))
        lines_new, starts = [], []
        extra = notes if isinstance(notes, list) else [""] * (len(texts) - 1) + [notes]
        for t, x in zip(texts, list(extra) + [""] * len(texts)):
            ln = "- [ ] " + t.replace("\n", " ").strip()
            ln = apply_changes(ln, {k: v for k, v in fields.items() if k in ("due", "scheduled", "start", "priority")}, today)
            ln = set_date(ln, "created", today)
            starts.append(len(lines_new))
            lines_new.append(default_start(ln, today))
            # notes use 4 spaces and no blank lines (a blank line would cut them off)
            for l in str(x or "").splitlines():
                if l.strip():
                    l = l.strip()
                    lines_new.append("    " + ("· " + l if TASK_RE.match(l) else l))  # so that a note doesn't pass for a task
        line = "\n".join(lines_new)
        heading = str(fields.get("heading") or "").strip()
        with self.lock:
            at = None
            if p.exists():
                st = p.stat()
                content = p.read_text(encoding="utf-8")
                self._backup(rel, p)
                lines = content.split("\n")
                if heading:
                    at = insert_at_heading_start(lines, line.split("\n"), heading)
                elif fields.get("where") == "start":     # at the top of the note (after the frontmatter and title)
                    at = insert_lines(lines, line.split("\n"), "start", None)
                if at is not None:
                    new_content = "\n".join(lines)
                else:
                    sep = "" if content == "" or content.endswith("\n") else "\n"
                    new_content = content + sep + line + "\n"
                self._write(p, new_content, st.st_mtime)
            else:
                p.parent.mkdir(parents=True, exist_ok=True)
                new_content = line + "\n"
                self._write(p, new_content, 0)
            self._log({"op": "create", "path": rel, "new": line, "heading": heading or None})
        tasks = parse_file(rel, new_content)
        if isinstance(text, list):     # several consecutive tasks: return them all
            by_line = {t.line: t for t in tasks}
            start = at + 1 if at is not None else tasks[-len(texts)].line
            return [by_line[start + k] for k in starts]
        return next(t for t in tasks if t.line == at + 1) if at is not None else tasks[-1]


class NotFoundError(Exception):
    pass


class ConflictError(Exception):
    pass


class UnprocessableError(Exception):
    pass


class SubtasksError(Exception):
    pass


# ---------------------------------------------------------------- HTTP

def task_json(t: Task, vault: Vault | None = None) -> dict:
    d = asdict(t)
    if vault:
        d["el_srv"], d["el_why"] = vault.el_of(t)
        d["cls"] = vault.class_of(t)
        d["cover"] = vault.cover_of(t)
        d["proj"] = vault.project_of(t)
        d["board"] = vault.column_of(t)
        d["added"], d["added_src"] = vault.added.of(t)
    return d


class Handler(BaseHTTPRequestHandler):
    vault: Vault
    token: str | None
    server_version = "Faena/0.14"

    def log_message(self, fmt, *args):  # short log to stderr (PM2 picks it up)
        sys.stderr.write("%s %s\n" % (self.address_string(), fmt % args))

    def _send(self, status: int, payload, etag: str | None = None) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode()
        gz = "gzip" in self.headers.get("Accept-Encoding", "") and len(body) > 1024
        if gz:
            body = gzip.compress(body, compresslevel=5)
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        if gz:
            self.send_header("Content-Encoding", "gzip")
        if etag:
            self.send_header("ETag", etag)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _authorized(self) -> bool:
        if self.token is None:
            return True
        got = self.headers.get("Authorization", "")
        return hmac.compare_digest(got.encode(), f"Bearer {self.token}".encode())

    def _body(self) -> dict:
        n = int(self.headers.get("Content-Length") or 0)
        if n > 4_000_000:
            raise ValueError(say("cuerpo demasiado grande", "the request is too large"))
        return json.loads(self.rfile.read(n) or b"{}")

    def _route(self, method: str) -> None:
        LANGUAGE.english = self.headers.get("X-Faena-Language", "").lower().startswith("en")
        url = urlparse(self.path)
        if url.path == "/health":
            return self._send(200, {"ok": True, "version": self.server_version})
        if not self._authorized():
            return self._send(401, {"error": say("token no válido", "invalid token")})
        try:
            if method == "GET" and url.path == "/tasks":
                return self._list(parse_qs(url.query))
            if method == "POST" and url.path == "/tasks":
                b = self._body()  # text, path, notes, heading, start/due/scheduled/priority
                t = self.vault.create(b.get("text", ""), b, b.get("path"), b.get("notes") or "")
                return self._send(201, task_json(t, self.vault))
            if method == "POST" and url.path == "/tasks/plan":
                return self._send(200, {"tasks": [task_json(t, self.vault) for t in self.vault.plan(list(self._body().get("items") or []))]})
            if method == "POST" and url.path == "/tasks/move":
                b = self._body()
                t = self.vault.move(b["path"], int(b["line"]), b["raw"], b["dest"], b.get("before"))
                return self._send(200, task_json(t, self.vault))
            if method == "POST" and url.path == "/tasks/bulk":
                b = self._body()
                done, errors = [], []
                for it in b.get("tasks") or []:
                    try:
                        done.append(task_json(self.vault.update(it["path"], int(it["line"]), it["raw"], b.get("changes", {})), self.vault))
                    except (NotFoundError, ConflictError, UnprocessableError, ValueError) as e:
                        errors.append({"raw": it.get("raw"), "error": str(e)})
                return self._send(200, {"tasks": done, "errors": errors})
            if method == "POST" and url.path == "/tasks/delete":
                b = self._body()
                return self._send(200, self.vault.delete(b["path"], int(b["line"]), b["raw"], bool(b.get("subtasks"))))
            if method == "GET" and url.path == "/trash":
                return self._send(200, {"items": self.vault.trash()})
            if method == "POST" and url.path == "/trash/restore":
                b = self._body()
                t = self.vault.restore(str(b["id"]))
                return self._send(200, task_json(t, self.vault) if t else {"restored": str(b["id"])})
            if method == "GET" and url.path == "/structure":
                return self._send(200, self.vault.structure())
            if method == "GET" and url.path == "/projects":
                return self._send(200, self.vault.projects())
            if method == "POST" and url.path == "/projects":
                return self._send(200, self.vault.save_project(self._body()))
            if method == "POST" and url.path == "/tasks/project":
                b = self._body()
                return self._send(200, self.vault.save_task_projects(dict(b.get("items") or {}), str(b.get("by") or "")))
            if method == "POST" and url.path == "/tasks/board":
                return self._send(200, self.vault.save_columns(dict(self._body().get("items") or {})))
            if url.path.startswith("/docs/") and method in ("GET", "PUT"):
                name = url.path[len("/docs/"):]
                if method == "GET":
                    return self._send(200, self.vault.doc(name))
                b = self._body()
                return self._send(200, self.vault.save_doc(name, b.get("data"), b.get("rev")))
            if method == "PUT" and url.path == "/structure":
                b = self._body()
                return self._send(200, self.vault.save_structure(b.get("items") or [], b.get("mtime")))
            if method == "GET" and url.path == "/daily":
                q = parse_qs(url.query)
                days = max(1, min(120, int((q.get("days") or ["14"])[0])))
                return self._send(200, {"notes": self.vault.daily_notes(days),
                                        "snoozed": self.vault.snoozed_blocks(self.vault.daily_dir)})
            if method == "GET" and url.path == "/bookmarks":
                return self._send(200, {"notes": self.vault.bookmark_notes(),
                                        "snoozed": self.vault.snoozed_blocks(self.vault.bookmarks_dir)})
            if method == "GET" and url.path == "/diary":
                return self._send(200, {"notes": self.vault.diary_notes(), "done": self.vault.diary_done,
                                        "snoozed": self.vault.snoozed_blocks(self.vault.diary_file)})
            if method == "POST" and url.path == "/notes/append":
                b = self._body()
                n = self.vault.append_blocks(b["path"], list(b.get("blocks") or []), b.get("where", "end"))
                return self._send(200, {"added": n})
            if method == "POST" and url.path == "/daily/block":
                b = self._body()
                if b.get("op") in ("snooze", "unsnooze"):
                    return self._send(200, self.vault.snooze_block(b))
                r = self.vault.block_op(b)
                if b.get("op") != "edit":
                    self.vault.forget_block(b.get("id"))
                elif r.get("line"):
                    self.vault.carry_block(b.get("id"), b["path"], r.pop("line"))
                return self._send(200, r)
            if method == "POST" and url.path == "/daily/scores":
                return self._send(200, {"saved": self.vault.save_scores(self._body().get("scores") or {})})
            if method == "POST" and url.path == "/covers":
                b = self._body()
                return self._send(200, self.vault.save_cover(str(b.get("id") or ""), base64.b64decode(str(b.get("image") or "")),
                                                             str(b.get("concept") or ""), str(b.get("by") or "")))
            if method == "GET" and url.path.startswith("/covers/"):
                data = self.vault.cover_file(url.path.rsplit("/", 1)[1]).read_bytes()
                self.send_response(200)
                self.send_header("Content-Type", "image/jpeg")
                self.send_header("Cache-Control", "private, max-age=31536000, immutable")   # the name is its hash
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
                return
            if method == "POST" and url.path in ("/covers/remove", "/covers/restore"):
                return self._send(200, self.vault.remove_covers(restore=url.path.endswith("restore")))
            if method == "POST" and url.path == "/daily/class":
                return self._send(200, self.vault.save_block_classes(dict(self._body().get("items") or {})))
            if method == "POST" and url.path == "/daily/digest":
                return self._send(200, self.vault.save_digests(dict(self._body().get("items") or {})))
            if method == "GET" and url.path == "/notifications/context":
                nid = (parse_qs(url.query).get("id") or [""])[0]
                return self._send(200, {"items": self.vault.notification_context(nid)})
            if method == "POST" and url.path == "/notifications/context":
                b = self._body()
                return self._send(200, self.vault.save_notification_context(str(b.get("id") or ""), dict(b.get("items") or {})))
            if method == "GET" and url.path == "/notifications":
                return self._send(200, {"notifications": self.vault.notifications()})
            if method == "POST" and url.path == "/notifications":
                return self._send(200, self.vault.save_notification(self._body()))
            if method == "POST" and url.path == "/notifications/groups":
                b = self._body()
                return self._send(200, self.vault.group_notification(str(b.get("id") or ""), dict(b.get("s") or {})))
            if method == "POST" and url.path == "/notifications/resolve":
                b = self._body()
                return self._send(200, self.vault.resolve_notification(str(b.get("id") or ""), list(b.get("tasks") or []),
                                                                       list(b.get("notes") or [])))
            if method == "GET" and url.path == "/summaries":
                return self._send(200, {"items": self.vault.summaries()})
            if method == "POST" and url.path == "/summaries":
                return self._send(200, self.vault.save_summary(self._body()))
            if method == "POST" and url.path == "/summaries/remove":
                return self._send(200, self.vault.remove_summary(str(self._body().get("id") or "")))
            if method == "POST" and url.path == "/summaries/restore":
                return self._send(200, self.vault.restore_summary(str(self._body().get("id") or "")))
            if method == "POST" and url.path == "/tasks/el":
                b = self._body()
                return self._send(200, self.vault.save_el(dict(b.get("scores") or {}), str(b.get("by") or "")))
            if method == "POST" and url.path == "/tasks/class":
                b = self._body()
                return self._send(200, self.vault.save_classes(dict(b.get("items") or {}), str(b.get("by") or "")))
            if method == "GET" and url.path == "/headings":
                q = parse_qs(url.query)
                return self._send(200, {"headings": self.vault.headings((q.get("path") or [""])[0])})
            if method == "GET" and url.path == "/note":
                return self._send(200, self.vault.read_note((parse_qs(url.query).get("path") or [""])[0]))
            if method == "PUT" and url.path == "/note":
                b = self._body()
                return self._send(200, self.vault.save_note(b["path"], str(b.get("text", "")), b.get("mtime")))
            if method == "GET" and url.path == "/notes":
                notes = self.vault.notes()
                folders = sorted({str(Path(n).parent) for n in notes} - {"."})
                return self._send(200, {"notes": notes, "folders": folders})
            if method == "PATCH" and url.path.startswith("/tasks/"):
                b = self._body()
                t = self.vault.update(b["path"], int(b["line"]), b["raw"], b.get("changes", {}))
                if "text" in b.get("changes", {}):
                    self.vault.carry(url.path.rsplit("/", 1)[1], t)
                return self._send(200, task_json(t, self.vault))
            return self._send(404, {"error": say("no existe", "not found")})
        except NotFoundError as e:
            return self._send(409, {"error": str(e), "code": "not_found"})
        except ConflictError as e:
            return self._send(409, {"error": str(e), "code": "conflict"})
        except UnprocessableError as e:
            return self._send(422, {"error": str(e), "code": "recurring"})
        except SubtasksError as e:
            return self._send(422, {"error": str(e), "code": "subtasks"})
        except PermissionError as e:
            return self._send(403, {"error": str(e)})
        except (KeyError, ValueError, json.JSONDecodeError) as e:
            return self._send(400, {"error": say(f"petición no válida: {e}", f"invalid request: {e}")})

    def _list(self, q: dict) -> None:
        tasks = self.vault.track()
        which = q.get("status", ["open"])[0]
        done_since = q.get("done_since", [None])[0]
        if which == "open":
            tasks = [t for t in tasks if t.status in OPEN_STATUSES]
        elif which == "done":
            tasks = [t for t in tasks if t.status not in OPEN_STATUSES and (not done_since or (t.done or t.cancelled or "") >= done_since)]
        elif which != "all":
            tasks = []  # e.g. status=none: check the token without downloading anything
        etag = '"' + hashlib.sha1(json.dumps([(t.id, t.raw, t.note_created, self.vault.el_of(t), self.vault.class_of(t), self.vault.cover_of(t), self.vault.project_of(t), self.vault.column_of(t), self.vault.added.of(t)) for t in tasks]).encode()).hexdigest()[:20] + '"'
        if self.headers.get("If-None-Match") == etag:
            self.send_response(304)
            self.send_header("ETag", etag)
            self.end_headers()
            return
        self._send(200, {"today": self.vault.today(), "tasks": [task_json(t, self.vault) for t in tasks]}, etag)

    def do_GET(self):
        self._route("GET")

    def do_POST(self):
        self._route("POST")

    def do_PATCH(self):
        self._route("PATCH")

    def do_PUT(self):
        self._route("PUT")


def watch_dates(vault: Vault, every: int = 60) -> None:
    """Every minute, records when new lines appear (even if Faena is closed)."""
    last = None
    while True:
        try:
            vault.dates.watch(vault.watched_notes())
            vault.track()
            last = None
        except Exception as e:  # noqa: BLE001: a failure here must not stop the server
            if str(e) != last:
                last = str(e)
                print(f"dates: {last}", flush=True)
        time.sleep(every)


def main() -> None:
    vault_path = os.environ.get("FAENA_VAULT")
    if not vault_path or not Path(vault_path).is_dir():
        sys.exit("FAENA_VAULT does not point to a folder")
    token = os.environ.get("FAENA_TOKEN")
    if not token and os.environ.get("FAENA_INSECURE") != "1":
        sys.exit("FAENA_TOKEN is missing")
    exclude = [s.strip() for s in os.environ.get("FAENA_EXCLUDE", ",".join(DEFAULT_EXCLUDE)).split(",") if s.strip()]
    vault = Vault(
        Path(vault_path),
        Path(os.environ.get("FAENA_DATA", Path.home() / ".faena")),
        exclude,
        os.environ.get("FAENA_DAILY_DIR", "Daily_Notes"),
        os.environ.get("FAENA_INBOX_FILE", "Inbox/Entrada Faena.md"),
        os.environ.get("FAENA_STRUCTURE_FILE", DEFAULT_STRUCTURE_FILE),
        os.environ.get("FAENA_BOOKMARKS_DIR", DEFAULT_BOOKMARKS_DIR),
        os.environ.get("FAENA_DIARY_FILE", DEFAULT_DIARY_FILE),
    )
    Handler.vault = vault
    Handler.token = token or None
    host = os.environ.get("FAENA_HOST", "127.0.0.1")
    port = int(os.environ.get("FAENA_PORT", "8770"))
    n = len(vault.scan())
    print(f"Faena at http://{host}:{port} · {n} tasks in {vault_path}", flush=True)
    threading.Thread(target=watch_dates, args=(vault,), daemon=True).start()
    ThreadingHTTPServer((host, port), Handler).serve_forever()


if __name__ == "__main__":
    main()
