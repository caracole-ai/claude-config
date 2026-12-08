#!/usr/bin/env python3
"""
Typecheck — vérification de types du projet en fin de tour (2026-10-22).

Pas un hook à part : scripts/dod-check.py (hook Stop) charge ce module et
fusionne son résultat dans son propre blocage. Deux hooks Stop qui bloquent
en parallèle, la doc ne dit pas comment leurs raisons se combinent ; un seul
point de sortie évite la question.

Ce qu'il fait (règles dans hooks/typecheck.json, ce script les applique) :
  1. Pour chaque fichier édité du tour dont l'extension compte (ts, tsx, vue…),
     cherche en remontant le package.json le plus proche qui définit un script
     `typecheck` ou `type-check` : le projet dit comment il se vérifie (tsc,
     vue-tsc, nuxt typecheck, turbo, pnpm -r). Un lancement par package.
  2. Gestionnaire d'après le premier lockfile trouvé en remontant ; npm sinon.
  3. Analyse les erreurs TS (`f(l,c): error TSn: msg` et `f:l:c - error TSn: msg`,
     préfixes pnpm -r tolérés, ANSI retirés) et ne renvoie que les NOUVELLES :
     comparées au dernier passage (cache par package dans ~/.claude/.tmp/typecheck,
     clé fichier|code|message sans numéro de ligne, qui bouge à chaque édition).
     Premier passage sans cache : seulement les erreurs des fichiers édités,
     sinon un projet déjà en erreur bloquerait chaque tour.

Fail-open : timeout (budget total timeout_s), gestionnaire introuvable, sortie
non nulle sans erreur TS lisible = rien renvoyé, une ligne stderr.
Escape hatch (contrôlé par l'humain) : touch ~/.claude/typecheck.off
Tests : hooks/typecheck-tests.sh. TYPECHECK_STATE_DIR remplace le dossier de cache.

Test manuel (paths absolus) :
  echo '{"paths":["/Volumes/SSD/PROJECTS/agency-harness/moteur/src/x.ts"]}' | ./typecheck.py
"""
import hashlib
import json
import os
import re
import signal
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
CLAUDE_DIR = os.path.dirname(HERE)
RULES_PATH = os.path.join(HERE, "typecheck.json")
OFF_FILE = os.path.join(CLAUDE_DIR, "typecheck.off")
STATE_DIR = os.environ.get("TYPECHECK_STATE_DIR") or os.path.join(CLAUDE_DIR, ".tmp", "typecheck")
HOME = os.path.abspath(os.path.expanduser("~"))
ANSI_RE = re.compile(r"\x1b\[[0-9;?]*[ -/]*[@-~]")
TS_ERROR_RE = re.compile(
    r"(?P<file>[^\s:()'\"]+\.[A-Za-z]+)"
    r"(?:\((?P<l1>\d+),(?P<c1>\d+)\)|:(?P<l2>\d+):(?P<c2>\d+))"
    r"\s*(?::|-)\s*error\s+(?P<code>TS\d+):\s*(?P<msg>.*\S)"
)


def log(msg):
    sys.stderr.write("[typecheck] " + msg + "\n")


def load_rules():
    with open(RULES_PATH, "r", encoding="utf-8") as f:
        return json.load(f)


def extension(path):
    return os.path.splitext(path)[1].lstrip(".").lower()


def relevant(paths, rules=None):
    """Fichiers édités dont l'extension déclenche la vérification."""
    rules = rules or load_rules()
    exts = set(rules.get("extensions", []))
    return [p for p in paths if isinstance(p, str) and extension(p) in exts]


def parents(start):
    d = os.path.abspath(start)
    while True:
        if d == HOME:
            return
        yield d
        up = os.path.dirname(d)
        if up == d:
            return
        d = up


def find_package(path, scripts):
    """(dossier du package.json, nom du script) le plus proche, sinon None."""
    for d in parents(os.path.dirname(path)):
        pkg = os.path.join(d, "package.json")
        if not os.path.isfile(pkg):
            continue
        try:
            with open(pkg, "r", encoding="utf-8") as f:
                defined = (json.load(f).get("scripts") or {})
        except (OSError, ValueError, AttributeError):
            continue
        for name in scripts:
            if name in defined:
                return d, name
    return None


def package_manager(pkg_dir, lockfiles):
    for d in parents(pkg_dir):
        for name, pm in lockfiles:
            if os.path.exists(os.path.join(d, name)):
                return pm
    return "npm"


