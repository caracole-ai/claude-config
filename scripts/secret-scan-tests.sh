#!/usr/bin/env bash
# Tests de scripts/secret-scan.py dans un dépôt git jetable.
# Usage : scripts/secret-scan-tests.sh   (une ligne PASS/FAIL par cas + total, exit 1 si échec)
# Les fausses clés sont assemblées à l'exécution : ce fichier n'en contient aucune et passe son propre scan.
set -u
SCAN="$(cd "$(dirname "$0")" && pwd)/secret-scan.py"
WORK="$(cd "${TMPDIR:-/tmp}" && pwd)/secret-scan-tests.$$"
mkdir -p "$WORK" && cd "$WORK" || exit 1
trap 'rm -rf "$WORK"' EXIT
git init -q . && git config user.email t@t && git config user.name t && git config commit.gpgsign false

FILLER=$(printf 'a1B2c3D4e5%.0s' 1 2 3)
ANTHROPIC="sk-ant-""api03-$FILLER"
PRIVATE="-----BEGIN ""OPENSSH PRIVATE KEY-----"

pass=0; fail=0
ok() { pass=$((pass+1)); echo "PASS $1"; }
ko() { fail=$((fail+1)); echo "FAIL $1 (exit $RC, out: ${OUT:0:200})"; }
# scan [--history] -> $RC, $OUT (stderr)
scan() { OUT=$(python3 "$SCAN" "$@" 2>&1 >/dev/null); RC=$?; }
stage() { printf '%s\n' "$2" > "$1"; git add "$1"; }

stage notes.md "texte sans clé"; scan
[ "$RC" = 0 ] && ok "texte sans clé -> 0" || ko "texte sans clé -> 0"
git commit -qm init

stage notes.md $'ligne 1\nANTHROPIC_API_KEY='"$ANTHROPIC"; scan
if [ "$RC" = 1 ] && printf '%s' "$OUT" | grep -q "notes.md:2  anthropic"; then ok "clé ajoutée -> 1, chemin:ligne"; else ko "clé ajoutée -> 1, chemin:ligne"; fi
printf '%s' "$OUT" | grep -qF "$FILLER" && ko "valeur masquée" || ok "valeur masquée"

stage notes.md "$PRIVATE"; scan
[ "$RC" = 1 ] && printf '%s' "$OUT" | grep -q private_key && ok "clé privée -> 1" || ko "clé privée -> 1"

stage notes.md $'postgres://app:<POSTGRES_PASSWORD>@db:5432/app\nredis://u:${REDIS_PASS}@cache\nstop-and-ask-means-free-text-turn'; scan
[ "$RC" = 0 ] && ok "placeholders et mots composés -> 0" || ko "placeholders et mots composés -> 0"

URL_PASS="hunter2secret"
stage notes.md "https://u:$URL_PASS@example.com/x"; scan
[ "$RC" = 1 ] && printf '%s' "$OUT" | grep -q url_credentials && ok "mot de passe dans une URL -> 1" || ko "mot de passe dans une URL -> 1"

# Clé déjà commitée : modifier une autre ligne du fichier ne bloque pas (seules les lignes ajoutées comptent).
printf '%s\n' "ancienne $ANTHROPIC" > old.md; git add old.md; git commit -qm old --no-verify
printf '%s\n%s\n' "ancienne $ANTHROPIC" "nouvelle ligne" > old.md; git add old.md; git checkout -q -- notes.md 2>/dev/null; git reset -q notes.md; scan
[ "$RC" = 0 ] && ok "clé préexistante, autre ligne modifiée -> 0" || ko "clé préexistante, autre ligne modifiée -> 0"
git commit -qm more --no-verify

# Historique : la clé supprimée du dernier commit reste détectée.
git rm -q old.md && git commit -qm rm; scan --history
[ "$RC" = 1 ] && printf '%s' "$OUT" | grep -q "old.md:1  anthropic" && ok "--history voit une clé supprimée -> 1" || ko "--history voit une clé supprimée -> 1"

echo "---"
echo "$pass PASS, $fail FAIL"
[ "$fail" = 0 ]
