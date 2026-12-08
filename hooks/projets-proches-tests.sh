#!/usr/bin/env bash
# Tests du hook UserPromptSubmit hooks/projets-proches.py : dossiers et dépôts jetables, aucun appel réseau.
# Usage : hooks/projets-proches-tests.sh   (sortie : une ligne PASS/FAIL par cas + total, exit 1 si échec)
set -u
HOOKS="$(cd "$(dirname "$0")" && pwd)"
WORK="$(cd "${TMPDIR:-/tmp}" && pwd -P)/projets-proches-tests.$$"
mkdir -p "$WORK/claude/hooks" "$WORK/home" "$WORK/p"
trap 'rm -rf "$WORK"' EXIT

# Copie du hook : CLAUDE_DIR devient $WORK/claude (état et kill-switch jetables).
cp "$HOOKS/projets-proches.py" "$HOOKS/projets-proches.json" "$WORK/claude/hooks/"
RUN="$WORK/claude/hooks/projets-proches.py"
STATE="$WORK/claude/projets-proches-state.json"
IDEE="Je veux créer une application de suivi des tournées de livraison"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS  $1"; }
ko()  { FAIL=$((FAIL+1)); echo "FAIL  $1 -- $2"; }

# lance <cwd> <prompt> [transcript] [entrypoint] : la sortie du hook
lance() {
  local transcript="${3:-}" entree="${4:-cli}"
  jq -n --arg cwd "$1" --arg prompt "$2" --arg t "$transcript" \
    '{cwd:$cwd, prompt:$prompt, transcript_path:$t, session_id:"s", hook_event_name:"UserPromptSubmit"}' \
    | HOME="$WORK/home" CLAUDE_CODE_ENTRYPOINT="$entree" python3 "$RUN" 2>/dev/null
}
fires()  { case "$(lance "$@")" in *projets-proches*) return 0;; *) return 1;; esac; }
attend() { if fires "${@:2}"; then ok "$1"; else ko "$1" "consigne attendue"; fi; }
refuse() { if fires "${@:2}"; then ko "$1" "consigne inattendue"; else ok "$1"; fi; }

depot() { # depot <dossier> <nb de commits>
  mkdir -p "$1"; git -C "$1" init -q
  for i in $(seq 1 "$2"); do
    git -C "$1" -c core.hooksPath=/dev/null -c user.name=t -c user.email=t@t commit -q --allow-empty -m "c$i"
  done
}

# --- dossier vide : trois prompts, puis plus rien
d="$WORK/p/vide"; mkdir -p "$d"
attend "dossier vide : 1er prompt" "$d" "$IDEE"
sortie="$(lance "$d" "$IDEE")"
case "$sortie" in *"prompt 2/3"*) ok "le compte est dit dans la consigne";; *) ko "le compte est dit dans la consigne" "$sortie";; esac
echo "$sortie" | jq -e '.hookSpecificOutput.hookEventName == "UserPromptSubmit" and (.hookSpecificOutput.additionalContext | type == "string")' >/dev/null \
  && ok "sortie JSON conforme" || ko "sortie JSON conforme" "$sortie"
attend "dossier vide : 3e prompt" "$d" "$IDEE"
refuse "dossier vide : 4e prompt, plus de consigne" "$d" "$IDEE"

# --- prompts qui ne comptent pas
d="$WORK/p/court"; mkdir -p "$d"
refuse "prompt court" "$d" "ok vas-y"
refuse "commande /" "$d" "/help avec beaucoup de texte derrière"
attend "ils n'ont pas consommé le compte" "$d" "$IDEE"
case "$(lance "$d" "$IDEE")" in *"prompt 2/3"*) ok "compte intact après les prompts ignorés";; *) ko "compte intact après les prompts ignorés" "";; esac

