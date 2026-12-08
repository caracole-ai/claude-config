#!/bin/bash
# Tests DoD v2 — ~/.claude/scripts/dod-snapshot.py (UserPromptSubmit) + dod-check.py (Stop).
# Usage : scripts/dod-tests.sh   (DOD_SCRIPTS=<dossier> pour tester une autre copie des scripts)
# Tout est écrit dans un dossier temporaire hors de tout dépôt git, supprimé en fin de run.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPTS="${DOD_SCRIPTS:-$HOME/.claude/scripts}"
python3 - "$HERE" "$SCRIPTS" <<'PY'
import json, os, shutil, subprocess, sys, tempfile

here, scripts = sys.argv[1], sys.argv[2]
work = tempfile.mkdtemp(prefix="dod-tests.")
nogit = os.path.join(work, "nogit")
os.makedirs(nogit)
CHECK = os.path.join(scripts, "dod-check.py")
SNAP = os.path.join(scripts, "dod-snapshot.py")
SNAPDIR = os.path.expanduser("~/.claude/.tmp/dod")
results = []


def record(name, ok, detail=""):
    results.append(ok)
    print(("PASS  " if ok else "FAIL  ") + name + ("" if ok else "   -> " + detail))


def user(text):
    return {"type": "user", "message": {"role": "user", "content": text}}


def tool_use(name, inp):
    return {"type": "assistant", "message": {"role": "assistant", "content": [
        {"type": "tool_use", "id": "t1", "name": name, "input": inp}]}}


def tool_result():
    return {"type": "user", "message": {"role": "user", "content": [
        {"type": "tool_result", "tool_use_id": "t1", "content": "ok"}]}}


