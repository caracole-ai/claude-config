#!/bin/bash
# SessionStart hook — Cognitive posture directive injection
#
# Injects a single "anticipate side effects" directive plus its guard-rail
# (explicit, never silent scope creep — Surgical changes / Coherence first win)
# once per session (startup, resume, clear, compact) rather than on every prompt,
# so it never accumulates in context. Trimmed 2026-09-21: the former bullets
# (bug classes, proactive risk reporting, solutions over observations) duplicated
# CLAUDE.md rules (Pattern-bug → Explore agent, DoD "Non vérifié, risque") or the
# model's defaults.
#
# Activation:
#   1) Path gate — the project dir (CLAUDE_PROJECT_DIR, else the hook payload's
#      cwd, else PWD) is /Volumes/SSD/PROJECTS or any directory below it.
#      Anything else: no-op.
#   2) Stage exclusion — when metaDashboard has written <project>/.claude/active-flow
#      with a stage type, only whitelisted stages get the directive. Other stages
#      (incubation, brainstorm, design, awwwards, promo…) are intentionally skipped:
#      the directive would be redundant (Hugo already critiques) or counterproductive
#      (design audacity, marketing copy). No sentinel = interactive work = inject.
#
# Whitelist matches metaDashboard's spawnStage config.type values:
#   pipeline_specs (30)  · build (40)  · validation (45)  · review (50)
#   pipeline_domain_spec (63) · pipeline_administrability (65)
#   pipeline_hardening (67)   · pipeline_seo_optimizer (68)
#
# Manual test (expect the directive JSON):
#   echo '{"cwd":"/Volumes/SSD/PROJECTS/x"}' | env -u CLAUDE_PROJECT_DIR ./cognitive-posture.sh

set -u

WHITELIST=(
  pipeline_specs
  build
  validation
  review
  pipeline_domain_spec
  pipeline_administrability
  pipeline_hardening
  pipeline_seo_optimizer
)

DIRECTIVE='[Posture cognitive]
Pour cette session : anticiper les effets de bord avant qu'\''ils n'\''apparaissent.

Garde-fou : si l'\''anticipation produit du scope creep ou de la sur-ingénierie, l'\''expliciter au lieu de l'\''implémenter silencieusement. Les règles « Surgical changes » et « Coherence first » du CLAUDE.md priment.'

inject() {
  jq -n --arg c "$DIRECTIVE" \
    '{hookSpecificOutput:{hookEventName:"SessionStart",additionalContext:$c}}'
  exit 0
}

# Empty JSON object = valid no-op. Empty stdout fails Claude Code's JSON
# validation with "Hook JSON output validation failed — (root): Invalid input".
noop() {
  printf '{}\n'
  exit 0
}

INPUT=$(cat)
PAYLOAD_CWD=$(printf '%s' "$INPUT" | jq -r '.cwd // empty' 2>/dev/null)
PROJECT_DIR="${CLAUDE_PROJECT_DIR:-${PAYLOAD_CWD:-$PWD}}"

# Gate 1 — path: /Volumes/SSD/PROJECTS itself or anything below it.
case "$PROJECT_DIR" in
  /Volumes/SSD/PROJECTS|/Volumes/SSD/PROJECTS/*) ;;
  *) noop ;;
esac

# Gate 2 — stage exclusion (flow piloted by metaDashboard).
SENTINEL="$PROJECT_DIR/.claude/active-flow"
if [ -f "$SENTINEL" ]; then
  # Sentinel format: {"stage":"pipeline_specs","projectId":"...","pid":1234,"startedAt":"..."}
  STAGE=$(sed -n 's/.*"stage"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$SENTINEL" 2>/dev/null | head -1)
  if [ -n "$STAGE" ]; then
    for s in "${WHITELIST[@]}"; do
      [ "$STAGE" = "$s" ] && inject
    done
    noop
  fi
fi

inject
