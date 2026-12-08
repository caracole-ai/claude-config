#!/usr/bin/env python3
"""
Projets proches — hook UserPromptSubmit (2026-11-02).

Sur les premiers prompts d'un projet naissant, injecte la consigne de
hooks/projets-proches.json : chercher ce qui existe déjà et en donner un listing
si le prompt énonce une idée à construire. Le code décide QUAND (déterministe) ;
le modèle juge si le prompt est une idée, et fait la recherche, car un hook
n'a ni WebSearch ni le sens du prompt.

Le projet (racine git, sinon dossier courant) est jugé une seule fois, à sa
première vue, pour que ses commits suivants ne changent pas le compte :
  - exclus : le home, ~/.claude, le dossier temporaire ;
  - dépôt git : naissant s'il a au plus max_commits commits ;
  - hors git : naissant s'il a au plus max_entrees entrées visibles ;
  - une session Claude antérieure dans ce dossier : jamais naissant.
Le jugement et le compte de prompts vivent dans ~/.claude/projets-proches-state.json.

Sortie : {} si rien à faire ; sinon {"hookSpecificOutput": {"hookEventName":
"UserPromptSubmit", "additionalContext": "…"}}. Jamais decision=block. Toute
erreur interne = {} + stderr (fail-open).

Escape hatch (contrôlé par l'humain) :
  touch ~/.claude/projets-proches.off   -> no-op, noté sur stderr

Tests : hooks/projets-proches-tests.sh (aucun appel réseau).
Pour débrancher : retirer l'entrée UserPromptSubmit « projets-proches.py » dans
~/.claude/settings.json ; supprimer projets-proches.py, .json et -state.json.
"""
import json
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
CLAUDE_DIR = os.path.dirname(HERE)
RULES_PATH = os.path.join(HERE, "projets-proches.json")
STATE_PATH = os.path.join(CLAUDE_DIR, "projets-proches-state.json")
OFF_FILE = os.path.join(CLAUDE_DIR, "projets-proches.off")
EVENT = "UserPromptSubmit"
GIT_TIMEOUT_S = 3


def emit_noop():
    print("{}")
    sys.exit(0)


def git(cwd, *args):
    """La sortie de git, ou None hors dépôt, sur dépôt vide ou en cas d'échec."""
    try:
        done = subprocess.run(["git", "-C", cwd] + list(args), capture_output=True,
                              text=True, timeout=GIT_TIMEOUT_S)
    except (OSError, subprocess.SubprocessError):
        return None
    return done.stdout.strip() if done.returncode == 0 else None


def racine_git(cwd):
    return git(cwd, "rev-parse", "--show-toplevel")


def exclu(dossier):
    reels = [os.path.expanduser("~"), CLAUDE_DIR, tempfile.gettempdir()]
    return os.path.realpath(dossier) in {os.path.realpath(d) for d in reels}


def session_anterieure(transcript):
    """Une autre session Claude existe-t-elle déjà dans ce dossier ?"""
    if not transcript:
        return False
    dossier = os.path.dirname(transcript)
    if not os.path.isdir(dossier):
        return False
    propre = os.path.basename(transcript)
    return any(f.endswith(".jsonl") and f != propre for f in os.listdir(dossier))


def est_naissant(dossier, est_git, transcript, regles):
    if exclu(dossier) or session_anterieure(transcript):
        return False
    if est_git:
        commits = git(dossier, "rev-list", "--count", "HEAD")
        return int(commits or 0) <= regles["max_commits"]
    visibles = [e for e in os.listdir(dossier) if not e.startswith(".")]
    return len(visibles) <= regles["max_entrees"]


def lire_etat():
    try:
        with open(STATE_PATH) as f:
            etat = json.load(f)
        return etat if isinstance(etat, dict) else {}
    except (OSError, ValueError):
        return {}


def ecrire_etat(etat):
    temporaire = "%s.%d" % (STATE_PATH, os.getpid())
    with open(temporaire, "w") as f:
        json.dump(etat, f, ensure_ascii=False, indent=1)
    os.replace(temporaire, STATE_PATH)


def compte(prompt, regles):
    """Un prompt compte s'il peut énoncer une idée : ni commande, ni simple « ok »."""
    texte = prompt.strip()
    return len(texte) >= regles["min_caracteres"] and not texte.startswith("/")


def main():
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        emit_noop()
    try:
        if os.path.exists(OFF_FILE):
            sys.stderr.write("[projets-proches] ~/.claude/projets-proches.off présent : désactivé\n")
            emit_noop()
        with open(RULES_PATH) as f:
            regles = json.load(f)
        entree = os.environ.get("CLAUDE_CODE_ENTRYPOINT", "")
        if any(entree.startswith(p) for p in regles["entrypoints_ignores"]):
            emit_noop()
        cwd = payload.get("cwd") or os.getcwd()
        if not os.path.isdir(cwd):
            emit_noop()

        racine = racine_git(cwd)
        dossier = os.path.realpath(racine or cwd)
        etat = lire_etat()
        projet = etat.get(dossier)
        if projet is None:
            # Jugé dès le tout premier prompt, même un /… : un /clear ouvre une session de plus.
            naissant = est_naissant(dossier, racine is not None, payload.get("transcript_path"), regles)
            projet = etat[dossier] = {"naissant": naissant, "prompts": 0}
            ecrire_etat(etat)
        if (projet["naissant"] and projet["prompts"] < regles["max_prompts"]
                and compte(payload.get("prompt") or "", regles)):
            projet["prompts"] += 1
            ecrire_etat(etat)
            consigne = regles["consigne"].replace("{n}", str(projet["prompts"])).replace("{max}", str(regles["max_prompts"]))
            print(json.dumps({"hookSpecificOutput": {"hookEventName": EVENT, "additionalContext": consigne}},
                             ensure_ascii=False))
            sys.exit(0)
    except SystemExit:
        raise
    except Exception as exc:  # fail-open, mais visible
        sys.stderr.write("[projets-proches] erreur interne, consigne ignorée : %r\n" % (exc,))
    emit_noop()


if __name__ == "__main__":
    main()
