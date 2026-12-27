#!/usr/bin/env python3
"""Task covers with the OpenAI image API (black line drawing, thick stroke, white background, no text). Runs on the Mac:

    python3 generar.py conceptos.json [--solo ID…] [--prueba]

`conceptos.json`: {task id: "what to draw", in English}. Each image is downscaled to a 512 px JPEG and
uploaded to Faena (`POST /covers`); the OpenAI key and the token (API_KEY_OPEN_AI and FAENA_TOKEN) come from the environment or from
~/.cursor/secrets.env, without printing them; the server address, from FAENA_SERVER.
At the end it reports the cost based on the tokens returned by the API."""
import argparse, base64, json, os, subprocess, sys, tempfile, urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

MODELO = "gpt-image-2.5-sunburst"
SERVIDOR = os.environ.get("FAENA_SERVER", "")
# Price per million tokens (December 2026, according to third parties): text input and image output.
PRECIO_ENTRADA, PRECIO_SALIDA = 5.0, 30.0

ESTILO = (
    "Minimal technical line drawing in the style of a scientific instrument diagram. "
    "Pure black strokes on a pure white background. Compass-and-ruler geometric precision, "
    "generous empty white space, perfectly centered square composition. "
    "Absolutely no text, no letters, no numbers, no labels. "
    "No shading, no gradients, no colour, no texture, no drop shadows. Sober and restrained."
)
TRAZO = ("Thick bold uniform contour throughout, as if drawn with a broad marker. Poster weight, high presence, "
         "still a single flat black line with no fill. It must read clearly at 60 pixels.")


def secreto(nombre: str) -> str:
    if os.environ.get(nombre):
        return os.environ[nombre]
    for l in (Path.home() / ".cursor/secrets.env").read_text(encoding="utf-8").splitlines():
        n, _, v = l.strip().removeprefix("export ").partition("=")
        if n.strip() == nombre and v.strip():
            return v.strip().strip("\"'")
    sys.exit(f"Falta {nombre} en ~/.cursor/secrets.env")


def pedir(url: str, datos: dict, token: str, timeout: int = 300) -> dict:
    req = urllib.request.Request(url, data=json.dumps(datos).encode(), method="POST",
                                 headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.load(r)


def una(tid: str, concepto: str, clave: str, token: str, prueba: bool) -> tuple[str, str, dict]:
    r = pedir("https://api.openai.com/v1/images/generations",
              {"model": MODELO, "prompt": f"{concepto}\n\n{TRAZO}\n\n{ESTILO}", "size": "1024x1024", "n": 1}, clave)
    png = base64.b64decode(r["data"][0]["b64_json"])
    with tempfile.TemporaryDirectory() as d:
        a, b = Path(d, "a.png"), Path(d, "b.jpg")
        a.write_bytes(png)
        subprocess.run(["sips", "-Z", "512", "-s", "format", "jpeg", "-s", "formatOptions", "85", str(a), "--out", str(b)],
                       check=True, capture_output=True)
        jpg = b.read_bytes()
    if prueba:
        out = Path(tempfile.gettempdir(), f"caratula-{tid}.jpg")
        out.write_bytes(jpg)
        return tid, str(out), r.get("usage", {})
    s = pedir(SERVIDOR + "/covers", {"id": tid, "image": base64.b64encode(jpg).decode(), "concept": concepto,
                                     "by": f"{MODELO} prueba 2026-12-21"}, token, 60)
    return tid, s["file"], r.get("usage", {})


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("conceptos")
    ap.add_argument("--solo", nargs="*")
    ap.add_argument("--prueba", action="store_true", help="no sube nada: deja los JPEG en la carpeta temporal")
    a = ap.parse_args()
    conceptos = json.loads(Path(a.conceptos).read_text(encoding="utf-8"))
    if a.solo:
        conceptos = {k: v for k, v in conceptos.items() if k in a.solo}
    clave, token = secreto("API_KEY_OPEN_AI"), secreto("FAENA_TOKEN")
    entrada = salida = 0
    with ThreadPoolExecutor(max_workers=5) as ex:
        futs = {ex.submit(una, k, v, clave, token, a.prueba): k for k, v in conceptos.items()}
        for f, k in futs.items():
            try:
                tid, res, u = f.result()
                entrada += u.get("input_tokens", 0)
                salida += u.get("output_tokens", 0)
                print(f"  {tid}: {res} ({u.get('output_tokens', '?')} tokens de imagen)")
            except Exception as e:  # one that fails doesn't stop the others
                print(f"  {k}: ERROR {type(e).__name__}: {str(e)[:200]}")
    coste = entrada / 1e6 * PRECIO_ENTRADA + salida / 1e6 * PRECIO_SALIDA
    print(f"{len(conceptos)} carátulas · {entrada} tokens de entrada, {salida} de salida · ≈ {coste:.3f} $")


if __name__ == "__main__":
    main()
