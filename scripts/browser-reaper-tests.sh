#!/usr/bin/env bash
# Tests de scripts/browser-reaper.py.
#  - cas simulés (sortie ps factice, horloge injectée, --dry-run) : détection, inactivité, veille, âge max, lanceur orphelin ;
#  - cas réel : un chrome-headless-shell lancé ici doit être fermé quand idle_minutes=0.
# Usage : scripts/browser-reaper-tests.sh   (une ligne PASS/FAIL par cas + total, exit 1 si échec)
set -u
REAPER="$(cd "$(dirname "$0")" && pwd)/browser-reaper.py"
WORK="${TMPDIR:-/tmp}/browser-reaper-tests.$$"
mkdir -p "$WORK"
trap 'rm -rf "$WORK"' EXIT
export BROWSER_REAPER_STATE="$WORK/state.json" BROWSER_REAPER_LOG="$WORK/reaper.log" BROWSER_REAPER_CONFIG="$WORK/cfg.json"
cat > "$WORK/cfg.json" <<'EOF'
{"idle_minutes": 30, "idle_cpu_percent": 1.0, "max_age_hours": 12, "orphan_launchers": ["hyperframes preview"]}
EOF

pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS $1"; }
ko()  { fail=$((fail+1)); echo "FAIL $1 — $2"; }

T0=1793800000   # epoch de référence
START="Wed Nov  4 20:00:00 2026"
# ps <cpu_headless> <cpu_userchrome> : écrit une sortie ps factice
ps_fake() {
  cat > "$WORK/ps.txt" <<EOF
    1     0 Tue Oct 20 10:02:12 2026   1:00.00 /sbin/launchd
  500     1 $START   0:01.00 node /x/.bin/hyperframes preview --foreground --no-open --force-new
  501   500 $START   $1 /c/chrome-headless-shell-mac-arm64/chrome-headless-shell --enable-automation --headless=new --remote-debugging-pipe
  502   501 $START   0:00.10 /c/chrome-headless-shell-mac-arm64/chrome-headless-shell --type=renderer --headless=old
  600     1 $START   $2 /Applications/Google Chrome.app/Contents/MacOS/Google Chrome
  601   600 $START   0:00.10 /Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer) --type=renderer
  700     1 $START   0:00.50 node /x/chrome-devtools-mcp --isolated --headless
  800   700 $START   0:00.20 /x/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing --remote-debugging-pipe --user-data-dir=/tmp/p
  900     1 $START   0:00.20 /usr/bin/soffice --headless --convert-to pdf
EOF
}
# run_dry <now> : décisions sans écrire l'état
run_dry() { BROWSER_REAPER_PS_FILE="$WORK/ps.txt" BROWSER_REAPER_NOW="$1" python3 -I "$REAPER" --dry-run; }
# passage non dry sur ps factice : écrit l'état ; le reaper n'envoie aucun signal quand BROWSER_REAPER_PS_FILE est posé
seed() { BROWSER_REAPER_PS_FILE="$WORK/ps.txt" BROWSER_REAPER_NOW="$1" python3 -I "$REAPER"; }

# 1. première vue : rien n'est fermé (délai de grâce)
rm -f "$WORK/state.json"; ps_fake 0:10.00 5:00.00
out=$(run_dry $T0)
[ -z "$out" ] && ok "première vue : délai de grâce" || ko "première vue" "$out"

# 2. inactif 30 min (passages toutes les 5 min, CPU constant) → le headless et Chrome for Testing sont visés, pas le Chrome perso ni soffice
rm -f "$WORK/state.json"; t=$T0
for i in 0 1 2 3 4 5; do seed $t >/dev/null; t=$((t+300)); done
out=$(run_dry $t)
echo "$out" | grep -q "pid 501 " && ok "headless inactif 30 min → fermé" || ko "headless inactif" "$out"
echo "$out" | grep -q "pid 800 " && ok "Chrome for Testing (chrome-devtools-mcp) inactif → fermé" || ko "Chrome for Testing" "$out"
echo "$out" | grep -q "lanceur pid 500" && ok "lanceur orphelin hyperframes preview fermé avec" || ko "lanceur orphelin" "$out"
echo "$out" | grep -qE "pid (600|601|700|900) " && ko "exclusions" "$out" || ok "Chrome perso, MCP node et soffice ignorés"
echo "$out" | grep -q "pid 800 .*lanceur" && ko "lanceur non listé" "$out" || ok "lanceur non listé (chrome-devtools-mcp) épargné"

