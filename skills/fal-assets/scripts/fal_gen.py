#!/usr/bin/env python3
"""fal.ai — génération et retouche d'assets graphiques (queue API, stdlib seulement).

Clé : FAL_KEY dans l'environnement, sinon ~/.claude/fal-credentials.json {"api_key": "...", "budget_usd": 15}.
Registre des dépenses : ~/.claude/fal-usage.jsonl (une ligne par appel, coût estimé via l'API pricing).

Usage :
  fal_gen.py gen "prompt" [--model draft|std|pro|vector|illus|text|typo|ultra] [--ratio 16:9] [--size WxH|2K] [-n 2] [-o out] [--format png] [--arg k=v ...]
  fal_gen.py edit "instruction" -i a.png [b.png ...] [--model std|pro|kontext|recraft] [-o out]
  fal_gen.py rembg in.png [-o out.png]
  fal_gen.py upscale in.png [-o out.png]
  fal_gen.py vectorize in.png [-o out.svg]
  fal_gen.py run <endpoint> --json '{...}' [-i fichier ...] [--image-field image_urls] [-o out]
  fal_gen.py schema <endpoint>        # champs d'entrée (OpenAPI fal)
  fal_gen.py price <endpoint> [...]   # prix unitaire
  fal_gen.py budget                   # dépensé / restant d'après le registre

Sortie : chemins des fichiers sauvés (défaut ~/Downloads/fal_<modèle>_<horodatage>_<i>.<ext>) puis une ligne coût.
"""
from __future__ import annotations

import argparse
import base64
import json
import mimetypes
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime
from pathlib import Path

QUEUE_BASE = "https://queue.fal.run"
API_BASE = "https://api.fal.ai/v1"
OPENAPI_URL = "https://fal.ai/api/openapi/queue/openapi.json?endpoint_id="
CREDENTIALS = Path.home() / ".claude" / "fal-credentials.json"
LEDGER = Path.home() / ".claude" / "fal-usage.jsonl"
DEFAULT_OUT_DIR = Path.home() / "Downloads"
POLL_TIMEOUT_S = 600
WARN_RATIO = 0.8
DEFAULT_VIDEO_SECONDS = 5  # durée par défaut des endpoints vidéo fal quand ni la sortie ni la requête ne la donnent

# Alias -> (endpoint, champ image, famille de taille, arguments fixes)
# famille : "image_size" (preset ou {width,height}) | "aspect_ratio" (+ resolution 0.5K/1K/2K/4K) | None
GEN_MODELS = {
    "draft": ("fal-ai/flux/schnell", None, "image_size", {}),
    "std": ("fal-ai/nano-banana-2", None, "aspect_ratio", {}),
    "pro": ("fal-ai/nano-banana-pro", None, "aspect_ratio", {}),
    "vector": ("fal-ai/recraft/v3/text-to-image", None, "image_size", {"style": "vector_illustration"}),
    "illus": ("fal-ai/recraft/v3/text-to-image", None, "image_size", {"style": "digital_illustration"}),
    "text": ("fal-ai/ideogram/v3", None, "image_size", {}),
    "typo": ("openai/gpt-image-2", None, "image_size", {"quality": "medium"}),
    "ultra": ("fal-ai/flux-pro/v1.1-ultra", None, "aspect_ratio", {}),
}
EDIT_MODELS = {
    "std": ("fal-ai/nano-banana-2/edit", "image_urls", "aspect_ratio", {}),
    "pro": ("fal-ai/nano-banana-pro/edit", "image_urls", "aspect_ratio", {}),
    "kontext": ("fal-ai/flux-pro/kontext", "image_url", None, {}),
    "recraft": ("fal-ai/recraft/v3/image-to-image", "image_url", None, {}),
}
TOOL_MODELS = {
    "rembg": ("fal-ai/bria/background/remove", "image_url"),
    "upscale": ("fal-ai/recraft/upscale/crisp", "image_url"),
    "vectorize": ("fal-ai/recraft/vectorize", "image_url"),
}
RATIO_TO_PRESET = {
    "1:1": "square_hd", "4:3": "landscape_4_3", "3:4": "portrait_4_3",
    "16:9": "landscape_16_9", "9:16": "portrait_16_9",
}
# Multiplicateurs de prix connus (page du modèle, 2026-09-22) — l'API pricing ne renvoie que le tarif de base.
RESOLUTION_MULT = {"0.5K": 0.75, "1K": 1.0, "2K": 1.5, "4K": 2.0}
# openai/gpt-image-2 est facturé en "units" opaques : tarif 1024x1024 par qualité (page du modèle, 2026-09-22).
GPT_IMAGE_2_USD = {"low": 0.006, "medium": 0.053, "high": 0.211, "auto": 0.211}


