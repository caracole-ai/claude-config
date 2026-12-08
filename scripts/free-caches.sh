#!/usr/bin/env bash
# free-caches.sh — purge déterministe des caches réinstallables (macOS, poste caracole)
#
# Usage :
#   ~/.claude/scripts/free-caches.sh              purge la liste par défaut
#   ~/.claude/scripts/free-caches.sh --dry-run    montre ce qui serait supprimé, ne touche à rien
#   ~/.claude/scripts/free-caches.sh --all        ajoute toutes les cibles opt-in
#   opt-in unitaires : --cursor-snapshots  --claude-vm  --docker-build
#
# Règles :
#   - liste fixe de cibles, aucune découverte automatique : même commande, même résultat ;
#   - les caches d'une app ouverte (Chrome, Cursor, Claude) sont sautés et signalés :
#     quitter l'app puis relancer pour les récupérer ;
#   - jamais rien sous ~/.claude, dans les projets, dans node_modules ni dans des données ;
#   - ~/.cache/whisper (modèles, 1,6 Go) est volontairement conservé ;
#   - une ligne de journal par exécution dans ~/.claude/scripts/free-caches.log.
#
# Cibles par défaut (toutes se reconstituent seules à la prochaine utilisation) :
#   Chrome cache · Cursor caches (Cache, CachedData, Code Cache, GPUCache, VSIX, logs)
#   Claude Desktop caches (Cache, Code Cache, GPUCache) · updater Electron ShipIt · dotslash
#   pip · pnpm (cache + store prune) · npm cache · uv cache · Homebrew cleanup
#   ~/.cache/* sauf whisper · Xcode DerivedData
# Opt-in :
#   --cursor-snapshots  Cursor/snapshots : points de restauration des agents Cursor (2,9 Go)
#   --claude-vm         Claude Desktop vm_bundles : VM du mode agent local (11 Go, re-téléchargée)
#   --docker-build      docker builder prune -f : cache de build Docker (images/volumes intacts)

set -u
H="$HOME"
AS="$H/Library/Application Support"
CA="$H/Library/Caches"
LOG="$H/.claude/scripts/free-caches.log"

DRY=0; CURSOR_SNAP=0; CLAUDE_VM=0; DOCKER_BUILD=0
for a in "$@"; do
  case "$a" in
    --dry-run) DRY=1 ;;
    --all) CURSOR_SNAP=1; CLAUDE_VM=1; DOCKER_BUILD=1 ;;
    --cursor-snapshots) CURSOR_SNAP=1 ;;
    --claude-vm) CLAUDE_VM=1 ;;
    --docker-build) DOCKER_BUILD=1 ;;
    -h|--help) sed -n '2,27p' "$0"; exit 0 ;;
    *) echo "option inconnue : $a (voir --help)" >&2; exit 2 ;;
  esac
done

running() { pgrep -xq "$1"; }
kb() { du -sk "$1" 2>/dev/null | cut -f1; }
fmt() { awk -v k="${1:-0}" 'BEGIN { if (k >= 1048576) printf "%.1f Go", k/1048576; else printf "%d Mo", k/1024 }'; }
free_kb() { df -k /System/Volumes/Data | awk 'NR==2 {print $4}'; }

TOTAL=0
SKIPPED=""
FAILED=""

# purge <label> <chemin> [app à quitter]
purge() {
  local label="$1" path="$2" app="${3:-}" k left err
  if [ ! -e "$path" ]; then printf '  %-44s %9s\n' "$label" "absent"; return; fi
  k=$(kb "$path")
  if [ -n "$app" ] && running "$app"; then
    printf '  %-44s %9s  SAUTÉ, %s est ouvert\n' "$label" "$(fmt "$k")" "$app"
    case "|$SKIPPED|" in *"|$app|"*) ;; *) SKIPPED="$SKIPPED|$app|" ;; esac
    return
  fi
  if [ "$DRY" = 1 ]; then
    printf '  %-44s %9s  (dry-run)\n' "$label" "$(fmt "$k")"
    TOTAL=$((TOTAL + k))
    return
  fi
  # Certains caches posent des fichiers verrouillés (uchg) ou des dossiers sans droit
  # d'écriture : on lève ces protections avant de supprimer, et on mesure ce qui reste
  # au lieu de croire rm sur parole.
  chflags -R nouchg "$path" 2>/dev/null
  chmod -R u+w "$path" 2>/dev/null
  err=$(rm -rf "$path" 2>&1 | head -1)
  if [ -e "$path" ]; then
    left=$(kb "$path"); left=${left:-0}
    printf '  %-44s %9s  PARTIEL, reste %s (%s)\n' "$label" "$(fmt $((k - left)))" "$(fmt "$left")" "${err#rm: }"
    TOTAL=$((TOTAL + k - left)); FAILED="$FAILED $label"
  else
    printf '  %-44s %9s  supprimé\n' "$label" "$(fmt "$k")"
    TOTAL=$((TOTAL + k))
  fi
}