# 3. actif : le CPU du headless monte à chaque passage → jamais fermé
rm -f "$WORK/state.json"; t=$T0; cpu=10
for i in 0 1 2 3 4 5 6 7; do ps_fake "0:$((cpu)).00" 5:00.00; seed $t >/dev/null; t=$((t+300)); cpu=$((cpu+9)); done
ps_fake "0:$((cpu)).00" 5:00.00
out=$(run_dry $t)
echo "$out" | grep -q "pid 501 " && ko "headless actif" "$out" || ok "headless actif (3 % CPU) → épargné"

# 4. retour de veille : écart de 8 h entre deux passages → compteur remis à zéro
rm -f "$WORK/state.json"; ps_fake 0:10.00 5:00.00
seed $T0 >/dev/null; seed $((T0+300)) >/dev/null
out=$(run_dry $((T0+300+8*3600)))
echo "$out" | grep -q "pid 501 " && ko "retour de veille" "$out" || ok "retour de veille → délai de grâce"

# 5. âge max : process démarré il y a > 12 h, actif → fermé quand même
rm -f "$WORK/state.json"; START="Mon Nov  2 08:00:00 2026"; t=$(python3 -c "import datetime;print(int(datetime.datetime(2026,11,4,9).timestamp()))")
ps_fake 0:10.00 5:00.00; seed $t >/dev/null
out=$(run_dry $((t+300)))
echo "$out" | grep -q "pid 501 (âgé" && ok "âge > 12 h → fermé" || ko "âge max" "$out"
START="Wed Nov  4 20:00:00 2026"

# 6. coupure : browser-reaper.off ne s'applique qu'au mode réel → vérifié par lecture du code
grep -q 'OFF_FLAG.exists() and not dry' "$REAPER" && ok "interrupteur browser-reaper.off présent" || ko "interrupteur" "absent"

# 7. cas réel : un vrai chrome-headless-shell lancé ici est fermé avec idle_minutes=0
BIN=$(ls -d "$HOME"/.cache/hyperframes/chrome/chrome-headless-shell/*/chrome-headless-shell-*/chrome-headless-shell 2>/dev/null | head -1)
if [ -n "$BIN" ]; then
  cat > "$WORK/cfg.json" <<'EOF'
{"idle_minutes": 0, "idle_cpu_percent": 1000, "max_age_hours": 12, "orphan_launchers": []}
EOF
  "$BIN" --headless=new --enable-automation --remote-debugging-port=0 --user-data-dir="$WORK/prof" about:blank >/dev/null 2>&1 &
  CPID=$!
  sleep 3
  rm -f "$WORK/state.json"
  BROWSER_REAPER_ONLY_PID=$CPID python3 -I "$REAPER" >/dev/null   # 1er passage : vu, délai 0 → fermé
  sleep 1
  if kill -0 $CPID 2>/dev/null; then ko "réel" "pid $CPID toujours vivant"; kill -9 $CPID; else ok "réel : chrome-headless-shell fermé"; fi
  grep -q "pid $CPID" "$WORK/reaper.log" && ok "réel : fermeture journalisée" || ko "journal" "$(cat "$WORK/reaper.log" 2>/dev/null)"
  pgrep -f "$WORK/prof" >/dev/null && ko "réel" "processus enfants restants" || ok "réel : aucun processus enfant restant"
else
  echo "SKIP cas réel : chrome-headless-shell introuvable"
fi

echo "---"; echo "$pass PASS, $fail FAIL"
[ "$fail" -eq 0 ]