def die(msg: str, code: int = 2) -> None:
    print(f"fal_gen: {msg}", file=sys.stderr)
    sys.exit(code)


def load_config() -> dict:
    cfg = {}
    if CREDENTIALS.exists():
        try:
            cfg = json.loads(CREDENTIALS.read_text())
        except json.JSONDecodeError as e:
            die(f"{CREDENTIALS} illisible : {e}")
    key = os.environ.get("FAL_KEY")
    if not key:
        key = cfg.get("api_key")
    if not key:
        die(f"clé absente : exporter FAL_KEY ou écrire {CREDENTIALS} {{\"api_key\": \"...\", \"budget_usd\": 15}}")
    budget = cfg.get("budget_usd")
    if budget is None:
        die(f"budget_usd absent de {CREDENTIALS} (le garde-fou budget en dépend)")
    return {"key": key, "budget": float(budget)}


def http(method: str, url: str, key: str, body: dict | None = None, timeout: int = 120) -> dict:
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Authorization", f"Key {key}")
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            raw = r.read()
    except urllib.error.HTTPError as e:
        raw = e.read().decode(errors="replace")
        die(f"HTTP {e.code} sur {method} {url}\n{raw[:2000]}", 1)
    return json.loads(raw) if raw else {}


def download(url: str, key: str) -> tuple[bytes, str]:
    if url.startswith("data:"):
        head, b64 = url.split(",", 1)
        return base64.b64decode(b64), head[5:].split(";")[0]
    req = urllib.request.Request(url)
    with urllib.request.urlopen(req, timeout=300) as r:
        return r.read(), r.headers.get("Content-Type", "")


def to_data_uri(path_or_url: str) -> str:
    if re.match(r"^(https?:|data:)", path_or_url):
        return path_or_url
    p = Path(path_or_url).expanduser()
    if not p.is_file():
        die(f"fichier introuvable : {p}")
    mime = mimetypes.guess_type(p.name)[0] or "application/octet-stream"
    raw = p.read_bytes()
    if len(raw) > 8 * 1024 * 1024:
        print(f"fal_gen: attention, {p.name} fait {len(raw) / 1e6:.1f} Mo (inline base64)", file=sys.stderr)
    return f"data:{mime};base64,{base64.b64encode(raw).decode()}"


# ---------------------------------------------------------------- budget

def ledger_total() -> float:
    if not LEDGER.exists():
        return 0.0
    total = 0.0
    for line in LEDGER.read_text().splitlines():
        if line.strip():
            total += float(json.loads(line).get("cost_usd") or 0)
    return total


def ledger_append(entry: dict) -> None:
    with LEDGER.open("a") as f:
        f.write(json.dumps(entry, ensure_ascii=False) + "\n")


def check_budget(cfg: dict, force: bool) -> float:
    spent = ledger_total()
    if spent >= cfg["budget"] and not force:
        die(f"budget épuisé d'après le registre : {spent:.3f} $ / {cfg['budget']:.2f} $ "
            f"(vérifier sur fal.ai/dashboard, augmenter budget_usd dans {CREDENTIALS}, ou --force)")
    if spent >= WARN_RATIO * cfg["budget"]:
        print(f"fal_gen: attention, {spent:.2f} $ dépensés sur {cfg['budget']:.2f} $", file=sys.stderr)
    return spent


def unit_price(endpoint: str, key: str) -> tuple[float | None, str]:
    q = urllib.parse.urlencode({"endpoint_id": endpoint})
    res = http("GET", f"{API_BASE}/models/pricing?{q}", key)
    for p in res.get("prices", []):
        if p["endpoint_id"] == endpoint:
            return float(p["unit_price"]), p["unit"]
    return None, "?"


def output_seconds(o: dict, args: dict) -> float:
    """Durée facturée d'une sortie vidéo/audio : durée renvoyée par fal, sinon durée demandée, sinon défaut des endpoints vidéo."""
    for v in (o.get("duration"), args.get("duration")):
        m = re.match(r"^\s*(\d+(?:\.\d+)?)", str(v)) if v is not None else None
        if m:
            return float(m.group(1))
    return DEFAULT_VIDEO_SECONDS


