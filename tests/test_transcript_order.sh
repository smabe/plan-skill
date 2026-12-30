#!/bin/bash
# transcript-order.py prints a worker transcript's tool calls in order.
#
# It deliberately makes no judgement about what a command did, so there is
# nothing here about classifying writes. What must hold is that every tool call
# appears, in file order, with its input visible, and that a run's verdict is
# pulled out of the result the script does not print.
set -uo pipefail
cd "$(dirname "$0")/.."
SCRIPT=skills/plan/scripts/transcript-order.py
pass=0; fail=0
# An empty tmp is not a harmless failure: every fixture path below is built by
# concatenation, so the suite would create /claude.jsonl, /codex.jsonl and the
# rest at the filesystem root, and the cleanup trap would then rm -rf them.
# Same guard as tests/test_code_review_gate.sh, for the same reason.
tmp=$(mktemp -d 2>/dev/null || mktemp -d -t torder) || tmp=
if [ -z "$tmp" ] || [ ! -d "$tmp" ]; then
    printf 'cannot create a scratch directory — refusing to run rather than writing fixtures to absolute paths from /\n' >&2
    exit 1
fi
trap 'rm -rf "$tmp"' EXIT

ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL: $1"; echo "--- got ---"; cat "$2"; }

check() { # name file pattern
    if grep -qF -- "$3" "$2"; then ok; else bad "$1 — output lacks '$3'" "$2"; fi
}

# A Claude transcript: a write, a test run that fails, an assistant line.
cat > "$tmp/claude.jsonl" <<'JSON'
{"type":"assistant","timestamp":"2026-01-01T10:00:01.000Z","message":{"role":"assistant","content":[{"type":"tool_use","id":"a","name":"Write","input":{"file_path":"/repo/src/prod.py"}}]}}
{"type":"assistant","timestamp":"2026-01-01T10:00:02.000Z","message":{"role":"assistant","content":[{"type":"tool_use","id":"b","name":"Bash","input":{"command":"sed -i '' 's/a/b/' src/prod.py"}}]}}
{"type":"assistant","timestamp":"2026-01-01T10:00:03.000Z","message":{"role":"assistant","content":[{"type":"text","text":"Now the tests."}]}}
{"type":"assistant","timestamp":"2026-01-01T10:00:04.000Z","message":{"role":"assistant","content":[{"type":"tool_use","id":"c","name":"mcp__XcodeBuildMCP__test_sim","input":{"extraArgs":["-only-testing:Suite/theTest"]}}]}}
{"type":"user","timestamp":"2026-01-01T10:00:05.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"c","content":"Test Failures (1):\n  ✗ Suite / theTest: XCTAssertEqual failed: 1 != 2\n"}]}}
JSON
OUT="$tmp/claude.out"; python3 "$SCRIPT" "$tmp/claude.jsonl" > "$OUT" 2>&1

check "a Write call is printed with its path"      "$OUT" "10:00:01  Write"
check "a Write call shows the file it wrote"       "$OUT" "/repo/src/prod.py"
# The command is printed verbatim. This is the whole design: the script does not
# decide that `sed -i` mutates anything, it shows the reader the command.
check "a Bash command is printed verbatim"         "$OUT" "sed -i '' 's/a/b/' src/prod.py"
check "an assistant line is printed"               "$OUT" "say   Now the tests."
check "a test run shows its scope"                 "$OUT" "-only-testing:Suite/theTest"
check "a failing run reports its verdict"          "$OUT" "-> FAILED"
check "a failing run names the failing test"       "$OUT" "Suite / theTest: XCTAssertEqual failed"

# Order is the point: every row must appear in file order.
if [ "$(grep -n "Write\|test_sim" "$OUT" | head -1 | cut -d: -f1)" -lt \
     "$(grep -n "test_sim" "$OUT" | head -1 | cut -d: -f1)" ]; then ok
else bad "calls appear in file order" "$OUT"; fi

# A Codex rollout: apply_patch through custom_tool_call, and an assistant message.
cat > "$tmp/codex.jsonl" <<'JSON'
{"timestamp":"2026-01-01T11:00:01.000Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Dispatch id: abc-123"}]}}
{"timestamp":"2026-01-01T11:00:02.000Z","type":"response_item","payload":{"type":"custom_tool_call","call_id":"z","name":"exec","input":"tools.apply_patch(\"*** Begin Patch\\n*** Update File: src/prod.py\")"}}
JSON
OUT2="$tmp/codex.out"; python3 "$SCRIPT" "$tmp/codex.jsonl" > "$OUT2" 2>&1

check "a Codex assistant message is printed"       "$OUT2" "say   Dispatch id: abc-123"
check "a Codex tool call is printed"               "$OUT2" "11:00:02  exec"
check "a Codex call shows its patch target"        "$OUT2" "Update File: src/prod.py"

