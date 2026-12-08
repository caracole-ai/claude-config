#!/usr/bin/env bash
# Tests du hook PostToolUse hooks/repo-collab.py : faux gh (aucun appel réseau), payloads Bash et MCP.
# Usage : hooks/repo-collab-tests.sh   (sortie : une ligne PASS/FAIL par cas + total, exit 1 si échec)
set -u
HOOKS="$(cd "$(dirname "$0")" && pwd)"
HOOK="$HOOKS/repo-collab.py"
WORK="$(cd "${TMPDIR:-/tmp}" && pwd)/repo-collab-tests.$$"
mkdir -p "$WORK/hook" "$WORK/bin"
trap 'rm -rf "$WORK"' EXIT

# Copie du hook : CLAUDE_DIR devient $WORK (kill-switch $WORK/repo-collab.off), gh_candidates vide.
cp "$HOOK" "$WORK/hook/"
python3 - "$HOOKS/repo-collab.json" "$WORK/hook/repo-collab.json" <<'PY'
import json, sys
rules = json.load(open(sys.argv[1]))
rules["gh_candidates"] = []
rules["timeout_s"] = 5
json.dump(rules, open(sys.argv[2], "w"))
PY
RUN="$WORK/hook/repo-collab.py"
LOGIN=$(jq -r .collaborator "$HOOKS/repo-collab.json")

# Faux gh : journalise ses arguments, répond selon FAKE_GH (owner_type, admin, collab, putfail).
cat > "$WORK/bin/gh" <<'PY'
#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
open(os.environ["FAKE_GH_LOG"], "a").write(" ".join(args) + "\n")
mode = dict(kv.split("=") for kv in os.environ.get("FAKE_GH", "").split(",") if kv)
login = os.environ["FAKE_LOGIN"]
path = next(a for a in args if a.startswith("repos/"))
parts = path.split("/")
full = "/".join(parts[1:3])
if "-X" in args:
    if mode.get("putfail"):
        sys.stderr.write("HTTP 422: Validation Failed\n"); sys.exit(1)
    print(json.dumps({"invitee": {"login": login}, "permissions": "admin" if "permission=admin" in args else "write"}))
elif len(parts) == 3:
    if parts[2] == "missing":
        sys.stderr.write("gh: Not Found (HTTP 404)\n"); sys.exit(1)
    owner = mode.get("owner", parts[1])
    print(json.dumps({"full_name": full, "owner": {"login": owner, "type": mode.get("type", "User")},
                      "permissions": {"admin": mode.get("admin", "1") == "1"}}))
elif parts[3] == "collaborators":
    sys.exit(0 if mode.get("collab") else 1)
elif parts[3] == "invitations":
    perm = "admin" if mode.get("type") == "Organization" else "write"
    print(json.dumps([{"invitee": {"login": login}, "permissions": perm}]))
PY
chmod +x "$WORK/bin/gh"

pass=0; fail=0
ok() { pass=$((pass+1)); echo "PASS $1"; }
ko() { fail=$((fail+1)); echo "FAIL $1 (out: ${OUT:0:200})"; [ -s "$WORK/stderr" ] && sed 's/^/     stderr: /' "$WORK/stderr"; }

# run <fake_gh_mode> <payload_json>  -> $OUT, $CTX, $WORK/gh.log, $WORK/stderr
run() {
  : > "$WORK/gh.log"
  OUT=$(printf '%s' "$2" | PATH="$WORK/bin:/usr/bin:/bin" FAKE_GH="$1" FAKE_GH_LOG="$WORK/gh.log" FAKE_LOGIN="$LOGIN" \
        python3 "$RUN" 2>"$WORK/stderr")
  CTX=$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.additionalContext // empty' 2>/dev/null)
}
bash_payload() { jq -cn --arg c "$1" --arg o "$2" --arg e "${3:-}" \
  '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:$c},tool_response:{stdout:$o,stderr:$e,interrupted:false}}'; }
mcp_payload() { jq -cn --arg t "$1" --arg x "$2" \
  '{hook_event_name:"PostToolUse",tool_name:$t,tool_input:{},tool_response:[{type:"text",text:$x}]}'; }
puts() { grep -c -- "-X PUT" "$WORK/gh.log"; }
calls() { grep -c . "$WORK/gh.log"; }

# 1. gh repo create, dépôt personnel : PUT sans permission=admin, invitation write relayée
run "" "$(bash_payload 'gh repo create foo --private' 'https://github.com/caracole-ai/foo')"
if [ "$(puts)" = 1 ] && ! grep -q "permission=admin" "$WORK/gh.log" && printf '%s' "$CTX" | grep -q "invité sur caracole-ai/foo, droits write (maximum"; then
  ok "create personnel -> PUT write"; else ko "create personnel -> PUT write"; fi

# 2. dépôt d'organisation : permission=admin
run "type=Organization" "$(bash_payload 'gh repo create acme/foo --public' 'https://github.com/acme/foo')"
if grep -q "PUT repos/acme/foo/collaborators/$LOGIN -f permission=admin" "$WORK/gh.log" && printf '%s' "$CTX" | grep -q "droits admin"; then
  ok "create organisation -> PUT admin"; else ko "create organisation -> PUT admin"; fi