def estimate_cost(endpoint: str, args: dict, outputs: list[dict], key: str) -> tuple[float | None, str]:
    """Coût estimé d'un appel : tarif unitaire × quantité, corrigé des multiplicateurs connus."""
    if endpoint.startswith("openai/gpt-image-2"):
        n = max(1, int(args.get("num_images", 1)))
        return n * GPT_IMAGE_2_USD.get(str(args.get("quality", "high")), GPT_IMAGE_2_USD["high"]), "gpt-image-2 grille 1024²"
    price, unit = unit_price(endpoint, key)
    if price is None:
        return None, "tarif inconnu"
    if unit == "megapixels":
        mp = sum((o.get("width") or 1024) * (o.get("height") or 1024) for o in outputs) / 1e6
        return price * mp, f"{mp:.2f} MP × {price}"
    if unit.startswith("second"):
        secs = sum(output_seconds(o, args) for o in outputs) or output_seconds({}, args)
        return price * secs, f"{secs:g} s × {price}"
    n = max(1, len(outputs) or int(args.get("num_images", 1)))
    mult = 1.0
    if "nano-banana" in endpoint:
        mult = RESOLUTION_MULT.get(str(args.get("resolution", "1K")), 1.0)
    if endpoint == "fal-ai/recraft/v3/text-to-image" and str(args.get("style", "")).startswith("vector"):
        mult = 2.0
    return price * n * mult, f"{n} × {price}" + (f" × {mult}" if mult != 1.0 else "")


# ---------------------------------------------------------------- queue

def submit_and_wait(endpoint: str, args: dict, key: str, verbose: bool) -> dict:
    sub = http("POST", f"{QUEUE_BASE}/{endpoint}", key, args)
    status_url, response_url = sub.get("status_url"), sub.get("response_url")
    if not status_url or not response_url:
        die(f"réponse de soumission inattendue : {json.dumps(sub)[:500]}", 1)
    t0, delay = time.time(), 1.0
    while True:
        st = http("GET", f"{status_url}?logs=1", key)
        s = st.get("status")
        if verbose:
            for lg in st.get("logs") or []:
                print(f"  [{lg.get('level', 'log')}] {lg.get('message', '')}", file=sys.stderr)
        if s == "COMPLETED":
            break
        if st.get("error") or s in ("FAILED", "ERROR"):
            die(f"échec côté fal : {json.dumps(st)[:1000]}", 1)
        if time.time() - t0 > POLL_TIMEOUT_S:
            die(f"timeout après {POLL_TIMEOUT_S}s (request_id {sub.get('request_id')})", 1)
        time.sleep(delay)
        delay = min(delay * 1.5, 4.0)
    return http("GET", response_url, key)


def collect_outputs(result: dict) -> list[dict]:
    outs = []
    for k in ("images", "image", "video", "output"):
        v = result.get(k)
        if isinstance(v, dict) and v.get("url"):
            outs.append(v)
        elif isinstance(v, list):
            outs.extend(o for o in v if isinstance(o, dict) and o.get("url"))
    return outs


def ext_for(o: dict) -> str:
    ct = (o.get("content_type") or "").split(";")[0]
    table = {"image/png": "png", "image/jpeg": "jpg", "image/webp": "webp", "image/svg+xml": "svg", "video/mp4": "mp4"}
    if ct in table:
        return table[ct]
    m = re.search(r"\.(png|jpe?g|webp|svg|mp4|gif)(\?|$)", o.get("url", ""), re.I)
    if not m:
        return "bin"
    e = m.group(1).lower()
    return "jpg" if e == "jpeg" else e


def save_outputs(outs: list[dict], endpoint: str, out: str | None, key: str) -> list[str]:
    slug = re.sub(r"[^a-z0-9]+", "-", endpoint.split("/", 1)[-1].lower()).strip("-")
    stamp = datetime.now().strftime("%Y%m%d_%H%M%S")
    paths = []
    for i, o in enumerate(outs, 1):
        data, ct = download(o["url"], key)
        if not o.get("content_type") and ct:
            o["content_type"] = ct
        ext = ext_for(o)
        if out and (len(outs) == 1 and not out.endswith("/") and not Path(out).expanduser().is_dir()):
            p = Path(out).expanduser()
            if not p.suffix:
                p = p.with_suffix("." + ext)
        else:
            d = Path(out).expanduser() if out else DEFAULT_OUT_DIR
            d.mkdir(parents=True, exist_ok=True)
            p = d / f"fal_{slug}_{stamp}_{i}.{ext}"
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(data)
        paths.append(str(p))
    return paths