def text(t):
    return {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": t}]}}


FAIT = "Fait."
DOD = "**Vérifié** : /x. **Non vérifié, risque** : rien."
EDIT = {"file_path": "/x", "old_string": "a", "new_string": "b"}


def turn(tool, inp, final=FAIT):
    return [user("fais"), tool_use(tool, inp), tool_result(), text(final)]


def write_transcript(name, entries):
    path = os.path.join(work, name + ".jsonl")
    with open(path, "w", encoding="utf-8") as f:
        for e in entries:
            f.write(json.dumps(e, ensure_ascii=False) + "\n")
    return path


def run(script, payload_bytes):
    r = subprocess.run([script], input=payload_bytes, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=30)
    return r.returncode, r.stdout.decode("utf-8", "replace"), r.stderr.decode("utf-8", "replace")


def check(name, entries, expect, session_id="dodv2-nosnap", cwd=here, stop_hook_active=False):
    path = write_transcript(name, entries)
    code, out, err = run(CHECK, json.dumps({"session_id": session_id, "transcript_path": path,
                                            "cwd": cwd, "stop_hook_active": stop_hook_active}).encode())
    reason = ""
    if code != 0:
        got = "exit%d" % code
    elif not out.strip():
        got = "pass"
    else:
        try:
            parsed = json.loads(out)
            got = parsed.get("decision") or "pass"
            reason = parsed.get("reason", "")
        except ValueError:
            got = "invalid-json"
    record(name + " -> " + expect, got == expect and not err.strip(),
           "got=%s stderr=%s out=%s" % (got, err.strip()[:120], out[:120]))
    return reason


print("=== (a) scan du transcript ===")
check("edit_sans_dod", turn("Edit", EDIT), "block")
check("edit_avec_dod", turn("Edit", EDIT, DOD), "pass")
check("bash_sed_i", turn("Bash", {"command": "sed -i 's/a/b/' /x"}), "block")
check("bash_redirect_tmp", turn("Bash", {"command": "echo x > /tmp/y"}), "pass")
check("bash_lecture_pipe", turn("Bash", {"command": "cat /etc/hosts | grep a"}), "pass")
check("bash_git_commit", turn("Bash", {"command": "git commit -m x"}), "block")
check("mcp_github_push_files", turn("mcp__plugin_github_github__push_files", {}), "block")
check("mcp_jcodemunch_get_symbol", turn("mcp__jcodemunch__get_symbol", {"repo": "r", "symbol_id": "s"}), "pass")
check("mcp_jcodemunch_index_folder", turn("mcp__jcodemunch__index_folder", {"path": "."}), "pass")
check("artifact_read", turn("Artifact", {"action": "read", "url": "u"}), "pass")
check("artifact_sans_action", turn("Artifact", {"file_path": "/x.html"}), "block")
check("agent_explore", turn("Agent", {"subagent_type": "Explore", "prompt": "p", "description": "d"}), "pass")
check("agent_general_purpose", turn("Agent", {"subagent_type": "general-purpose", "prompt": "p", "description": "d"}), "block")
check("tour_sans_outil", [user("salut"), text(FAIT)], "pass")
check("stop_hook_active", turn("Edit", EDIT), "pass", stop_hook_active=True)
check("bypass_keyword", turn("Edit", EDIT, "Fait. __bypass_dod__"), "pass")

print("=== (a bis) cas limites Bash / MCP ===")
check("bash_rtk_proxy_ls", turn("Bash", {"command": "rtk proxy ls -la /Users/caracole"}), "pass")
check("bash_cd_and_rm_dist", turn("Bash", {"command": "cd /p && rm -rf ./dist"}), "block")
check("bash_var_scratchpad", turn("Bash", {"command": 'S=/private/tmp/x/scratchpad; mkdir -p "$S/a" && echo 1 > "$S/a/f"'}), "pass")
check("bash_heredoc_python_write", turn("Bash", {"command": "python3 - <<'EOF'\nopen('f','w').write('x')\nEOF"}), "block")
check("bash_python_read_only", turn("Bash", {"command": "python3 -c \"import json;print(json.load(open('/etc/x.json')))\""}), "pass")
check("bash_stderr_dup", turn("Bash", {"command": "ls /nope 2>&1 | head -1"}), "pass")
check("bash_multiline_rm", turn("Bash", {"command": "cd /p\nrm -rf ./build"}), "block")
check("bash_apostrophe_heredoc_sed", turn("Bash", {"command": "cat <<'EOF'\nl'audit\nEOF\nsed -i 's/a/b/' f.txt"}), "block")
check("bash_git_status", turn("Bash", {"command": "git status --short && git log --oneline -3"}), "pass")
check("bash_git_tag_list", turn("Bash", {"command": "git tag -l 'v*'"}), "pass")
check("bash_git_stash_list", turn("Bash", {"command": "git stash list"}), "pass")
check("bash_git_C_push", turn("Bash", {"command": "git -C /p push origin main"}), "block")
check("bash_npm_install", turn("Bash", {"command": "npm install lodash"}), "block")
check("bash_npm_test", turn("Bash", {"command": "npm test"}), "pass")
check("bash_sed_n", turn("Bash", {"command": "sed -n '1,5p' f"}), "pass")
check("bash_chmod_tmp", turn("Bash", {"command": "chmod +x /tmp/x.sh"}), "pass")
check("bash_chmod_project", turn("Bash", {"command": "chmod +x ./s.sh"}), "block")
check("bash_tee_project", turn("Bash", {"command": "echo a | tee out.txt"}), "block")
check("bash_for_do_rm", turn("Bash", {"command": "for f in a b; do rm -rf \"$f\"; done"}), "block")
check("bash_claude_plugin_disable", turn("Bash", {"command": "claude plugin disable foo@bar"}), "block")
check("mcp_hostinger_getAttached", turn("mcp__hostinger__VPS_getAttachedPublicKeysV1", {}), "pass")
check("mcp_figma_set_fills", turn("mcp__figma-console__figma_set_fills", {}), "block")
check("mcp_docs_read", turn("mcp__claude_ai_Claude_Docs__read", {}), "pass")
check("mcp_docs_batch", turn("mcp__claude_ai_Claude_Docs__batch", {}), "block")
check("mcp_chrome_navigate", turn("mcp__claude-in-chrome__navigate", {"url": "u"}), "pass")
check("mcp_context7_resolve", turn("mcp__plugin_context7_context7__resolve-library-id", {}), "pass")
check("agent_sans_type", turn("Agent", {"prompt": "p", "description": "d"}), "block")
check("agent_guide", turn("Agent", {"subagent_type": "claude-code-guide", "prompt": "p", "description": "d"}), "pass")

print("=== (a ter) substance v3 : test, visuel, typecheck ===")


def seq(*uses, final=DOD):
    entries = [user("fais")]
    for name, inp in uses:
        entries += [tool_use(name, inp), tool_result()]
    return entries + [text(final)]


def edit(path):
    return ("Edit", {"file_path": path, "old_string": "a", "new_string": "b"})


def bash(cmd):
    return ("Bash", {"command": cmd})


TS, CSS, VUE = "/proj/src/a.ts", "/proj/src/a.css", "/proj/src/A.vue"
r = check("ts_sans_test", seq(edit(TS)), "block")
record("ts_sans_test_raison_code", "Code modifié (/proj/src/a.ts)" in r, r[:200])
record("ts_sans_test_marqueurs_presents_pas_de_manquant", "Manquant" not in r, r[:200])
check("ts_puis_test", seq(edit(TS), bash("pnpm test")), "pass")
check("ts_puis_check_rtk", seq(edit(TS), bash("rtk pnpm -s check")), "pass")
check("ts_test_avant_edit", seq(bash("pnpm test"), edit(TS)), "block")
check("ts_raison_declaree", seq(edit(TS), final="**Vérifié** : /x. **Non vérifié, risque** : aucun test, projet sans suite."), "pass")
check("ts_raison_avant_non_verifie_ignoree", seq(edit(TS), final="Pas de test. **Vérifié** : /x. **Non vérifié, risque** : rien."), "block")
check("md_sans_test", seq(edit("/proj/README.md")), "pass")
check("ts_scratchpad_ignore", seq(edit("/private/tmp/claude-501/x/scratchpad/s.ts")), "pass")
r = check("css_sans_navigateur", seq(edit(CSS)), "block")
record("css_raison_interface", "Interface modifiée (/proj/src/a.css)" in r and "Code modifié" not in r, r[:200])
check("css_puis_playwright", seq(edit(CSS), bash("playwright-cli screenshot")), "pass")
check("css_puis_chrome_mcp", seq(edit(CSS), ("mcp__claude-in-chrome__computer", {"action": "screenshot"})), "pass")
check("css_raison_visuel", seq(edit(CSS), final="**Vérifié** : /x. **Non vérifié, risque** : rendu visuel non regardé, retouche de marge."), "pass")
r = check("vue_ni_test_ni_visuel", seq(edit(VUE)), "block")
record("vue_deux_raisons", "Code modifié" in r and "Interface modifiée" in r, r[:300])
check("vue_test_et_navigateur", seq(edit(VUE), bash("pnpm vitest run"), bash("agent-browser snapshot")), "pass")
check("stop_hook_active_substance", seq(edit(TS)), "pass", stop_hook_active=True)

# Branchement typecheck : faux projet npm hors préfixe tmp (sinon l'édition serait ignorée).
fixture = os.path.join(os.path.expanduser("~/.claude/.tmp"), "dod-typecheck.%d" % os.getpid())
os.makedirs(os.path.join(fixture, "src"))
with open(os.path.join(fixture, "package.json"), "w") as f:
    json.dump({"name": "fx", "scripts": {"typecheck": "node fake.js"}}, f)
open(os.path.join(fixture, "package-lock.json"), "w").close()
with open(os.path.join(fixture, "fake.js"), "w") as f:
    f.write("process.stdout.write('src/a.ts(2,3): error TS2322: Type bad.\\n');process.exit(2)\n")
os.environ["TYPECHECK_STATE_DIR"] = tempfile.mkdtemp(prefix="dod-typecheck-state.")
FX = os.path.join(fixture, "src", "a.ts")
r = check("typecheck_erreur_nouvelle", seq(edit(FX), bash("pnpm test")), "block")
record("typecheck_raison_listee", "Nouvelles erreurs de types" in r and "src/a.ts(2,3): TS2322 Type bad." in r, r[:300])
shutil.rmtree(os.environ["TYPECHECK_STATE_DIR"], ignore_errors=True)
check("typecheck_deja_lance_par_le_modele", seq(edit(FX), bash("pnpm typecheck && pnpm test")), "pass")
check("typecheck_premier_passage_fichier_edite", seq(edit(FX), bash("pnpm test")), "block")
check("typecheck_cache_connu_2e_passage", seq(edit(FX), bash("pnpm test")), "pass")
shutil.rmtree(fixture, ignore_errors=True)
shutil.rmtree(os.environ.pop("TYPECHECK_STATE_DIR"), ignore_errors=True)

print("=== (b) empreinte git ===")
repo = os.path.join(work, "repo")
shutil.rmtree(repo, ignore_errors=True)
os.makedirs(repo)
subprocess.run(["git", "init", "-q"], cwd=repo, check=True)
subprocess.run(["git", "config", "user.email", "t@t"], cwd=repo, check=True)
subprocess.run(["git", "config", "user.name", "t"], cwd=repo, check=True)
with open(os.path.join(repo, "f.txt"), "w") as f:
    f.write("a\n")
with open(os.path.join(repo, ".gitignore"), "w") as f:
    f.write("build/\n")
subprocess.run(["git", "add", "-A"], cwd=repo, check=True)
subprocess.run(["git", "commit", "-q", "-m", "init"], cwd=repo, check=True)


def snapshot(session_id, cwd):
    code, out, err = run(SNAP, json.dumps({"session_id": session_id, "cwd": cwd, "transcript_path": "", "prompt": "x"}).encode())
    data = None
    try:
        with open(os.path.join(SNAPDIR, session_id + ".json")) as f:
            data = json.load(f)
    except (OSError, ValueError):
        pass
    return code, out, err, data


code, out, err, snap = snapshot("dodv2-fp", repo)
record("snapshot_git_fingerprint_non_null",
       code == 0 and out.strip() == "{}" and not err and bool(snap) and bool(snap.get("fingerprint"))
       and snap.get("toplevel") == os.path.realpath(repo),
       "code=%s out=%r err=%r snap=%s" % (code, out, err, snap))
with open(os.path.join(repo, "f.txt"), "a") as f:
    f.write("b\n")
reason = check("fp_modif_tracked_sans_dod", [user("x"), text(FAIT)], "block", session_id="dodv2-fp", cwd=repo)
record("fp_modif_tracked_declencheur_empreinte", "empreinte git modifiée" in reason, reason[:160])
check("fp_modif_tracked_avec_dod", [user("x"), text(DOD)], "pass", session_id="dodv2-fp", cwd=repo)
snapshot("dodv2-fp", repo)
check("fp_sans_modif", [user("x"), text(FAIT)], "pass", session_id="dodv2-fp", cwd=repo)
with open(os.path.join(repo, "new.txt"), "w") as f:
    f.write("n\n")
check("fp_nouveau_fichier_untracked", [user("x"), text(FAIT)], "block", session_id="dodv2-fp", cwd=repo)
snapshot("dodv2-fp", repo)
os.makedirs(os.path.join(repo, "build"))
with open(os.path.join(repo, "build", "out.js"), "w") as f:
    f.write("//\n")
check("fp_fichier_gitignore_ignore", [user("x"), text(FAIT)], "pass", session_id="dodv2-fp", cwd=repo)
sub = os.path.join(repo, "sub")
os.makedirs(sub)
snapshot("dodv2-fp", sub)
with open(os.path.join(repo, "f.txt"), "a") as f:
    f.write("c\n")
check("fp_cwd_sous_dossier", [user("x"), text(FAIT)], "block", session_id="dodv2-fp", cwd=sub)

code, out, err, snap = snapshot("dodv2-nogit", nogit)
record("snapshot_hors_git_fingerprint_null",
       code == 0 and out.strip() == "{}" and not err and bool(snap) and snap.get("fingerprint") is None,
       "code=%s out=%r err=%r snap=%s" % (code, out, err, snap))
check("nogit_edit_retombe_sur_B", turn("Edit", EDIT), "block", session_id="dodv2-nogit", cwd=nogit)
check("nogit_sans_outil", [user("x"), text(FAIT)], "pass", session_id="dodv2-nogit", cwd=nogit)
check("snapshot_absent_edit", turn("Edit", EDIT), "block", session_id="dodv2-jamais-vu", cwd=repo)

print("=== (c) robustesse ===")
for label, payload in (("stdin_vide", b""), ("stdin_invalide", b"{not json")):
    code, out, err = run(SNAP, payload)
    record("snapshot_" + label, code == 0 and out.strip() == "{}" and not err, "code=%s out=%r err=%r" % (code, out, err))
    code, out, err = run(CHECK, payload)
    record("check_" + label, code == 0 and not out.strip() and not err, "code=%s out=%r err=%r" % (code, out, err))
for script in (SNAP, CHECK):
    with open(script) as f:
        first = f.readline().rstrip("\n")
    record(os.path.basename(script) + "_executable_shebang",
           os.access(script, os.X_OK) and first == "#!/usr/bin/env python3", "x=%s shebang=%r" % (os.access(script, os.X_OK), first))

# nettoyage
shutil.rmtree(work, ignore_errors=True)
for sid in ("dodv2-fp", "dodv2-nogit"):
    try:
        os.unlink(os.path.join(SNAPDIR, sid + ".json"))
    except OSError:
        pass
print("TOTAL %d/%d PASS" % (sum(results), len(results)))
sys.exit(0 if all(results) else 1)
PY
