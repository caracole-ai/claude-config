#!/usr/bin/env python3
"""
Secret scan — hook git pre-commit du dépôt claude-config (2026-10-28).

Bloque un commit dont les lignes ajoutées contiennent une clé d'API, un jeton
ou une clé privée. Les mémoires sont du texte libre : le .gitignore exclut les
fichiers de clés par leur nom, ce scan couvre les clés recopiées dans le texte.

Usage :
  scripts/secret-scan.py            lignes ajoutées de l'index (pre-commit) ; exit 1 si détection
  scripts/secret-scan.py --history  tous les blobs de tout l'historique (audit) ; exit 1 si détection

Installation, une fois par clone (les hooks git ne sont pas versionnés) :
  ln -sf ../../scripts/secret-scan.py .git/hooks/pre-commit

Les valeurs détectées sont masquées à l'affichage (4 premiers caractères +
longueur) : la sortie peut finir dans un terminal partagé ou un contexte de
modèle. Faux positif : `git commit --no-verify` pour ce commit seulement.
Tests : scripts/secret-scan-tests.sh.
"""
import re
import subprocess
import sys

# Préfixes publiés par chaque fournisseur, plus deux motifs génériques
# (identifiants dans une URL, affectation clé=valeur longue).
PATTERNS = {
    "anthropic": r"\bsk-ant-[A-Za-z0-9_-]{20,}",
    "openai": r"(?<![A-Za-z0-9_-])sk-(?:proj-|svcacct-|admin-)?[A-Za-z0-9_-]{20,}",
    "github": r"\b(?:ghp|gho|ghs|ghu|ghr)_[A-Za-z0-9]{30,}|\bgithub_pat_[A-Za-z0-9_]{30,}",
    "aws": r"\bAKIA[0-9A-Z]{16}\b",
    "google": r"\bAIza[0-9A-Za-z_-]{30,}",
    "slack": r"\bxox[abprs]-[A-Za-z0-9-]{10,}",
    "stripe": r"\b(?:sk|rk)_(?:live|test)_[A-Za-z0-9]{16,}",
    "jwt": r"\beyJ[A-Za-z0-9_-]{15,}\.eyJ[A-Za-z0-9_-]{15,}\.[A-Za-z0-9_-]{10,}",
    "private_key": r"-----BEGIN [A-Z ]*PRIVATE KEY-----",
    "fal": r"\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}:[0-9a-f]{32}\b",
    "huggingface": r"\bhf_[A-Za-z0-9]{30,}",
    "runpod": r"\brpa_[A-Za-z0-9]{30,}",
    # Placeholders exclus : <MOT_DE_PASSE>, ${VAR}.
    "url_credentials": r"\b[a-z][a-z0-9+.-]*://[^\s:/@<>${}]+:[^\s@/<>${}]{6,}@",
    "assignment": r"(?i)\b(?:api[_-]?key|secret|token|password|passwd|bearer)[\"'\s]*[:=]\s*[\"']?[A-Za-z0-9_\-./+]{16,}",
}
COMPILED = [(name, re.compile(p)) for name, p in PATTERNS.items()]


def mask(value):
    return "%s…(%d car.)" % (value[:4], len(value))


def scan_text(text):
    """[(motif, valeur masquée, n° de ligne)] pour un texte."""
    hits = []
    for name, regex in COMPILED:
        for m in regex.finditer(text):
            hits.append((name, mask(m.group(0)), text.count("\n", 0, m.start()) + 1))
    return hits


def git(*args):
    return subprocess.run(["git", *args], capture_output=True, check=True).stdout


def scan_index():
    """Lignes ajoutées de l'index : (chemin, ligne, motif, valeur masquée)."""
    diff = git("diff", "--cached", "-U0", "--no-color", "--no-ext-diff", "--diff-filter=ACMR")
    found, path, line = [], None, 0
    for raw in diff.decode("utf-8", "replace").split("\n"):
        if raw.startswith("+++ "):
            path = raw[6:] if raw.startswith("+++ b/") else None
        elif raw.startswith("@@"):
            m = re.search(r"\+(\d+)", raw)
            line = int(m.group(1)) if m else 0
        elif raw.startswith("+") and path:
            found += [(path, line, name, value) for name, value, _ in scan_text(raw[1:])]
            line += 1
    return found


def scan_history():
    """Chaque blob de chaque ref : (chemin, ligne, motif, valeur masquée), un blob scanné une fois."""
    paths = {}
    for entry in git("rev-list", "--all", "--objects").decode("utf-8", "replace").splitlines():
        sha, _, path = entry.partition(" ")
        if path and sha not in paths:
            paths[sha] = path
    batch = subprocess.run(["git", "cat-file", "--batch"], input="\n".join(paths).encode() + b"\n",
                           capture_output=True, check=True).stdout
    found, pos = [], 0
    while pos < len(batch):
        header_end = batch.index(b"\n", pos)
        sha, kind, size = batch[pos:header_end].decode().split()
        body = batch[header_end + 1:header_end + 1 + int(size)]
        pos = header_end + 1 + int(size) + 1
        if kind == "blob" and b"\0" not in body[:8000]:
            text = body.decode("utf-8", "replace")
            found += [(paths[sha], line, name, value) for name, value, line in scan_text(text)]
    return found


def main():
    history = "--history" in sys.argv[1:]
    found = scan_history() if history else scan_index()
    if not found:
        return 0
    where = "dans l'historique" if history else "dans les lignes ajoutées"
    sys.stderr.write("[secret-scan] %d clé(s) probable(s) %s :\n" % (len(found), where))
    for path, line, name, value in sorted(set(found)):
        sys.stderr.write("  %s:%d  %s  %s\n" % (path, line, name, value))
    if not history:
        sys.stderr.write("Commit refusé. Retirer la valeur (ou ignorer le fichier dans .gitignore) ; "
                         "faux positif : git commit --no-verify.\n")
    return 1


if __name__ == "__main__":
    sys.exit(main())
