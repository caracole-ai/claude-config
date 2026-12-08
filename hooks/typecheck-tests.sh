#!/bin/bash
# Tests de hooks/typecheck.py : faux projet npm dont le script typecheck imprime des erreurs TS choisies.
# Usage : hooks/typecheck-tests.sh   (sortie : une ligne PASS/FAIL par cas + total, exit 1 si échec)
# Fixture sous ~/.claude/.tmp (hors du home direct, pas sous un préfixe tmp), cache dans un dossier jetable.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
python3 - "$HERE" <<'PY'
import importlib.util, json, os, shutil, subprocess, sys, tempfile

here = sys.argv[1]
state = tempfile.mkdtemp(prefix="typecheck-state.")
os.environ["TYPECHECK_STATE_DIR"] = state
fixture = os.path.join(os.path.expanduser("~/.claude/.tmp"), "typecheck-tests.%d" % os.getpid())
results = []


def record(name, ok, detail=""):
    results.append(ok)
    print(("PASS  " if ok else "FAIL  ") + name + ("" if ok else "   -> " + detail))


spec = importlib.util.spec_from_file_location("typecheck", os.path.join(here, "typecheck.py"))
tc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tc)

pkg = os.path.join(fixture, "app")
os.makedirs(os.path.join(pkg, "src"))
with open(os.path.join(pkg, "package.json"), "w") as f:
    json.dump({"name": "app", "scripts": {"type-check": "node fake.js"}}, f)
open(os.path.join(pkg, "package-lock.json"), "w").close()
with open(os.path.join(pkg, "fake.js"), "w") as f:
    f.write("const fs=require('fs');const o=fs.readFileSync('out.txt','utf8');"
            "if(o.includes('SLEEP'))setTimeout(()=>{},60000);else{process.stdout.write(o);process.exit(o.trim()?2:0)}\n")
A, B = os.path.join(pkg, "src", "a.ts"), os.path.join(pkg, "src", "b.ts")


def out(text):
    with open(os.path.join(pkg, "out.txt"), "w") as f:
        f.write(text)


def run_cli(paths):
    r = subprocess.run([os.path.join(here, "typecheck.py")], input=json.dumps({"paths": paths}).encode(),
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=60)
    return json.loads(r.stdout or b"{}").get("errors"), r.stderr.decode()


ERR_A = "src/a.ts(3,5): error TS2322: Type 'string' is not assignable to type 'number'.\n"
ERR_B = "src/b.ts(10,1): error TS2304: Cannot find name 'x'.\n"

print("=== analyse de sortie ===")
p = tc.parse_errors("\x1b[96msrc/a.ts\x1b[0m:\x1b[93m3\x1b[0m:\x1b[93m5\x1b[0m - \x1b[91merror\x1b[0m TS2322: Type bad.\n")
record("format_pretty_ansi", [k for k, _, _ in p] == ["src/a.ts|TS2322|Type bad."], repr(p))
p = tc.parse_errors("moteur typecheck: src/x.ts(1,2): error TS1005: ';' expected.\n")
record("prefixe_pnpm_r", [f for _, _, f in p] == ["src/x.ts"], repr(p))
p = tc.parse_errors(ERR_A + ERR_A.replace("(3,5)", "(4,5)"))
record("doublon_meme_cle_hors_ligne", len(p) == 1, repr(p))
record("relevant_extensions", tc.relevant(["/a.ts", "/b.vue", "/c.js", "/d.md", "/e.tsx"]) == ["/a.ts", "/b.vue", "/e.tsx"])

print("=== projet ===")
out("")
errs, err = run_cli([A])
record("propre_rien", errs == [] and not err, "%r %r" % (errs, err))
record("hors_package_rien", run_cli(["/nulle/part/x.ts"])[0] == [])
record("js_ignore", run_cli([os.path.join(pkg, "src", "c.js")])[0] == [])

shutil.rmtree(state); os.makedirs(state)
out(ERR_A + ERR_B)
errs, _ = run_cli([A])
record("premier_passage_fichier_edite_seul", len(errs) == 1 and "src/a.ts(3,5): TS2322" in errs[0], repr(errs))
errs, _ = run_cli([A])
record("deuxieme_passage_deja_connu", errs == [], repr(errs))
out(ERR_A.replace("(3,5)", "(7,5)") + ERR_B)
record("ligne_deplacee_pas_nouvelle", run_cli([A])[0] == [])
out(ERR_A + ERR_B + "src/c.ts(1,1): error TS2554: Expected 1 arguments, but got 0.\n")
errs, _ = run_cli([A])
record("nouvelle_erreur_ailleurs_signalee", len(errs) == 1 and "src/c.ts" in errs[0] and "npm run type-check" in errs[0], repr(errs))

out("Error: something broke\n")
errs, err = run_cli([A])
record("exit_sans_erreur_ts_failopen", errs == [] and "sans erreur TS lisible" in err, "%r %r" % (errs, err))

out("SLEEP")
r = tc.run_script("npm", "type-check", pkg, 2)
record("timeout_none", r is None)

record("pm_npm_par_lockfile", tc.package_manager(pkg, tc.load_rules()["lockfiles"]) == "npm")
open(os.path.join(fixture, "pnpm-lock.yaml"), "w").close()
os.unlink(os.path.join(pkg, "package-lock.json"))
record("pm_pnpm_remonte", tc.package_manager(pkg, tc.load_rules()["lockfiles"]) == "pnpm")

shutil.rmtree(fixture, ignore_errors=True)
shutil.rmtree(state, ignore_errors=True)
print("TOTAL %d/%d PASS" % (sum(results), len(results)))
sys.exit(0 if all(results) else 1)
PY
