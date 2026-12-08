#!/usr/bin/env python3
"""browser-reaper — ferme les navigateurs headless / pilotés restés inactifs.

Lancé par launchd toutes les 5 min (agent fr.caracole.browser-reaper). À chaque passage :
  1. repère les processus racines de navigateur automatisés : binaire Chrome/Chromium/
     chrome-headless-shell lancé avec --headless, --enable-automation ou
     --remote-debugging-pipe (Playwright, Puppeteer, HyperFrames, chrome-devtools-mcp,
     agent-browser). Le Chrome de l'utilisateur (aucun de ces drapeaux) n'est jamais visé ;
  2. mesure le temps CPU cumulé de l'arbre (racine + processus --type=…) depuis le passage
     précédent : au-dessus de idle_cpu_percent, l'arbre est « actif » ;
  3. ferme (SIGTERM puis SIGKILL après 3 s) l'arbre inactif depuis idle_minutes, ou âgé de
     plus de max_age_hours. Si son lanceur est un démon orphelin (ppid 1) listé dans
     orphan_launchers (ex. « hyperframes preview »), le lanceur est fermé aussi, sauf si un
     client est connecté à l'un de ses ports d'écoute : dans ce cas rien n'est touché.

Après une veille (écart entre deux passages > 3 intervalles), le compteur d'inactivité
repart de zéro pour ne pas tout fermer au réveil.

Usage : browser-reaper.py [--dry-run]       (--dry-run : affiche les décisions, ne tue rien)
Coupure : touch ~/.claude/browser-reaper.off
Installation : cp scripts/browser-reaper.plist ~/Library/LaunchAgents/fr.caracole.browser-reaper.plist
  && launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/fr.caracole.browser-reaper.plist
Réglages : scripts/browser-reaper.json. État : ~/.claude/state/browser-reaper.json, journal
~/.claude/state/browser-reaper.log.
Variables de test : BROWSER_REAPER_PS_FILE (sortie ps simulée), BROWSER_REAPER_NOW (epoch),
BROWSER_REAPER_STATE, BROWSER_REAPER_CONFIG, BROWSER_REAPER_LOG, BROWSER_REAPER_ONLY_PID (ne vise
que ce pid). Avec BROWSER_REAPER_PS_FILE, aucun signal n'est envoyé (les pid sont factices).
"""
from __future__ import annotations

import json
import os
import re
import signal
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path

HOME = Path.home()
HERE = Path(__file__).resolve().parent
OFF_FLAG = HOME / ".claude" / "browser-reaper.off"
CONFIG = Path(os.environ.get("BROWSER_REAPER_CONFIG", HERE / "browser-reaper.json"))
STATE = Path(os.environ.get("BROWSER_REAPER_STATE", HOME / ".claude/state/browser-reaper.json"))
LOG = Path(os.environ.get("BROWSER_REAPER_LOG", HOME / ".claude/state/browser-reaper.log"))
INTERVAL_S = 300  # doit suivre StartInterval du plist
LOG_KEEP = 500

BROWSER_NAMES = re.compile(
    r"^(chrome-headless-shell|headless_shell|chrome|chromium|google chrome( for testing| canary| beta| dev)?)$",
    re.IGNORECASE,
)
AUTOMATION_FLAGS = ("--headless", "--enable-automation", "--remote-debugging-pipe")


def parse_cputime(s: str) -> float:
    """ps `time` : [jours-]hh:mm:ss.cc ou mm:ss.cc → secondes."""
    days = 0
    if "-" in s:
        d, s = s.split("-", 1)
        days = int(d)
    secs = 0.0
    for part in s.split(":"):
        secs = secs * 60 + float(part)
    return days * 86400 + secs


def read_ps() -> list[dict]:
    fake = os.environ.get("BROWSER_REAPER_PS_FILE")
    if fake:
        out = Path(fake).read_text()
    else:
        out = subprocess.run(
            ["ps", "-axww", "-o", "pid=,ppid=,lstart=,time=,command="],
            capture_output=True, text=True, env={**os.environ, "LC_ALL": "C"}, check=True,
        ).stdout
    procs = []
    for line in out.splitlines():
        tok = line.split(None, 8)
        if len(tok) < 9:
            continue
        pid, ppid = int(tok[0]), int(tok[1])
        lstart = " ".join(tok[2:7])
        cputime, command = tok[7], tok[8]
        try:
            start = datetime.strptime(lstart, "%a %b %d %H:%M:%S %Y").timestamp()
        except ValueError:
            continue
        procs.append({"pid": pid, "ppid": ppid, "start": start, "lstart": lstart,
                      "cpu": parse_cputime(cputime), "cmd": command})
    return procs


def is_browser_root(cmd: str) -> bool:
    if " --type=" in cmd:
        return False
    head = cmd.split(" --", 1)[0].rstrip()
    if not BROWSER_NAMES.match(os.path.basename(head)):
        return False
    return any(f in cmd for f in AUTOMATION_FLAGS)


