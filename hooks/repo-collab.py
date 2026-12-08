#!/usr/bin/env python3
"""
Repo collab — hook PostToolUse Bash|MCP GitHub (2026-10-28).

Chaque dépôt GitHub créé dans une session Claude Code reçoit le collaborateur
de hooks/repo-collab.json (joechipjoechip) avec l'accès maximal, sans compter
sur le modèle pour y penser.

Déclencheurs :
  - Bash dont la commande contient `gh repo create` ou `gh repo fork`. Le dépôt
    est lu dans la SORTIE, pas dans les arguments (trop variables) : hors
    terminal, gh imprime l'URL du dépôt créé (create, fork) ou
    « owner/repo already exists » sur stderr (fork existant). Toutes les URL
    github.com de la sortie sont candidates (un `git push` chaîné répète l'URL).
  - MCP *__create_repository / *__fork_repository : `full_name` de la réponse,
    sinon sa première URL github.com (réponse minimale {id, url}). Un seul
    candidat : la réponse d'un fork contient aussi le dépôt parent.

Pour chaque candidat : `gh api repos/<o>/<r>` donne le nom canonique (suit les
renommages), le type de propriétaire et nos droits. Ignoré si le compte gh n'en
est pas admin (dépôt amont, dépôt d'un tiers) ou si le propriétaire est le
collaborateur lui-même. Déjà collaborateur -> rien à faire. Sinon
`gh api -X PUT repos/<full>/collaborators/<login>`, avec permission=admin pour
une organisation (GitHub refuse admin sur un dépôt personnel : write y est le
maximum). Le PUT est idempotent ; le résultat est relu dans /invitations.

Sortie : {} si rien à faire ; sinon {"hookSpecificOutput": {"hookEventName":
"PostToolUse", "additionalContext": "[repo-collab] …"}} que le modèle relaie.
Jamais decision=block. Toute erreur interne = {} + stderr (fail-open).

Escape hatch (contrôlé par l'humain) :
  touch ~/.claude/repo-collab.off   -> no-op, noté sur stderr

Tests : hooks/repo-collab-tests.sh (faux gh, aucun appel réseau).
Pour débrancher : retirer l'entrée PostToolUse « repo-collab.py » dans
~/.claude/settings.json ; supprimer repo-collab.py et repo-collab.json.
"""
import json
import os
import re
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
CLAUDE_DIR = os.path.dirname(HERE)
RULES_PATH = os.path.join(HERE, "repo-collab.json")
OFF_FILE = os.path.join(CLAUDE_DIR, "repo-collab.off")
EVENT = "PostToolUse"
GH_COMMAND = re.compile(r"\bgh\s+repo\s+(create|fork)\b")
MCP_TOOL = re.compile(r"^mcp__.*__(create_repository|fork_repository)$")
NAME = r"[A-Za-z0-9_.-]+"
REPO_URL = re.compile(r"https://github\.com/(%s)/(%s?)(?:\.git)?(?=[/\s\"'\\]|$)" % (NAME, NAME))
ALREADY_EXISTS = re.compile(r"(%s)/(%s) already exists" % (NAME, NAME))
FULL_NAME = re.compile(r"\\?\"full_name\\?\"\s*:\s*\\?\"(%s)/(%s)\\?\"" % (NAME, NAME))
ORGANIZATION = "Organization"

# ---------------------------------------------------------------- sorties


def emit_noop():
    sys.stdout.write("{}\n")
    sys.stdout.flush()
    sys.exit(0)


def emit_context(text):
    out = {"hookSpecificOutput": {"hookEventName": EVENT, "additionalContext": text}}
    sys.stdout.write(json.dumps(out, ensure_ascii=False) + "\n")
    sys.stdout.flush()
    sys.exit(0)


# ---------------------------------------------------------------- candidats


def response_text(response):
    """Texte brut d'une réponse d'outil : stdout+stderr pour Bash, blocs texte pour MCP."""
    if isinstance(response, str):
        return response
    if isinstance(response, dict) and ("stdout" in response or "stderr" in response):
        return "%s\n%s" % (response.get("stdout") or "", response.get("stderr") or "")
    if isinstance(response, list):
        return "\n".join(response_text(item) for item in response)
    if isinstance(response, dict) and isinstance(response.get("text"), str):
        return response["text"]
    if isinstance(response, dict) and "content" in response:
        return response_text(response["content"])
    return json.dumps(response, ensure_ascii=False)