def run_endpoint(endpoint: str, args: dict, out: str | None, cfg: dict, force: bool, verbose: bool) -> None:
    check_budget(cfg, force)
    if verbose:
        shown = {k: (v[:60] + "…" if isinstance(v, str) and v.startswith("data:") else v) for k, v in args.items()}
        print(f"→ {endpoint} {json.dumps(shown, ensure_ascii=False)}", file=sys.stderr)
    t0 = time.time()
    result = submit_and_wait(endpoint, args, cfg["key"], verbose)
    outs = collect_outputs(result)
    if not outs:
        print(json.dumps(result, ensure_ascii=False)[:3000])
        die("aucun fichier dans la réponse (voir JSON ci-dessus)", 1)
    paths = save_outputs(outs, endpoint, out, cfg["key"])
    cost, how = estimate_cost(endpoint, args, outs, cfg["key"])
    ledger_append({
        "ts": datetime.now().astimezone().isoformat(timespec="seconds"),
        "endpoint": endpoint,
        "n": len(outs),
        "cost_usd": round(cost, 4) if cost is not None else None,
        "cost_basis": how,
        "seed": result.get("seed"),
        "paths": paths,
        "prompt": (args.get("prompt") or "")[:200],
    })
    for p in paths:
        print(f"saved: {p}")
    if result.get("seed") is not None:
        print(f"seed: {result['seed']}")
    if result.get("description"):
        print(f"description: {str(result['description'])[:300]}")
    spent = ledger_total()
    cost_s = f"{cost:.3f} $" if cost is not None else "inconnu"
    print(f"cost ≈ {cost_s} ({how}) | spent ≈ {spent:.3f} $ / {cfg['budget']:.2f} $ | {time.time() - t0:.0f}s")


# ---------------------------------------------------------------- args helpers

def parse_kv(items: list[str]) -> dict:
    d = {}
    for it in items or []:
        if "=" not in it:
            die(f"--arg attend k=v, reçu : {it}")
        k, v = it.split("=", 1)
        try:
            d[k] = json.loads(v)
        except json.JSONDecodeError:
            d[k] = v
    return d


def apply_size(args: dict, family: str | None, ratio: str | None, size: str | None) -> None:
    if family == "image_size":
        if size and re.match(r"^\d+x\d+$", size):
            w, h = size.lower().split("x")
            args["image_size"] = {"width": int(w), "height": int(h)}
        elif size:
            args["image_size"] = size
        elif ratio:
            if ratio not in RATIO_TO_PRESET:
                die(f"ratio {ratio} sans preset image_size ; utiliser --size WxH ({', '.join(RATIO_TO_PRESET)})")
            args["image_size"] = RATIO_TO_PRESET[ratio]
    elif family == "aspect_ratio":
        if ratio:
            args["aspect_ratio"] = ratio
        if size:
            args["resolution"] = size.upper()


