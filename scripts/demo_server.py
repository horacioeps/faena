#!/usr/bin/env python3
"""A Faena server with an invented vault, to try the app without touching yours: python3 scripts/demo_server.py

In the app, open Settings and use the address http://127.0.0.1:8799 and the token «demo».
The vault is a temporary folder: it is deleted when you stop the server (Ctrl+C).
"""
import datetime as dt
import json
import os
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
    ("Preparar la charla del club de lectura #personal", "Personal/Club de lectura", "⏫", 0, 3, "Lectura", "sesion", "ya", "Escribir", 5, "Se queda: es esta semana"),
    ("Pedir presupuesto para pintar la cocina #personal", "Personal/Casa", "🔼", -2, None, "Casa", "rapida", "pronto", "Contactar", 12, "Se queda: hay que hacerlo antes de enero"),
    ("Enviar la factura de diciembre a Taller Norte #work", "Trabajo/Clientes", "🔺", -1, 0, "Clientes", "rapida", "ya", "Pagar o comprar", 2, "Se queda: vence hoy"),
    ("Revisar el borrador del artículo sobre mapas antiguos #work", "Trabajo/Artículo de mapas", "⏫", 0, 6, "Artículos", "sesion", "pronto", "Revisar", 8, "Se queda: tiene fecha"),
    ("Dibujar las tres figuras del artículo #work", "Trabajo/Artículo de mapas", "🔼", 0, None, "Artículos", "dias", "pronto", "Escribir", 10, "Se queda: es parte del artículo"),
    ("Probar el filtro de fechas en la app de recetas #coding", "Código/App de recetas", "🔼", -3, None, "App de recetas", "sesion", "sin_prisa", "Programar", 20, "Se queda: es reciente"),
    ("Mirar cursos de cerámica para otoño #personal", "Personal/Ideas", "🔽", -40, None, "Ocio", "rapida", "sin_prisa", "Decidir", 78, "Zombi: el otoño ya pasó"),
    ("Comprar entradas para el teatro #personal", "Personal/Ideas", None, 0, 9, "Ocio", "rapida", "pronto", "Pagar o comprar", 6, "Se queda: tiene fecha"),
    ("Actualizar las dependencias de la web #coding", "Código/Web", "🔽", -12, None, "Web", "sesion", "sin_prisa", "Programar", 41, "Dudosa: nadie la espera"),
    ("Reservar el tren a Valencia #personal", "Personal/Viaje a Valencia", "⏫", 1, 12, "Viajes", "rapida", "pronto", "Pagar o comprar", 4, "Se queda: sube de precio"),
    ("Escribir el resumen de la reunión de socios #work", "Trabajo/Clientes", None, 2, None, "Clientes", "sesion", "pronto", "Escribir", 15, "Se queda: es de esta semana"),
    ("Ordenar las fotos del verano #personal", "Personal/Ideas", None, None, None, "Ocio", "dias", "sin_prisa", "Organizar", 55, "Dudosa: lleva meses igual"),
]
DAILY = """Una app que diga qué fruta es de temporada en cada provincia

Para la charla: empezar con el mapa que tenía el error a propósito
- buscar la imagen en buena calidad
- pedir permiso al archivo

Llamar a Marta para lo del sábado
"""
DIARY = """## Ideas

Comparar tres editores de mapas libres y quedarse con uno

## Lecturas

Artículo sobre cómo se dibujaban las costas antes del GPS
"""
BOOKMARKS = """Three cheap ways to print a map at home: 1. A plotter from the library, by the hour. 2. Four sheets glued on the back. 3. A copy shop, if you take… [X](https://x.com/example/status/1)
…the file as a PDF at real size. The second one is the most fun with children • use thick paper • leave a centimetre to overlap
— Ana (@example) · 2026-12-20

A list of museums with free images of old maps [LinkedIn](https://www.linkedin.com/feed/update/urn:li:activity:1/)
— Pablo · publicado el 2026-12-18
"""
STRUCTURE = """- Trabajo · 📁 Trabajo
\t- Artículo de mapas · [[Trabajo/Artículo de mapas]]
\t- Clientes · [[Trabajo/Clientes]]
- Personal · 📁 Personal
\t- Viaje a Valencia · [[Personal/Viaje a Valencia]]
- Código · 📁 Código
"""


def call(path, body=None):
    r = urllib.request.Request(f"http://127.0.0.1:{PORT}{path}", json.dumps(body).encode() if body is not None else None,
                               {"Authorization": "Bearer demo", "Content-Type": "application/json"})
    return json.load(urllib.request.urlopen(r, timeout=10))


def write_vault(root):
    notes = {}
    for text, note, prio, start, due, *_ in TASKS:
        line = f"- [ ] {text}" + (f" {prio}" if prio else "") + f" ➕ {day(min(start or 0, 0) - 1)}"
        line += (f" 🛫 {day(start)}" if start is not None else "") + (f" 📅 {day(due)}" if due is not None else "")
        notes.setdefault(note, []).append(line)
    files = {f"{n}.md": f"# {n.split('/')[-1]}\n\n" + "\n".join(ls) + "\n" for n, ls in notes.items()}
    files[f"Daily_Notes/{day(0)}.md"] = DAILY
    files["Inbox/Investigación diaria.md"] = DIARY
    files["@Sistema/Apps/Faena/Áreas y proyectos.md"] = STRUCTURE
    files["@Sistema/Apps/Marcadores/X.md"] = BOOKMARKS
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
    call("/notifications", {"id": "demo-1", "topic": "Reuniones", "title": "Reunión de socios", "date": day(-1), "source": "Reuniones",
                            "tag": "work", "items": [{"t": "Mandar el calendario de enero a los socios", "h": "10:20", "g": "Clientes"},
                                                     {"t": "Pedir dos presupuestos de imprenta", "h": "10:45", "g": "Clientes"}]})
    call("/notifications/context", {"id": "demo-1", "items": {
        "0": {"c": "Lo pidió Marta: los socios quieren ver las fechas de enero antes de reservar la sala.",
              "x": "[10:18] Entonces, ¿cuándo quedamos en enero?\n[10:20] Mándales el calendario y que elijan, que luego la sala se llena.\n"
                   "[10:21] Vale, lo mando esta tarde."},
        "1": {"c": "Para el folleto de primavera; el de siempre ha subido el precio.", "x": "[10:45] Pide al menos dos precios."}}})
    first = next(b for n in call("/bookmarks")["notes"] for b in n["blocks"])
    call("/daily/digest", {"items": {first["id"]: {"title": "Tres maneras baratas de imprimir un mapa en casa",
         "text": "- Usar por horas el plóter de una biblioteca.\n- Imprimir cuatro hojas y pegarlas por detrás.\n"
                 "- Llevar a una copistería el PDF a tamaño real."}}})


def main():
    with tempfile.TemporaryDirectory(prefix="faena-demo-") as tmp:
        root = Path(tmp) / "vault"
        write_vault(root)
        env = dict(os.environ, FAENA_VAULT=str(root), FAENA_TOKEN="demo", FAENA_PORT=PORT, FAENA_DATA=f"{tmp}/data",
                   FAENA_SYNC_DB="/nonexistent")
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