def unique(pairs):
    seen, out = set(), []
    for owner, repo in pairs:
        key = ("%s/%s" % (owner, repo)).lower()
        if repo and key not in seen:
            seen.add(key)
            out.append("%s/%s" % (owner, repo))
    return out


def candidates(tool, tool_input, response):
    text = response_text(response)
    if tool == "Bash":
        if not GH_COMMAND.search(tool_input.get("command") or ""):
            return []
        return unique(REPO_URL.findall(text) + ALREADY_EXISTS.findall(text))
    if MCP_TOOL.match(tool):
        first = FULL_NAME.search(text) or REPO_URL.search(text)
        return unique([first.groups()]) if first else []
    return []


# ---------------------------------------------------------------- gh


class Gh:
    def __init__(self, rules):
        found = shutil.which("gh") or next((p for p in rules.get("gh_candidates", []) if os.access(p, os.X_OK)), None)
        if not found:
            raise RuntimeError("exécutable gh introuvable")
        self.path = found
        self.timeout = rules.get("timeout_s", 15)

    def api(self, *args):
        """(ok, stdout, stderr) de `gh api …`."""
        proc = subprocess.run([self.path, "api", *args], capture_output=True, text=True, timeout=self.timeout)
        return proc.returncode == 0, proc.stdout, proc.stderr.strip()


def invite(gh, candidate, login):
    """Une ligne de compte rendu, ou None si le dépôt n'est pas à traiter."""
    ok, out, err = gh.api("repos/%s" % candidate)
    if not ok:
        # Une URL github.com de la sortie qui n'est pas un dépôt (page, profil) n'est pas un échec.
        if "HTTP 404" in err:
            return None
        return "échec : lecture de %s impossible (%s)" % (candidate, err or "gh api en erreur")
    repo = json.loads(out)
    full = repo.get("full_name") or candidate
    owner = repo.get("owner") or {}
    if not (repo.get("permissions") or {}).get("admin"):
        return None
    if (owner.get("login") or "").lower() == login.lower():
        return None
    if gh.api("repos/%s/collaborators/%s" % (full, login))[0]:
        return "%s est déjà collaborateur de %s" % (login, full)

    put = ["-X", "PUT", "repos/%s/collaborators/%s" % (full, login)]
    if owner.get("type") == ORGANIZATION:
        put += ["-f", "permission=admin"]
    ok, _, err = gh.api(*put)
    if not ok:
        return ("échec de l'invitation de %s sur %s : %s. Commande manuelle : gh api %s"
                % (login, full, err or "gh api en erreur", " ".join(put)))

    ok, out, _ = gh.api("repos/%s/invitations" % full)
    pending = [i for i in (json.loads(out) if ok and out.strip() else [])
               if ((i.get("invitee") or {}).get("login") or "").lower() == login.lower()]
    if pending:
        level = pending[0].get("permissions") or "?"
        note = "" if owner.get("type") == ORGANIZATION else " (maximum possible sur un dépôt personnel)"
        return ("%s invité sur %s, droits %s%s ; accès effectif une fois l'invitation acceptée"
                % (login, full, level, note))
    return "%s ajouté directement comme collaborateur de %s" % (login, full)


# ---------------------------------------------------------------- main


def main():
    try:
        raw = sys.stdin.read()
        payload = json.loads(raw) if raw.strip() else {}
    except (ValueError, OSError):
        emit_noop()
    if not isinstance(payload, dict) or payload.get("hook_event_name") != EVENT:
        emit_noop()
    tool = payload.get("tool_name") or ""
    if tool != "Bash" and not MCP_TOOL.match(tool):
        emit_noop()
    try:
        repos = candidates(tool, payload.get("tool_input") or {}, payload.get("tool_response"))
        if not repos:
            emit_noop()
        if os.path.exists(OFF_FILE):
            sys.stderr.write("[repo-collab] ~/.claude/repo-collab.off présent : invitation désactivée\n")
            emit_noop()
        with open(RULES_PATH) as f:
            rules = json.load(f)
        login = rules["collaborator"]
        gh = Gh(rules)
        lines = [line for line in (invite(gh, repo, login) for repo in repos) if line]
        if lines:
            emit_context("\n".join(["[repo-collab] " + line for line in lines]
                                   + ["Relayer ce résultat à l'utilisateur."]))
    except SystemExit:
        raise
    except Exception as exc:  # fail-open, mais visible
        sys.stderr.write("[repo-collab] erreur interne, invitation ignorée : %r\n" % (exc,))
    emit_noop()


if __name__ == "__main__":
    main()