# A Write's content and an Edit's replacement text are the mutation itself.
# Reducing them to a path hides what the reader is auditing.
cat > "$tmp/content.jsonl" <<'JSON'
{"type":"assistant","timestamp":"2026-01-01T12:00:01.000Z","message":{"role":"assistant","content":[{"type":"tool_use","id":"w","name":"Write","input":{"file_path":"/repo/src/prod.py","content":"def f():\n    return 42\n"}}]}}
{"type":"assistant","timestamp":"2026-01-01T12:00:02.000Z","message":{"role":"assistant","content":[{"type":"tool_use","id":"e","name":"Edit","input":{"file_path":"/repo/src/prod.py","old_string":"return 42","new_string":"return 43  # TDD RED MUTATION"}}]}}
JSON
OUT4="$tmp/content.out"; python3 "$SCRIPT" "$tmp/content.jsonl" > "$OUT4" 2>&1
check "a Write shows the content it wrote"         "$OUT4" "content=def f():"
check "an Edit shows the text it replaced"         "$OUT4" "old_string=return 42"
check "an Edit shows its replacement"              "$OUT4" "TDD RED MUTATION"

# A verdict may sit behind kilobytes of runner diagnostics, and the runner
# prefixes those diagnostics with the same marker it uses for failing tests.
python3 - "$tmp/late.jsonl" <<'PYGEN'
import json, sys
noise = "\n".join("\u2717 %d [IPC] Passing along Model Catalog error" % i for i in range(120))
res = noise + "\nTest Failures (1):\n  \u2717 Suite / realTest: XCTAssertNil failed\n\u274c 1 test failed\n"
rows = [
 {"type":"assistant","timestamp":"2026-01-01T13:00:01.000Z","message":{"role":"assistant","content":[
   {"type":"tool_use","id":"L","name":"mcp__XcodeBuildMCP__test_sim","input":{"extraArgs":["-only-testing:Suite"]}}]}},
 {"type":"user","timestamp":"2026-01-01T13:00:02.000Z","message":{"role":"user","content":[
   {"type":"tool_result","tool_use_id":"L","content":res}]}},
]
open(sys.argv[1],"w").write("\n".join(json.dumps(r) for r in rows))
PYGEN
OUT5="$tmp/late.out"; python3 "$SCRIPT" "$tmp/late.jsonl" > "$OUT5" 2>&1
check "a verdict past 4k of diagnostics is found"  "$OUT5" "-> FAILED"
check "the real failing test is named"             "$OUT5" "Suite / realTest: XCTAssertNil failed"
if grep -q "Model Catalog" "$OUT5"; then
    bad "runner diagnostics are not mistaken for failing tests" "$OUT5"
else ok; fi

# Piped output uses the system's code page on Windows, where the marks below do
# not exist, and Windows' line ends. This script can be started without python.sh.
cat > "$tmp/marks.jsonl" <<'JSON'
{"type":"assistant","timestamp":"2026-01-01T14:00:01.000Z","message":{"role":"assistant","content":[{"type":"text","text":"done \u2713"}]}}
JSON
OUT6="$tmp/marks.out"; PYTHONIOENCODING=cp1252 python3 "$SCRIPT" "$tmp/marks.jsonl" 2>&1 | cat > "$OUT6"
check "text outside the code page is printed as UTF-8" "$OUT6" "say   done ✓"
if grep -q "$(printf '\r')" "$OUT6"; then bad "lines end with LF" "$OUT6"; else ok; fi

# On Windows the file that Claude Code names for a worker stays empty. The real
# transcript is under the session's folder; without one, silence would pass for
# an examined worker.
mkdir -p "$tmp/home/.claude/projects/repo/sess-1/subagents" "$tmp/tasks/sess-1/tasks"
cp "$tmp/claude.jsonl" "$tmp/home/.claude/projects/repo/sess-1/subagents/agent-abc1.jsonl"
: >"$tmp/tasks/sess-1/tasks/abc1.output"
: >"$tmp/tasks/sess-1/tasks/abc2.output"
WANT=$(python3 "$SCRIPT" "$tmp/claude.jsonl" | tr -d '\r')
GOT=$(HOME="$tmp/home" USERPROFILE="$tmp/home" python3 "$SCRIPT" "$tmp/tasks/sess-1/tasks/abc1.output" 2>/dev/null | tr -d '\r')
if [ -n "$WANT" ] && [ "$GOT" = "$WANT" ]; then ok; else printf "%s\n" "$GOT" >"$tmp/got"; bad "an empty task file leads to the worker's transcript" "$tmp/got"; fi
OUT=$(HOME="$tmp/home" USERPROFILE="$tmp/home" python3 "$SCRIPT" "$tmp/tasks/sess-1/tasks/abc2.output" 2>&1); RC=$?
case "$RC $OUT" in "2 "*"is empty"*) ok ;; *) printf "%s\n" "exit $RC: $OUT" >"$tmp/got"; bad "an empty transcript is refused" "$tmp/got" ;; esac

# Neither is a file without a single record of the worker's.
for text in '' 'no json' '{"type":"user","message":{"role":"user","content":"go"}}'; do
    printf '%s\n' "$text" >"$tmp/nothing"
    python3 "$SCRIPT" "$tmp/nothing" >"$tmp/got" 2>&1; RC=$?
    if [ "$RC" -eq 2 ]; then ok; else bad "a file without a tool call is refused (exit $RC): $text" "$tmp/got"; fi
done

# --grep narrows without reordering.
OUT3="$tmp/grep.out"; python3 "$SCRIPT" "$tmp/claude.jsonl" --grep prod.py > "$OUT3" 2>&1
check "--grep keeps matching rows"                 "$OUT3" "/repo/src/prod.py"
if grep -q "test_sim" "$OUT3"; then bad "--grep drops non-matching rows" "$OUT3"; else ok; fi

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