# --- dépôts
d="$WORK/p/jeune"; depot "$d" 2
attend "dépôt de 2 commits" "$d" "$IDEE"
d="$WORK/p/vide-git"; depot "$d" 0
attend "dépôt sans commit" "$d" "$IDEE"
d="$WORK/p/ancien"; depot "$d" 4
refuse "dépôt de 4 commits" "$d" "$IDEE"
d="$WORK/p/mono"; depot "$d" 1; mkdir -p "$d/sous/dossier"
attend "sous-dossier d'un dépôt jeune" "$d/sous/dossier" "$IDEE"
case "$(lance "$d" "$IDEE")" in *"prompt 2/3"*) ok "même projet depuis la racine";; *) ko "même projet depuis la racine" "";; esac

# --- le jugement est figé à la première vue
d="$WORK/p/fige"; depot "$d" 1
attend "jeune à la première vue" "$d" "$IDEE"
for i in 1 2 3 4 5; do git -C "$d" -c core.hooksPath=/dev/null -c user.name=t -c user.email=t@t commit -q --allow-empty -m "x$i"; done
attend "reste naissant malgré de nouveaux commits" "$d" "$IDEE"
d="$WORK/p/fige2"; depot "$d" 5
refuse "établi à la première vue" "$d" "$IDEE"
git -C "$d" update-ref -d HEAD
refuse "reste établi ensuite" "$d" "$IDEE"

# --- hors git
d="$WORK/p/plein"; mkdir -p "$d"; for i in $(seq 1 11); do : > "$d/f$i"; done
refuse "11 entrées hors git" "$d" "$IDEE"
d="$WORK/p/caches"; mkdir -p "$d"; for i in $(seq 1 11); do : > "$d/.f$i"; done; : > "$d/a"
attend "fichiers cachés non comptés" "$d" "$IDEE"

# --- session antérieure
t="$WORK/transcripts"; mkdir -p "$t"; : > "$t/ancienne.jsonl"
d="$WORK/p/repris"; mkdir -p "$d"
refuse "session antérieure dans ce dossier" "$d" "$IDEE" "$t/courante.jsonl"
t2="$WORK/transcripts2"; mkdir -p "$t2"; : > "$t2/courante.jsonl"
d="$WORK/p/nouveau"; mkdir -p "$d"
attend "seule la session courante existe" "$d" "$IDEE" "$t2/courante.jsonl"

# --- /clear après une première commande : le projet reste naissant
t3="$WORK/transcripts3"; mkdir -p "$t3"; : > "$t3/premiere.jsonl"
d="$WORK/p/clear"; mkdir -p "$d"
refuse "première commande /" "$d" "/init" "$t3/premiere.jsonl"
: > "$t3/apres-clear.jsonl"
attend "idée après /clear" "$d" "$IDEE" "$t3/apres-clear.jsonl"

# --- exclusions
refuse "le home" "$WORK/home" "$IDEE"
refuse "~/.claude" "$WORK/claude" "$IDEE"
refuse "dossier inexistant" "$WORK/p/nulle-part" "$IDEE"
d="$WORK/p/pipeline"; mkdir -p "$d"
refuse "pipeline claude -p" "$d" "$IDEE" "" "sdk-cli"
attend "le pipeline n'a pas consommé le projet" "$d" "$IDEE"

# --- kill-switch
d="$WORK/p/off"; mkdir -p "$d"
touch "$WORK/claude/projets-proches.off"
refuse "kill-switch" "$d" "$IDEE"
rm "$WORK/claude/projets-proches.off"

# --- fail-open
d="$WORK/p/corrompu"; mkdir -p "$d"
cp "$STATE" "$STATE.bak"; echo "pas du json" > "$STATE"
attend "état corrompu : repart de zéro" "$d" "$IDEE"
sortie="$(echo 'pas du json' | HOME="$WORK/home" python3 "$RUN" 2>/dev/null)"
[ "$sortie" = "{}" ] && ok "entrée illisible : {}" || ko "entrée illisible : {}" "$sortie"
mv "$WORK/claude/hooks/projets-proches.json" "$WORK/claude/hooks/x.json"
sortie="$(lance "$d" "$IDEE")"
[ "$sortie" = "{}" ] && ok "règles absentes : {}" || ko "règles absentes : {}" "$sortie"
mv "$WORK/claude/hooks/x.json" "$WORK/claude/hooks/projets-proches.json"

echo "---"
echo "$PASS réussis, $FAIL échoués"
[ "$FAIL" -eq 0 ]