def add_common(p: argparse.ArgumentParser) -> None:
    p.add_argument("-o", "--output", help="fichier (1 image) ou dossier de sortie ; défaut ~/Downloads")
    p.add_argument("--arg", action="append", metavar="k=v", help="paramètre brut du modèle (JSON accepté), répétable")
    p.add_argument("--force", action="store_true", help="ignorer le garde-fou budget")
    p.add_argument("-v", "--verbose", action="store_true")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sp = ap.add_subparsers(dest="cmd", required=True)

    g = sp.add_parser("gen", help="texte → image")
    g.add_argument("prompt")
    g.add_argument("--model", default="std", choices=sorted(GEN_MODELS))
    g.add_argument("--ratio", help="1:1 16:9 9:16 4:3 3:4 (aspect_ratio : aussi 21:9 3:2 2:3 4:5 5:4)")
    g.add_argument("--size", help="WxH (famille image_size) ou 0.5K/1K/2K/4K (nano-banana)")
    g.add_argument("-n", type=int, default=1, help="num_images")
    g.add_argument("--format", choices=["png", "jpeg", "webp"], help="output_format")
    g.add_argument("--style", help="style Recraft (ex. vector_illustration/line_art) ou Ideogram")
    g.add_argument("--seed", type=int)
    add_common(g)

    e = sp.add_parser("edit", help="image(s) + instruction → image")
    e.add_argument("prompt")
    e.add_argument("-i", "--image", nargs="+", required=True, help="fichiers locaux ou URLs")
    e.add_argument("--model", default="std", choices=sorted(EDIT_MODELS))
    e.add_argument("--ratio")
    e.add_argument("--size")
    e.add_argument("-n", type=int, default=1)
    e.add_argument("--format", choices=["png", "jpeg", "webp"])
    e.add_argument("--seed", type=int)
    add_common(e)

    for name, help_ in (("rembg", "détourage (fond transparent)"), ("upscale", "agrandissement net"), ("vectorize", "raster → SVG")):
        t = sp.add_parser(name, help=help_)
        t.add_argument("image")
        add_common(t)

    r = sp.add_parser("run", help="endpoint quelconque avec arguments JSON")
    r.add_argument("endpoint")
    r.add_argument("--json", default="{}", help="arguments du modèle")
    r.add_argument("-i", "--image", nargs="*", help="fichiers locaux → data URI")
    r.add_argument("--image-field", help="nom du champ image (défaut : image_url si 1 fichier, sinon image_urls)")
    add_common(r)

    s = sp.add_parser("schema", help="champs d'entrée d'un endpoint")
    s.add_argument("endpoint")

    pr = sp.add_parser("price", help="tarif unitaire")
    pr.add_argument("endpoint", nargs="+")

    sp.add_parser("budget", help="dépensé / restant")

    a = ap.parse_args()

    if a.cmd == "schema":
        with urllib.request.urlopen(OPENAPI_URL + urllib.parse.quote(a.endpoint, safe="/"), timeout=30) as resp:
            spec = json.load(resp)
        for name, sch in spec.get("components", {}).get("schemas", {}).items():
            if not name.endswith("Input"):
                continue
            req = set(sch.get("required", []))
            for k, v in sch.get("properties", {}).items():
                typ = v.get("type") or "|".join(str(x.get("type", x.get("$ref", "?")).split("/")[-1]) for x in v.get("anyOf", [])) or "?"
                enum = f" {v['enum']}" if v.get("enum") else ""
                dflt = f" default={json.dumps(v['default'])}" if "default" in v else ""
                print(f"{'*' if k in req else ' '} {k}: {typ}{enum}{dflt}")
        return

    cfg = load_config()

    if a.cmd == "budget":
        spent = ledger_total()
        print(f"spent ≈ {spent:.3f} $ / {cfg['budget']:.2f} $ — reste ≈ {cfg['budget'] - spent:.3f} $ (registre {LEDGER}, estimation ; solde réel : fal.ai/dashboard)")
        return

    if a.cmd == "price":
        q = urllib.parse.urlencode([("endpoint_id", x) for x in a.endpoint])
        for p in http("GET", f"{API_BASE}/models/pricing?{q}", cfg["key"]).get("prices", []):
            print(f"{p['endpoint_id']}: {p['unit_price']} $ / {p['unit']}")
        return

    extra = parse_kv(a.arg)

    if a.cmd == "gen":
        endpoint, _, family, fixed = GEN_MODELS[a.model]
        args = {"prompt": a.prompt, **fixed}
        apply_size(args, family, a.ratio, a.size)
        if a.n != 1:
            args["num_images"] = a.n
        if a.format:
            args["output_format"] = a.format
        if a.style:
            args["style"] = a.style
        if a.seed is not None:
            args["seed"] = a.seed
        args.update(extra)
        run_endpoint(endpoint, args, a.output, cfg, a.force, a.verbose)

    elif a.cmd == "edit":
        endpoint, field, family, fixed = EDIT_MODELS[a.model]
        uris = [to_data_uri(x) for x in a.image]
        if field == "image_url" and len(uris) > 1:
            die(f"{endpoint} n'accepte qu'une image (champ image_url)")
        args = {"prompt": a.prompt, field: uris if field == "image_urls" else uris[0], **fixed}
        apply_size(args, family, a.ratio, a.size)
        if a.n != 1:
            args["num_images"] = a.n
        if a.format:
            args["output_format"] = a.format
        if a.seed is not None:
            args["seed"] = a.seed
        args.update(extra)
        run_endpoint(endpoint, args, a.output, cfg, a.force, a.verbose)

    elif a.cmd in TOOL_MODELS:
        endpoint, field = TOOL_MODELS[a.cmd]
        args = {field: to_data_uri(a.image), **extra}
        run_endpoint(endpoint, args, a.output, cfg, a.force, a.verbose)

    elif a.cmd == "run":
        try:
            args = json.loads(a.json)
        except json.JSONDecodeError as ex:
            die(f"--json invalide : {ex}")
        if a.image:
            uris = [to_data_uri(x) for x in a.image]
            field = a.image_field or ("image_url" if len(uris) == 1 else "image_urls")
            args[field] = uris if field.endswith("s") else uris[0]
        args.update(extra)
        run_endpoint(a.endpoint, args, a.output, cfg, a.force, a.verbose)


if __name__ == "__main__":
    main()