# run_cmd <label> <dossier mesuré> <commande...>
run_cmd() {
  local label="$1" dir="$2"; shift 2
  local before after
  if ! command -v "$1" >/dev/null 2>&1; then printf '  %-44s %9s\n' "$label" "outil absent"; return; fi
  before=$(kb "$dir"); before=${before:-0}
  if [ "$DRY" = 1 ]; then
    printf '  %-44s %9s  (dry-run : %s)\n' "$label" "$(fmt "$before")" "$*"
    return
  fi
  "$@" >/dev/null 2>&1
  after=$(kb "$dir"); after=${after:-0}
  printf '  %-44s %9s  libéré\n' "$label" "$(fmt $((before - after)))"
  TOTAL=$((TOTAL + before - after))
}

FREE_BEFORE=$(free_kb)
echo "free-caches — $(date '+%Y-%m-%d %H:%M')  [$([ "$DRY" = 1 ] && echo dry-run || echo purge)]"
echo "Espace libre avant : $(fmt "$FREE_BEFORE")"
echo
echo "Caches d'applications"
purge "Chrome cache"                       "$CA/Google/Chrome"                        "Google Chrome"
purge "Cursor Cache"                       "$AS/Cursor/Cache"                          "Cursor"
purge "Cursor CachedData"                  "$AS/Cursor/CachedData"                     "Cursor"
purge "Cursor Code Cache"                  "$AS/Cursor/Code Cache"                     "Cursor"
purge "Cursor GPUCache"                    "$AS/Cursor/GPUCache"                       "Cursor"
purge "Cursor CachedExtensionVSIXs"        "$AS/Cursor/CachedExtensionVSIXs"           "Cursor"
purge "Cursor logs"                        "$AS/Cursor/logs"                           "Cursor"
purge "Claude Desktop Cache"               "$AS/Claude/Cache"                          "Claude"
purge "Claude Desktop Code Cache"          "$AS/Claude/Code Cache"                     "Claude"
purge "Claude Desktop GPUCache"            "$AS/Claude/GPUCache"                       "Claude"
purge "Electron updater ShipIt (Cursor)"   "$CA/com.todesktop.230313mzl4w4u92.ShipIt"
purge "dotslash"                           "$CA/dotslash"
purge "Xcode DerivedData"                  "$H/Library/Developer/Xcode/DerivedData"
echo
echo "Caches d'outils de dev"
purge "pip cache"                          "$CA/pip"
purge "pnpm cache (métadonnées)"           "$CA/pnpm"
for d in "$H"/.cache/*; do
  [ -e "$d" ] || continue
  case "$(basename "$d")" in whisper) continue ;; esac
  purge "~/.cache/$(basename "$d")" "$d"
done
run_cmd "npm cache clean"                  "$H/.npm/_cacache"          npm cache clean --force
run_cmd "pnpm store prune"                 "$H/Library/pnpm/store"     pnpm store prune
run_cmd "uv cache clean"                   "$H/.cache/uv"              uv cache clean
run_cmd "brew cleanup"                     "$CA/Homebrew"              brew cleanup -s --prune=all
echo
echo "Opt-in"
if [ "$CURSOR_SNAP" = 1 ]; then purge "Cursor snapshots (points de restauration)" "$AS/Cursor/snapshots" "Cursor"; else printf '  %-44s %9s\n' "Cursor snapshots" "--cursor-snapshots"; fi
if [ "$CLAUDE_VM" = 1 ]; then purge "Claude Desktop vm_bundles (mode agent local)" "$AS/Claude/vm_bundles" "Claude"; else printf '  %-44s %9s\n' "Claude Desktop vm_bundles" "--claude-vm"; fi
if [ "$DOCKER_BUILD" = 1 ]; then
  if docker info >/dev/null 2>&1; then
    if [ "$DRY" = 1 ]; then printf '  %-44s %9s\n' "docker builder prune" "(dry-run)"; else docker builder prune -f 2>/dev/null | tail -1 | sed 's/^/  docker builder prune : /'; fi
  else printf '  %-44s %9s\n' "docker builder prune" "Docker arrêté"; fi
else printf '  %-44s %9s\n' "docker builder prune" "--docker-build"; fi
echo
FREE_AFTER=$(free_kb)
echo "Total ciblé : $(fmt "$TOTAL")   Espace libre après : $(fmt "$FREE_AFTER")   ($(df -h /System/Volumes/Data | awk 'NR==2 {print $5}') utilisés)"
[ -n "$SKIPPED" ] && echo "Sauté car ouvert : $(echo "$SKIPPED" | sed 's/||/, /g; s/|//g') — quitter puis relancer."
[ -n "$FAILED" ] && echo "Suppression partielle :$FAILED — un fichier résiste malgré chmod/chflags, voir le message entre parenthèses."
[ "$DRY" = 1 ] || echo "$(date '+%Y-%m-%dT%H:%M') libéré=$(fmt "$TOTAL") libre_avant=$(fmt "$FREE_BEFORE") libre_apres=$(fmt "$FREE_AFTER") opts=$*" >> "$LOG"
exit 0