def descendants(root: int, children: dict[int, list[dict]]) -> list[dict]:
    out, stack = [], [root]
    while stack:
        for c in children.get(stack.pop(), []):
            out.append(c)
            stack.append(c["pid"])
    return out


def has_clients(pid: int) -> bool:
    """Vrai si un client est connecté à l'un des ports TCP sur lesquels `pid` écoute."""
    def lsof(state: str) -> list[str]:
        r = subprocess.run(["lsof", "-nP", "-a", "-p", str(pid), "-iTCP", f"-sTCP:{state}"],
                           capture_output=True, text=True)
        return r.stdout.splitlines()[1:]
    ports = {l.split()[-2].rsplit(":", 1)[-1] for l in lsof("LISTEN")}
    if not ports:
        return False
    for l in lsof("ESTABLISHED"):
        local = l.split()[-2].split("->", 1)[0]
        if local.rsplit(":", 1)[-1] in ports:
            return True
    return False


def alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def log(msg: str) -> None:
    LOG.parent.mkdir(parents=True, exist_ok=True)
    lines = LOG.read_text().splitlines() if LOG.exists() else []
    lines.append(f"{datetime.now():%Y-%m-%d %H:%M:%S} {msg}")
    LOG.write_text("\n".join(lines[-LOG_KEEP:]) + "\n")


def main() -> int:
    dry = "--dry-run" in sys.argv
    simulated = bool(os.environ.get("BROWSER_REAPER_PS_FILE"))
    only_pid = int(os.environ.get("BROWSER_REAPER_ONLY_PID", "0"))
    if OFF_FLAG.exists() and not dry:
        return 0
    cfg = json.loads(CONFIG.read_text())
    idle_s = float(cfg["idle_minutes"]) * 60
    idle_pct = float(cfg["idle_cpu_percent"])
    max_age_s = float(cfg["max_age_hours"]) * 3600
    launchers = [p.lower() for p in cfg.get("orphan_launchers", [])]
    now = float(os.environ.get("BROWSER_REAPER_NOW", time.time()))

    state = json.loads(STATE.read_text()) if STATE.exists() else {}
    procs = read_ps()
    by_pid = {p["pid"]: p for p in procs}
    children: dict[int, list[dict]] = {}
    for p in procs:
        children.setdefault(p["ppid"], []).append(p)

    new_state, to_kill = {}, []
    for root in (p for p in procs if is_browser_root(p["cmd"])):
        if only_pid and root["pid"] != only_pid:
            continue
        key = f'{root["pid"]}@{root["lstart"]}'
        tree = [root] + descendants(root["pid"], children)
        cpu = sum(p["cpu"] for p in tree)
        prev = state.get(key)
        if prev is None or now - prev["seen"] > 3 * INTERVAL_S:
            active_at = now  # première vue, ou retour de veille : délai de grâce complet
        else:
            elapsed = max(now - prev["seen"], 1.0)
            pct = (cpu - prev["cpu"]) / elapsed * 100
            active_at = now if pct > idle_pct else prev["active_at"]
        new_state[key] = {"cpu": cpu, "seen": now, "active_at": active_at}

        idle_for, age = now - active_at, now - root["start"]
        if idle_for >= idle_s:
            reason = f"inactif depuis {idle_for / 60:.0f} min"
        elif age >= max_age_s:
            reason = f"âgé de {age / 3600:.1f} h"
        else:
            continue

        launcher = by_pid.get(root["ppid"])
        victims = [root]
        if launcher and launcher["ppid"] == 1 and any(l in launcher["cmd"].lower() for l in launchers):
            if not simulated and has_clients(launcher["pid"]):
                continue  # quelqu'un regarde la prévisualisation : on ne touche à rien
            victims.insert(0, launcher)
        exe = os.path.basename(root["cmd"].split(" --", 1)[0])
        desc = f'{exe} pid {root["pid"]} ({reason}, {len(tree)} processus)'
        if len(victims) > 1:
            desc += f' + lanceur pid {launcher["pid"]} « {launcher["cmd"][:80]} »'
        to_kill.append((victims, tree, desc))

    for victims, tree, desc in to_kill:
        if dry or simulated:
            print(f"REAP {desc}")
            continue
        for v in victims:
            try:
                os.kill(v["pid"], signal.SIGTERM)
            except ProcessLookupError:
                pass
        log(f"fermé : {desc}")
    if to_kill and not dry and not simulated:
        time.sleep(3)
        for victims, tree, _ in to_kill:
            for p in victims + tree:
                if alive(p["pid"]):
                    try:
                        os.kill(p["pid"], signal.SIGKILL)
                    except ProcessLookupError:
                        pass

    if not dry:
        STATE.parent.mkdir(parents=True, exist_ok=True)
        STATE.write_text(json.dumps(new_state, indent=1))
    return 0


if __name__ == "__main__":
    sys.exit(main())