def parse_errors(output):
    """[(clé sans ligne, ligne affichable, fichier)] dans l'ordre, sans doublon."""
    seen, out = set(), []
    for raw in ANSI_RE.sub("", output).splitlines():
        m = TS_ERROR_RE.search(raw)
        if not m:
            continue
        f = m.group("file")
        line = m.group("l1") or m.group("l2")
        col = m.group("c1") or m.group("c2")
        key = "%s|%s|%s" % (f, m.group("code"), m.group("msg"))
        if key in seen:
            continue
        seen.add(key)
        out.append((key, "%s(%s,%s): %s %s" % (f, line, col, m.group("code"), m.group("msg")), f))
    return out


def state_path(pkg_dir, script):
    digest = hashlib.sha1((pkg_dir + "\0" + script).encode("utf-8")).hexdigest()[:16]
    return os.path.join(STATE_DIR, digest + ".json")


def load_baseline(path):
    try:
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
        return set(data["errors"]) if isinstance(data, dict) and isinstance(data.get("errors"), list) else None
    except (OSError, ValueError, KeyError):
        return None


def save_baseline(path, pkg_dir, keys):
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            json.dump({"package": pkg_dir, "ts": int(time.time()), "errors": sorted(keys)}, f)
    except OSError as exc:
        log("cache non écrit : %r" % (exc,))


def run_script(pm, script, pkg_dir, timeout):
    """(code, sortie) ou None si le lancement échoue ou dépasse le délai."""
    env = dict(os.environ, NO_COLOR="1", FORCE_COLOR="0", CI="1")
    try:
        proc = subprocess.Popen([pm, "run", script], cwd=pkg_dir, env=env, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
    except OSError as exc:
        log("%s run %s impossible dans %s : %r" % (pm, script, pkg_dir, exc))
        return None
    try:
        out, _ = proc.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)  # pnpm/turbo lancent des enfants : tuer le groupe
        except OSError:
            pass
        proc.communicate()
        log("%s run %s dépasse %ds dans %s : rien signalé" % (pm, script, int(timeout), pkg_dir))
        return None
    return proc.returncode, out.decode("utf-8", "replace")


def edited_match(error_file, edited):
    rel = error_file[2:] if error_file.startswith("./") else error_file
    return any(p == rel or p.endswith("/" + rel) for p in edited)


def check(paths):
    """Lignes d'erreurs TS nouvelles pour les fichiers édités ; [] si rien ou en cas d'échec."""
    if os.path.exists(OFF_FILE):
        log("~/.claude/typecheck.off présent : vérification de types désactivée")
        return []
    try:
        rules = load_rules()
        targets = relevant(paths, rules)
        packages = {}
        for p in targets:
            found = find_package(os.path.abspath(p), rules.get("scripts", []))
            if found:
                packages.setdefault(found, []).append(os.path.abspath(p))
        deadline = time.monotonic() + float(rules.get("timeout_s", 120))
        new_lines = []
        for (pkg_dir, script), edited in sorted(packages.items()):
            remaining = deadline - time.monotonic()
            if remaining <= 1:
                log("budget épuisé, %s non vérifié" % pkg_dir)
                break
            pm = package_manager(pkg_dir, rules.get("lockfiles", []))
            result = run_script(pm, script, pkg_dir, remaining)
            if result is None:
                continue
            code, output = result
            errors = parse_errors(output) if code != 0 else []
            if code != 0 and not errors:
                log("%s run %s : exit %d sans erreur TS lisible dans %s" % (pm, script, code, pkg_dir))
                continue
            spath = state_path(pkg_dir, script)
            baseline = load_baseline(spath)
            for key, shown, f in errors:
                if (key not in baseline) if baseline is not None else edited_match(f, edited):
                    new_lines.append("%s (%s run %s, %s)" % (shown, pm, script, pkg_dir))
            save_baseline(spath, pkg_dir, [k for k, _, _ in errors])
        return new_lines[: int(rules.get("max_errors", 15))]
    except Exception as exc:  # fail-open, mais visible
        log("erreur interne, rien signalé : %r" % (exc,))
        return []


def main():
    try:
        data = json.loads(sys.stdin.read() or "{}")
    except ValueError:
        data = {}
    paths = data.get("paths") if isinstance(data, dict) else None
    print(json.dumps({"errors": check(paths if isinstance(paths, list) else [])}, ensure_ascii=False))


if __name__ == "__main__":
    main()
