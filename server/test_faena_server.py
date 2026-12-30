"""Faena server tests: python3 -m unittest test_faena_server (from server/)."""

import json
import re
import os
import tempfile
import threading
import unittest
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path

import faena_server as fs

TODAY = fs.dt.date.today().isoformat()

NOTE = """# Proyecto

Texto suelto.

- [ ] Llamar a Marta #work ⏫ ➕ 2026-10-12 🛫 2026-10-12
	- [ ] Preparar guion 📅 2026-10-30
- [x] Revisar paper ✅ 2026-10-01
- [ ] Repetida
- [ ] Repetida
- [ ] Con bloque 🛫 2026-11-01 ^abc-1
- [ ] Pagar recibo 🔁 every month 📅 2026-11-05

```
- [ ] dentro de código
```

## Otra sección
* [/] En marcha 🔼
"""


class ParseTests(unittest.TestCase):
    def setUp(self):
        self.tasks = fs.parse_file("Inbox/Proyecto.md", NOTE)
        self.by_text = {t.text: t for t in self.tasks}

    def test_finds_tasks_outside_code(self):
        self.assertEqual(len(self.tasks), 8)
        self.assertNotIn("dentro de código", self.by_text)

    def test_metadata(self):
        t = self.by_text["Llamar a Marta #work"]
        self.assertEqual((t.priority, t.created, t.start, t.tags), ("high", "2026-10-12", "2026-10-12", ["work"]))
        self.assertEqual(t.heading, "Proyecto")
        self.assertEqual(self.by_text["Pagar recibo"].recurrence, "every month")
        self.assertEqual(self.by_text["En marcha"].status, "/")
        self.assertEqual(self.by_text["En marcha"].heading, "Otra sección")

    def test_subtasks(self):
        parent = self.by_text["Llamar a Marta #work"]
        child = self.by_text["Preparar guion"]
        self.assertEqual(child.parent, parent.id)
        self.assertEqual(parent.children, [child.id])

    def test_duplicate_ids_differ(self):
        ids = [t.id for t in self.tasks if t.text == "Repetida"]
        self.assertEqual(len(set(ids)), 2)

    def test_id_stable_when_metadata_changes(self):
        line = "- [ ] Llamar a Marta #work ⏫ ➕ 2026-10-12 🛫 2026-10-12"
        changed = fs.apply_changes(line, {"due": "2026-11-01", "priority": "low"}, TODAY)
        self.assertEqual(fs.identity_body(line), fs.identity_body(changed))


class EditTests(unittest.TestCase):
    def test_set_and_remove_dates(self):
        line = "- [ ] Algo 🛫 2026-10-12 ^id1"
        self.assertEqual(fs.set_date(line, "start", "2026-10-30"), "- [ ] Algo 🛫 2026-10-30 ^id1")
        self.assertEqual(fs.set_date(line, "due", "2026-11-01"), "- [ ] Algo 🛫 2026-10-12 📅 2026-11-01 ^id1")
        self.assertEqual(fs.set_date(line, "start", None), "- [ ] Algo ^id1")

    def test_priority(self):
        line = "- [ ] Algo ⏫ 📅 2026-10-12"
        self.assertEqual(fs.set_priority(line, "highest"), "- [ ] Algo 📅 2026-10-12 🔺")
        self.assertEqual(fs.set_priority(line, None), "- [ ] Algo 📅 2026-10-12")

    def test_complete_and_reopen(self):
        line = "\t- [ ] Algo #x 📅 2026-10-12"
        done = fs.apply_changes(line, {"status": "x"}, "2026-10-25")
        self.assertEqual(done, "\t- [x] Algo #x 📅 2026-10-12 ✅ 2026-10-25")
        self.assertEqual(fs.apply_changes(done, {"status": " "}, "2026-10-26"), line)
        self.assertEqual(fs.apply_changes(done, {"status": "x"}, "2026-10-30"), done)

    def test_set_text_keeps_metadata(self):
        line = "- [ ] Viejo texto ⏫ 📅 2026-10-12 ^b1"
        self.assertEqual(fs.set_text(line, "Nuevo"), "- [ ] Nuevo ⏫ 📅 2026-10-12 ^b1")
        self.assertEqual(fs.set_text("- [ ] Solo ^b2", "Otro"), "- [ ] Otro ^b2")

    def test_set_tags(self):
        line = "- [ ] Llamar #work ⏫ 📅 2026-10-12 #viejo ^b1"
        self.assertEqual(fs.set_tags(line, ["personal"], []), "- [ ] Llamar #work #personal ⏫ 📅 2026-10-12 #viejo ^b1")
        self.assertEqual(fs.set_tags(line, ["Work"], []), line)  # already has it
        self.assertEqual(fs.set_tags(line, [], ["viejo"]), "- [ ] Llamar #work ⏫ 📅 2026-10-12 ^b1")
        self.assertEqual(fs.set_tags(line, ["coding"], ["work"]), "- [ ] Llamar #coding ⏫ 📅 2026-10-12 #viejo ^b1")
        self.assertEqual(fs.set_tags("- [ ] Taller #workshop", [], ["work"]), "- [ ] Taller #workshop")
        self.assertEqual(fs.set_tags("- [ ] Solo ^b2", ["a/b"], []), "- [ ] Solo #a/b ^b2")
        self.assertEqual(fs.set_tags("\t- [/] Sin nada", ["x"], []), "\t- [/] Sin nada #x")
        with self.assertRaises(ValueError):
            fs.set_tags(line, ["con espacio"], [])
        with self.assertRaises(ValueError):
            fs.set_tags(line, ["2026"], [])

    def test_rejects_bad_values(self):
        with self.assertRaises(ValueError):
            fs.set_date("- [ ] a", "due", "mañana")
        with self.assertRaises(ValueError):
            fs.set_priority("- [ ] a", "urgentísima")

    def test_resolve_moved_and_edited_line(self):
        lines = ["intro", "- [ ] Tarea ⏫", "- [x] Otra ✅ 2026-10-01"]
        self.assertEqual(fs.resolve_line(lines, 1, "- [ ] Tarea ⏫", False), (1, False))
        self.assertEqual(fs.resolve_line(lines, 2, "- [ ] Tarea 📅 2026-10-12", False), (1, False))
        self.assertEqual(fs.resolve_line(lines, 3, "- [ ] Otra", False), (2, True))
        self.assertEqual(fs.resolve_line(lines, 2, "- [ ] No existe", False), (None, False))


class StructureTests(unittest.TestCase):
    def test_parse_and_render_round_trip(self):
        md = (fs.STRUCTURE_HEADER
              + "- Work · [[Work/Clases]]\n\t- Curso · [[Curso PdC]]\n\t\t- Memoria\n"
              + "- Personal · 📁 Personal\n  - [[Club niños|Club]]\n- [ ] esto es una tarea, no cuenta\n")
        items = fs.parse_structure(md)
        self.assertEqual([n["name"] for n in items], ["Work", "Personal"])
        self.assertEqual(items[0]["link"], {"type": "note", "target": "Work/Clases"})
        self.assertEqual(items[0]["children"][0]["children"][0]["name"], "Memoria")
        self.assertEqual(items[1]["link"], {"type": "folder", "target": "Personal"})
        self.assertEqual(items[1]["children"][0]["name"], "Club")
        again = fs.parse_structure(fs.render_structure(items))
        self.assertEqual(again[0], items[0])
        self.assertIn("\t- Club · [[Club niños]]", fs.render_structure(items))

    def test_review_and_paused_round_trip(self):
        md = fs.STRUCTURE_HEADER + "- Work\n\t- Libro · [[Libro]] 📅 2026-12-01 🔎 2026-11-20\n\t- Vieja · [[Vieja]] ⏸\n"
        items = fs.parse_structure(md)
        libro, vieja = items[0]["children"]
        self.assertEqual((libro["name"], libro["review"], libro["deadline"]), ("Libro", "2026-11-20", "2026-12-01"))
        self.assertEqual((vieja["name"], vieja["paused"], vieja["link"]["target"]), ("Vieja", True, "Vieja"))
        text = fs.render_structure(items)
        self.assertIn("🔎 2026-11-20", text)
        self.assertIn("\t- Vieja · [[Vieja]] ⏸", text)
        self.assertEqual(fs.parse_structure(text), items)

    def test_render_rejects_bad_input(self):
        with self.assertRaises(ValueError):
            fs.render_structure([{"name": "  ", "children": []}])
        with self.assertRaises(ValueError):
            fs.render_structure([{"name": "A", "link": {"type": "note", "target": "x]]y"}}])


class VaultHTTPTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name) / "vault"
        (root / "Inbox").mkdir(parents=True)
        (root / "Daily_Notes").mkdir()
        (root / "Adjuntos").mkdir()
        (root / ".obsidian").mkdir()
        (root / "Inbox" / "Proyecto.md").write_text(NOTE, encoding="utf-8")
        (root / "Adjuntos" / "x.md").write_text("- [ ] excluida\n", encoding="utf-8")
        (root / ".obsidian" / "y.md").write_text("- [ ] oculta\n", encoding="utf-8")
        self.root = root
        self.vault = fs.Vault(root, Path(self.tmp.name) / "data", ["Adjuntos"], "Daily_Notes", "Inbox/Entrada Faena.md")
        fs.Handler.vault = self.vault
        fs.Handler.token = "secreto"
        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), fs.Handler)
        self.base = f"http://127.0.0.1:{self.httpd.server_address[1]}"
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def tearDown(self):
        self.httpd.shutdown()
        self.httpd.server_close()
        self.tmp.cleanup()

    def call(self, method, path, body=None, token="secreto"):
        req = urllib.request.Request(self.base + path, method=method, data=json.dumps(body).encode() if body else None)
        if token:
            req.add_header("Authorization", f"Bearer {token}")
        req.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(req) as r:
                return r.status, json.loads(r.read())
        except urllib.error.HTTPError as e:
            return e.code, json.loads(e.read() or b"{}")

    def test_errors_in_the_language_of_the_app(self):
        def ask(lang, token="secreto"):
            req = urllib.request.Request(self.base + "/summaries/remove", method="POST", data=b'{"id": "nada"}')
            req.add_header("Authorization", f"Bearer {token}")
            if lang:
                req.add_header("X-Faena-Language", lang)
            with self.assertRaises(urllib.error.HTTPError) as c:
                urllib.request.urlopen(req)
            return json.loads(c.exception.read())["error"]
        self.assertEqual(ask("en"), "that task has no summary")
        self.assertEqual(ask("es"), "esa tarea no tiene resumen")
        self.assertEqual(ask(None), "esa tarea no tiene resumen")
        self.assertEqual(ask("en", token="otro"), "invalid token")

    def test_every_error_has_both_languages(self):
        code = Path(fs.__file__).read_text(encoding="utf-8")
        loose = re.findall(r'(?:raise \w+\(|"error": )f?"[^"]+"', code)
        self.assertEqual(loose, [])

    def test_task_el_outside_vault(self):
        f = self.root / "Inbox" / "El.md"
        f.write_text("- [ ] tarea larga para reconocer por su texto #work\n- [ ] con el suyo (EL=40%)\n- [ ] corta\n", encoding="utf-8")
        get = lambda: {t["text"].split(" #")[0]: t for t in self.call("GET", "/tasks")[1]["tasks"] if t["note"] in ("El", "Otra")}
        by = get()
        larga, suya, corta = by["tarea larga para reconocer por su texto"], by["con el suyo (EL=40%)"], by["corta"]
        self.assertIsNone(larga["el_srv"])
        before = f.read_text(encoding="utf-8")
        st, r = self.call("POST", "/tasks/el", {"by": "prueba", "scores": {
            larga["id"]: {"el": 130, "why": " zombi  claro "}, corta["id"]: {"el": 10}, suya["id"]: {"el": 1}, "nada": {"el": 5}}})
        self.assertEqual((st, r["saved"], sorted(r["skipped"])), (200, 2, sorted([suya["id"], "nada"])))
        by = get()
        self.assertEqual((by["tarea larga para reconocer por su texto"]["el_srv"], by["tarea larga para reconocer por su texto"]["el_why"]), (100, "zombi claro"))
        self.assertIsNone(by["con el suyo (EL=40%)"]["el_srv"])          # the one in the note wins
        self.assertEqual(f.read_text(encoding="utf-8"), before)           # the vault doesn't change
        # Changing the text from Faena keeps the EL, and the note still doesn't have it.
        st, t = self.call("PATCH", "/tasks/" + corta["id"], {"path": corta["path"], "line": corta["line"], "raw": corta["raw"], "changes": {"text": "menos corta"}})
        self.assertEqual((st, t["el_srv"]), (200, 10))
        self.assertNotEqual(t["id"], corta["id"])
        # Changing the date doesn't change the id; moving the task to another note recognizes it by its text.
        larga = get()["tarea larga para reconocer por su texto"]
        st, t = self.call("PATCH", "/tasks/" + larga["id"], {"path": larga["path"], "line": larga["line"], "raw": larga["raw"], "changes": {"due": "2030-01-01"}})
        self.assertEqual(t["el_srv"], 100)
        (self.root / "Inbox" / "Otra.md").write_text(f.read_text(encoding="utf-8").splitlines()[0] + "\n", encoding="utf-8")
        f.write_text("- [ ] menos corta\n", encoding="utf-8")
        by = get()
        self.assertEqual((by["tarea larga para reconocer por su texto"]["note"], by["tarea larga para reconocer por su texto"]["el_srv"]), ("Otra", 100))
        self.assertEqual(by["menos corta"]["el_srv"], 10)

    def test_diary_blocks_go_to_done_note(self):
        f = self.root / "Inbox" / "Investigación diaria.md"
        f.write_text("hablar con Pablo\n- lo de la web\n\n- [ ] ya es tarea\n\n-----\n\n## Grupo\n\n### Reuniones\n\npedir sala\n\notra idea\n", encoding="utf-8")
        st, r = self.call("GET", "/diary")
        [n] = r["notes"]
        self.assertEqual([(b["title"], b["heading"]) for b in n["blocks"]],
                         [("hablar con Pablo", None), ("pedir sala", "Reuniones"), ("otra idea", "Reuniones")])
        done = self.root / "Inbox" / "Investigación diaria · procesadas.md"
        self.assertFalse(done.exists())
        for i in (1, 0):
            b = n["blocks"][i]
            st, r = self.call("POST", "/daily/block", {**b, "op": "task"})
            self.assertEqual((st, r["task"]["path"]), (200, "Inbox/Investigación diaria · procesadas.md"))
            self.assertEqual(r["task"]["text"], b["title"])
        txt = done.read_text(encoding="utf-8")
        self.assertRegex(txt, r"^- \[ \] hablar con Pablo ➕ \S+ 🛫 \S+\n    - lo de la web\n\n- \[ \] pedir sala ➕ \S+ 🛫 \S+\n$")
        self.assertEqual(f.read_text(encoding="utf-8"), "- [ ] ya es tarea\n\n-----\n\n## Grupo\n\n### Reuniones\n\notra idea\n")
        # Snooze: it leaves the list and shows in this note's «pospuestos».
        b = self.call("GET", "/diary")[1]["notes"][0]["blocks"][0]
        self.call("POST", "/daily/block", {**b, "op": "snooze", "until": "2999-01-01"})
        st, r = self.call("GET", "/diary")
        self.assertEqual((r["notes"][0]["blocks"], [s["title"] for s in r["snoozed"]]), ([], ["otra idea"]))

    def test_task_classes(self):
        t = self.call("GET", "/tasks")[1]["tasks"][0]
        self.assertIsNone(t["cls"])
        st, r = self.call("POST", "/tasks/class", {"by": "x", "items": {
            t["id"]: {"topic": " Radio ", "effort": "rapida", "urgency": "", "otra": "no",
                      "related": [{"id": "z", "dup": True}, {"id": "y"}, "mal"]}, "nada": {"topic": "a"}}})
        self.assertEqual((st, r["saved"], r["skipped"]), (200, 1, ["nada"]))
        t2 = self.call("GET", "/tasks")[1]["tasks"][0]
        want = {"topic": "Radio", "effort": "rapida", "related": [{"id": "z", "dup": True}, {"id": "y"}]}
        self.assertEqual(t2["cls"], want)
        st, t3 = self.call("PATCH", "/tasks/" + t["id"], {"path": t["path"], "line": t["line"], "raw": t["raw"], "changes": {"text": "otro texto"}})
        self.assertEqual((t3["text"], t3["cls"]), ("otro texto", want))

    def test_added_dates(self):
        import datetime as dt, time
        p = self.root / "Inbox" / "Proyecto.md"
        get = lambda: {t["text"]: t for t in self.call("GET", "/tasks")[1]["tasks"]}
        first = get()
        # The ➕ of the note, only the day; without it, the date of the note, marked as such.
        t = first["Llamar a Marta #work"]
        self.assertEqual((dt.datetime.fromtimestamp(t["added"], dt.timezone.utc).isoformat(), t["added_src"]), ("2026-10-12T12:00:00+00:00", "day"))
        old = next(t for t in first.values() if not t["created"])
        self.assertEqual(old["added_src"], "note")
        # Written in Obsidian, without ➕: its time.
        p.write_text(p.read_text(encoding="utf-8") + "\n- [ ] Regar las plantas del patio\n", encoding="utf-8")
        new = get()["Regar las plantas del patio"]
        self.assertEqual((new["added_src"], abs(new["added"] - time.time()) < 60), ("time", True))
        # Corrected or moved, it keeps it.
        stamp = new["added"] - 3600
        rows, notes = self.vault.added._load()
        self.vault.added._save({**rows, new["id"]: {**rows[new["id"]], "at": stamp}}, notes)
        p.write_text(p.read_text(encoding="utf-8").replace("plantas del patio", "plantas del patio grande"), encoding="utf-8")
        self.assertEqual(get()["Regar las plantas del patio grande"]["added"], stamp)
        p.write_text(p.read_text(encoding="utf-8").replace("- [ ] Regar las plantas del patio grande\n", ""), encoding="utf-8")
        get()
        (self.root / "Inbox" / "Casa.md").write_text("- [ ] Regar las plantas del patio grande\n", encoding="utf-8")
        moved = get()["Regar las plantas del patio grande"]
        self.assertEqual(moved["added"], stamp)
        # Changed from the app.
        r = self.call("PATCH", "/tasks/" + moved["id"], {"path": moved["path"], "line": moved["line"], "raw": moved["raw"], "changes": {"text": "otra cosa"}})[1]
        self.assertEqual((r["text"], r["added"]), ("otra cosa", stamp))
        # The rest hasn't changed, and a broken file neither stops the list nor is overwritten.
        self.assertEqual(get()[old["text"]]["added"], old["added"])
        self.vault.added.path.write_text("{", encoding="utf-8")
        self.assertIn(old["text"], get())
        self.assertEqual(self.vault.added.path.read_text(encoding="utf-8"), "{")

    def test_task_projects(self):
        t = self.call("GET", "/tasks")[1]["tasks"][0]
        self.assertIsNone(t["proj"])
        st, r = self.call("POST", "/tasks/project", {"by": "x", "items": {t["id"]: "Work/a.md", "nada": "Work/a.md"}})
        self.assertEqual((st, r["saved"], r["skipped"]), (200, 1, ["nada"]))
        st, t2 = self.call("PATCH", "/tasks/" + t["id"], {"path": t["path"], "line": t["line"], "raw": t["raw"], "changes": {"text": "otro texto"}})
        self.assertEqual((t2["text"], t2["proj"]), ("otro texto", "Work/a.md"))
        self.call("POST", "/tasks/project", {"items": {t2["id"]: ""}})
        self.assertEqual(next(x for x in self.call("GET", "/tasks")[1]["tasks"] if x["id"] == t2["id"])["proj"], "")

    def test_board_columns(self):
        t = self.call("GET", "/tasks")[1]["tasks"][0]
        self.assertIsNone(t["board"])
        st, r = self.call("POST", "/tasks/board", {"items": {t["id"]: {"column": "waiting", "status": t["status"]}, "nada": {"column": "x", "status": " "}}})
        self.assertEqual((st, r["saved"]), (200, 1))
        change = lambda t, c: self.call("PATCH", "/tasks/" + t["id"], {"path": t["path"], "line": t["line"], "raw": t["raw"], "changes": c})[1]
        t = change(t, {"text": "otro texto de tarea"})
        self.assertEqual(t["board"], "waiting")
        # Started in Obsidian: «waiting» was for the open task, so it no longer counts.
        t = change(t, {"status": "/"})
        self.assertIsNone(t["board"])
        self.assertEqual(change(t, {"status": " "})["board"], "waiting")

    def test_docs(self):
        self.assertEqual(self.call("GET", "/docs/day")[1], {"data": None, "rev": 0})
        self.assertEqual(self.call("PUT", "/docs/day", {"data": {"a": 1}, "rev": 0}), (200, {"rev": 1}))
        self.assertEqual(self.call("PUT", "/docs/day", {"data": {"a": 2}, "rev": 0})[0], 409)   # another device was first
        self.assertEqual(self.call("GET", "/docs/day")[1], {"data": {"a": 1}, "rev": 1})
        self.assertEqual(self.call("PUT", "/docs/day", {"data": None, "rev": 1})[0], 400)
        self.assertEqual(self.call("GET", "/docs/../el")[0], 400)

    def test_mcp(self):
        import faena_mcp as mcp
        os.environ["FAENA_SERVER"], os.environ["FAENA_TOKEN"] = self.base, "secreto"
        self.addCleanup(lambda: [os.environ.pop(k, None) for k in ("FAENA_SERVER", "FAENA_TOKEN")])

        def use(name, bad=False, **args):
            r = mcp.answer({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": args}})["result"]
            self.assertEqual(r["isError"], bad, r)
            return r["content"][0]["text"] if bad else json.loads(r["content"][0]["text"])

        self.assertEqual(mcp.answer({"id": 0, "method": "initialize", "params": {}})["result"]["serverInfo"]["name"], "faena")
        self.assertIsNone(mcp.answer({"method": "notifications/initialized"}))
        t = use("search_tasks", text="llamar marta")["tasks"][0]
        self.assertEqual((t["text"], t["priority"]), ("Llamar a Marta #work", "high"))
        self.assertIn("Texto suelto", use("get_task", id=t["id"])["context"])
        self.assertEqual(use("update_task", id=t["id"], due="2026-12-31", priority="none")["due"], "2026-12-31")
        self.assertIn("YYYY-MM-DD", use("update_task", bad=True, id=t["id"], due="mañana"))
        self.assertEqual(use("add_to_day_plan", id=t["id"], minutes=45)["plan"][0]["minutes"], 45)
        self.assertTrue(use("add_to_day_plan", id=t["id"])["already"])
        self.assertEqual(use("set_status", id=t["id"], status="waiting")["column"], "waiting")
        self.assertEqual(use("set_status", id=t["id"], status="doing")["status"], "in progress")
        self.assertIn("There are", use("set_status", bad=True, id=t["id"], status="nada"))
        new = use("create_task", text="Nueva por MCP", note="Inbox/Proyecto.md", priority="low")
        self.assertEqual(new["note"], "Inbox/Proyecto.md")
        self.assertIn("no note", use("create_task", bad=True, text="x", note="Inbox/No está.md"))
        self.assertFalse((self.root / "Inbox" / "No está.md").exists())
        use("set_status", id=new["id"], status="done")
        self.assertIn("Nueva por MCP", [x["text"] for x in use("done_tasks")["tasks"]])
        coded = use("update_task", id=t["id"], give_code=True)["code"]
        self.assertRegex(coded, "^TF-[a-z0-9]{6}$")
        self.assertEqual((use("get_task", id=coded.lower())["id"], [x["id"] for x in use("search_tasks", text="go on with " + coded)["tasks"]]), (t["id"], [t["id"]]))
        linked = use("update_task", id=coded, text="Llamar a Marta [▶ Claude: Garden](cursor://anthropic.claude-code/open?session=78997911-5b79-4771-9550-3c4fe28268aa) #work")
        self.assertEqual((linked["sessions"], use("get_task", id="SH-m8qe2m")["code"]), (["SH-m8qe2m"], coded))
        self.assertIn("No task", use("get_task", bad=True, id="TF-zzzzzz"))
        self.assertIn("Missing", use("get_task", bad=True))
        self.assertTrue(use("list_projects")["projects"])
        self.assertNotIn("secreto", json.dumps(use("list_tasks", list="all")))

    def test_project_prefs(self):
        note = self.call("GET", "/tasks")[1]["tasks"][0]["path"]
        s = self.call("GET", "/structure")[1]
        st, _ = self.call("PUT", "/structure", {"mtime": s["mtime"], "items": [{"name": "Area", "children": [
            {"name": "Mi proyecto", "link": {"type": "note", "target": note[:-3]}, "children": []}]}]})
        self.assertEqual(st, 200)
        # The first time, those of the areas and projects note.
        self.assertEqual(self.call("GET", "/projects")[1], {"pinned": [note], "hidden": [], "names": {note: "Mi proyecto"}})
        st, d = self.call("POST", "/projects", {"path": "x/Otra.md", "pinned": True, "name": " Otra  cosa "})
        self.assertEqual((st, d["pinned"], d["names"]["x/Otra.md"]), (200, [note, "x/Otra.md"], "Otra cosa"))
        d = self.call("POST", "/projects", {"path": note, "pinned": False, "hidden": True, "name": ""})[1]
        self.assertEqual(d, {"pinned": ["x/Otra.md"], "hidden": [note], "names": {"x/Otra.md": "Otra cosa"}})
        self.assertEqual(self.call("GET", "/projects")[1], d)
        self.assertEqual(self.call("POST", "/projects", {"pinned": True})[0], 400)

    def test_covers(self):
        import base64
        t = self.call("GET", "/tasks")[1]["tasks"][0]
        self.assertIsNone(t["cover"])
        img = b"\xff\xd8\xff\xe0fake-jpeg"
        st, r = self.call("POST", "/covers", {"id": t["id"], "image": base64.b64encode(img).decode(), "concept": "un dibujo", "by": "x"})
        self.assertEqual(st, 200)
        self.assertEqual(self.call("GET", "/tasks")[1]["tasks"][0]["cover"], r["file"])
        req = urllib.request.Request(self.base + "/covers/" + r["file"], headers={"Authorization": "Bearer secreto"})
        with urllib.request.urlopen(req) as resp:
            self.assertEqual((resp.headers["Content-Type"], resp.read()), ("image/jpeg", img))
        self.assertEqual(self.call("POST", "/covers", {"id": t["id"], "image": base64.b64encode(b"png").decode()})[0], 400)
        self.assertEqual(self.call("GET", "/covers/x..%2Fel.json")[0], 409)   # «no existe» on this server
        self.call("POST", "/covers/remove", {})
        self.assertIsNone(self.call("GET", "/tasks")[1]["tasks"][0]["cover"])
        self.call("POST", "/covers/restore", {})
        self.assertEqual(self.call("GET", "/tasks")[1]["tasks"][0]["cover"], r["file"])

    def test_el_changes_etag_and_broken_file_is_kept(self):
        t = self.call("GET", "/tasks")[1]["tasks"][0]
        def etag():
            req = urllib.request.Request(self.base + "/tasks", headers={"Authorization": "Bearer secreto"})
            with urllib.request.urlopen(req) as r:
                return r.headers["ETag"]
        a = etag()
        self.assertEqual(self.call("POST", "/tasks/el", {"scores": {t["id"]: {"el": 5}}})[1]["saved"], 1)
        self.assertNotEqual(a, etag())
        p = self.vault.data_dir / "el.json"
        p.write_text("{roto", encoding="utf-8")
        self.assertEqual(self.call("GET", "/tasks")[0], 200)              # the list still shows up
        self.assertEqual(self.call("POST", "/tasks/el", {"scores": {t["id"]: {"el": 6}}})[0], 400)
        self.assertEqual(p.read_text(encoding="utf-8"), "{roto")          # and it isn't overwritten

    def test_note_read_and_save(self):
        st, r = self.call("GET", "/note?path=Inbox/Proyecto.md")
        self.assertEqual(st, 200)
        self.assertEqual(r["text"], NOTE)
        st, w = self.call("PUT", "/note", {"path": "Inbox/Proyecto.md", "text": "# nueva\n\n- a\n\t- b\n", "mtime": r["mtime"]})
        self.assertEqual(st, 200)
        self.assertEqual((self.root / "Inbox" / "Proyecto.md").read_text(encoding="utf-8"), "# nueva\n\n- a\n\t- b\n")
        st, _ = self.call("PUT", "/note", {"path": "Inbox/Proyecto.md", "text": "pisar", "mtime": r["mtime"]})
        self.assertEqual(st, 409)  # the old mtime is no longer valid
        st, _ = self.call("PUT", "/note", {"path": "../fuera.md", "text": "x", "mtime": 0})
        self.assertEqual(st, 403)
        st, n = self.call("GET", "/note?path=Inbox/Nueva.md")
        self.assertEqual((st, n["text"], n["mtime"]), (200, "", 0))

    def _twins(self, nfc_text, nfd_text):
        nfd = fs.unicodedata.normalize("NFD", "Canción") + ".md"
        (self.root / "Inbox" / "Canción.md").write_text(nfc_text, encoding="utf-8")
        try:
            (self.root / "Inbox" / nfd).write_text(nfd_text, encoding="utf-8")
        except OSError:
            self.skipTest("el sistema de ficheros no distingue NFC/NFD")
        if (self.root / "Inbox" / nfd).read_text(encoding="utf-8") == (self.root / "Inbox" / "Canción.md").read_text(encoding="utf-8"):
            self.skipTest("macOS normaliza los nombres; la prueba solo vale en Linux")
        return self.root / "Inbox" / "Canción.md", self.root / "Inbox" / nfd

    def _fake_sync_db(self, live, rel="Inbox/Canción.md"):
        import sqlite3
        db = Path(self.tmp.name) / "state.db"
        c = sqlite3.connect(db)
        c.execute("create table local_files (path text primary key, data text)")
        st = live.stat()
        c.execute("insert into local_files values (?, ?)", (rel, json.dumps({"path": rel, "mtime": round(st.st_mtime * 1000), "size": st.st_size})))
        c.commit()
        c.close()
        self.vault.sync = fs.SyncState(db)

    def test_note_created_from_obsidian_sync(self):
        import sqlite3
        db = Path(self.tmp.name) / "state.db"
        c = sqlite3.connect(db)
        c.execute("create table local_files (path text primary key, data text)")
        c.execute("create table server_files (path text primary key, data text)")
        c.execute("insert into server_files values (?, ?)", ("Inbox/Proyecto.md", json.dumps({"ctime": 1648312146000, "mtime": 1}))) # 2022-03-26
        c.commit()
        c.close()
        self.vault.sync = fs.SyncState(db)
        (self.root / "Daily_Notes").mkdir(exist_ok=True)
        (self.root / "Daily_Notes" / "2026-10-22.md").write_text("- [ ] del día\n", encoding="utf-8")
        _, data = self.call("GET", "/tasks")
        by_path = {t["path"]: t["note_created"] for t in data["tasks"]}
        self.assertEqual(by_path["Inbox/Proyecto.md"], "2022-03-26")
        self.assertEqual(by_path["Daily_Notes/2026-10-22.md"], "2026-10-22")

    def test_twin_reads_the_copy_ob_sync_follows(self):
        nfc, nfd = self._twins("- [ ] vieja\n", "- [x] hecha ✅ 2026-10-06\n")
        os.utime(nfc, (2_000_000_000, 2_000_000_000))  # the dead one is the most recent: it must not win
        self._fake_sync_db(nfd)
        _, data = self.call("GET", "/tasks?status=all")
        mine = [t for t in data["tasks"] if t["path"] == "Inbox/Canción.md"]
        self.assertEqual([(t["text"], t["status"]) for t in mine], [("hecha", "x")])

    def test_note_gone_from_obsidian_sync_is_hidden(self):
        # Note moved on the Mac: the old copy stays on the VPS and `local_files` keeps its row. `server_files` is
        # authoritative: the old copy isn't shown; the note in its new folder is.
        import sqlite3
        (self.root / "Personal").mkdir()
        old = self.root / "Inbox" / "Movida.md"
        new = self.root / "Personal" / "Movida.md"
        borrada = self.root / "Inbox" / "Borrada.md"
        for f, texto in ((old, "- [ ] copia vieja\n"), (new, "- [ ] en su sitio\n"), (borrada, "- [ ] borrada en el Mac\n")):
            f.write_text(texto, encoding="utf-8")
            os.utime(f, (1_000_000_000, 1_000_000_000))
        db = Path(self.tmp.name) / "state.db"
        c = sqlite3.connect(db)
        c.execute("create table local_files (path text primary key, data text)")
        c.execute("create table server_files (path text primary key, data text)")
        for rel in ("Inbox/Movida.md", "Personal/Movida.md", "Inbox/Borrada.md"):
            c.execute("insert into local_files values (?, ?)", (rel, json.dumps({"path": rel, "mtime": 1, "size": 1})))
        c.execute("insert into server_files values (?, ?)", ("Personal/Movida.md", json.dumps({"ctime": 1, "deleted": False})))
        c.execute("insert into server_files values (?, ?)", ("Inbox/Borrada.md", json.dumps({"ctime": 1, "deleted": True})))
        c.execute("insert into server_files values (?, ?)", ("Personal", json.dumps({"folder": True, "deleted": False})))
        c.commit()
        c.close()
        self.vault.sync = fs.SyncState(db)
        _, data = self.call("GET", "/tasks")
        texts = {t["text"] for t in data["tasks"]}
        self.assertIn("en su sitio", texts)
        self.assertNotIn("copia vieja", texts)
        self.assertNotIn("borrada en el Mac", texts)
        self.assertIn("Llamar a Marta #work", texts)   # just created: not in Sync yet, and it's shown

    def test_note_ob_sync_does_not_follow_is_hidden(self):
        # Note renamed on the Mac: the copy with the old name stays on the VPS and ob sync no longer tracks it.
        old = self.root / "Inbox" / "Nombre viejo.md"
        old.write_text("- [ ] resto\n", encoding="utf-8")
        os.utime(old, (1_000_000_000, 1_000_000_000))
        recent = self.root / "Inbox" / "Recién creada.md"
        recent.write_text("- [ ] nueva\n", encoding="utf-8")
        self._fake_sync_db(self.root / "Inbox" / "Proyecto.md", rel="Inbox/Proyecto.md")
        paths = {t["path"] for t in self.call("GET", "/tasks")[1]["tasks"]}
        self.assertNotIn("Inbox/Nombre viejo.md", paths)
        self.assertIn("Inbox/Recién creada.md", paths)   # ob sync hasn't seen it yet
        self.assertIn("Inbox/Proyecto.md", paths)
        self.assertTrue(old.exists())                    # it isn't deleted

    def test_twin_write_goes_to_every_copy(self):
        nfc, nfd = self._twins("- [ ] tarea\n", "- [ ] tarea\n")
        self._fake_sync_db(nfd)
        _, data = self.call("GET", "/tasks")
        t = next(t for t in data["tasks"] if t["path"] == "Inbox/Canción.md")
        status, _ = self.call("PATCH", "/tasks/x", {"path": t["path"], "line": t["line"], "raw": t["raw"], "changes": {"notes": "nota"}})
        self.assertEqual(status, 200)
        for f in (nfc, nfd):
            self.assertEqual(f.read_text(encoding="utf-8"), "- [ ] tarea\n    nota\n")

    def test_twin_without_db_uses_newest(self):
        nfc, nfd = self._twins("- [ ] vieja\n", "- [ ] nueva\n")
        os.utime(nfc, (1_000_000_000, 1_000_000_000))
        self.vault.sync = fs.SyncState(None)
        texts = {t["text"] for t in self.call("GET", "/tasks")[1]["tasks"] if t["path"] == "Inbox/Canción.md"}
        self.assertEqual(texts, {"nueva"})

    def test_nfd_path_in_request_is_normalized(self):
        self.assertEqual(self.vault.safe_path(fs.unicodedata.normalize("NFD", "Inbox/Proyecto.md")).name, "Proyecto.md")
        p = self.vault.safe_path("Inbox/" + fs.unicodedata.normalize("NFD", "Canción.md"))
        self.assertTrue(fs.unicodedata.is_normalized("NFC", p.name))  # doesn't exist: it would be created in NFC

    def test_auth(self):
        self.assertEqual(self.call("GET", "/tasks", token="mal")[0], 401)
        self.assertEqual(self.call("GET", "/health", token=None)[0], 200)

    def test_list_excludes_hidden_and_excluded(self):
        status, data = self.call("GET", "/tasks")
        self.assertEqual(status, 200)
        texts = {t["text"] for t in data["tasks"]}
        self.assertNotIn("excluida", texts)
        self.assertNotIn("oculta", texts)
        self.assertNotIn("Revisar paper", texts)  # only open ones by default
        self.assertIn("En marcha", texts)

    def test_complete_writes_file_backup_and_log(self):
        _, data = self.call("GET", "/tasks")
        t = next(t for t in data["tasks"] if t["text"] == "Preparar guion")
        status, upd = self.call("PATCH", f"/tasks/{t['id']}", {"path": t["path"], "line": t["line"], "raw": t["raw"], "changes": {"status": "x"}})
        self.assertEqual(status, 200)
        self.assertEqual(upd["status"], "x")
        content = (self.root / "Inbox" / "Proyecto.md").read_text(encoding="utf-8")
        self.assertIn(f"\t- [x] Preparar guion 📅 2026-10-30 ✅ {TODAY}\n", content)
        self.assertEqual(content.count("\n"), NOTE.count("\n"))  # nothing is lost or added
        self.assertTrue(any((Path(self.tmp.name) / "data" / "copias").rglob("Proyecto.md")))
        self.assertIn("Preparar guion", (Path(self.tmp.name) / "data" / "registro.jsonl").read_text(encoding="utf-8"))
        self.assertFalse(any(p.name.endswith(".faena-tmp") for p in self.root.rglob("*")))

    def test_tags_change_over_http(self):
        _, data = self.call("GET", "/tasks")
        t = next(t for t in data["tasks"] if t["text"] == "Con bloque")
        status, upd = self.call("PATCH", f"/tasks/{t['id']}", {"path": t["path"], "line": t["line"], "raw": t["raw"], "changes": {"tags": {"add": ["work"]}}})
        self.assertEqual(status, 200)
        self.assertEqual(upd["tags"], ["work"])
        self.assertEqual(upd["raw"], "- [ ] Con bloque #work 🛫 2026-11-01 ^abc-1")

    def test_structure_save_load_and_counts(self):
        status, empty = self.call("GET", "/structure")
        self.assertEqual((status, empty["items"], empty["mtime"]), (200, [], None))
        items = [{"name": "Trabajo", "link": {"type": "folder", "target": "Inbox"}, "children": [
            {"name": "Proyecto", "link": {"type": "note", "target": "Proyecto"}, "children": []},
            {"name": "Roto", "link": {"type": "note", "target": "No existe"}, "children": []}]}]
        status, saved = self.call("PUT", "/structure", {"items": items, "mtime": None})
        self.assertEqual(status, 200)
        proj = saved["items"][0]["children"][0]
        self.assertEqual(proj["path"], "Inbox/Proyecto.md")  # resolved by name, like Obsidian
        self.assertGreater(proj["open"], 0)
        self.assertEqual(saved["items"][0]["path"], "Inbox")
        self.assertIsNone(saved["items"][0]["children"][1]["path"])
        text = (self.root / fs.DEFAULT_STRUCTURE_FILE).read_text(encoding="utf-8")
        self.assertIn("- Trabajo · 📁 Inbox\n\t- Proyecto · [[Proyecto]]\n", text)
        status, _ = self.call("PUT", "/structure", {"items": items, "mtime": 1.0})
        self.assertEqual(status, 409)  # someone changed it: don't overwrite
        status, _ = self.call("PUT", "/structure", {"items": items, "mtime": saved["mtime"]})
        self.assertEqual(status, 200)

    def test_notes_list(self):
        status, data = self.call("GET", "/notes")
        self.assertEqual(status, 200)
        self.assertIn("Inbox/Proyecto.md", data["notes"])
        self.assertNotIn("Adjuntos/x.md", data["notes"])
        self.assertIn("Inbox", data["folders"])

    def test_stale_line_still_resolves(self):
        _, data = self.call("GET", "/tasks")
        t = next(t for t in data["tasks"] if t["text"] == "Con bloque")
        p = self.root / "Inbox" / "Proyecto.md"
        p.write_text("Línea nueva arriba\n" + p.read_text(encoding="utf-8"), encoding="utf-8")
        status, upd = self.call("PATCH", "/tasks/x", {"path": t["path"], "line": t["line"], "raw": t["raw"], "changes": {"priority": "high"}})
        self.assertEqual(status, 200)
        self.assertEqual(upd["raw"], "- [ ] Con bloque 🛫 2026-11-01 ⏫ ^abc-1")

    def test_recurring_completion_creates_next(self):
        _, data = self.call("GET", "/tasks")
        t = next(t for t in data["tasks"] if t["text"] == "Pagar recibo")
        status, upd = self.call("PATCH", "/tasks/x", {"path": t["path"], "line": t["line"], "raw": t["raw"], "changes": {"status": "x"}})
        self.assertEqual(status, 200)
        self.assertEqual(upd["status"], "x")
        content = (self.root / "Inbox" / "Proyecto.md").read_text(encoding="utf-8")
        self.assertIn(f"- [ ] Pagar recibo 🔁 every month 📅 2026-12-05\n- [x] Pagar recibo 🔁 every month 📅 2026-11-05 ✅ {TODAY}\n", content)

    def test_unknown_rule_refused(self):
        p = self.root / "Inbox" / "Proyecto.md"
        p.write_text(p.read_text(encoding="utf-8").replace("every month", "every monday"), encoding="utf-8")
        _, data = self.call("GET", "/tasks")
        t = next(t for t in data["tasks"] if t["text"] == "Pagar recibo")
        status, err = self.call("PATCH", "/tasks/x", {"path": t["path"], "line": t["line"], "raw": t["raw"], "changes": {"status": "x"}})
        self.assertEqual((status, err["code"]), (422, "recurring"))

    def test_notes_read_and_write(self):
        p = self.root / "Inbox" / "Proyecto.md"
        p.write_text(p.read_text(encoding="utf-8").replace("- [ ] Con bloque 🛫 2026-11-01 ^abc-1\n",
                     "- [ ] Con bloque 🛫 2026-11-01 ^abc-1\n    nota vieja\n    - punto\n"), encoding="utf-8")
        _, data = self.call("GET", "/tasks")
        t = next(t for t in data["tasks"] if t["text"] == "Con bloque")
        self.assertEqual(t["notes"], "nota vieja\n- punto")
        status, upd = self.call("PATCH", "/tasks/x", {"path": t["path"], "line": t["line"], "raw": t["raw"], "changes": {"notes": "nueva\n\notra"}})
        self.assertEqual((status, upd["notes"]), (200, "nueva\notra"))
        content = p.read_text(encoding="utf-8")
        self.assertIn("- [ ] Con bloque 🛫 2026-11-01 ^abc-1\n    nueva\n    otra\n- [ ] Pagar", content)
        # The notes for «Llamar a Marta» don't exist: its subtask doesn't count as a note.
        j = next(t for t in data["tasks"] if t["text"].startswith("Llamar"))
        self.assertEqual(j["notes"], "")

    def _named(self, *names):
        _, data = self.call("GET", "/tasks")
        return [{k: next(t for t in data["tasks"] if t["text"].startswith(n))[k] for k in ("path", "line", "raw")} for n in names]

    def test_plan_links_tasks_as_the_tasks_plugin(self):
        p = self.root / "Inbox" / "Proyecto.md"
        before = p.read_text(encoding="utf-8")
        marta, block, bill = self._named("Llamar", "Con bloque", "Pagar")
        status, data = self.call("POST", "/tasks/plan", {"items": [
            {**block, "add": [marta, bill], "start": "2026-12-01", "due": "2026-12-03"}, {**bill, "add": [marta]}]})
        self.assertEqual(status, 200)
        by = {t["text"]: t for t in data["tasks"]}
        m, b, r = by["Llamar a Marta #work"], by["Con bloque"], by["Pagar recibo"]
        self.assertRegex(m["uid"], "^[a-z0-9]{6}$")
        self.assertEqual((b["depends_on"], r["depends_on"], b["uid"]), ([m["uid"], r["uid"]], [m["uid"]], None))
        self.assertEqual(b["raw"], f"- [ ] Con bloque 🛫 2026-12-01 ⛔ {m['uid']},{r['uid']} 📅 2026-12-03 ^abc-1")
        self.assertEqual(r["recurrence"], "every month")
        after = p.read_text(encoding="utf-8")
        self.assertEqual(len([1 for x, y in zip(before.splitlines(), after.splitlines()) if x != y]), 3)
        # Removing the links leaves the rest of the line as it was.
        block = self._named("Con bloque")[0]
        status, data = self.call("POST", "/tasks/plan", {"items": [{**block, "remove": [m["uid"], r["uid"]]}]})
        self.assertEqual(data["tasks"][0]["raw"], "- [ ] Con bloque 🛫 2026-12-01 📅 2026-12-03 ^abc-1")

    def test_plan_refuses_loops_and_writes_nothing(self):
        p = self.root / "Inbox" / "Proyecto.md"
        a, b, c = self._named("Llamar", "Con bloque", "Pagar")
        before = p.read_text(encoding="utf-8")
        for items in ([{**a, "add": [a]}], [{**a, "add": [b]}, {**b, "add": [c]}, {**c, "add": [a]}], [{**a, "add": [b], "due": "mañana"}]):
            status, _ = self.call("POST", "/tasks/plan", {"items": items})
            self.assertEqual((status, p.read_text(encoding="utf-8")), (400, before))
        status, _ = self.call("POST", "/tasks/plan", {"items": [{**a, "add": [{**b, "raw": "- [ ] Otra cosa"}]}]})
        self.assertEqual((status, p.read_text(encoding="utf-8")), (409, before))

    def test_short_code_when_asked_or_linked(self):
        p = self.root / "Inbox" / "Proyecto.md"
        a, b = self._named("Con bloque", "Pagar")
        before = p.read_text(encoding="utf-8").splitlines()
        _, t = self.call("PATCH", "/tasks/x", {**a, "changes": {"uid": True}})
        self.assertRegex(t["raw"], r"^- \[ \] Con bloque 🛫 2026-11-01 🆔 [a-z0-9]{6} \^abc-1$")
        _, same = self.call("PATCH", "/tasks/x", {"path": t["path"], "line": t["line"], "raw": t["raw"], "changes": {"uid": True, "due": "2026-12-01"}})
        self.assertEqual(same["uid"], t["uid"])
        link = "[▶ SH-abc: Garden](hypercoder://session/78997911-5b79-4771-9550-3c4fe28268aa)"
        _, u = self.call("PATCH", "/tasks/x", {**b, "changes": {"text": "Pagar recibo " + link}})
        self.assertRegex(u["uid"], "^[a-z0-9]{6}$")
        self.assertEqual((u["text"], u["recurrence"]), ("Pagar recibo " + link, "every month"))
        _, plain = self.call("PATCH", "/tasks/x", {**self._named("Llamar")[0], "changes": {"text": "Llamar a Ana #work"}})
        self.assertIsNone(plain["uid"])
        after = p.read_text(encoding="utf-8").splitlines()
        self.assertEqual((len(before), len([1 for x, y in zip(before, after) if x != y])), (len(after), 3))

    def test_repeated_tasks_are_told_apart_by_their_line(self):
        _, data = self.call("GET", "/tasks")
        one, two = [{k: t[k] for k in ("path", "line", "raw")} for t in data["tasks"] if t["text"] == "Repetida"]
        status, data = self.call("POST", "/tasks/plan", {"items": [{**two, "add": [one]}]})
        self.assertEqual((status, [t["line"] for t in data["tasks"]]), (200, [one["line"], two["line"]]))

    def test_next_occurrence_has_no_dependencies(self):
        line = "- [ ] C 🆔 ab12cd ⛔ xx11yy, zz 🔁 every month 📅 2026-01-31"
        t = fs.parse_file("a.md", line)[0]
        self.assertEqual((t.uid, t.depends_on, t.recurrence, t.text), ("ab12cd", ["xx11yy", "zz"], "every month", "C"))
        self.assertEqual(fs.next_occurrence(line, TODAY), "- [ ] C 🔁 every month 📅 2026-02-28")

    def test_reminder_and_recurrence_changes(self):
        line = "- [ ] Algo 📅 2026-11-05 ^b1"
        self.assertEqual(fs.set_reminder(line, "2026-11-04 09:30"), "- [ ] Algo 📅 2026-11-05 ⏰ 2026-11-04 09:30 ^b1")
        with_r = fs.apply_changes(line, {"reminder": "2026-11-04 09:30"}, TODAY)
        self.assertEqual(fs.apply_changes(with_r, {"reminder": None}, TODAY), line)
        t = fs.parse_file("x.md", with_r)[0]
        self.assertEqual((t.text, t.reminder), ("Algo", "2026-11-04 09:30"))
        rec = fs.apply_changes(line, {"recurrence": "every 2 weeks"}, TODAY)
        self.assertEqual(rec, "- [ ] Algo 📅 2026-11-05 🔁 every 2 weeks ^b1")
        self.assertEqual(fs.apply_changes(rec, {"recurrence": "every week when done"}, TODAY), "- [ ] Algo 📅 2026-11-05 🔁 every week when done ^b1")
        self.assertEqual(fs.apply_changes(rec, {"recurrence": None}, TODAY), line)
        with self.assertRaises(ValueError):
            fs.set_recurrence(line, "rm -rf")
        self.assertEqual(fs.next_occurrence("- [x] B 🔁 every 3 days 🛫 2026-01-30 📅 2026-01-31", TODAY), "- [ ] B 🔁 every 3 days 🛫 2026-02-02 📅 2026-02-03")
        self.assertEqual(fs.next_occurrence("- [ ] C 🔁 every month 📅 2026-01-31", TODAY), "- [ ] C 🔁 every month 📅 2026-02-28")

    def test_move_within_and_between_notes(self):
        _, data = self.call("GET", "/tasks")
        t = next(t for t in data["tasks"] if t["text"].startswith("Llamar"))
        anchor = next(t for t in data["tasks"] if t["text"] == "Con bloque")
        status, moved = self.call("POST", "/tasks/move", {"path": t["path"], "line": t["line"], "raw": t["raw"], "dest": t["path"],
                                                          "before": {"line": anchor["line"], "raw": anchor["raw"]}})
        self.assertEqual(status, 200)
        content = (self.root / "Inbox" / "Proyecto.md").read_text(encoding="utf-8")
        self.assertIn("- [ ] Repetida\n- [ ] Llamar a Marta #work ⏫ ➕ 2026-10-12 🛫 2026-10-12\n\t- [ ] Preparar guion 📅 2026-10-30\n- [ ] Con bloque", content)
        status, moved = self.call("POST", "/tasks/move", {"path": moved["path"], "line": moved["line"], "raw": moved["raw"], "dest": "Inbox/Otra.md"})
        self.assertEqual((status, moved["path"], moved["line"]), (200, "Inbox/Otra.md", 1))
        self.assertEqual((self.root / "Inbox" / "Otra.md").read_text(encoding="utf-8"),
                         "- [ ] Llamar a Marta #work ⏫ ➕ 2026-10-12 🛫 2026-10-12\n\t- [ ] Preparar guion 📅 2026-10-30\n")
        self.assertNotIn("Llamar", (self.root / "Inbox" / "Proyecto.md").read_text(encoding="utf-8"))

    def test_bulk_complete(self):
        _, data = self.call("GET", "/tasks")
        items = [{"path": t["path"], "line": t["line"], "raw": t["raw"]} for t in data["tasks"] if t["text"] in ("Repetida", "Con bloque")]
        status, res = self.call("POST", "/tasks/bulk", {"tasks": items, "changes": {"status": "x"}})
        self.assertEqual((status, len(res["tasks"]), res["errors"]), (200, 3, []))
        content = (self.root / "Inbox" / "Proyecto.md").read_text(encoding="utf-8")
        self.assertEqual(content.count(f"✅ {TODAY}"), 3)

    def test_delete_task_with_notes_and_restore(self):
        f = self.root / "Inbox" / "Proyecto.md"
        f.write_text(NOTE.replace("- [ ] Con bloque 🛫 2026-11-01 ^abc-1\n",
                                  "- [ ] Con bloque (EL=93%) 🛫 2026-11-01 ^abc-1\n    Eliminator JR (EL=93%): zombi\n"), encoding="utf-8")
        _, data = self.call("GET", "/tasks")
        t = next(t for t in data["tasks"] if t["text"].startswith("Con bloque"))
        self.assertIn("zombi", t["notes"])
        status, entry = self.call("POST", "/tasks/delete", {"path": t["path"], "line": t["line"], "raw": t["raw"]})
        self.assertEqual(status, 200)
        self.assertEqual(entry["lines"], ["- [ ] Con bloque (EL=93%) 🛫 2026-11-01 ^abc-1", "    Eliminator JR (EL=93%): zombi"])
        self.assertEqual(f.read_text(encoding="utf-8"), NOTE.replace("- [ ] Con bloque 🛫 2026-11-01 ^abc-1\n", ""))
        _, trash = self.call("GET", "/trash")
        self.assertEqual([e["id"] for e in trash["items"]], [entry["id"]])
        # Meanwhile the note is edited: it's still restored below the line that was above it.
        f.write_text("Nueva primera línea\n" + f.read_text(encoding="utf-8"), encoding="utf-8")
        status, back = self.call("POST", "/trash/restore", {"id": entry["id"]})
        self.assertEqual((status, back["text"]), (200, "Con bloque (EL=93%)"))
        content = f.read_text(encoding="utf-8")
        self.assertIn("- [ ] Repetida\n- [ ] Con bloque (EL=93%) 🛫 2026-11-01 ^abc-1\n    Eliminator JR (EL=93%): zombi\n- [ ] Pagar recibo", content)
        self.assertEqual(self.call("GET", "/trash")[1]["items"], [])
        self.assertEqual(self.call("POST", "/trash/restore", {"id": entry["id"]})[0], 409)

    def test_delete_with_subtasks_needs_confirmation(self):
        _, data = self.call("GET", "/tasks")
        t = next(t for t in data["tasks"] if t["text"].startswith("Llamar"))
        body = {"path": t["path"], "line": t["line"], "raw": t["raw"]}
        status, err = self.call("POST", "/tasks/delete", body)
        self.assertEqual((status, err["code"]), (422, "subtasks"))
        self.assertIn("Llamar", (self.root / "Inbox" / "Proyecto.md").read_text(encoding="utf-8"))
        status, entry = self.call("POST", "/tasks/delete", {**body, "subtasks": True})
        self.assertEqual((status, len(entry["lines"])), (200, 2))
        content = (self.root / "Inbox" / "Proyecto.md").read_text(encoding="utf-8")
        self.assertNotIn("Llamar", content)
        self.assertNotIn("Preparar guion", content)
        self.assertTrue(any((Path(self.tmp.name) / "data" / "copias").rglob("Proyecto.md")))

    def test_delete_needs_exact_line_and_picks_nearest_duplicate(self):
        _, data = self.call("GET", "/tasks")
        reps = [t for t in data["tasks"] if t["text"] == "Repetida"]
        status, err = self.call("POST", "/tasks/delete", {"path": reps[0]["path"], "line": reps[0]["line"], "raw": "- [ ] Repetida 📅 2026-01-01"})
        self.assertEqual((status, err["code"]), (409, "not_found"))
        status, entry = self.call("POST", "/tasks/delete", {"path": reps[1]["path"], "line": reps[1]["line"], "raw": reps[1]["raw"]})
        self.assertEqual((status, entry["line"]), (200, reps[1]["line"]))
        self.assertEqual((self.root / "Inbox" / "Proyecto.md").read_text(encoding="utf-8").count("- [ ] Repetida\n"), 1)

    def test_structure_dates(self):
        items = [{"name": "Viaje", "deadline": "2026-12-01", "completed": "2026-11-01", "children": []}]
        md = fs.render_structure(items)
        self.assertIn("- Viaje 📅 2026-12-01 ✅ 2026-11-01\n", md)
        self.assertEqual(fs.parse_structure(md), [{"name": "Viaje", "link": None, "children": [], "deadline": "2026-12-01", "completed": "2026-11-01"}])
        md2 = fs.render_structure([{"name": "P", "link": {"type": "note", "target": "N"}, "deadline": "2026-12-01"}])
        self.assertEqual(fs.parse_structure(md2)[0]["link"], {"type": "note", "target": "N"})

    def test_missing_task_is_409(self):
        status, err = self.call("PATCH", "/tasks/x", {"path": "Inbox/Proyecto.md", "line": 5, "raw": "- [ ] Fantasma", "changes": {"status": "x"}})
        self.assertEqual((status, err["code"]), (409, "not_found"))

    def test_path_escape_refused(self):
        status, _ = self.call("PATCH", "/tasks/x", {"path": "../fuera.md", "line": 1, "raw": "- [ ] a", "changes": {}})
        self.assertEqual(status, 403)
        status, _ = self.call("POST", "/tasks", {"text": "a", "path": ".obsidian/z.md"})
        self.assertEqual(status, 403)

    def test_create_goes_to_inbox_then_daily(self):
        status, t = self.call("POST", "/tasks", {"text": "Nueva", "start": TODAY, "priority": "high"})
        self.assertEqual((status, t["path"]), (201, "Inbox/Entrada Faena.md"))
        self.assertEqual(t["raw"], f"- [ ] Nueva 🛫 {TODAY} ⏫ ➕ {TODAY}")
        daily = self.root / "Daily_Notes" / f"{TODAY}.md"
        daily.write_text("Notas del día", encoding="utf-8")
        status, t = self.call("POST", "/tasks", {"text": "Otra"})
        self.assertEqual(t["path"], f"Daily_Notes/{TODAY}.md")
        self.assertEqual(daily.read_text(encoding="utf-8"), f"Notas del día\n- [ ] Otra ➕ {TODAY} 🛫 {TODAY}\n")

    def test_bookmarks_append_and_list(self):
        status, r = self.call("POST", "/notes/append", {"path": fs.DEFAULT_BOOKMARKS_DIR + "/X.md",
                                                        "blocks": ["Primero [X](https://x.com/a/status/1)\n\n— Ana (@ana)", "  ", "Segundo"]})
        self.assertEqual((status, r["added"]), (200, 2))
        note = self.root / fs.DEFAULT_BOOKMARKS_DIR / "X.md"
        self.assertEqual(note.read_text(encoding="utf-8"), "Primero [X](https://x.com/a/status/1)\n— Ana (@ana)\n\nSegundo\n")
        self.call("POST", "/notes/append", {"path": fs.DEFAULT_BOOKMARKS_DIR + "/X.md", "blocks": ["Nuevo"], "where": "start"})
        self.call("POST", "/notes/append", {"path": fs.DEFAULT_BOOKMARKS_DIR + "/X.md", "blocks": ["Último"]})
        self.assertEqual(note.read_text(encoding="utf-8"),
                         "Nuevo\n\nPrimero [X](https://x.com/a/status/1)\n— Ana (@ana)\n\nSegundo\n\nÚltimo\n")
        (self.root / fs.DEFAULT_BOOKMARKS_DIR / "LinkedIn.md").write_text("Post de LinkedIn\n", encoding="utf-8")
        status, r = self.call("GET", "/bookmarks")
        self.assertEqual([n["date"] for n in r["notes"]], ["LinkedIn", "X"])
        x = r["notes"][1]
        self.assertEqual([b["title"] for b in x["blocks"]], ["Nuevo", "Primero [X](https://x.com/a/status/1)", "Segundo", "Último"])
        # a bookmark is processed like a daily note block: into a task
        b = x["blocks"][1]
        status, r = self.call("POST", "/daily/block", {"path": b["path"], "line": b["line"], "lines": b["lines"], "op": "task"})
        self.assertEqual(status, 200)
        self.assertIn("- [ ] Primero [X](https://x.com/a/status/1)", note.read_text(encoding="utf-8"))

    def test_create_at_heading_start(self):
        note = self.root / "Inbox" / "Investigación diaria.md"
        note.write_text("## Mejora\nalgo\n\n## Inbox (debe estar vacío) de prueba\n\n- [ ] vieja\n\n## Otra\n", encoding="utf-8")
        status, t = self.call("POST", "/tasks", {"text": "Nueva #work", "priority": "high", "path": "Inbox/Investigación diaria.md",
                                                 "heading": "inbox", "notes": "💬 Chat · Ana"})
        self.assertEqual((status, t["line"], t["notes"]), (201, 6, "💬 Chat · Ana"))
        self.assertEqual(note.read_text(encoding="utf-8"),
                         "## Mejora\nalgo\n\n## Inbox (debe estar vacío) de prueba\n\n"
                         f"- [ ] Nueva #work ⏫ ➕ {TODAY} 🛫 {TODAY}\n    💬 Chat · Ana\n\n- [ ] vieja\n\n## Otra\n")
        # heading at the end of the file
        note.write_text("## Inbox\n", encoding="utf-8")
        self.call("POST", "/tasks", {"text": "Sola", "path": "Inbox/Investigación diaria.md", "heading": "Inbox"})
        self.assertEqual(note.read_text(encoding="utf-8"), f"## Inbox\n\n- [ ] Sola ➕ {TODAY} 🛫 {TODAY}\n")
        # without the section: at the end of the note
        self.call("POST", "/tasks", {"text": "Fuera", "path": "Inbox/Investigación diaria.md", "heading": "No existe"})
        self.assertTrue(note.read_text(encoding="utf-8").endswith(f"- [ ] Fuera ➕ {TODAY} 🛫 {TODAY}\n"))

    def test_create_in_latest_daily_with_notes(self):
        old = self.root / "Daily_Notes" / "2020-01-02.md"
        old.write_text("Viejo\n", encoding="utf-8")
        (self.root / "Daily_Notes" / "2999-01-01.md").write_text("futuro\n", encoding="utf-8")  # in the future: doesn't count
        status, t = self.call("POST", "/tasks", {"text": "Mirar el mensaje #work", "priority": "high",
                                                 "path": "@ultima-diaria",
                                                 "notes": "Chat: Grupo · Ana\n\n- [ ] no es tarea\nhttps://chat.google.com/x"})
        self.assertEqual((status, t["path"]), (201, "Daily_Notes/2020-01-02.md"))
        self.assertEqual(old.read_text(encoding="utf-8"),
                         f"Viejo\n- [ ] Mirar el mensaje #work ⏫ ➕ {TODAY} 🛫 {TODAY}\n"
                         "    Chat: Grupo · Ana\n    · - [ ] no es tarea\n    https://chat.google.com/x\n")
        self.assertEqual(t["notes"], "Chat: Grupo · Ana\n· - [ ] no es tarea\nhttps://chat.google.com/x")
        daily = self.root / "Daily_Notes" / f"{TODAY}.md"
        daily.write_text("Hoy\n", encoding="utf-8")
        status, t = self.call("POST", "/tasks", {"text": "Otra", "path": "@ultima-diaria"})
        self.assertEqual(t["path"], f"Daily_Notes/{TODAY}.md")


DAILY = """---
tags: diario
---
Secuenciador
- seguir dos caminos
\t- nuevos samples

Una idea suelta

- [ ] Tarea ya hecha tarea
    notas de la tarea
Texto pegado a la tarea

```
código

con hueco
```
"""


class DailyBlockTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name) / "vault"
        (root / "Daily_Notes").mkdir(parents=True)
        (root / "Proyectos").mkdir()
        (root / "Daily_Notes" / "2026-11-02.md").write_text(DAILY, encoding="utf-8")
        (root / "Daily_Notes" / "2026-11-01.md").write_text("Ayer\n", encoding="utf-8")
        (root / "Daily_Notes" / "Otra cosa.md").write_text("no es diaria\n", encoding="utf-8")
        (root / "Proyectos" / "Huerto.md").write_text("# Huerto\n\nIntro\n\n## Ideas\n- vieja\n\n## Final\nfin\n", encoding="utf-8")
        self.root = root
        self.vault = fs.Vault(root, Path(self.tmp.name) / "data", [], "Daily_Notes", "Inbox/Entrada.md")

    def tearDown(self):
        self.tmp.cleanup()

    def blocks(self):
        notes = self.vault.daily_notes(14)
        return {b["title"]: b for b in notes[0]["blocks"]}, notes

    def text(self, rel):
        return (self.root / rel).read_text(encoding="utf-8")

    def test_snooze_hides_until_date_and_comes_back(self):
        by, _ = self.blocks()
        b = by["Una idea suelta"]
        req = {"id": b["id"], "path": b["path"], "line": b["line"], "lines": b["lines"], "op": "snooze", "until": "2999-01-01"}
        self.vault.snooze_block(req)
        by2, _ = self.blocks()
        self.assertNotIn("Una idea suelta", by2)
        self.assertEqual([x["until"] for x in self.vault.snoozed_blocks("Daily_Notes")], ["2999-01-01"])
        self.assertIn("Una idea suelta", self.text("Daily_Notes/2026-11-02.md"))  # the note doesn't change
        self.vault.snooze_block({"id": b["id"], "op": "unsnooze"})
        self.assertIn("Una idea suelta", self.blocks()[0])
        with self.assertRaises(ValueError):
            self.vault.snooze_block({**req, "until": "mañana"})

    def test_snoozed_block_returns_from_old_note_alone(self):
        (self.root / "Daily_Notes" / "2020-01-01.md").write_text("Viejo A\n\nViejo B\n", encoding="utf-8")
        old = [n for n in self.vault.daily_notes(120) if n["date"] == "2020-01-01"][0]["blocks"][1]
        self.vault.snooze_block({"id": old["id"], "path": old["path"], "line": old["line"], "lines": old["lines"],
                                 "op": "snooze", "until": "2020-02-01"})
        notes = self.vault.daily_notes(2)   # the window doesn't reach 2020, but it's already due back
        self.assertEqual([n["date"] for n in notes], ["2026-11-02", "2026-11-01", "2020-01-01"])
        self.assertEqual([b["title"] for b in notes[-1]["blocks"]], ["Viejo B"])
        self.vault.forget_block(old["id"])
        self.assertEqual([n["date"] for n in self.vault.daily_notes(2)], ["2026-11-02", "2026-11-01"])

    def test_scores_show_in_blocks(self):
        b = self.blocks()[0]["Una idea suelta"]
        self.assertNotIn("el", b)
        self.vault.save_scores({b["id"]: {"el": 150, "why": "repetida"}})
        b = self.blocks()[0]["Una idea suelta"]
        self.assertEqual((b["el"], b["elReason"]), (100, "repetida"))
        self.vault.forget_block(b["id"])
        self.assertNotIn("el", self.blocks()[0]["Una idea suelta"])

    def test_block_classes_and_edit_keeps_them(self):
        b = self.blocks()[0]["Una idea suelta"]
        self.vault.save_scores({b["id"]: {"el": 20, "why": "x"}})
        r = self.vault.save_block_classes({b["id"]: {"topic": "Salud", "sub": "Dieta", "sub2": "", "effort": "", "related": [{"id": "t1", "dup": True}]}, "z": {}})
        self.assertEqual(r["saved"], 1)
        want = {"topic": "Salud", "sub": "Dieta", "related": [{"id": "t1", "dup": True}]}
        self.assertEqual(self.blocks()[0]["Una idea suelta"]["cls"], want)
        res = self.vault.block_op({**b, "op": "edit", "text": "Una idea corregida"})
        self.vault.carry_block(b["id"], b["path"], res["line"])
        new = self.blocks()[0]["Una idea corregida"]
        self.assertEqual((new["cls"], new["el"]), (want, 20))
        self.vault.forget_block(new["id"])
        self.assertNotIn("cls", self.blocks()[0]["Una idea corregida"])

    def test_posted_date_of_bookmarks(self):
        d = "@Sistema/Apps/Marcadores"
        self.assertEqual(fs.posted_date(d + "/X.md", ["texto", "— wast3 (@0xWast3) · 2026-12-19"], d), {"added": 1797681600, "posted": True})
        self.assertEqual(fs.posted_date(d + "/LinkedIn.md", ["- [ ] a", "    — Kike · publicado hacia el 2026-11-08 (hace 1 sem)"], d)["added"], 1794139200)
        self.assertEqual(fs.posted_date("Inbox/x.md", ["— a · 2026-12-19"], d), {})
        self.assertEqual(fs.posted_date(d + "/X.md", ["sin fecha"], d), {})

    def test_line_dates(self):
        D, day = fs.LineDates, 86400
        notes: dict = {}
        D.apply(notes, "Daily_Notes/2026-01-01.md", "una frase larga que viene de otra nota\n", day)
        rel = "Inbox/Investigación diaria.md"
        D.apply(notes, rel, "# Hoy\n\n- vieja idea\n", 2 * day)
        notes[rel]["lines"]["vieja idea"].append(1)                              # «that day or earlier»
        D.apply(notes, rel, "hablar con\n\n- vieja idea\n", 5 * day)
        D.apply(notes, rel, "", 5 * day + 5)                                   # emptied for a moment: loses nothing
        D.apply(notes, rel, "hablar con\n\n- vieja idea\n", 5 * day + 9)
        D.apply(notes, rel, "Hablar con Pablo del congreso\n\n* ~~Vieja  idea~~\n  - más\n\nuna frase larga que viene de otra nota", 8 * day)
        d = D(Path(self.tmp.name) / "f.json")
        self.assertEqual(d.of(notes, rel, ["Hablar con Pablo del congreso"]), {"added": 5 * day})
        self.assertEqual(d.of(notes, rel, ["* ~~Vieja  idea~~", "  - más"]), {"added": 2 * day, "addedBefore": True, "grown": 8 * day})
        self.assertEqual(d.of(notes, rel, ["una frase larga que viene de otra nota"])["added"], day)
        self.assertEqual(d.of(notes, rel, ["no está"]), {})
        self.assertEqual(d.of(notes, "otra.md", ["x"]), {})

    def test_dates_are_watched_and_shown(self):
        f = self.root / "Daily_Notes" / "2026-11-01.md"
        os.utime(f, (1000, 1000))
        self.vault.dates.watch(self.vault.watched_notes())
        f.write_text("Ayer\n\notra cosa nueva\n", encoding="utf-8")
        os.utime(f, (90000, 90000))
        self.vault.dates.watch(self.vault.watched_notes())
        got = {b["title"]: b["added"] for b in self.vault.daily_notes(14)[1]["blocks"]}
        self.assertEqual(got, {"Ayer": 1000, "otra cosa nueva": 90000})
        p = self.vault.dates.path
        p.write_text("{roto", encoding="utf-8")
        self.assertNotIn("added", self.vault.daily_notes(14)[1]["blocks"][0])   # the list still shows up
        with self.assertRaises(ValueError):
            os.utime(f, (99000, 99000))
            self.vault.dates.watch(self.vault.watched_notes())
        self.assertEqual(p.read_text(encoding="utf-8"), "{roto")                # and it isn't overwritten

    def test_notifications_pick_tasks(self):
        (self.root / "Inbox").mkdir(exist_ok=True)
        (self.root / "Inbox" / "Investigación diaria.md").write_text("# Hoy\n\n## Inbox 📥\n- [ ] vieja\n\n## Otra\n", encoding="utf-8")
        n = {"id": "reuniones-2026-11-14", "topic": "Reuniones", "date": "2026-11-14", "tag": "reuniones",
             "dest": {"path": "Inbox/Investigación diaria.md", "heading": "Inbox"},
             "items": [{"t": "Comprar piña", "h": "19:05", "g": "Compras"}, {"t": "Secar el pelo", "h": "10:21"},
                       {"t": "Escanear dibujos", "h": "19:51"}, {"t": "   "}]}
        self.vault.save_notification(n)
        self.vault.save_notification(n)                       # repeating doesn't duplicate
        [got] = self.vault.notifications()
        self.assertEqual(len(got["items"]), 3)
        r = self.vault.resolve_notification("reuniones-2026-11-14", ["Comprar piña #reuniones", "Escanear dibujos #reuniones"])
        self.assertEqual(r["done"]["made"], 2)
        self.assertEqual(r["done"]["dropped"], 1)
        txt = self.text("Inbox/Investigación diaria.md")
        self.assertRegex(txt, r"## Inbox 📥\n\n- \[ \] Comprar piña #reuniones .*\n- \[ \] Escanear dibujos #reuniones .*\n\n- \[ \] vieja")
        self.assertEqual(self.vault.notifications(), [])
        self.vault.save_notification(n)                       # already reviewed: doesn't come back
        self.assertEqual(self.vault.notifications(), [])
        self.assertEqual(self.vault.resolve_notification("reuniones-2026-11-14", ["otra"])["created"], [])

    def test_notification_context(self):
        (self.root / "Inbox").mkdir(exist_ok=True)
        (self.root / "Inbox" / "Nota.md").write_text("idea suelta\n", encoding="utf-8")
        self.vault.save_notification({"id": "g", "topic": "Reuniones", "dest": {"path": "Inbox/Nota.md", "where": "start"},
                                      "items": [{"t": "a"}, {"t": "b"}, {"t": "c"}]})
        r = self.vault.save_notification_context("g", {"0": {"c": " Lo pidió  Marta ", "x": "uno\ndos"}, "2": {"x": "tres"}, "9": {"c": "no"}})
        self.assertEqual(r["saved"], 2)
        [n] = self.vault.notifications()
        self.assertEqual([i["c"] for i in n["items"]], ["Lo pidió Marta", "", ""])
        self.assertNotIn("dos", json.dumps(n))                 # the long text goes separately
        self.assertEqual(self.vault.notification_context("g"), {"0": "uno\ndos", "2": "tres"})
        r = self.vault.resolve_notification("g", ["a", "b", "c"], ["Lo pidió Marta\n- [ ] trampa", "", "fin"])
        self.assertEqual([c["text"] for c in r["created"]], ["a", "b", "c"])
        self.assertEqual([c["line"] for c in r["created"]], [1, 4, 5])
        ls = self.text("Inbox/Nota.md").splitlines()
        self.assertEqual((ls[1], ls[2], ls[5]), ("    Lo pidió Marta", "    · - [ ] trampa", "    fin"))
        with self.assertRaises(fs.NotFoundError):
            self.vault.save_notification_context("g", {"0": {"c": "tarde"}})   # already reviewed
        self.assertEqual(self.vault.notification_context("no"), {})

    def test_block_digest(self):
        (self.root / "Inbox").mkdir(exist_ok=True)
        (self.root / "Inbox" / "Nota.md").write_text("un marcador\n\notro\n", encoding="utf-8")
        block = lambda k: self.vault.block_notes(["Inbox/Nota.md"])[0]["blocks"][k]
        self.vault.save_digests({block(0)["id"]: {"title": " De  qué va ", "text": "- uno\n- dos", "link": ""}})
        self.assertEqual(block(0)["digest"], {"title": "De qué va", "text": "- uno\n- dos"})
        self.assertNotIn("digest", block(1))
        self.vault.save_digests({block(0)["id"]: {}})
        self.assertNotIn("digest", block(0))

    def test_notification_subgroups(self):
        self.vault.save_notification({"id": "g", "topic": "Reuniones", "items": [
            {"t": "a", "g": "X"}, {"t": "b", "g": "X"}, {"t": "c", "g": "X", "s": "ya"}, {"t": "d", "g": "Y"}, {"t": "e", "g": "X"}]})
        n = self.vault.group_notification("g", {"0": "Uno", "1": " Dos ", "2": "no", "3": "", "4": "Uno"})
        self.assertEqual([(i["t"], i["s"]) for i in n["items"]], [("a", "Uno"), ("b", "Dos"), ("c", "ya"), ("d", ""), ("e", "Uno")])
        self.vault.save_notification({"id": "h", "topic": "Reuniones", "items": [{"t": t, "g": "X"} for t in "abc"]})
        n = self.vault.group_notification("h", {"0": "Uno", "1": "Dos", "2": "Uno"})
        self.assertEqual([(i["i"], i["s"]) for i in n["items"]], [(0, "Uno"), (2, "Uno"), (1, "Dos")])
        with self.assertRaises(fs.NotFoundError):
            self.vault.group_notification("no", {})

    def test_summaries_add_remove_restore(self):
        before = self.text("Daily_Notes/2026-11-02.md")
        rec = self.vault.save_summary({"id": "abc", "text": "  Hacer   esto ", "path": "P.md", "match": "p.md\nhacer"})
        self.assertEqual(rec["text"], "Hacer esto")
        self.assertEqual(self.vault.summaries()["abc"]["match"], "p.md\nhacer")
        self.vault.remove_summary("abc")
        self.assertEqual(self.vault.summaries(), {})
        self.vault.restore_summary("abc")
        self.assertEqual(self.vault.summaries()["abc"]["text"], "Hacer esto")
        with self.assertRaises(fs.NotFoundError):
            self.vault.restore_summary("abc")               # already set
        with self.assertRaises(fs.NotFoundError):
            self.vault.remove_summary("otra")
        with self.assertRaises(ValueError):
            self.vault.save_summary({"id": "x", "text": "   "})
        self.assertEqual(self.text("Daily_Notes/2026-11-02.md"), before)   # the vault doesn't change

    def test_notification_to_note_start(self):
        (self.root / "Inbox").mkdir(exist_ok=True)
        (self.root / "Inbox" / "Nota.md").write_text("idea suelta\n\n## Más abajo\n", encoding="utf-8")
        self.vault.save_notification({"id": "g", "topic": "Reuniones", "items": [{"t": "a"}, {"t": "b"}],
                                      "dest": {"path": "Inbox/Nota.md", "where": "start"}})
        r = self.vault.resolve_notification("g", ["a #reuniones", "b #reuniones"])
        self.assertEqual([c["line"] for c in r["created"]], [1, 2])
        self.assertTrue(self.text("Inbox/Nota.md").startswith("- [ ] a #reuniones"))
        self.assertIn("🛫", self.text("Inbox/Nota.md").splitlines()[1])
        self.assertIn("\n\nidea suelta\n", self.text("Inbox/Nota.md"))

    def test_notification_discard_and_unknown(self):
        self.vault.save_notification({"id": "x", "topic": "Radares", "items": [{"t": "a"}]})
        self.assertEqual(self.vault.resolve_notification("x", [])["done"]["dropped"], 1)
        with self.assertRaises(fs.NotFoundError):
            self.vault.resolve_notification("nada", [])
        with self.assertRaises(ValueError):
            self.vault.save_notification({"topic": "sin id"})

    def test_list_blocks(self):
        by, notes = self.blocks()
        self.assertEqual([n["date"] for n in notes], ["2026-11-02", "2026-11-01"])
        self.assertEqual(list(by), ["Secuenciador", "Una idea suelta", "Texto pegado a la tarea", "```"])
        self.assertEqual(by["Secuenciador"]["lines"], ["Secuenciador", "- seguir dos caminos", "\t- nuevos samples"])
        self.assertEqual(len(by["```"]["lines"]), 5)   # the code isn't split at the blank line

    def op(self, title, **kw):
        by, _ = self.blocks()
        b = by[title]
        return self.vault.block_op({"path": b["path"], "line": b["line"], "lines": b["lines"], **kw})

    def test_edit(self):
        self.op("Una idea suelta", op="edit", text="Una idea mejor\n- con detalle\n")
        self.assertIn("\nUna idea mejor\n- con detalle\n\n- [ ] Tarea", self.text("Daily_Notes/2026-11-02.md"))

    def test_task(self):
        r = self.op("Secuenciador", op="task")
        self.assertEqual(r["task"]["text"], "Secuenciador")
        self.assertEqual(r["task"]["notes"], "- seguir dos caminos\n    - nuevos samples")
        self.assertIn(f"- [ ] Secuenciador ➕ {TODAY} 🛫 {TODAY}\n    - seguir dos caminos\n        - nuevos samples\n", self.text("Daily_Notes/2026-11-02.md"))

    def test_delete_and_restore(self):
        before = self.text("Daily_Notes/2026-11-02.md")
        r = self.op("Una idea suelta", op="delete")
        after = self.text("Daily_Notes/2026-11-02.md")
        self.assertNotIn("Una idea suelta", after)
        self.assertNotIn("\n\n\n", after)
        self.assertIsNone(self.vault.restore(r["trash"]["id"]))
        self.assertIn("Una idea suelta", self.text("Daily_Notes/2026-11-02.md"))

    def test_move_end_start_heading(self):
        self.op("Una idea suelta", op="move", dest="Proyectos/Huerto", where="heading", heading="Ideas")
        self.assertEqual(self.text("Proyectos/Huerto.md"), "# Huerto\n\nIntro\n\n## Ideas\n- vieja\n\nUna idea suelta\n\n## Final\nfin\n")
        self.op("Secuenciador", op="move", dest="Proyectos/Huerto.md", where="start")
        self.assertTrue(self.text("Proyectos/Huerto.md").startswith("# Huerto\n\nSecuenciador\n- seguir dos caminos\n\t- nuevos samples\n\nIntro"))
        self.op("Texto pegado a la tarea", op="move", dest="Proyectos/Huerto.md", where="end")
        self.assertTrue(self.text("Proyectos/Huerto.md").endswith("fin\n\nTexto pegado a la tarea\n"))
        daily = self.text("Daily_Notes/2026-11-02.md")
        for t in ("Una idea suelta", "Secuenciador", "Texto pegado"):
            self.assertNotIn(t, daily)
        self.assertIn("- [ ] Tarea ya hecha tarea\n    notas de la tarea\n", daily)

    def test_move_to_new_note_in_folder(self):
        r = self.op("Secuenciador", op="move", folder="Proyectos")
        self.assertEqual(r["dest"], "Proyectos/Secuenciador.md")
        self.assertEqual(self.text("Proyectos/Secuenciador.md"), "- seguir dos caminos\n\t- nuevos samples\n")
        r = self.op("Una idea suelta", op="move", folder="Proyectos", name="Secuenciador")
        self.assertEqual(r["dest"], "Proyectos/Secuenciador 2.md")

    def test_default_start(self):
        self.assertEqual(fs.default_start("- [ ] a ➕ 2026-11-03", "2026-11-03"), "- [ ] a ➕ 2026-11-03 🛫 2026-11-03")
        self.assertEqual(fs.default_start("- [ ] a 🛫 2026-12-01", "2026-11-03"), "- [ ] a 🛫 2026-12-01")
        self.assertEqual(fs.default_start("- [ ] a ⏳ 2026-12-01", "2026-11-03"), "- [ ] a ⏳ 2026-12-01")
        self.assertEqual(fs.default_start("- [ ] a #someday", "2026-11-03"), "- [ ] a #someday")

    def test_ids_do_not_depend_on_line(self):
        by, _ = self.blocks()
        before = by["Texto pegado a la tarea"]["id"]
        self.op("Una idea suelta", op="delete")
        by, _ = self.blocks()
        self.assertEqual(by["Texto pegado a la tarea"]["id"], before)

    def test_conflict_when_changed(self):
        by, _ = self.blocks()
        b = by["Una idea suelta"]
        (self.root / "Daily_Notes" / "2026-11-02.md").write_text(DAILY.replace("Una idea suelta", "Cambiada"), encoding="utf-8")
        with self.assertRaises(fs.NotFoundError):
            self.vault.block_op({"path": b["path"], "line": b["line"], "lines": b["lines"], "op": "delete"})


if __name__ == "__main__":
    unittest.main()
