#!/usr/bin/env bash
# publish-config.sh — exporte la config publiable de ~/.claude vers le clone du dépôt public.
#
# Deux dépôts, deux historiques :
#   ~/.claude                            -> caracole-ai/claude-memory (PRIVÉ) : config + mémoires de projets
#   /Volumes/SSD/PROJECTS/claude-config  -> caracole-ai/claude-config (PUBLIC) : config seule
#
# Liste blanche : seuls les chemins de ALLOW, et parmi eux seuls les fichiers suivis par git
# dans ~/.claude, sont copiés. projects/ (mémoires : données personnelles, infra, tiers) n'y
# figure pas et ne doit jamais y entrer ; le script refuse de continuer s'il en voit un.
#
# Le script copie, retire du clone les fichiers disparus de la source, scanne, puis s'arrête :
# commit et push restent manuels, après relecture du `git status` affiché.
#
# Usage :
#   publish-config.sh            exporte
#   publish-config.sh --dry-run  montre ce qui serait copié ou retiré, ne touche à rien
set -euo pipefail

SRC="$HOME/.claude"
PUBLIC_DIR="/Volumes/SSD/PROJECTS/claude-config"
PUBLIC_REMOTE_SUFFIX="caracole-ai/claude-config.git"
ALLOW=(
  CLAUDE.md
  settings.json
  hooks
  scripts
  skills/fal-assets
  plugins/installed_plugins.json
  plugins/known_marketplaces.json
  plugins/blocklist.json
)
# Fichiers propres au dépôt public, jamais écrasés ni retirés par l'export.
KEEP=(README.md .gitignore)

DRY_RUN=0
[ "${1:-}" = "--dry-run" ] && DRY_RUN=1

die() { echo "publish-config: $*" >&2; exit 1; }

[ -d "$PUBLIC_DIR/.git" ] || die "clone public introuvable : $PUBLIC_DIR (SSD monté ?)"
remote="$(git -C "$PUBLIC_DIR" remote get-url origin 2>/dev/null || true)"
case "$remote" in
  *"$PUBLIC_REMOTE_SUFFIX") ;;
  *) die "origin de $PUBLIC_DIR = '$remote', attendu *$PUBLIC_REMOTE_SUFFIX" ;;
esac

list="$(mktemp)"
trap 'rm -f "$list"' EXIT
git -C "$SRC" ls-files -- "${ALLOW[@]}" > "$list"
[ -s "$list" ] || die "aucun fichier à exporter"
if grep -qE '^projects/' "$list"; then
  die "la liste d'export contient projects/ : arrêt"
fi

# Fichiers suivis dans le clone public qui n'existent plus à la source.
stale=()
while IFS= read -r f; do
  keep=0
  for k in "${KEEP[@]}"; do [ "$f" = "$k" ] && keep=1; done
  [ "$keep" = 1 ] && continue
  grep -qxF -- "$f" "$list" || stale+=("$f")
done < <(git -C "$PUBLIC_DIR" ls-files)

if [ "$DRY_RUN" = 1 ]; then
  echo "== serait copié ($(wc -l < "$list" | tr -d ' ') fichiers suivis, modifiés seulement) :"
  rsync -a -n -i --files-from="$list" "$SRC/" "$PUBLIC_DIR/" | grep -v '^\.' || true
  echo "== serait retiré : ${stale[*]:-rien}"
  exit 0
fi

rsync -a --files-from="$list" "$SRC/" "$PUBLIC_DIR/"
for f in "${stale[@]:-}"; do
  [ -n "$f" ] && git -C "$PUBLIC_DIR" rm -q -- "$f"
done

[ -e "$PUBLIC_DIR/projects" ] && die "projects/ présent dans le clone public : arrêt"

if command -v gitleaks >/dev/null 2>&1; then
  gitleaks dir --redact --no-banner "$PUBLIC_DIR" || die "gitleaks a détecté une clé : rien n'est commité"
else
  echo "publish-config: gitleaks absent, seul le hook pre-commit (secret-scan.py) scannera" >&2
fi

echo "== export terminé, à relire avant commit/push :"
git -C "$PUBLIC_DIR" status --short