# 3. déjà collaborateur : pas de PUT
run "collab=1" "$(bash_payload 'gh repo create foo' 'https://github.com/caracole-ai/foo')"
if [ "$(puts)" = 0 ] && printf '%s' "$CTX" | grep -q "déjà collaborateur"; then
  ok "déjà collaborateur -> pas de PUT"; else ko "déjà collaborateur -> pas de PUT"; fi

# 4. --source --push : URL répétée (.git) -> un seul PUT
run "" "$(bash_payload 'gh repo create foo --source=. --push' $'https://github.com/caracole-ai/foo\n✓ Added remote https://github.com/caracole-ai/foo.git\nTo https://github.com/caracole-ai/foo.git')"
if [ "$(puts)" = 1 ]; then ok "URL répétée -> un seul PUT"; else ko "URL répétée -> un seul PUT"; fi

# 5. fork existant (stderr « already exists »)
run "" "$(bash_payload 'rtk gh repo fork cli/cli --clone=false' '' 'caracole-ai/cli already exists')"
if grep -q "PUT repos/caracole-ai/cli/collaborators/$LOGIN" "$WORK/gh.log"; then
  ok "fork existant (stderr) -> PUT"; else ko "fork existant (stderr) -> PUT"; fi

# 6. dépôt dont on n'est pas admin (amont) : ignoré en silence
run "admin=0" "$(bash_payload 'gh repo fork cli/cli' 'https://github.com/cli/cli')"
if [ "$OUT" = "{}" ] && [ "$(puts)" = 0 ] && [ ! -s "$WORK/stderr" ]; then
  ok "non admin -> {}"; else ko "non admin -> {}"; fi

# 7. Bash sans gh repo create|fork : gh jamais appelé
run "" "$(bash_payload 'git push origin main' 'To https://github.com/caracole-ai/foo.git')"
if [ "$OUT" = "{}" ] && [ "$(calls)" = 0 ]; then ok "autre commande -> {} sans appel gh"; else ko "autre commande -> {} sans appel gh"; fi

# 8. MCP create_repository, réponse minimale {id, url}
run "" "$(mcp_payload mcp__plugin_github_github__create_repository '{"id":"1","url":"https://github.com/caracole-ai/bar"}')"
if grep -q "PUT repos/caracole-ai/bar/collaborators/$LOGIN" "$WORK/gh.log"; then
  ok "MCP create (url) -> PUT"; else ko "MCP create (url) -> PUT"; fi

# 9. MCP fork : full_name du fork, jamais le parent
run "" "$(mcp_payload mcp__plugin_github_github__fork_repository '{"full_name":"caracole-ai/cli","html_url":"https://github.com/caracole-ai/cli","parent":{"full_name":"cli/cli","html_url":"https://github.com/cli/cli"}}')"
if [ "$(puts)" = 1 ] && grep -q "PUT repos/caracole-ai/cli/" "$WORK/gh.log" && ! grep -q "repos/cli/cli" "$WORK/gh.log"; then
  ok "MCP fork -> fork seul"; else ko "MCP fork -> fork seul"; fi

# 10. échec du PUT : relayé avec la commande manuelle
run "putfail=1" "$(bash_payload 'gh repo create foo' 'https://github.com/caracole-ai/foo')"
if printf '%s' "$CTX" | grep -q "échec de l'invitation.*HTTP 422.*Commande manuelle : gh api -X PUT"; then
  ok "PUT en échec -> relayé"; else ko "PUT en échec -> relayé"; fi

# 11. propriétaire = collaborateur : rien
run "owner=$LOGIN" "$(bash_payload 'gh repo create foo' "https://github.com/$LOGIN/foo")"
if [ "$OUT" = "{}" ] && [ "$(puts)" = 0 ]; then ok "propriétaire = collaborateur -> {}"; else ko "propriétaire = collaborateur -> {}"; fi

# 12. URL github.com qui n'est pas un dépôt (404) : ignorée en silence
run "" "$(bash_payload 'gh repo create foo' $'https://github.com/caracole-ai/missing\nhttps://github.com/caracole-ai/foo')"
if [ "$(puts)" = 1 ] && ! printf '%s' "$CTX" | grep -q "échec"; then ok "404 -> ignoré"; else ko "404 -> ignoré"; fi

# 13. kill-switch
touch "$WORK/repo-collab.off"
run "" "$(bash_payload 'gh repo create foo' 'https://github.com/caracole-ai/foo')"
if [ "$OUT" = "{}" ] && [ "$(calls)" = 0 ] && grep -q "repo-collab.off" "$WORK/stderr"; then
  ok "kill-switch -> {}"; else ko "kill-switch -> {}"; fi
rm -f "$WORK/repo-collab.off"

# 14. entrée invalide / autre événement : fail-open
OUT=$(printf 'pas du json' | python3 "$RUN" 2>/dev/null)
[ "$OUT" = "{}" ] && ok "stdin invalide -> {}" || ko "stdin invalide -> {}"

echo "---"
echo "$pass PASS, $fail FAIL"
[ "$fail" = 0 ]
