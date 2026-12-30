#!/usr/bin/env bash
# Portable behavioral fixtures for auto-review's phase-review.py. Every repository
# pins core.hooksPath locally so the machine-wide review gate cannot influence
# setup commits or make a passing result depend on the operator's installation.

set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
HELPER="$ROOT/skills/auto-review/scripts/phase-review.py"
PEER="$ROOT/skills/auto-review/scripts/peer-review.sh"
TMP=$(mktemp -d 2>/dev/null || mktemp -d -t phase-review) || exit 1
NO_HOOKS="$TMP/no-hooks"
mkdir -p "$NO_HOOKS"
trap 'rm -rf "$TMP"' EXIT

# On Windows a commit gate is not tested: the hooks below ask for \$PPID, which is
# bash's own number there and not a Windows one, and no gate ships here. The
# cases that need one are left out by name, and the others run with plain hooks.
WINDOWS=no
case "$OSTYPE" in msys* | cygwin*) WINDOWS=yes ;; esac
left_out() { printf 'left out on Windows: %s\n' "$1"; }

PASS=0
FAIL=0
LAST_OUT=
LAST_ERR=
LAST_RC=0

ok() { PASS=$((PASS + 1)); }
bad() { printf 'not ok: %s\n' "$1" >&2; FAIL=$((FAIL + 1)); }

json_value() {
    python3 - "$1" "$2" <<'PY'
import json
import sys

sys.stdout.reconfigure(newline="\n")
value = json.load(open(sys.argv[1], encoding="utf-8"))
for component in sys.argv[2].split("."):
    value = value[component]
if isinstance(value, bool):
    print("true" if value else "false")
elif value is None:
    print("null")
else:
    print(value)
PY
}

invoke() {
    local repo=$1
    shift
    LAST_OUT="$TMP/last.out"
    LAST_ERR="$TMP/last.err"
    python3 "$HELPER" --repo "$repo" "$@" >"$LAST_OUT" 2>"$LAST_ERR"
    LAST_RC=$?
}

expect_ok() {
    local description=$1 repo=$2
    shift 2
    invoke "$repo" "$@"
    if [ "$LAST_RC" -eq 0 ] \
       && [ "$(json_value "$LAST_OUT" ok 2>/dev/null)" = true ]; then
        ok
    else
        bad "$description (rc=$LAST_RC, stderr=$(tr '\n' ' ' <"$LAST_ERR"))"
    fi
}

expect_fail() {
    local description=$1 expected_rc=$2 expected_code=$3 repo=$4
    shift 4
    invoke "$repo" "$@"
    local actual_code=
    actual_code=$(json_value "$LAST_ERR" error.code 2>/dev/null)
    if [ "$LAST_RC" -eq "$expected_rc" ] && [ "$actual_code" = "$expected_code" ]; then
        ok
    else
        bad "$description (wanted rc=$expected_rc/$expected_code, got rc=$LAST_RC/$actual_code; stderr=$(tr '\n' ' ' <"$LAST_ERR"))"
    fi
}

make_repo() {
    local name=$1 repo="$TMP/$1"
    mkdir -p "$repo"
    git -C "$repo" init -q -b main
    git -C "$repo" config user.name Fixture
    git -C "$repo" config user.email fixture@example.invalid
    git -C "$repo" config core.hooksPath "$NO_HOOKS"
    git -C "$repo" config core.autocrlf false
    printf 'ignored/\n' >"$repo/.gitignore"
    printf 'seed\n' >"$repo/seed.txt"
    git -C "$repo" add .gitignore seed.txt
    git -C "$repo" commit -qm seed
    printf '%s\n' "$repo"
}

# install_phase_hooks <repo> <name>: hooks that speak the helper's side of the
# contract with a commit gate and nothing else. A gate runs the repository's own
# pre-commit first and then asks hook-authorize about the exact index; after the
# commit it calls post-commit-notify before the repository's own post-commit.
# Real gates ship separately and add their own policy, which is not tested here.
install_phase_hooks() {
    local repo=$1 hooks="$TMP/hooks-$2"
    mkdir -p "$hooks"
    if [ "$WINDOWS" = yes ]; then
        git -C "$repo" config core.hooksPath "$hooks"
        printf '%s\n' "$hooks"
        return
    fi
    cat >"$hooks/pre-commit" <<EOF
#!/usr/bin/env bash
own=\$(git rev-parse --git-common-dir)/hooks/pre-commit
if [ -x "\$own" ]; then "\$own" || exit 1; fi
python3 "$HELPER" --repo . hook-authorize \\
    --token "\${PHASE_REVIEW_CHECKPOINT_TOKEN:-}" --git-pid "\$PPID" >/dev/null
EOF
    cat >"$hooks/post-commit" <<EOF
#!/usr/bin/env bash
python3 "$HELPER" --repo . post-commit-notify \\
    --token "\${PHASE_REVIEW_CHECKPOINT_TOKEN:-}" --git-pid "\$PPID" >/dev/null
own=\$(git rev-parse --git-common-dir)/hooks/post-commit
if [ -x "\$own" ]; then exec "\$own"; fi
EOF
    chmod +x "$hooks/pre-commit" "$hooks/post-commit"
    git -C "$repo" config core.hooksPath "$hooks"
    printf '%s\n' "$hooks"
}

file_sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}

phase_id_from_last() { json_value "$LAST_OUT" phase.phase_id; }
git_dir_of() { git -C "$1" rev-parse --absolute-git-dir; }
record_of() { printf '%s/phase-review/phases/%s.json\n' "$(git_dir_of "$1")" "$2"; }

fixture_commit() {
    local repo=$1 message=$2
    git -C "$repo" -c core.hooksPath="$NO_HOOKS" commit -qm "$message"
}

# P2 precedes the public checkpoint transition. Fixtures therefore land real
# commits through their own inert hooks, then seed only the mutable expected
# HEAD slot through the validated store. The immutable original base remains
# exactly the one recorded by begin.
seed_fixture_candidate() {
    local repo=$1 phase=$2 original_base=$3
    python3 - "$HELPER" "$repo" "$phase" "$original_base" <<'PY'
import copy
import importlib.util
import json
import sys

spec = importlib.util.spec_from_file_location("phase_review", sys.argv[1])
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
snapshot = module.resolve_snapshot(sys.argv[2])
store = module.PhaseStore(snapshot)
path = store.record_path(sys.argv[3])
record = json.loads(path.read_text())
assert record["base"]["commit"] == sys.argv[4]
previous = copy.deepcopy(record)
record["expected_head"] = snapshot.head
record["status"] = "open"
record["pending_checkpoint"] = None
record["latest_review_attempt"] = None
record["final_receipt"] = None
record["closure"] = None
record["updated_at"] = module._utc_now()
store.write_record(record, previous=previous)
PY
}

make_phase_receipt() {
    local repo=$1 phase=$2 output=$3 thread=$4 consensus=$5
    python3 - "$repo" "$phase" "$output" "$thread" "$consensus" <<'PY'
import hashlib
import json
from pathlib import Path
import subprocess
import sys

repo, phase, output, thread, consensus = sys.argv[1:]
git_dir = Path(subprocess.check_output(
    ["git", "-C", repo, "rev-parse", "--absolute-git-dir"], text=True
).strip())
record_path = git_dir / "phase-review" / "phases" / f"{phase}.json"
record = json.loads(record_path.read_text())
attempt = record["latest_review_attempt"]
output_sha = hashlib.sha256(Path(output).read_bytes()).hexdigest()
receipt = {
    "version": 2,
    "mode": "phase",
    "phase_id": phase,
    "attempt_id": attempt["attempt_id"],
    "worktree": record["worktree"]["path"],
    "git_dir": record["worktree"]["git_dir"],
    "plan": record["plan"]["id"],
    "shard": record["plan"]["shard"],
    "base_commit": record["base"]["commit"],
    "base_tree": record["base"]["tree"],
    "candidate_head": attempt["candidate"]["commit"],
    "candidate_tree": attempt["candidate"]["tree"],
    "patch_sha256": attempt["patch_sha256"],
    "reviewer": attempt["reviewer"],
    "model": "fixture-model",
    "effort": "high",
    "thread": thread,
    "review_output_sha256": output_sha,
    "consensus": consensus,
}
rounds = git_dir / "auto-review" / "rounds"
rounds.mkdir(parents=True, exist_ok=True)
path = rounds / f"{phase}-{attempt['attempt_id']}.phase-receipt.json"
path.write_text(json.dumps(receipt, sort_keys=True) + "\n")
sys.stdout.reconfigure(newline="\n")
print(path)
PY
}

complete_fixture_review() {
    local repo=$1 phase=$2 consensus=$3 thread=$4 label=$5
    local output="$TMP/$label.output" patch="$TMP/$label.reviewed.patch" receipt attempt
    printf 'Fixture review.\n\n%s\n' "$consensus" >"$output"
    python3 - "$HELPER" "$repo" "$phase" "$patch" <<'PY'
import importlib.util
import json
from pathlib import Path
import sys

spec = importlib.util.spec_from_file_location("phase_review", sys.argv[1])
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
snapshot = module.resolve_snapshot(sys.argv[2])
store = module.PhaseStore(snapshot)
record = json.loads(store.record_path(sys.argv[3]).read_text())
Path(sys.argv[4]).write_bytes(module._canonical_patch(record, snapshot.worktree))
PY
    attempt=$(json_value "$(record_of "$repo" "$phase")" latest_review_attempt.attempt_id)
    receipt=$(make_phase_receipt "$repo" "$phase" "$output" "$thread" "$consensus")
    expect_ok "$label completion failed" "$repo" review-complete \
        --phase-id "$phase" --attempt-id "$attempt" --receipt "$receipt" \
        --output "$output" --patch-file "$patch"
}

# Clean begin writes all immutable identity/base slots beneath the absolute Git
# dir, plus the mutable slots later phases own.
LIFECYCLE=$(make_repo lifecycle)
BASE=$(git -C "$LIFECYCLE" rev-parse HEAD)
BASE_TREE=$(git -C "$LIFECYCLE" rev-parse HEAD^{tree})
expect_ok "clean begin is refused" "$LIFECYCLE" begin --plan fixture-plan --shard p1
PHASE=$(phase_id_from_last)
RECORD=$(record_of "$LIFECYCLE" "$PHASE")
if [ -f "$RECORD" ] \
   && [ "$(json_value "$RECORD" phase_id)" = "$PHASE" ] \
   && [ "$(json_value "$RECORD" plan.id)" = fixture-plan ] \
   && [ "$(json_value "$RECORD" plan.shard)" = p1 ] \
   && [ "$(json_value "$RECORD" base.commit)" = "$BASE" ] \
   && [ "$(json_value "$RECORD" base.tree)" = "$BASE_TREE" ] \
   && [ "$(json_value "$RECORD" expected_head)" = "$BASE" ] \
   && [ "$(json_value "$RECORD" status)" = open ] \
   && [ "$(json_value "$RECORD" latest_review_attempt)" = null ] \
   && [ "$(json_value "$RECORD" pending_checkpoint)" = null ]; then
    ok
else
    bad "begin did not persist the required phase identity, immutable base, and lifecycle slots"
fi
if [ "$(json_value "$LAST_OUT" stale_lock_recovered)" = false ] \
   && [ "$(json_value "$LAST_OUT" lock_owner)" = null ]; then
    ok
else
    bad "first begin falsely reported recovery of a stale lock owner"
fi

# P3's retained operator-disposition field is optional in schema v1 so phase
# records written by the already-shipped P1/P2 helper remain usable.
LEGACY_RECORD=$(make_repo legacy-record)
expect_ok "legacy-record fixture begin failed" "$LEGACY_RECORD" begin \
    --plan fixture-plan --shard p2
LEGACY_PHASE=$(phase_id_from_last)
python3 - "$(record_of "$LEGACY_RECORD" "$LEGACY_PHASE")" <<'PY'
import json, sys
p = sys.argv[1]
v = json.load(open(p))
del v["checkpoint_reconciliation"]
open(p, "w").write(json.dumps(v) + "\n")
PY
expect_ok "P1/P2-era schema-v1 record became unreadable" "$LEGACY_RECORD" status

ACTIVE="$(git_dir_of "$LIFECYCLE")/phase-review/active.json"
if [ "$(json_value "$ACTIVE" phase_id)" = "$PHASE" ]; then ok; else bad "active pointer does not name the new phase"; fi

python3 - "$HELPER" "$LIFECYCLE" "$PHASE" <<'PY'
import importlib.util
import json
import sys

spec = importlib.util.spec_from_file_location("phase_review", sys.argv[1])
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
store = module.PhaseStore(module.resolve_snapshot(sys.argv[2]))
path = store.record_path(sys.argv[3])
record = json.loads(path.read_text())
candidate = dict(record)
candidate["plan"] = {"id": "replacement", "shard": "p9"}
try:
    store.write_record(candidate, previous=record)
except module.PhaseFailure as error:
    raise SystemExit(0 if error.code == "IMMUTABLE_BINDING_CHANGED" else 2)
raise SystemExit(1)
PY
if [ $? -eq 0 ] && [ "$(json_value "$RECORD" plan.id)" = fixture-plan ]; then
    ok
else
    bad "record replacement changed an immutable plan identity"
fi

# Work-in-progress dirt is allowed after begin and is reported, not hidden.
printf 'work in progress\n' >>"$LIFECYCLE/seed.txt"
expect_ok "status refuses ordinary in-phase worktree edits" "$LIFECYCLE" status
if [ "$(json_value "$LAST_OUT" snapshot.clean)" = false ] \
   && [ "$(json_value "$LAST_OUT" phase.base.commit)" = "$BASE" ]; then
    ok
else
    bad "status did not report dirt while preserving the immutable base"
fi
git -C "$LIFECYCLE" checkout -q -- seed.txt

expect_fail "a second begin overwrites an active phase" 3 ACTIVE_PHASE \
    "$LIFECYCLE" begin --plan fixture-plan --shard p2

# A receipt-shaped file is not a transition and cannot satisfy assert-closed.
printf '{"result":"APPROVED"}\n' >"$(git_dir_of "$LIFECYCLE")/fake-review.json"
expect_fail "fake review evidence closes an open phase" 3 PHASE_NOT_CLOSED \
    "$LIFECYCLE" assert-closed --phase-id "$PHASE" --plan fixture-plan --shard p1

FAKE_CLOSED=$(make_repo fake-closed)
expect_ok "fake-closed fixture begin failed" "$FAKE_CLOSED" begin --plan fixture-plan --shard p1
FAKE_PHASE=$(phase_id_from_last)
FAKE_RECORD=$(record_of "$FAKE_CLOSED" "$FAKE_PHASE")
python3 - "$FAKE_RECORD" <<'PY'
import json, sys
p = sys.argv[1]
v = json.load(open(p))
v["status"] = "closed"
v["closure"] = {"reviewed_head": v["expected_head"]}
v["final_receipt"] = {"path": "fabricated"}
open(p, "w").write(json.dumps(v))
PY
mv "$(git_dir_of "$FAKE_CLOSED")/phase-review/active.json" "$TMP/fake-active.saved"
expect_fail "fabricated closed-shaped state passes exact P2 validation" \
    4 CORRUPT_STATE "$FAKE_CLOSED" assert-closed \
    --phase-id "$FAKE_PHASE" --plan fixture-plan --shard p1

# Killing a writer after it fsyncs the replacement but before os.replace leaves
# the old record intact and parseable. This drives the same atomic primitive
# used for all phase state, without a production-only sleep/test command.
python3 - "$HELPER" "$LIFECYCLE" "$PHASE" >"$TMP/atomic.out" 2>"$TMP/atomic.err" <<'PY' &
import importlib.util
import json
import os
import signal
import sys

spec = importlib.util.spec_from_file_location("phase_review", sys.argv[1])
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
snapshot = module.resolve_snapshot(sys.argv[2])
store = module.PhaseStore(snapshot)
with store.lock("atomic-crash-fixture"):
    path = store.record_path(sys.argv[3])
    record = json.loads(path.read_text())
    record["updated_at"] = "replacement-that-must-not-land"
    module._atomic_write_json(
        path, record, before_replace=lambda: os.kill(
            os.getpid(), getattr(signal, "SIGKILL", signal.SIGTERM)  # Windows ends it by either
        )
    )
PY
ATOMIC_PID=$!
wait "$ATOMIC_PID" 2>/dev/null
ATOMIC_RC=$?
ATOMIC_TEMPS=$(find "$(dirname "$RECORD")" -name ".${PHASE}.json.*.tmp" -type f | wc -l | tr -d ' ')
if [ "$ATOMIC_RC" -ne 0 ] \
   && [ ! -s "$TMP/atomic.err" ] \
   && [ "$ATOMIC_TEMPS" -eq 1 ] \
   && [ "$(json_value "$RECORD" updated_at)" != replacement-that-must-not-land ]; then
    ok
else
    bad "atomic crash fixture did not prove the writer reached the pre-replace window (rc=$ATOMIC_RC, temps=$ATOMIC_TEMPS, stderr=$(tr '\n' ' ' <"$TMP/atomic.err"))"
fi
expect_ok "atomic-write interruption leaves unreadable phase state" "$LIFECYCLE" status

# A live lock names its owner and refuses concurrent reads. Once the owner is
# killed, the kernel releases the advisory lock; the stale diagnostic file is
# reported but cannot permanently block the worktree.
READY="$TMP/holder.ready"
python3 - "$HELPER" "$LIFECYCLE" >"$READY" 2>"$TMP/holder.err" <<'PY' &
import importlib.util
import sys
import time

spec = importlib.util.spec_from_file_location("phase_review", sys.argv[1])
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
store = module.PhaseStore(module.resolve_snapshot(sys.argv[2]))
with store.lock("fixture-holder"):
    print("ready", flush=True)
    time.sleep(30)
PY
HOLDER=$!
for _attempt in 1 2 3 4 5 6 7 8 9 10; do
    [ -s "$READY" ] && break
    sleep 0.05
done
expect_fail "a concurrent status guesses through a live mutation" 5 LOCK_BUSY "$LIFECYCLE" status
if [ "$(json_value "$LAST_ERR" error.details.lock_owner.operation 2>/dev/null)" = fixture-holder ]; then
    ok
else
    bad "lock refusal omitted the current operation owner"
fi
kill -9 "$HOLDER" 2>/dev/null
wait "$HOLDER" 2>/dev/null
expect_ok "a dead lock owner blocks recovery forever" "$LIFECYCLE" status
if [ "$(json_value "$LAST_OUT" stale_lock_recovered)" = true ]; then
    ok
else
    bad "status did not report kernel recovery of stale lock ownership"
fi

# Exactly one concurrent begin owns a previously unused worktree. Followers
# may observe the live lock or the resulting active phase; neither may create a
# second record.
CONCURRENT=$(make_repo concurrent)
CONCURRENT_PIDS=
for index in 1 2 3 4; do
    python3 "$HELPER" --repo "$CONCURRENT" begin --plan fixture-plan --shard p1 \
        >"$TMP/concurrent.$index.out" 2>"$TMP/concurrent.$index.err" &
    CONCURRENT_PIDS="$CONCURRENT_PIDS $!"
done
CONCURRENT_OK=0
for pid in $CONCURRENT_PIDS; do
    wait "$pid"
    rc=$?
    [ "$rc" -eq 0 ] && CONCURRENT_OK=$((CONCURRENT_OK + 1))
done
CONCURRENT_RECORDS=$(find "$(git_dir_of "$CONCURRENT")/phase-review/phases" -name '*.json' -type f | wc -l | tr -d ' ')
if [ "$CONCURRENT_OK" -eq 1 ] && [ "$CONCURRENT_RECORDS" -eq 1 ]; then
    ok
else
    bad "concurrent begin produced $CONCURRENT_OK owners and $CONCURRENT_RECORDS records"
fi

# Every begin precondition has its own isolated repository.
DIRTY=$(make_repo dirty)
printf 'changed\n' >>"$DIRTY/seed.txt"
expect_fail "tracked dirt is accepted at begin" 3 DIRTY_WORKTREE \
    "$DIRTY" begin --plan fixture-plan --shard p1

STAGED=$(make_repo staged)
printf 'staged\n' >"$STAGED/staged.txt"
git -C "$STAGED" add staged.txt
expect_fail "index dirt is accepted at begin" 3 DIRTY_WORKTREE \
    "$STAGED" begin --plan fixture-plan --shard p1

UNTRACKED=$(make_repo untracked)
printf 'new\n' >"$UNTRACKED/new.txt"
expect_fail "nonignored untracked work is accepted at begin" 3 DIRTY_WORKTREE \
    "$UNTRACKED" begin --plan fixture-plan --shard p1

IGNORED=$(make_repo ignored)
mkdir -p "$IGNORED/ignored"
printf 'build output\n' >"$IGNORED/ignored/artifact.bin"
expect_ok "ignored artifacts block a clean begin" "$IGNORED" begin --plan fixture-plan --shard p1

UNBORN="$TMP/unborn"
mkdir -p "$UNBORN"
git -C "$UNBORN" init -q -b main
git -C "$UNBORN" config core.hooksPath "$NO_HOOKS"
expect_fail "an unborn branch begins a phase" 3 UNBORN_HEAD \
    "$UNBORN" begin --plan fixture-plan --shard p1

DETACHED=$(make_repo detached)
git -C "$DETACHED" checkout -q --detach
expect_fail "detached HEAD begins a phase" 3 DETACHED_HEAD \
    "$DETACHED" begin --plan fixture-plan --shard p1

# The active state is local to each absolute worktree Git dir. Copying the
# bytes into another worktree does not widen that identity binding.
MAIN=$(make_repo main-worktree)
LINKED="$TMP/linked-worktree"
git -C "$MAIN" worktree add -q -b linked "$LINKED"
expect_ok "main worktree begin failed" "$MAIN" begin --plan fixture-plan --shard p1
expect_ok "another worktree sees the main worktree active phase" "$LINKED" status
if [ "$(json_value "$LAST_OUT" active_phase)" = null ] \
   && [ "$(json_value "$LAST_OUT" lock_owner)" = null ] \
   && [ "$(json_value "$LAST_OUT" stale_lock_recovered)" = false ]; then
    ok
else
    bad "no-state status leaked phase state or returned a nonuniform result shape"
fi
cp -R "$(git_dir_of "$MAIN")/phase-review" "$(git_dir_of "$LINKED")/"
expect_fail "copied phase state is accepted in the wrong worktree" 4 IDENTITY_DRIFT "$LINKED" status

# Malformed, missing, unknown-version, unavailable-base, and orphaned records
# all fail closed without deleting the evidence an operator needs to recover.
UNKNOWN=$(make_repo unknown-version)
expect_ok "unknown-version fixture begin failed" "$UNKNOWN" begin --plan fixture-plan --shard p1
UNKNOWN_PHASE=$(phase_id_from_last)
UNKNOWN_RECORD=$(record_of "$UNKNOWN" "$UNKNOWN_PHASE")
python3 - "$UNKNOWN_RECORD" <<'PY'
import json, sys
p = sys.argv[1]
v = json.load(open(p))
v["schema_version"] = 999
open(p, "w").write(json.dumps(v))
PY
expect_fail "unknown state version is accepted" 4 UNSUPPORTED_STATE_VERSION "$UNKNOWN" status
[ -f "$UNKNOWN_RECORD" ] && ok || bad "unknown-version refusal deleted its evidence"

MALFORMED=$(make_repo malformed)
expect_ok "malformed fixture begin failed" "$MALFORMED" begin --plan fixture-plan --shard p1
MALFORMED_PHASE=$(phase_id_from_last)
MALFORMED_RECORD=$(record_of "$MALFORMED" "$MALFORMED_PHASE")
printf '{not-json' >"$MALFORMED_RECORD"
expect_fail "malformed JSON is accepted" 4 CORRUPT_STATE "$MALFORMED" status
[ -f "$MALFORMED_RECORD" ] && ok || bad "malformed-state refusal deleted its evidence"

MISSING_LOCK=$(make_repo missing-lock)
expect_ok "missing-lock fixture begin failed" "$MISSING_LOCK" begin --plan fixture-plan --shard p1
rm -f "$(git_dir_of "$MISSING_LOCK")/phase-review/lock"
expect_fail "nonempty phase state silently recreated its missing lock" 4 INCOMPLETE_STATE \
    "$MISSING_LOCK" status

MISSING=$(make_repo missing-field)
expect_ok "missing-field fixture begin failed" "$MISSING" begin --plan fixture-plan --shard p1
MISSING_PHASE=$(phase_id_from_last)
MISSING_RECORD=$(record_of "$MISSING" "$MISSING_PHASE")
python3 - "$MISSING_RECORD" <<'PY'
import json, sys
p = sys.argv[1]
v = json.load(open(p))
del v["expected_head"]
open(p, "w").write(json.dumps(v))
PY
expect_fail "a record missing required state is accepted" 4 CORRUPT_STATE "$MISSING" status

BASELESS=$(make_repo unavailable-base)
expect_ok "unavailable-base fixture begin failed" "$BASELESS" begin --plan fixture-plan --shard p1
BASELESS_PHASE=$(phase_id_from_last)
BASELESS_RECORD=$(record_of "$BASELESS" "$BASELESS_PHASE")
python3 - "$BASELESS_RECORD" <<'PY'
import json, sys
p = sys.argv[1]
v = json.load(open(p))
v["base"]["commit"] = "0" * len(v["base"]["commit"])
open(p, "w").write(json.dumps(v))
PY
expect_fail "an unavailable immutable base is accepted" 4 BASE_UNAVAILABLE "$BASELESS" status

ORPHAN=$(make_repo orphan)
expect_ok "orphan fixture begin failed" "$ORPHAN" begin --plan fixture-plan --shard p1
ORPHAN_PHASE=$(phase_id_from_last)
ORPHAN_BASE=$(json_value "$(record_of "$ORPHAN" "$ORPHAN_PHASE")" base.commit)
mv "$(git_dir_of "$ORPHAN")/phase-review/active.json" "$TMP/orphan-active.saved"
expect_fail "an unresolved record without its active pointer permits progress" 4 INCONSISTENT_STATE "$ORPHAN" status
expect_ok "explicit recovery did not restore a sole valid open record" "$ORPHAN" recover
if [ "$(json_value "$LAST_OUT" active_phase)" = "$ORPHAN_PHASE" ] \
   && [ "$(json_value "$(record_of "$ORPHAN" "$ORPHAN_PHASE")" base.commit)" = "$ORPHAN_BASE" ]; then
    ok
else
    bad "explicit recovery changed phase identity or immutable base"
fi
expect_ok "recovered phase is not visible through status" "$ORPHAN" status

# Strict record shape and immutable-base checks reject forward/corrupt data.
EXTRA=$(make_repo extra-field)
expect_ok "extra-field fixture begin failed" "$EXTRA" begin --plan fixture-plan --shard p1
EXTRA_PHASE=$(phase_id_from_last)
EXTRA_RECORD=$(record_of "$EXTRA" "$EXTRA_PHASE")
python3 - "$EXTRA_RECORD" <<'PY'
import json, sys
p = sys.argv[1]
v = json.load(open(p))
v["future_permission"] = True
open(p, "w").write(json.dumps(v))
PY
expect_fail "an unknown record field is accepted" 4 CORRUPT_STATE "$EXTRA" status

TREE_DRIFT=$(make_repo base-tree-drift)
expect_ok "base-tree-drift fixture begin failed" "$TREE_DRIFT" begin --plan fixture-plan --shard p1
TREE_PHASE=$(phase_id_from_last)
TREE_RECORD=$(record_of "$TREE_DRIFT" "$TREE_PHASE")
python3 - "$TREE_RECORD" <<'PY'
import json, sys
p = sys.argv[1]
v = json.load(open(p))
v["base"]["tree"] = "0" * len(v["base"]["tree"])
open(p, "w").write(json.dumps(v))
PY
expect_fail "a mismatched immutable base tree is accepted" 4 BASE_DRIFT "$TREE_DRIFT" status

# The optimistic replacement guards distinguish a concurrent rewrite from a
# record disappearing; later phase mutations depend on both refusals.
WRITE_GUARDS=$(make_repo write-guards)
expect_ok "write-guards fixture begin failed" "$WRITE_GUARDS" begin --plan fixture-plan --shard p1
WRITE_PHASE=$(phase_id_from_last)
python3 - "$HELPER" "$WRITE_GUARDS" "$WRITE_PHASE" <<'PY'
import importlib.util
import json
import sys

spec = importlib.util.spec_from_file_location("phase_review", sys.argv[1])
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
store = module.PhaseStore(module.resolve_snapshot(sys.argv[2]))
path = store.record_path(sys.argv[3])
original = json.loads(path.read_text())
concurrent = dict(original)
concurrent["updated_at"] = "concurrent-writer"
module._atomic_write_json(path, concurrent)
candidate = dict(original)
candidate["updated_at"] = "candidate-writer"
codes = []
try:
    store.write_record(candidate, previous=original)
except module.PhaseFailure as error:
    codes.append(error.code)
path.unlink()
try:
    store.write_record(candidate, previous=concurrent)
except module.PhaseFailure as error:
    codes.append(error.code)
raise SystemExit(0 if codes == ["STALE_STATE", "MISSING_STATE"] else 1)
PY
if [ $? -eq 0 ]; then ok; else bad "record replacement guards did not distinguish stale and missing state"; fi

# Unsupported history and branch movement are detected; the original record is
# retained and its base is never silently rewritten.
HEAD_DRIFT=$(make_repo head-drift)
expect_ok "head-drift fixture begin failed" "$HEAD_DRIFT" begin --plan fixture-plan --shard p1
HEAD_PHASE=$(phase_id_from_last)
HEAD_RECORD=$(record_of "$HEAD_DRIFT" "$HEAD_PHASE")
HEAD_BASE=$(json_value "$HEAD_RECORD" base.commit)
printf 'unexpected\n' >"$HEAD_DRIFT/unexpected.txt"
git -C "$HEAD_DRIFT" add unexpected.txt
git -C "$HEAD_DRIFT" commit -qm unexpected
expect_fail "unexpected commit drift is reconciled as permission" 4 HEAD_DRIFT "$HEAD_DRIFT" status
if [ "$(json_value "$HEAD_RECORD" base.commit)" = "$HEAD_BASE" ]; then ok; else bad "HEAD drift rewrote the immutable base"; fi

BRANCH_DRIFT=$(make_repo branch-drift)
expect_ok "branch-drift fixture begin failed" "$BRANCH_DRIFT" begin --plan fixture-plan --shard p1
git -C "$BRANCH_DRIFT" checkout -qb other
expect_fail "branch switch during an open phase is accepted" 4 IDENTITY_DRIFT "$BRANCH_DRIFT" status

# P2: two fixture-owned commits are reviewed as one deterministic base-to-HEAD
# binary patch. The caller's pre-existing patch bytes are replaced, and the
# phase receipt never creates the ordinary HEAD marker.
CUMULATIVE=$(make_repo cumulative)
expect_ok "cumulative fixture begin failed" "$CUMULATIVE" begin --plan fixture-plan --shard p2
CUMULATIVE_PHASE=$(phase_id_from_last)
CUMULATIVE_BASE=$(json_value "$(record_of "$CUMULATIVE" "$CUMULATIVE_PHASE")" base.commit)
printf 'early checkpoint\n' >"$CUMULATIVE/early.sh"
git -C "$CUMULATIVE" add early.sh
fixture_commit "$CUMULATIVE" "fixture checkpoint one"
printf '\000\001\002binary\003' >"$CUMULATIVE/archive.bin"
printf '*.bin diff=fixture-textconv\n' >"$CUMULATIVE/.gitattributes"
git -C "$CUMULATIVE" add archive.bin .gitattributes
fixture_commit "$CUMULATIVE" "fixture checkpoint two"
seed_fixture_candidate "$CUMULATIVE" "$CUMULATIVE_PHASE" "$CUMULATIVE_BASE"
cat >"$TMP/forbidden-diff" <<'EOF'
#!/usr/bin/env bash
printf 'external diff ran\n' >"$FORBIDDEN_DIFF_MARKER"
exit 91
EOF
chmod +x "$TMP/forbidden-diff"
export FORBIDDEN_DIFF_MARKER="$TMP/forbidden-diff.marker"
git -C "$CUMULATIVE" config diff.external "$TMP/forbidden-diff"
git -C "$CUMULATIVE" config diff.fixture-textconv.textconv "$TMP/forbidden-diff"
CUMULATIVE_PATCH="$TMP/cumulative.patch"
printf 'caller supplied bytes that must not be reviewed\n' >"$CUMULATIVE_PATCH"
expect_ok "cumulative review-start failed" "$CUMULATIVE" review-start \
    --phase-id "$CUMULATIVE_PHASE" --reviewer codex --patch-file "$CUMULATIVE_PATCH"
if grep -Fq 'early.sh' "$CUMULATIVE_PATCH" \
   && grep -Fq 'archive.bin' "$CUMULATIVE_PATCH" \
   && grep -Fq 'GIT binary patch' "$CUMULATIVE_PATCH" \
   && ! grep -Fq 'caller supplied bytes' "$CUMULATIVE_PATCH"; then
    ok
else
    bad "canonical cumulative patch omitted an earlier/binary change or retained caller bytes"
fi
if [ ! -e "$FORBIDDEN_DIFF_MARKER" ]; then
    ok
else
    bad "canonical phase patch invoked external diff or textconv"
fi
cp "$CUMULATIVE_PATCH" "$TMP/cumulative-first.patch"
expect_ok "repeat cumulative review-start failed" "$CUMULATIVE" review-start \
    --phase-id "$CUMULATIVE_PHASE" --reviewer codex --patch-file "$CUMULATIVE_PATCH"
if cmp -s "$CUMULATIVE_PATCH" "$TMP/cumulative-first.patch"; then
    ok
else
    bad "identical base and candidate produced different canonical patches"
fi
git -C "$CUMULATIVE" -c diff.external= diff --no-ext-diff --no-textconv --binary HEAD^ HEAD >"$TMP/last-commit.patch"
if ! cmp -s "$CUMULATIVE_PATCH" "$TMP/last-commit.patch"; then
    ok
else
    bad "cumulative phase patch collapsed to the last commit"
fi
complete_fixture_review "$CUMULATIVE" "$CUMULATIVE_PHASE" \
    'CONSENSUS: APPROVED' 11111111-2222-4333-8444-555555555555 cumulative-approved
expect_ok "approved phase review did not verify" "$CUMULATIVE" review-verify \
    --phase-id "$CUMULATIVE_PHASE" --thread 11111111-2222-4333-8444-555555555555 --reviewer codex
expect_ok "approved cumulative phase did not close" "$CUMULATIVE" close --phase-id "$CUMULATIVE_PHASE"
expect_ok "closed cumulative phase did not assert" "$CUMULATIVE" assert-closed \
    --phase-id "$CUMULATIVE_PHASE" --plan fixture-plan --shard p2
if [ ! -e "$(git_dir_of "$CUMULATIVE")/claude-code-review-head" ]; then
    ok
else
    bad "phase approval wrote the ordinary HEAD marker"
fi

# Closed records survive ordinary bookkeeping and a later active phase. Only
# the prior reviewed HEAD must remain an ancestor of the current branch.
printf 'later bookkeeping\n' >"$CUMULATIVE/bookkeeping.md"
git -C "$CUMULATIVE" add bookkeeping.md
fixture_commit "$CUMULATIVE" "ordinary bookkeeping"
expect_ok "closed phase failed after ordinary bookkeeping" "$CUMULATIVE" assert-closed \
    --phase-id "$CUMULATIVE_PHASE" --plan fixture-plan --shard p2
expect_ok "later phase begin overwrote retained closure" "$CUMULATIVE" begin \
    --plan fixture-plan --shard p3
LATER_PHASE=$(phase_id_from_last)
expect_ok "prior closure failed while later phase is active" "$CUMULATIVE" assert-closed \
    --phase-id "$CUMULATIVE_PHASE" --plan fixture-plan --shard p2
expect_fail "open later phase passes assert-closed" 3 PHASE_NOT_CLOSED "$CUMULATIVE" \
    assert-closed --phase-id "$LATER_PHASE" --plan fixture-plan --shard p3

# The latest attempt owns the result. Late completions remain historical files
# but cannot update state, and every newer attempt invalidates older approval.
OWNERSHIP=$(make_repo ownership)
expect_ok "ownership fixture begin failed" "$OWNERSHIP" begin --plan fixture-plan --shard p2
OWNERSHIP_PHASE=$(phase_id_from_last)
OWNERSHIP_BASE=$(json_value "$(record_of "$OWNERSHIP" "$OWNERSHIP_PHASE")" base.commit)
printf 'candidate\n' >"$OWNERSHIP/candidate.sh"
git -C "$OWNERSHIP" add candidate.sh
fixture_commit "$OWNERSHIP" "fixture candidate"
seed_fixture_candidate "$OWNERSHIP" "$OWNERSHIP_PHASE" "$OWNERSHIP_BASE"
expect_ok "ownership attempt one did not start" "$OWNERSHIP" review-start \
    --phase-id "$OWNERSHIP_PHASE" --reviewer codex --patch-file "$TMP/ownership-1.patch"
ATTEMPT_ONE=$(json_value "$(record_of "$OWNERSHIP" "$OWNERSHIP_PHASE")" latest_review_attempt.attempt_id)
OUTPUT_ONE="$TMP/ownership-1.output"
printf 'Old review.\n\nCONSENSUS: APPROVED\n' >"$OUTPUT_ONE"
RECEIPT_ONE=$(make_phase_receipt "$OWNERSHIP" "$OWNERSHIP_PHASE" "$OUTPUT_ONE" \
    22222222-3333-4444-8555-666666666666 'CONSENSUS: APPROVED')
expect_ok "ownership replacement attempt did not start" "$OWNERSHIP" review-start \
    --phase-id "$OWNERSHIP_PHASE" --reviewer codex --patch-file "$TMP/ownership-2.patch"
expect_fail "late approval replaced the newer attempt" 3 STALE_REVIEW_ATTEMPT "$OWNERSHIP" \
    review-complete --phase-id "$OWNERSHIP_PHASE" --attempt-id "$ATTEMPT_ONE" \
    --receipt "$RECEIPT_ONE" --output "$OUTPUT_ONE" --patch-file "$TMP/ownership-1.patch"
complete_fixture_review "$OWNERSHIP" "$OWNERSHIP_PHASE" \
    'CONSENSUS: APPROVED' 33333333-4444-4555-8666-777777777777 ownership-approved
expect_ok "new attempt after approval did not start" "$OWNERSHIP" review-start \
    --phase-id "$OWNERSHIP_PHASE" --reviewer codex --patch-file "$TMP/ownership-3.patch"
expect_fail "older approval closed after a newer unfinished attempt" 3 PHASE_NOT_APPROVED \
    "$OWNERSHIP" close --phase-id "$OWNERSHIP_PHASE"
complete_fixture_review "$OWNERSHIP" "$OWNERSHIP_PHASE" \
    'CONSENSUS: CHANGES_REQUESTED' 44444444-5555-4666-8777-888888888888 ownership-changes
expect_fail "changes-requested latest attempt closed" 3 PHASE_NOT_APPROVED \
    "$OWNERSHIP" close --phase-id "$OWNERSHIP_PHASE"
expect_ok "blocked ownership attempt did not start" "$OWNERSHIP" review-start \
    --phase-id "$OWNERSHIP_PHASE" --reviewer codex --patch-file "$TMP/ownership-4.patch"
complete_fixture_review "$OWNERSHIP" "$OWNERSHIP_PHASE" \
    'CONSENSUS: BLOCKED' 55555555-6666-4777-8888-999999999999 ownership-blocked
expect_fail "blocked latest attempt closed" 3 PHASE_NOT_APPROVED \
    "$OWNERSHIP" close --phase-id "$OWNERSHIP_PHASE"
expect_ok "final ownership attempt did not start" "$OWNERSHIP" review-start \
    --phase-id "$OWNERSHIP_PHASE" --reviewer codex --patch-file "$TMP/ownership-5.patch"
complete_fixture_review "$OWNERSHIP" "$OWNERSHIP_PHASE" \
    'CONSENSUS: APPROVED' 66666666-7777-4888-8999-aaaaaaaaaaaa ownership-final
expect_ok "current approved attempt did not close" "$OWNERSHIP" close --phase-id "$OWNERSHIP_PHASE"

# Wrong receipt identity and caller-altered patch hashes cannot become phase
# results. The owned attempt remains resumable after each refusal.
BINDING=$(make_repo receipt-binding)
expect_ok "receipt-binding fixture begin failed" "$BINDING" begin --plan fixture-plan --shard p2
BINDING_PHASE=$(phase_id_from_last)
BINDING_BASE=$(json_value "$(record_of "$BINDING" "$BINDING_PHASE")" base.commit)
printf 'binding\n' >"$BINDING/binding.sh"
git -C "$BINDING" add binding.sh
fixture_commit "$BINDING" "fixture candidate"
seed_fixture_candidate "$BINDING" "$BINDING_PHASE" "$BINDING_BASE"
printf '%s' "$(git -C "$BINDING" rev-parse HEAD)" >"$(git_dir_of "$BINDING")/claude-code-review-head"
expect_fail "ordinary HEAD marker authorized phase closure" 3 PHASE_NOT_APPROVED "$BINDING" \
    close --phase-id "$BINDING_PHASE"
rm -f "$(git_dir_of "$BINDING")/claude-code-review-head"
expect_ok "receipt-binding review did not start" "$BINDING" review-start \
    --phase-id "$BINDING_PHASE" --reviewer codex --patch-file "$TMP/binding.patch"
BINDING_ATTEMPT=$(json_value "$(record_of "$BINDING" "$BINDING_PHASE")" latest_review_attempt.attempt_id)
BINDING_OUTPUT="$TMP/binding.output"
printf 'Binding review.\n\nCONSENSUS: APPROVED\n' >"$BINDING_OUTPUT"
BINDING_RECEIPT=$(make_phase_receipt "$BINDING" "$BINDING_PHASE" "$BINDING_OUTPUT" \
    77777777-8888-4999-8aaa-bbbbbbbbbbbb 'CONSENSUS: APPROVED')
cp "$TMP/binding.patch" "$TMP/binding-altered.patch"
printf 'reviewer-visible tamper\n' >>"$TMP/binding-altered.patch"
expect_fail "altered reviewer-visible patch completed the phase review" 4 REVIEW_PATCH_CHANGED \
    "$BINDING" review-complete --phase-id "$BINDING_PHASE" \
    --attempt-id "$BINDING_ATTEMPT" --receipt "$BINDING_RECEIPT" \
    --output "$BINDING_OUTPUT" --patch-file "$TMP/binding-altered.patch"
expect_fail "missing reviewer-visible patch completed the phase review" 4 REVIEW_PATCH_UNREADABLE \
    "$BINDING" review-complete --phase-id "$BINDING_PHASE" \
    --attempt-id "$BINDING_ATTEMPT" --receipt "$BINDING_RECEIPT" \
    --output "$BINDING_OUTPUT" --patch-file "$TMP/missing-review.patch"
for field in base_commit worktree thread patch_sha256; do
    cp "$BINDING_RECEIPT" "$TMP/binding-original.json"
    python3 - "$BINDING_RECEIPT" "$field" <<'PY'
import json, sys
p, field = sys.argv[1:]
v = json.load(open(p))
v[field] = "0" * 64 if field == "patch_sha256" else "wrong-binding"
open(p, "w").write(json.dumps(v) + "\n")
PY
    expect_fail "wrong $field receipt binding was accepted" 4 RECEIPT_MISMATCH "$BINDING" \
        review-complete --phase-id "$BINDING_PHASE" --attempt-id "$BINDING_ATTEMPT" \
        --receipt "$BINDING_RECEIPT" --output "$BINDING_OUTPUT" \
        --patch-file "$TMP/binding.patch"
    cp "$TMP/binding-original.json" "$BINDING_RECEIPT"
done
expect_ok "valid bound receipt did not complete" "$BINDING" review-complete \
    --phase-id "$BINDING_PHASE" --attempt-id "$BINDING_ATTEMPT" \
    --receipt "$BINDING_RECEIPT" --output "$BINDING_OUTPUT" \
    --patch-file "$TMP/binding.patch"
cp "$BINDING_RECEIPT" "$TMP/binding-approved-receipt.json"
printf 'tamper\n' >>"$BINDING_RECEIPT"
expect_fail "changed approved receipt authorized close" 4 RECEIPT_CHANGED "$BINDING" \
    close --phase-id "$BINDING_PHASE"
cp "$TMP/binding-approved-receipt.json" "$BINDING_RECEIPT"

# Dirty state and unsupported HEAD movement refuse close. A fixture repair
# commit explicitly reseeds expected HEAD and clears approval, requiring a new
# cumulative round.
printf 'dirty\n' >>"$BINDING/binding.sh"
expect_fail "unstaged dirt closed an approved phase" 3 DIRTY_WORKTREE "$BINDING" \
    close --phase-id "$BINDING_PHASE"
git -C "$BINDING" checkout -q -- binding.sh
printf 'staged\n' >>"$BINDING/binding.sh"
git -C "$BINDING" add binding.sh
expect_fail "staged dirt closed an approved phase" 3 DIRTY_WORKTREE "$BINDING" \
    close --phase-id "$BINDING_PHASE"
git -C "$BINDING" reset -q --hard HEAD
printf 'untracked\n' >"$BINDING/untracked.sh"
expect_fail "untracked dirt closed an approved phase" 3 DIRTY_WORKTREE "$BINDING" \
    close --phase-id "$BINDING_PHASE"
rm -f "$BINDING/untracked.sh"
printf 'repair\n' >>"$BINDING/binding.sh"
git -C "$BINDING" add binding.sh
fixture_commit "$BINDING" "fixture repair checkpoint"
# Preserve the prior approval while advancing only expected_head, which is the
# state P3's real checkpoint transition will create before invalidating review.
python3 - "$HELPER" "$BINDING" "$BINDING_PHASE" <<'PY'
import copy
import importlib.util
import json
import sys

spec = importlib.util.spec_from_file_location("phase_review", sys.argv[1])
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
snapshot = module.resolve_snapshot(sys.argv[2])
store = module.PhaseStore(snapshot)
path = store.record_path(sys.argv[3])
record = json.loads(path.read_text())
previous = copy.deepcopy(record)
record["expected_head"] = snapshot.head
record["updated_at"] = module._utc_now()
store.write_record(record, previous=previous)
PY
expect_fail "stale approval patch hash closed a repair checkpoint" 4 PATCH_CHANGED \
    "$BINDING" close --phase-id "$BINDING_PHASE"
python3 - "$HELPER" "$BINDING" "$BINDING_PHASE" <<'PY'
import copy
import hashlib
import importlib.util
import json
import sys

spec = importlib.util.spec_from_file_location("phase_review", sys.argv[1])
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
snapshot = module.resolve_snapshot(sys.argv[2])
store = module.PhaseStore(snapshot)
path = store.record_path(sys.argv[3])
record = json.loads(path.read_text())
previous = copy.deepcopy(record)
record["latest_review_attempt"]["patch_sha256"] = hashlib.sha256(
    module._canonical_patch(record, snapshot.worktree)
).hexdigest()
record["updated_at"] = module._utc_now()
store.write_record(record, previous=previous)
PY
expect_fail "stale approval candidate identity closed a repair checkpoint" 4 CANDIDATE_DRIFT \
    "$BINDING" close --phase-id "$BINDING_PHASE"
seed_fixture_candidate "$BINDING" "$BINDING_PHASE" "$BINDING_BASE"
expect_fail "repair checkpoint retained old approval" 3 PHASE_NOT_APPROVED "$BINDING" \
    close --phase-id "$BINDING_PHASE"
expect_ok "repair cumulative review did not start" "$BINDING" review-start \
    --phase-id "$BINDING_PHASE" --reviewer codex --patch-file "$TMP/binding-repair.patch"
complete_fixture_review "$BINDING" "$BINDING_PHASE" \
    'CONSENSUS: APPROVED' 88888888-9999-4aaa-8bbb-cccccccccccc binding-repair
expect_ok "re-reviewed repair did not close" "$BINDING" close --phase-id "$BINDING_PHASE"

# Start from a genuinely closed record, then break one retained binding at a
# time so assert-closed reaches its exact evidence checks rather than stopping
# at schema validation.
BINDING_RECORD=$(record_of "$BINDING" "$BINDING_PHASE")
cp "$BINDING_RECORD" "$TMP/binding-closed-record.json"
python3 - "$BINDING_RECORD" <<'PY'
import json, sys, uuid
p = sys.argv[1]
v = json.load(open(p))
v["closure"]["attempt_id"] = str(uuid.uuid4())
open(p, "w").write(json.dumps(v) + "\n")
PY
expect_fail "a closed record with the wrong final attempt asserted" 4 CLOSURE_MISMATCH \
    "$BINDING" assert-closed --phase-id "$BINDING_PHASE" --plan fixture-plan --shard p2
cp "$TMP/binding-closed-record.json" "$BINDING_RECORD"
python3 - "$BINDING_RECORD" <<'PY'
import json, sys
p = sys.argv[1]
v = json.load(open(p))
v["closure"]["reviewed"]["tree"] = v["base"]["tree"]
open(p, "w").write(json.dumps(v) + "\n")
PY
expect_fail "a closed record with the wrong reviewed tree asserted" 4 CLOSURE_SNAPSHOT_MISMATCH \
    "$BINDING" assert-closed --phase-id "$BINDING_PHASE" --plan fixture-plan --shard p2
cp "$TMP/binding-closed-record.json" "$BINDING_RECORD"
BINDING_OUTPUT_REF=$(json_value "$BINDING_RECORD" closure.receipt.output_path)
BINDING_STORED_OUTPUT="$(git_dir_of "$BINDING")/$BINDING_OUTPUT_REF"
mv "$BINDING_STORED_OUTPUT" "$TMP/binding-retained-output.saved"
expect_fail "closure asserted without its retained review output" 4 REVIEW_OUTPUT_UNREADABLE \
    "$BINDING" assert-closed --phase-id "$BINDING_PHASE" --plan fixture-plan --shard p2
mv "$TMP/binding-retained-output.saved" "$BINDING_STORED_OUTPUT"
BINDING_RECEIPT_REF=$(json_value "$BINDING_RECORD" closure.receipt.path)
BINDING_STORED_RECEIPT="$(git_dir_of "$BINDING")/$BINDING_RECEIPT_REF"
mv "$BINDING_STORED_RECEIPT" "$TMP/binding-retained-receipt.saved"
expect_fail "closure asserted without its retained receipt" 4 RECEIPT_UNREADABLE \
    "$BINDING" assert-closed --phase-id "$BINDING_PHASE" --plan fixture-plan --shard p2
mv "$TMP/binding-retained-receipt.saved" "$BINDING_STORED_RECEIPT"
expect_ok "restored exact closure evidence did not assert" "$BINDING" assert-closed \
    --phase-id "$BINDING_PHASE" --plan fixture-plan --shard p2

HEAD_CLOSE=$(make_repo close-head-drift)
expect_ok "close-head-drift fixture begin failed" "$HEAD_CLOSE" begin --plan fixture-plan --shard p2
HEAD_CLOSE_PHASE=$(phase_id_from_last)
HEAD_CLOSE_BASE=$(json_value "$(record_of "$HEAD_CLOSE" "$HEAD_CLOSE_PHASE")" base.commit)
printf 'candidate\n' >"$HEAD_CLOSE/candidate.sh"
git -C "$HEAD_CLOSE" add candidate.sh
fixture_commit "$HEAD_CLOSE" "fixture candidate"
seed_fixture_candidate "$HEAD_CLOSE" "$HEAD_CLOSE_PHASE" "$HEAD_CLOSE_BASE"
expect_ok "close-head-drift review did not start" "$HEAD_CLOSE" review-start \
    --phase-id "$HEAD_CLOSE_PHASE" --reviewer codex --patch-file "$TMP/head-close.patch"
complete_fixture_review "$HEAD_CLOSE" "$HEAD_CLOSE_PHASE" \
    'CONSENSUS: APPROVED' 99999999-aaaa-4bbb-8ccc-dddddddddddd head-close
printf 'unexpected\n' >"$HEAD_CLOSE/unexpected.sh"
git -C "$HEAD_CLOSE" add unexpected.sh
fixture_commit "$HEAD_CLOSE" "unsupported commit"
expect_fail "unexpected HEAD movement closed an approved phase" 4 HEAD_DRIFT "$HEAD_CLOSE" \
    close --phase-id "$HEAD_CLOSE_PHASE"

# Explicit no-net-change closes an equal-tree phase without any review. It works
# for a different commit with the base tree, but refuses any actual content delta.
NO_CHANGE=$(make_repo no-net-change)
expect_ok "no-net-change fixture begin failed" "$NO_CHANGE" begin --plan fixture-plan --shard p2
NO_CHANGE_PHASE=$(phase_id_from_last)
NO_CHANGE_BASE=$(json_value "$(record_of "$NO_CHANGE" "$NO_CHANGE_PHASE")" base.commit)
printf 'temporary\n' >>"$NO_CHANGE/seed.txt"
git -C "$NO_CHANGE" add seed.txt
fixture_commit "$NO_CHANGE" "temporary fixture change"
git -C "$NO_CHANGE" checkout -q "$NO_CHANGE_BASE" -- seed.txt
git -C "$NO_CHANGE" add seed.txt
fixture_commit "$NO_CHANGE" "restore fixture tree"
seed_fixture_candidate "$NO_CHANGE" "$NO_CHANGE_PHASE" "$NO_CHANGE_BASE"
expect_ok "equal-tree candidate did not record no-net-change" "$NO_CHANGE" \
    no-net-change --phase-id "$NO_CHANGE_PHASE"
expect_ok "explicit no-net-change candidate did not close" "$NO_CHANGE" \
    close --phase-id "$NO_CHANGE_PHASE"
expect_ok "no-net-change closure did not assert" "$NO_CHANGE" assert-closed \
    --phase-id "$NO_CHANGE_PHASE" --plan fixture-plan --shard p2
if [ "$(json_value "$(record_of "$NO_CHANGE" "$NO_CHANGE_PHASE")" final_receipt)" = null ]; then
    ok
else
    bad "no-net-change closure invented a review receipt"
fi
git -C "$NO_CHANGE" reset -q --hard "$NO_CHANGE_BASE"
expect_fail "closed reviewed HEAD need not remain an ancestor" 4 CLOSED_HEAD_NOT_ANCESTOR \
    "$NO_CHANGE" assert-closed --phase-id "$NO_CHANGE_PHASE" --plan fixture-plan --shard p2

HAS_CHANGE=$(make_repo has-net-change)
expect_ok "has-net-change fixture begin failed" "$HAS_CHANGE" begin --plan fixture-plan --shard p2
HAS_CHANGE_PHASE=$(phase_id_from_last)
HAS_CHANGE_BASE=$(json_value "$(record_of "$HAS_CHANGE" "$HAS_CHANGE_PHASE")" base.commit)
printf 'real delta\n' >"$HAS_CHANGE/delta.sh"
git -C "$HAS_CHANGE" add delta.sh
fixture_commit "$HAS_CHANGE" "fixture delta"
seed_fixture_candidate "$HAS_CHANGE" "$HAS_CHANGE_PHASE" "$HAS_CHANGE_BASE"
expect_fail "changed tree recorded no-net-change" 3 HAS_NET_CHANGE "$HAS_CHANGE" \
    no-net-change --phase-id "$HAS_CHANGE_PHASE"

# A same-family fallback review closes a phase when the external peer cannot
# run. The fallback agents review the helper's canonical patch from
# export-patch; the host's adjudicated report must name that patch's hash and
# end in an APPROVED consensus. Its retained copy is re-hashed at close and
# assert-closed. It supersedes an external attempt the peer never finished,
# whose late completion is then stale.
FALLBACK=$(make_repo fallback)
expect_ok "fallback fixture begin failed" "$FALLBACK" begin --plan fixture-plan --shard p2
FALLBACK_PHASE=$(phase_id_from_last)
FALLBACK_BASE=$(json_value "$(record_of "$FALLBACK" "$FALLBACK_PHASE")" base.commit)
printf 'fallback delta\n' >"$FALLBACK/delta.sh"
git -C "$FALLBACK" add delta.sh
fixture_commit "$FALLBACK" "fixture delta"
seed_fixture_candidate "$FALLBACK" "$FALLBACK_PHASE" "$FALLBACK_BASE"
expect_ok "fallback fixture external attempt did not start" "$FALLBACK" review-start \
    --phase-id "$FALLBACK_PHASE" --reviewer codex --patch-file "$TMP/fallback.patch"
STALE_FALLBACK_ATTEMPT=$(json_value "$(record_of "$FALLBACK" "$FALLBACK_PHASE")" latest_review_attempt.attempt_id)
expect_ok "export-patch did not write the canonical patch" "$FALLBACK" export-patch \
    --phase-id "$FALLBACK_PHASE" --patch-file "$TMP/fallback-export.patch"
FALLBACK_SHA=$(json_value "$LAST_OUT" patch_sha256)
if grep -Fq 'delta.sh' "$TMP/fallback-export.patch" \
   && [ "$(file_sha256 "$TMP/fallback-export.patch")" = "$FALLBACK_SHA" ] \
   && cmp -s "$TMP/fallback-export.patch" "$TMP/fallback.patch" \
   && [ "$(json_value "$(record_of "$FALLBACK" "$FALLBACK_PHASE")" latest_review_attempt.attempt_id)" = "$STALE_FALLBACK_ATTEMPT" ]; then
    ok
else
    bad "export-patch did not reproduce the canonical patch without touching the attempt"
fi
printf 'Fallback review.\n\nCONSENSUS: APPROVED\n' >"$TMP/fallback-unbound.md"
expect_fail "a fallback report naming no patch approved the phase" 3 FALLBACK_PATCH_MISMATCH \
    "$FALLBACK" fallback-approve --phase-id "$FALLBACK_PHASE" --report "$TMP/fallback-unbound.md"
printf 'Fallback review.\npatch-sha256: %064d\n\nCONSENSUS: APPROVED\n' 0 >"$TMP/fallback-stale.md"
expect_fail "a fallback report for another patch approved the phase" 3 FALLBACK_PATCH_MISMATCH \
    "$FALLBACK" fallback-approve --phase-id "$FALLBACK_PHASE" --report "$TMP/fallback-stale.md"
if grep -Fq "$FALLBACK_SHA" "$LAST_ERR"; then
    bad "the patch-hash refusal revealed the hash a stale report needs to pass"
else
    ok
fi
printf 'Fallback review found one issue.\npatch-sha256: %s\n\nCONSENSUS: CHANGES_REQUESTED\n' "$FALLBACK_SHA" >"$TMP/fallback-changes.md"
expect_fail "a non-approving fallback report approved the phase" 3 FALLBACK_NOT_APPROVED \
    "$FALLBACK" fallback-approve --phase-id "$FALLBACK_PHASE" --report "$TMP/fallback-changes.md"
printf 'Fallback review.\r\npatch-sha256: %s\r\n\r\nCONSENSUS: CHANGES_REQUESTED\r\n' "$FALLBACK_SHA" >"$TMP/fallback-crlf.md"
expect_fail "a CRLF report's patch line was not recognized" 3 FALLBACK_NOT_APPROVED \
    "$FALLBACK" fallback-approve --phase-id "$FALLBACK_PHASE" --report "$TMP/fallback-crlf.md"
printf 'Host-native fallback review: Codex usage limit reached.\npatch-sha256: %s\n\nCONSENSUS: APPROVED\n' "$FALLBACK_SHA" >"$TMP/fallback-approved.md"
expect_ok "an approving fallback report was refused" "$FALLBACK" fallback-approve \
    --phase-id "$FALLBACK_PHASE" --report "$TMP/fallback-approved.md"
FALLBACK_RECORD=$(record_of "$FALLBACK" "$FALLBACK_PHASE")
if [ "$(json_value "$FALLBACK_RECORD" latest_review_attempt.status)" = fallback-approved ] \
   && [ "$(json_value "$FALLBACK_RECORD" latest_review_attempt.attempt_id)" != "$STALE_FALLBACK_ATTEMPT" ] \
   && [ "$(json_value "$FALLBACK_RECORD" final_receipt)" = null ]; then
    ok
else
    bad "fallback approval did not supersede the external attempt without inventing a receipt"
fi
expect_fail "the superseded external attempt completed over the fallback approval" 3 STALE_REVIEW_ATTEMPT \
    "$FALLBACK" review-complete --phase-id "$FALLBACK_PHASE" --attempt-id "$STALE_FALLBACK_ATTEMPT" \
    --receipt "$TMP/none.receipt" --output "$TMP/none.output" --patch-file "$TMP/fallback.patch"
expect_fail "a fallback attempt verified as an external receipt" 3 NO_REVIEW_RECEIPT \
    "$FALLBACK" review-verify --phase-id "$FALLBACK_PHASE" \
    --thread 11111111-2222-4333-8444-555555555555 --reviewer codex
FALLBACK_REPORT="$(git_dir_of "$FALLBACK")/$(json_value "$FALLBACK_RECORD" latest_review_attempt.fallback_report.path)"
cp "$FALLBACK_REPORT" "$TMP/fallback-report.saved"
printf 'edited before close\n' >>"$FALLBACK_REPORT"
expect_fail "a fallback phase closed with an edited report" 4 FALLBACK_REPORT_CHANGED \
    "$FALLBACK" close --phase-id "$FALLBACK_PHASE"
cp "$TMP/fallback-report.saved" "$FALLBACK_REPORT"
expect_ok "fallback-approved phase did not close" "$FALLBACK" close --phase-id "$FALLBACK_PHASE"
if [ "$(json_value "$FALLBACK_RECORD" closure.result)" = fallback-approved ]; then
    ok
else
    bad "fallback closure did not record its result"
fi
expect_ok "fallback closure did not assert" "$FALLBACK" assert-closed \
    --phase-id "$FALLBACK_PHASE" --plan fixture-plan --shard p2
printf 'edited after closure\n' >>"$FALLBACK_REPORT"
expect_fail "fallback closure asserted with an edited report" 4 FALLBACK_REPORT_CHANGED \
    "$FALLBACK" assert-closed --phase-id "$FALLBACK_PHASE" --plan fixture-plan --shard p2
cp "$TMP/fallback-report.saved" "$FALLBACK_REPORT"
cp "$FALLBACK_RECORD" "$TMP/fallback-closed-record.json"
python3 - "$FALLBACK_RECORD" <<'PY2'
import json, sys
p = sys.argv[1]
v = json.load(open(p))
v["latest_review_attempt"]["fallback_report"]["path"] = "auto-review/rounds/../escape.md"
open(p, "w").write(json.dumps(v) + "\n")
PY2
expect_fail "a fallback report reference escaping the rounds directory loaded" 4 CORRUPT_STATE \
    "$FALLBACK" assert-closed --phase-id "$FALLBACK_PHASE" --plan fixture-plan --shard p2
cp "$TMP/fallback-closed-record.json" "$FALLBACK_RECORD"
expect_ok "restored fallback record did not assert" "$FALLBACK" assert-closed \
    --phase-id "$FALLBACK_PHASE" --plan fixture-plan --shard p2

# A finished external verdict on the current candidate is the peer having run.
# The fallback cannot overrule it; a repair checkpoint or a resumed external
# round must answer it instead.
for verdict in APPROVED CHANGES_REQUESTED BLOCKED; do
    VERDICT_REPO=$(make_repo "fallback-after-$verdict")
    expect_ok "fallback-after-$verdict begin failed" "$VERDICT_REPO" begin --plan fixture-plan --shard p2
    VERDICT_PHASE=$(phase_id_from_last)
    VERDICT_BASE=$(json_value "$(record_of "$VERDICT_REPO" "$VERDICT_PHASE")" base.commit)
    printf 'verdict delta\n' >"$VERDICT_REPO/delta.sh"
    git -C "$VERDICT_REPO" add delta.sh
    fixture_commit "$VERDICT_REPO" "fixture delta"
    seed_fixture_candidate "$VERDICT_REPO" "$VERDICT_PHASE" "$VERDICT_BASE"
    expect_ok "fallback-after-$verdict review did not start" "$VERDICT_REPO" review-start \
        --phase-id "$VERDICT_PHASE" --reviewer codex --patch-file "$TMP/verdict-$verdict.patch"
    complete_fixture_review "$VERDICT_REPO" "$VERDICT_PHASE" "CONSENSUS: $verdict" \
        aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee "fallback-after-$verdict"
    VERDICT_SHA=$(file_sha256 "$TMP/verdict-$verdict.patch")
    printf 'Fallback review.\npatch-sha256: %s\n\nCONSENSUS: APPROVED\n' "$VERDICT_SHA" >"$TMP/verdict-$verdict.md"
    expect_fail "a fallback approval overruled an external $verdict verdict" 3 EXTERNAL_VERDICT_EXISTS \
        "$VERDICT_REPO" fallback-approve --phase-id "$VERDICT_PHASE" --report "$TMP/verdict-$verdict.md"
    if [ "$verdict" = APPROVED ]; then
        grep -Fq 'verify' "$LAST_ERR" && ok || bad "the refusal after an external approval did not point to verify and close"
    else
        grep -Fq 'repair checkpoint' "$LAST_ERR" && ok || bad "the refusal after an external $verdict did not point to a repair or resumed round"
    fi
done

FALLBACK_EQUAL=$(make_repo fallback-equal)
expect_ok "fallback-equal fixture begin failed" "$FALLBACK_EQUAL" begin --plan fixture-plan --shard p2
FALLBACK_EQUAL_PHASE=$(phase_id_from_last)
expect_fail "fallback approved an equal-tree phase instead of no-net-change" 3 NO_NET_CHANGE \
    "$FALLBACK_EQUAL" fallback-approve --phase-id "$FALLBACK_EQUAL_PHASE" \
    --report "$TMP/fallback-approved.md"

# P3: the helper is the only supported commit route while a phase is active.
# Every fixture owns its hooks directory; real commits exercise the helper's
# hook commands without consulting live settings.
CHECKPOINT=$(make_repo checkpoint)
install_phase_hooks "$CHECKPOINT" checkpoint >/dev/null
expect_ok "checkpoint fixture begin failed" "$CHECKPOINT" begin \
    --plan fixture-plan --shard p3
CHECKPOINT_PHASE=$(phase_id_from_last)
CHECKPOINT_RECORD=$(record_of "$CHECKPOINT" "$CHECKPOINT_PHASE")
printf 'one\n' >"$CHECKPOINT/one.sh"
git -C "$CHECKPOINT" add one.sh
expect_ok "explicit checkpoint did not land" "$CHECKPOINT" checkpoint \
    --phase-id "$CHECKPOINT_PHASE" --message "first partial checkpoint" --path one.sh
CHECKPOINT_ONE=$(git -C "$CHECKPOINT" rev-parse HEAD)
CHECKPOINT_TOKEN=$(json_value "$LAST_OUT" token)
CHECKPOINT_SUBJECT=$(git -C "$CHECKPOINT" log -1 --format=%s)
CHECKPOINT_PARENTS=$(git -C "$CHECKPOINT" rev-list --parents -n 1 HEAD | awk '{print NF}')
if [ "$CHECKPOINT_SUBJECT" = "UNREVIEWED phase $CHECKPOINT_PHASE: first partial checkpoint" ] \
   && [ "$CHECKPOINT_PARENTS" -eq 2 ] \
   && [ "$(json_value "$CHECKPOINT_RECORD" expected_head)" = "$CHECKPOINT_ONE" ] \
   && [ "$(json_value "$CHECKPOINT_RECORD" status)" = review-pending ] \
   && [ "$(json_value "$CHECKPOINT_RECORD" pending_checkpoint)" = null ] \
   && [ ! -e "$(git_dir_of "$CHECKPOINT")/claude-code-review-head" ]; then
    ok
else
    bad "landed checkpoint lacked its visible identity, single parent, or reconciled review-pending state"
fi

# The old invocation token cannot authorize another in-phase commit. A fresh
# helper invocation can.
printf 'two\n' >"$CHECKPOINT/two.sh"
git -C "$CHECKPOINT" add two.sh
if [ "$WINDOWS" = yes ]; then
    left_out "a spent checkpoint token, and one of another worktree, which only a commit gate refuses"
else
BEFORE=$(git -C "$CHECKPOINT" rev-parse HEAD)
PHASE_REVIEW_CHECKPOINT_TOKEN=$CHECKPOINT_TOKEN \
    git -C "$CHECKPOINT" commit -qm "reused token attempt" >/dev/null 2>&1
REUSE_RC=$?
if [ "$REUSE_RC" -ne 0 ] && [ "$(git -C "$CHECKPOINT" rev-parse HEAD)" = "$BEFORE" ]; then
    ok
else
    bad "a spent checkpoint token authorized another commit"
fi
fi
expect_ok "second explicit checkpoint did not land" "$CHECKPOINT" checkpoint \
    --phase-id "$CHECKPOINT_PHASE" --message "second partial checkpoint" --path two.sh
if [ "$(git -C "$CHECKPOINT" rev-list --count "$(json_value "$CHECKPOINT_RECORD" base.commit)..HEAD")" -eq 2 ]; then
    ok
else
    bad "two explicit checkpoint invocations did not create a two-commit lineage"
fi

# Checkpoint tokens and active state are scoped to the absolute worktree Git
# directory, not the repository's common object store.
if [ "$WINDOWS" = no ]; then
CHECKPOINT_LINKED="$TMP/checkpoint-linked"
git -C "$CHECKPOINT" worktree add -q -b checkpoint-linked "$CHECKPOINT_LINKED"
printf 'linked\n' >"$CHECKPOINT_LINKED/linked.sh"
git -C "$CHECKPOINT_LINKED" add linked.sh
LINKED_BEFORE=$(git -C "$CHECKPOINT_LINKED" rev-parse HEAD)
PHASE_REVIEW_CHECKPOINT_TOKEN=$CHECKPOINT_TOKEN \
    git -C "$CHECKPOINT_LINKED" commit -qm "foreign worktree token" >/dev/null 2>&1
LINKED_RC=$?
if [ "$LINKED_RC" -ne 0 ] \
   && [ "$(git -C "$CHECKPOINT_LINKED" rev-parse HEAD)" = "$LINKED_BEFORE" ]; then
    ok
else
    bad "checkpoint token from one worktree authorized another worktree"
fi
git -C "$CHECKPOINT_LINKED" reset -q -- linked.sh
rm -f "$CHECKPOINT_LINKED/linked.sh"
fi

printf 'wrong path\n' >"$CHECKPOINT/wrong.sh"
git -C "$CHECKPOINT" add wrong.sh
expect_fail "checkpoint accepted a different intended path" 3 CHECKPOINT_PATH_MISMATCH \
    "$CHECKPOINT" checkpoint --phase-id "$CHECKPOINT_PHASE" \
    --message "wrong scope" --path absent.sh
if [ "$(json_value "$CHECKPOINT_RECORD" pending_checkpoint)" = null ]; then
    ok
else
    bad "preflight path mismatch persisted reusable checkpoint permission"
fi
git -C "$CHECKPOINT" reset -q -- wrong.sh
rm -f "$CHECKPOINT/wrong.sh"

# A repository pre-commit runs before phase authorization. If it changes the
# exact index, the checkpoint is refused and all staged bytes remain visible.
if [ "$WINDOWS" = yes ]; then
    left_out "a hook that changes the index, which only a commit gate refuses"
else
INJECT=$(make_repo hook-injection)
install_phase_hooks "$INJECT" hook-injection >/dev/null
mkdir -p "$INJECT/.git/hooks"
cat >"$INJECT/.git/hooks/pre-commit" <<'EOF'
#!/usr/bin/env bash
printf 'injected\n' > injected.sh
git add injected.sh
EOF
chmod +x "$INJECT/.git/hooks/pre-commit"
expect_ok "hook-injection fixture begin failed" "$INJECT" begin \
    --plan fixture-plan --shard p3
INJECT_PHASE=$(phase_id_from_last)
INJECT_RECORD=$(record_of "$INJECT" "$INJECT_PHASE")
printf 'intended\n' >"$INJECT/intended.sh"
git -C "$INJECT" add intended.sh
INJECT_BEFORE=$(git -C "$INJECT" rev-parse HEAD)
expect_fail "hook-injected index bytes landed" 3 CHECKPOINT_FAILED "$INJECT" checkpoint \
    --phase-id "$INJECT_PHASE" --message "hook mutation" --path intended.sh
INJECT_STAGED=$(git -C "$INJECT" diff --cached --name-only | tr '\n' ' ')
if [ "$(git -C "$INJECT" rev-parse HEAD)" = "$INJECT_BEFORE" ] \
   && [ "$INJECT_STAGED" = "injected.sh intended.sh " ] \
   && [ "$(json_value "$INJECT_RECORD" pending_checkpoint)" = null ]; then
    ok
else
    bad "hook mutation was discarded, committed, or left reusable permission"
fi
rm -f "$INJECT/.git/hooks/pre-commit"
fi

# A later commit-msg refusal also consumes the invocation. Retrying requires a
# new helper call, even if the staged bytes are unchanged.
MSGFAIL=$(make_repo commit-msg-failure)
MSGFAIL_HOOKS=$(install_phase_hooks "$MSGFAIL" commit-msg-failure)
cat >"$MSGFAIL_HOOKS/commit-msg" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$MSGFAIL_HOOKS/commit-msg"
expect_ok "commit-msg fixture begin failed" "$MSGFAIL" begin \
    --plan fixture-plan --shard p3
MSGFAIL_PHASE=$(phase_id_from_last)
MSGFAIL_RECORD=$(record_of "$MSGFAIL" "$MSGFAIL_PHASE")
printf 'held\n' >"$MSGFAIL/held.sh"
git -C "$MSGFAIL" add held.sh
expect_fail "commit-msg refusal was reported as a checkpoint" 3 CHECKPOINT_FAILED \
    "$MSGFAIL" checkpoint --phase-id "$MSGFAIL_PHASE" \
    --message "must fail once" --path held.sh
if [ "$(json_value "$MSGFAIL_RECORD" pending_checkpoint)" = null ]; then
    ok
else
    bad "failed commit-msg left reusable checkpoint permission"
fi
rm -f "$MSGFAIL_HOOKS/commit-msg"
expect_ok "fresh checkpoint after commit-msg refusal did not land" "$MSGFAIL" checkpoint \
    --phase-id "$MSGFAIL_PHASE" --message "fresh invocation" --path held.sh
MSGFAIL_BASE=$(json_value "$MSGFAIL_RECORD" base.commit)
git -C "$MSGFAIL" config core.hooksPath "$NO_HOOKS"
GIT_COMMITTER_DATE='2030-01-01T00:00:00Z' \
    git -C "$MSGFAIL" commit -q --amend --no-edit
expect_fail "unsupported amend/rewrite drift was silently accepted" 4 HEAD_DRIFT \
    "$MSGFAIL" status
if [ "$(json_value "$MSGFAIL_RECORD" base.commit)" = "$MSGFAIL_BASE" ]; then
    ok
else
    bad "amend/rewrite drift reset the immutable phase base"
fi

# Kill the wrapper while its recorded Git child is held in commit-msg. Neither
# recovery nor another checkpoint can clear the intent while that child can
# still land; releasing it lets the post hook reconcile exactly one commit.
HELD=$(make_repo held-child)
HELD_HOOKS=$(install_phase_hooks "$HELD" held-child)
HELD_READY="$TMP/held.ready"
HELD_RELEASE="$TMP/held.release"
export HELD_READY HELD_RELEASE
cat >"$HELD_HOOKS/commit-msg" <<'EOF'
#!/usr/bin/env bash
printf 'ready\n' >"$HELD_READY"
while [ ! -e "$HELD_RELEASE" ]; do sleep 0.05; done
EOF
chmod +x "$HELD_HOOKS/commit-msg"
expect_ok "held-child fixture begin failed" "$HELD" begin \
    --plan fixture-plan --shard p3
HELD_PHASE=$(phase_id_from_last)
HELD_RECORD=$(record_of "$HELD" "$HELD_PHASE")
printf 'held\n' >"$HELD/held.sh"
git -C "$HELD" add held.sh
python3 "$HELPER" --repo "$HELD" checkpoint --phase-id "$HELD_PHASE" \
    --message "held child" --path held.sh >"$TMP/held.out" 2>"$TMP/held.err" &
HELD_WRAPPER=$!
for _attempt in {1..100}; do [ -s "$HELD_READY" ] && break; sleep 0.05; done
if [ -s "$HELD_READY" ] \
   && [ "$(json_value "$HELD_RECORD" pending_checkpoint.state)" = "$([ "$WINDOWS" = yes ] && echo running || echo gate-authorized)" ]; then
    ok
else
    bad "held commit-msg fixture never reached the authorized child window"
fi
kill -9 "$HELD_WRAPPER" 2>/dev/null
wait "$HELD_WRAPPER" 2>/dev/null
expect_fail "recovery cleared a checkpoint whose Git child can still land" \
    5 CHECKPOINT_IN_PROGRESS "$HELD" recover
expect_fail "replacement checkpoint raced a child that can still land" \
    5 CHECKPOINT_PENDING "$HELD" checkpoint --phase-id "$HELD_PHASE" \
    --message "replacement" --path held.sh
: >"$HELD_RELEASE"
for _attempt in {1..100}; do
    invoke "$HELD" status
    [ "$LAST_RC" -eq 0 ] \
        && [ "$(json_value "$HELD_RECORD" pending_checkpoint 2>/dev/null)" = null ] \
        && break
    sleep 0.05
done
if [ "$(json_value "$HELD_RECORD" pending_checkpoint)" = null ] \
   && [ "$(git -C "$HELD" rev-list --count "$(json_value "$HELD_RECORD" base.commit)..HEAD")" -eq 1 ]; then
    ok
else
    bad "finished orphaned Git child did not reconcile exactly one checkpoint"
fi

# The same interrupted ownership path can end in failure. A dead child plus
# unchanged HEAD is completion evidence; timeout or unchanged HEAD alone was
# not enough while the child remained live above.
HELD_FAIL=$(make_repo held-failure)
HELD_FAIL_HOOKS=$(install_phase_hooks "$HELD_FAIL" held-failure)
HELD_FAIL_READY="$TMP/held-fail.ready"
HELD_FAIL_RELEASE="$TMP/held-fail.release"
export HELD_FAIL_READY HELD_FAIL_RELEASE
cat >"$HELD_FAIL_HOOKS/commit-msg" <<'EOF'
#!/usr/bin/env bash
printf 'ready\n' >"$HELD_FAIL_READY"
while [ ! -e "$HELD_FAIL_RELEASE" ]; do sleep 0.05; done
exit 1
EOF
chmod +x "$HELD_FAIL_HOOKS/commit-msg"
expect_ok "held-failure fixture begin failed" "$HELD_FAIL" begin \
    --plan fixture-plan --shard p3
HELD_FAIL_PHASE=$(phase_id_from_last)
HELD_FAIL_RECORD=$(record_of "$HELD_FAIL" "$HELD_FAIL_PHASE")
HELD_FAIL_BASE=$(git -C "$HELD_FAIL" rev-parse HEAD)
printf 'held failure\n' >"$HELD_FAIL/failure.sh"
git -C "$HELD_FAIL" add failure.sh
python3 "$HELPER" --repo "$HELD_FAIL" checkpoint --phase-id "$HELD_FAIL_PHASE" \
    --message "held failure" --path failure.sh \
    >"$TMP/held-fail.out" 2>"$TMP/held-fail.err" &
HELD_FAIL_WRAPPER=$!
for _attempt in {1..100}; do [ -s "$HELD_FAIL_READY" ] && break; sleep 0.05; done
kill -9 "$HELD_FAIL_WRAPPER" 2>/dev/null
wait "$HELD_FAIL_WRAPPER" 2>/dev/null
expect_fail "failure recovery cleared a still-live Git child" \
    5 CHECKPOINT_IN_PROGRESS "$HELD_FAIL" recover
: >"$HELD_FAIL_RELEASE"
for _attempt in {1..100}; do
    invoke "$HELD_FAIL" status
    [ "$LAST_RC" -eq 0 ] \
        && [ "$(json_value "$HELD_FAIL_RECORD" pending_checkpoint 2>/dev/null)" = null ] \
        && break
    sleep 0.05
done
if [ "$(json_value "$HELD_FAIL_RECORD" pending_checkpoint)" = null ] \
   && [ "$(git -C "$HELD_FAIL" rev-parse HEAD)" = "$HELD_FAIL_BASE" ] \
   && [ -f "$HELD_FAIL/failure.sh" ]; then
    ok
else
    bad "finished failed child landed a commit, discarded work, or retained permission"
fi

# With phase notification deliberately absent, kill the wrapper after HEAD has
# moved but while a fixture post-commit is held. Status must recover the exact
# parent/tree/token commit without waiting for the wrapper or minting approval.
POSTCRASH=$(make_repo post-crash)
POSTCRASH_HOOKS=$(install_phase_hooks "$POSTCRASH" post-crash)
rm -f "$POSTCRASH_HOOKS/post-commit"
POST_READY="$TMP/post.ready"
POST_RELEASE="$TMP/post.release"
export POST_READY POST_RELEASE
cat >"$POSTCRASH_HOOKS/post-commit" <<'EOF'
#!/usr/bin/env bash
printf 'ready\n' >"$POST_READY"
while [ ! -e "$POST_RELEASE" ]; do sleep 0.05; done
EOF
chmod +x "$POSTCRASH_HOOKS/post-commit"
expect_ok "post-crash fixture begin failed" "$POSTCRASH" begin \
    --plan fixture-plan --shard p3
POST_PHASE=$(phase_id_from_last)
POST_RECORD=$(record_of "$POSTCRASH" "$POST_PHASE")
printf 'post\n' >"$POSTCRASH/post.sh"
git -C "$POSTCRASH" add post.sh
python3 "$HELPER" --repo "$POSTCRASH" checkpoint --phase-id "$POST_PHASE" \
    --message "post crash" --path post.sh >"$TMP/post.out" 2>"$TMP/post.err" &
POST_WRAPPER=$!
for _attempt in {1..100}; do [ -s "$POST_READY" ] && break; sleep 0.05; done
kill -9 "$POST_WRAPPER" 2>/dev/null
wait "$POST_WRAPPER" 2>/dev/null
expect_ok "status did not recover a landed checkpoint after wrapper interruption" \
    "$POSTCRASH" status
if [ "$(json_value "$POST_RECORD" pending_checkpoint)" = null ] \
   && [ "$(json_value "$POST_RECORD" expected_head)" = "$(git -C "$POSTCRASH" rev-parse HEAD)" ] \
   && [ "$(json_value "$POST_RECORD" status)" = review-pending ]; then
    ok
else
    bad "status did not reconcile exact landed checkpoint evidence"
fi
: >"$POST_RELEASE"

# With the phase post hook installed, block only the repository-owned post
# hook. The record must already be reconciled before that chained hook releases,
# proving post-commit-notify itself ran rather than wrapper/status fallback.
if [ "$WINDOWS" = yes ]; then
    left_out "the notification after a commit, which a commit gate sends"
else
POST_NOTIFY=$(make_repo post-notify)
install_phase_hooks "$POST_NOTIFY" post-notify >/dev/null
POST_NOTIFY_READY="$TMP/post-notify.ready"
POST_NOTIFY_RELEASE="$TMP/post-notify.release"
export POST_NOTIFY_READY POST_NOTIFY_RELEASE
mkdir -p "$POST_NOTIFY/.git/hooks"
cat >"$POST_NOTIFY/.git/hooks/post-commit" <<'EOF'
#!/usr/bin/env bash
printf 'ready\n' >"$POST_NOTIFY_READY"
while [ ! -e "$POST_NOTIFY_RELEASE" ]; do sleep 0.05; done
EOF
chmod +x "$POST_NOTIFY/.git/hooks/post-commit"
expect_ok "post-notify fixture begin failed" "$POST_NOTIFY" begin \
    --plan fixture-plan --shard p3
POST_NOTIFY_PHASE=$(phase_id_from_last)
POST_NOTIFY_RECORD=$(record_of "$POST_NOTIFY" "$POST_NOTIFY_PHASE")
printf 'notify\n' >"$POST_NOTIFY/notify.sh"
git -C "$POST_NOTIFY" add notify.sh
python3 "$HELPER" --repo "$POST_NOTIFY" checkpoint --phase-id "$POST_NOTIFY_PHASE" \
    --message "prove post notification" --path notify.sh \
    >"$TMP/post-notify.out" 2>"$TMP/post-notify.err" &
POST_NOTIFY_WRAPPER=$!
for _attempt in {1..100}; do [ -s "$POST_NOTIFY_READY" ] && break; sleep 0.05; done
if [ -s "$POST_NOTIFY_READY" ] \
   && [ "$(json_value "$POST_NOTIFY_RECORD" pending_checkpoint)" = null ] \
   && [ "$(json_value "$POST_NOTIFY_RECORD" status)" = review-pending ]; then
    ok
else
    bad "real post-commit notification did not reconcile before the chained repository hook"
fi
: >"$POST_NOTIFY_RELEASE"
wait "$POST_NOTIFY_WRAPPER"
if [ $? -eq 0 ]; then ok; else bad "checkpoint wrapper failed after post notification proof"; fi
fi

# An unexpected single-parent commit cannot be auto-adopted, but status remains
# inspectable and the operator can name the exact current head/tree and pending
# token after the owned child has ended. The disposition is retained in state.
RECONCILE=$(make_repo operator-reconcile)
RECONCILE_HOOKS=$(install_phase_hooks "$RECONCILE" operator-reconcile)
RECONCILE_READY="$TMP/reconcile.ready"
RECONCILE_RELEASE="$TMP/reconcile.release"
export RECONCILE_READY RECONCILE_RELEASE
cat >"$RECONCILE_HOOKS/commit-msg" <<'EOF'
#!/usr/bin/env bash
printf 'ready\n' >"$RECONCILE_READY"
while [ ! -e "$RECONCILE_RELEASE" ]; do sleep 0.05; done
exit 1
EOF
chmod +x "$RECONCILE_HOOKS/commit-msg"
expect_ok "operator-reconcile fixture begin failed" "$RECONCILE" begin \
    --plan fixture-plan --shard p3
RECONCILE_PHASE=$(phase_id_from_last)
RECONCILE_RECORD=$(record_of "$RECONCILE" "$RECONCILE_PHASE")
printf 'pending\n' >"$RECONCILE/pending.sh"
git -C "$RECONCILE" add pending.sh
python3 "$HELPER" --repo "$RECONCILE" checkpoint --phase-id "$RECONCILE_PHASE" \
    --message "pending mismatch" --path pending.sh \
    >"$TMP/reconcile.out" 2>"$TMP/reconcile.err" &
RECONCILE_WRAPPER=$!
for _attempt in {1..100}; do [ -s "$RECONCILE_READY" ] && break; sleep 0.05; done
RECONCILE_TOKEN=$(json_value "$RECONCILE_RECORD" pending_checkpoint.token)
RECONCILE_PROCESS=$(json_value "$RECONCILE_RECORD" pending_checkpoint.git_pid)
RECONCILE_PARENT=$(json_value "$RECONCILE_RECORD" pending_checkpoint.expected_parent)
RECONCILE_PARENT_TREE=$(git -C "$RECONCILE" rev-parse HEAD^{tree})
expect_fail "explicit reconciliation overrode a live Git child" 5 CHECKPOINT_IN_PROGRESS \
    "$RECONCILE" reconcile --phase-id "$RECONCILE_PHASE" --token "$RECONCILE_TOKEN" \
    --disposition failed --head "$RECONCILE_PARENT" --tree "$RECONCILE_PARENT_TREE" \
    --process-pid "$RECONCILE_PROCESS"
RECONCILE_TREE=$(git -C "$RECONCILE" write-tree)
RECONCILE_COMMIT=$(printf 'operator-created unreviewed commit\n' | \
    git -C "$RECONCILE" commit-tree "$RECONCILE_TREE" -p "$RECONCILE_PARENT")
git -C "$RECONCILE" update-ref refs/heads/main "$RECONCILE_COMMIT" "$RECONCILE_PARENT"
kill -9 "$RECONCILE_WRAPPER" 2>/dev/null
wait "$RECONCILE_WRAPPER" 2>/dev/null
: >"$RECONCILE_RELEASE"
for _attempt in {1..100}; do
    invoke "$RECONCILE" status
    [ "$LAST_RC" -eq 0 ] \
        && [ "$(json_value "$LAST_OUT" checkpoint_reconciliation 2>/dev/null)" = unreconciled ] \
        && break
    sleep 0.05
done
# Git can land the commit and end just after a manual reconcile read HEAD. The
# commit is then there, so "failed" is refused and the intent stays.
git -C "$RECONCILE" update-ref refs/heads/main "$RECONCILE_PARENT"
if python3 - "$HELPER" "$RECONCILE" "$RECONCILE_PHASE" "$RECONCILE_TOKEN" "$RECONCILE_PARENT" \
    "$RECONCILE_PARENT_TREE" "$RECONCILE_PROCESS" "$RECONCILE_COMMIT" <<'PY'
import importlib.util, subprocess, sys
helper, repo, phase, token, head, tree, pid, commit = sys.argv[1:]
spec = importlib.util.spec_from_file_location("phase_review", helper)
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)


def lands_now(pending):
    subprocess.run(["git", "-C", repo, "update-ref", "refs/heads/main", commit], check=True)
    return "dead"


module._pending_process_state = lands_now
try:
    module.reconcile_checkpoint(repo, phase, token, "failed", head, tree, int(pid))
except module.PhaseFailure as error:
    sys.exit(0 if error.code == "RECONCILIATION_EVIDENCE_MISMATCH" else 1)
sys.exit(1)
PY
then ok; else bad "a manual failed disposition retired a commit that had just landed"; fi
if [ "$LAST_RC" -eq 0 ] \
   && [ "$(json_value "$LAST_OUT" checkpoint_diagnostic.code)" = CHECKPOINT_RECONCILIATION_REQUIRED ]; then
    ok
else
    bad "status did not expose the unreconciled checkpoint diagnostic"
fi
for _attempt in {1..100}; do
    invoke "$RECONCILE" reconcile --phase-id "$RECONCILE_PHASE" --token "$RECONCILE_TOKEN" \
        --disposition landed --head "$RECONCILE_PARENT" --tree "$RECONCILE_TREE" \
        --process-pid "$RECONCILE_PROCESS"
    [ "$LAST_RC" -ne 5 ] && break
    sleep 0.05
done
if [ "$LAST_RC" -eq 4 ] \
   && [ "$(json_value "$LAST_ERR" error.code)" = RECONCILIATION_EVIDENCE_MISMATCH ]; then
    ok
else
    bad "operator reconciliation accepted the wrong named head or stayed live indefinitely"
fi
for _attempt in {1..100}; do
    invoke "$RECONCILE" reconcile --phase-id "$RECONCILE_PHASE" --token "$RECONCILE_TOKEN" \
        --disposition landed --head "$RECONCILE_COMMIT" --tree "$RECONCILE_TREE" \
        --process-pid "$RECONCILE_PROCESS"
    [ "$LAST_RC" -eq 0 ] && break
    sleep 0.05
done
if [ "$LAST_RC" -eq 0 ] \
   && [ "$(json_value "$RECONCILE_RECORD" pending_checkpoint)" = null ] \
   && [ "$(json_value "$RECONCILE_RECORD" expected_head)" = "$RECONCILE_COMMIT" ] \
   && [ "$(json_value "$RECONCILE_RECORD" checkpoint_reconciliation.disposition)" = landed ]; then
    ok
else
    bad "explicit evidence-bound reconciliation did not adopt the named unreviewed commit"
fi

# A reader that has the record open, as a virus scanner can, does not make a
# write fail.
READER=$(make_repo open-reader)
expect_ok "open-reader fixture begin failed" "$READER" begin --plan fixture-plan --shard p3
READER_PHASE=$(phase_id_from_last)
printf 'x\n' >"$READER/x.sh"
git -C "$READER" add x.sh
python3 - "$(record_of "$READER" "$READER_PHASE")" "$TMP/reader.stop" <<'PY' &
import os, sys, time
deadline = time.monotonic() + 60
while not os.path.exists(sys.argv[2]) and time.monotonic() < deadline:
    try:
        with open(sys.argv[1], "rb") as stream:
            stream.read()
            open(sys.argv[2] + ".open", "w").close()
            time.sleep(0.7)
    except OSError:
        pass
    time.sleep(0.05)
PY
READER_PID=$!
for _attempt in {1..200}; do [ -e "$TMP/reader.stop.open" ] && break; sleep 0.05; done
expect_ok "a reader with the record open made a checkpoint fail" "$READER" checkpoint \
    --phase-id "$READER_PHASE" --message "read meanwhile" --path x.sh
: >"$TMP/reader.stop"
wait "$READER_PID"

# On Windows the recorded process is Git's parent. Ending only that one has to
# end Git and its hook, or a commit could land after recovery said dead.
if [ "$WINDOWS" = yes ]; then
    CHILD=$(make_repo child-ended)
    CHILD_HOOKS=$(install_phase_hooks "$CHILD" child-ended)
    CHILD_READY="$TMP/child.ready"
    CHILD_RELEASE="$TMP/child.release"
    export CHILD_READY CHILD_RELEASE
    cat >"$CHILD_HOOKS/commit-msg" <<'EOF'
#!/usr/bin/env bash
printf 'ready\n' >"$CHILD_READY"
while [ ! -e "$CHILD_RELEASE" ]; do sleep 0.05; done
EOF
    expect_ok "child-ended fixture begin failed" "$CHILD" begin --plan fixture-plan --shard p3
    CHILD_PHASE=$(phase_id_from_last)
    CHILD_RECORD=$(record_of "$CHILD" "$CHILD_PHASE")
    CHILD_BASE=$(git -C "$CHILD" rev-parse HEAD)
    printf 'child\n' >"$CHILD/child.sh"
    git -C "$CHILD" add child.sh
    python3 "$HELPER" --repo "$CHILD" checkpoint --phase-id "$CHILD_PHASE" \
        --message "child ended" --path child.sh >"$TMP/child.out" 2>"$TMP/child.err" &
    CHILD_WRAPPER=$!
    for _attempt in {1..200}; do [ -s "$CHILD_READY" ] && break; sleep 0.05; done
    CHILD_PID=$(json_value "$CHILD_RECORD" pending_checkpoint.git_pid)
    kill -9 "$CHILD_WRAPPER" 2>/dev/null
    wait "$CHILD_WRAPPER" 2>/dev/null
    expect_fail "recovery cleared a live child" 5 CHECKPOINT_IN_PROGRESS "$CHILD" recover
    MSYS_NO_PATHCONV=1 taskkill.exe /F /PID "$CHILD_PID" >/dev/null 2>&1
    expect_ok "recovery did not see that the recorded child is gone" "$CHILD" recover
    if [ "$(json_value "$LAST_OUT" checkpoint_reconciliation)" = failed ]; then ok; else
        bad "recovery of an ended child was not a failed checkpoint"
    fi
    : >"$CHILD_RELEASE"
    sleep 1
    if [ "$(git -C "$CHILD" rev-parse HEAD)" = "$CHILD_BASE" ]; then ok; else
        bad "a commit landed after the recorded child was reported dead"
    fi
fi

# Rewriting or resetting checkpoint history is unsupported. The phase freezes
# at its recorded expected HEAD and never moves the immutable base.
DRIFT_BASE=$(json_value "$CHECKPOINT_RECORD" base.commit)
git -C "$CHECKPOINT" reset -q --hard HEAD^
expect_fail "reset checkpoint history was silently accepted" 4 HEAD_DRIFT \
    "$CHECKPOINT" status
if [ "$(json_value "$CHECKPOINT_RECORD" base.commit)" = "$DRIFT_BASE" ]; then
    ok
else
    bad "history drift reset the immutable phase base"
fi

# P5: one public-command journey composes the shipped helper and the shipped peer
# launcher with no commit gate installed, because these skills ship none and must
# work without one. The peer executable is fake, but every commit, cumulative
# patch, receipt, recovery transition, and closure is real.
PUBLIC_BIN="$TMP/public-peer-bin"
mkdir -p "$PUBLIC_BIN"
cat >"$PUBLIC_BIN/codex" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$FAKE_CODEX_ARGS"
output=
want_json=0
while [ "$#" -gt 0 ]; do
    case $1 in
        -o|--output-last-message) output=$2; shift 2 ;;
        --json) want_json=1; shift ;;
        *) shift ;;
    esac
done
[ -n "$output" ] || exit 90
{
    printf 'Fixture peer inspected the cumulative phase patch.\n\n'
    printf '%s\n' "${FAKE_CODEX_MARKER:-CONSENSUS: APPROVED}"
} >"$output"
if [ "$want_json" -eq 1 ]; then
    printf '{"type":"thread.started","thread_id":"%s"}\n' \
        "${FAKE_CODEX_THREAD:-12345678-1234-4234-8234-123456789abc}"
fi
FAKE
chmod +x "$PUBLIC_BIN/codex"
PUBLIC_ARGS="$TMP/public-peer.args"
: >"$PUBLIC_ARGS"

JOURNEY=$(make_repo public-journey)
JOURNEY_BASE=$(git -C "$JOURNEY" rev-parse HEAD)
expect_ok "public journey begin failed" "$JOURNEY" begin \
    --plan public-journey --shard p5
JOURNEY_PHASE=$(phase_id_from_last)
JOURNEY_RECORD=$(record_of "$JOURNEY" "$JOURNEY_PHASE")

printf 'early checkpoint content\n' >"$JOURNEY/early.sh"
git -C "$JOURNEY" add early.sh
expect_ok "public journey first checkpoint failed" "$JOURNEY" checkpoint \
    --phase-id "$JOURNEY_PHASE" --message "early implementation" --path early.sh
JOURNEY_ONE=$(git -C "$JOURNEY" rev-parse HEAD)
printf 'late checkpoint content\n' >"$JOURNEY/late.sh"
git -C "$JOURNEY" add late.sh
expect_ok "public journey second checkpoint failed" "$JOURNEY" checkpoint \
    --phase-id "$JOURNEY_PHASE" --message "late implementation" --path late.sh
JOURNEY_TWO=$(git -C "$JOURNEY" rev-parse HEAD)
if git -C "$JOURNEY" merge-base --is-ancestor "$JOURNEY_BASE" "$JOURNEY_ONE" \
   && git -C "$JOURNEY" merge-base --is-ancestor "$JOURNEY_ONE" "$JOURNEY_TWO" \
   && [ "$(git -C "$JOURNEY" rev-list --count "$JOURNEY_BASE..$JOURNEY_TWO")" -eq 2 ] \
   && [ "$(git -C "$JOURNEY" show "$JOURNEY_ONE:early.sh")" = "early checkpoint content" ] \
   && [ "$(json_value "$JOURNEY_RECORD" expected_head)" = "$JOURNEY_TWO" ]; then
    ok
else
    bad "public checkpoints did not form the required two-commit ancestry and state"
fi

# Simulate a coordinator restart after the checkpoints by losing only the
# mutable active pointer. Recovery must rediscover the open record without
# changing its original immutable base.
rm -f "$(git_dir_of "$JOURNEY")/phase-review/active.json"
expect_fail "restart status guessed through a missing active pointer" \
    4 INCONSISTENT_STATE "$JOURNEY" status
expect_ok "public journey recovery failed" "$JOURNEY" recover
if [ "$(json_value "$LAST_OUT" active_phase)" = "$JOURNEY_PHASE" ] \
   && [ "$(json_value "$JOURNEY_RECORD" base.commit)" = "$JOURNEY_BASE" ] \
   && [ "$(json_value "$JOURNEY_RECORD" expected_head)" = "$JOURNEY_TWO" ]; then
    ok
else
    bad "restart recovery changed the immutable base or checkpoint candidate"
fi

if [ "$WINDOWS" = yes ]; then
    # The peer reviewer is not supported on Windows yet, so the phase closes
    # there the way it does for a user: with the host's own review.
    left_out "the peer's part of the public journey, which needs Codex"
    JOURNEY_REPAIR=$JOURNEY_TWO
    JOURNEY_THREAD=none
    JOURNEY_PATCH="$TMP/public.diff"
    expect_ok "public journey patch export failed" "$JOURNEY" export-patch \
        --phase-id "$JOURNEY_PHASE" --patch-file "$JOURNEY_PATCH"
    printf 'Reviewed.\npatch-sha256: %s\n\nCONSENSUS: APPROVED\n' "$(file_sha256 "$JOURNEY_PATCH")" >"$TMP/public.report"
    expect_ok "public journey fallback approval failed" "$JOURNEY" fallback-approve \
        --phase-id "$JOURNEY_PHASE" --report "$TMP/public.report"
    expect_ok "public journey did not close" "$JOURNEY" close --phase-id "$JOURNEY_PHASE"
    expect_ok "public closure did not assert" "$JOURNEY" assert-closed \
        --phase-id "$JOURNEY_PHASE" --plan public-journey --shard p5
else
JOURNEY_REVIEW="$TMP/public-review"
mkdir -p "$JOURNEY_REVIEW"
JOURNEY_PATCH="$JOURNEY_REVIEW/phase.diff"
JOURNEY_THREAD_FILE="$JOURNEY_REVIEW/thread"
FAKE_CODEX_ARGS="$PUBLIC_ARGS" PATH="$PUBLIC_BIN:$PATH" \
    "$PEER" start --phase-id "$JOURNEY_PHASE" \
    --diff-file "$JOURNEY_PATCH" --scope "public cumulative journey" \
    --effort high --thread-file "$JOURNEY_THREAD_FILE" \
    --output "$JOURNEY_REVIEW/round-1.txt" --repo "$JOURNEY" --reviewer codex \
    >"$JOURNEY_REVIEW/start.out" 2>"$JOURNEY_REVIEW/start.err"
JOURNEY_START_RC=$?
JOURNEY_THREAD=$(cat "$JOURNEY_THREAD_FILE" 2>/dev/null)
git -C "$JOURNEY" -c diff.external= -c diff.trustExitCode=false diff \
    --binary --full-index --no-ext-diff --no-textconv --no-color --no-renames \
    --diff-algorithm=myers --no-indent-heuristic --unified=3 \
    --src-prefix=a/ --dst-prefix=b/ "$JOURNEY_BASE" "$JOURNEY_TWO" -- \
    >"$JOURNEY_REVIEW/expected-round-1.diff"
if [ "$JOURNEY_START_RC" -eq 0 ] \
   && [ "$JOURNEY_THREAD" = 12345678-1234-4234-8234-123456789abc ] \
   && cmp -s "$JOURNEY_PATCH" "$JOURNEY_REVIEW/expected-round-1.diff" \
   && grep -Fq 'early.sh' "$JOURNEY_PATCH" \
   && grep -Fq 'late.sh' "$JOURNEY_PATCH"; then
    ok
else
    bad "public review did not inspect the exact base-to-second-checkpoint bytes"
fi

JOURNEY_FIRST_RECEIPT_REL=$(json_value "$JOURNEY_RECORD" final_receipt.path)
JOURNEY_FIRST_RECEIPT="$(git_dir_of "$JOURNEY")/$JOURNEY_FIRST_RECEIPT_REL"
JOURNEY_FIRST_OUTPUT_REL=$(json_value "$JOURNEY_RECORD" final_receipt.output_path)
JOURNEY_FIRST_OUTPUT="$(git_dir_of "$JOURNEY")/$JOURNEY_FIRST_OUTPUT_REL"
if [ -f "$JOURNEY_FIRST_RECEIPT" ] \
   && [ -f "$JOURNEY_FIRST_OUTPUT" ] \
   && [ "$(file_sha256 "$JOURNEY_FIRST_RECEIPT")" = "$(json_value "$JOURNEY_RECORD" final_receipt.sha256)" ] \
   && [ "$(file_sha256 "$JOURNEY_FIRST_OUTPUT")" = "$(json_value "$JOURNEY_RECORD" final_receipt.output_sha256)" ] \
   && [ "$(json_value "$JOURNEY_FIRST_RECEIPT" base_commit)" = "$JOURNEY_BASE" ] \
   && [ "$(json_value "$JOURNEY_FIRST_RECEIPT" candidate_head)" = "$JOURNEY_TWO" ] \
   && [ "$(json_value "$JOURNEY_FIRST_RECEIPT" patch_sha256)" = "$(file_sha256 "$JOURNEY_PATCH")" ] \
   && [ "$(json_value "$JOURNEY_FIRST_RECEIPT" consensus)" = "CONSENSUS: APPROVED" ]; then
    ok
else
    bad "public review state did not bind the retained receipt and output bytes"
fi

# Another phase cannot begin before closure, even when the current candidate
# already has approval.
expect_fail "next phase began before public journey closure" 3 ACTIVE_PHASE \
    "$JOURNEY" begin --plan public-journey --shard p6

# A real checkpoint after approval is the repair path: it retains the old
# historical receipt but removes it from current authorization. Close must
# reject that stale approval until the same reviewer thread checks the repair.
printf 'review repair content\n' >>"$JOURNEY/early.sh"
git -C "$JOURNEY" add early.sh
expect_ok "public journey repair checkpoint failed" "$JOURNEY" checkpoint \
    --phase-id "$JOURNEY_PHASE" --message "review repair" --path early.sh
JOURNEY_REPAIR=$(git -C "$JOURNEY" rev-parse HEAD)
if git -C "$JOURNEY" merge-base --is-ancestor "$JOURNEY_TWO" "$JOURNEY_REPAIR" \
   && [ "$(json_value "$JOURNEY_RECORD" latest_review_attempt)" = null ] \
   && [ "$(json_value "$JOURNEY_RECORD" final_receipt)" = null ] \
   && [ -f "$JOURNEY_FIRST_RECEIPT" ]; then
    ok
else
    bad "repair checkpoint did not invalidate current approval while retaining history"
fi
expect_fail "stale approval closed the repaired public journey" \
    3 PHASE_NOT_APPROVED "$JOURNEY" close --phase-id "$JOURNEY_PHASE"

printf 'Applied the requested repair and revalidated the cumulative phase.\n' \
    >"$JOURNEY_REVIEW/author-response.md"
FAKE_CODEX_ARGS="$PUBLIC_ARGS" PATH="$PUBLIC_BIN:$PATH" \
    "$PEER" resume --phase-id "$JOURNEY_PHASE" \
    --diff-file "$JOURNEY_PATCH" --scope "public cumulative journey" \
    --effort high --thread "$JOURNEY_THREAD" \
    --message-file "$JOURNEY_REVIEW/author-response.md" \
    --output "$JOURNEY_REVIEW/round-2.txt" --repo "$JOURNEY" --reviewer codex \
    >"$JOURNEY_REVIEW/resume.out" 2>"$JOURNEY_REVIEW/resume.err"
JOURNEY_RESUME_RC=$?
git -C "$JOURNEY" -c diff.external= -c diff.trustExitCode=false diff \
    --binary --full-index --no-ext-diff --no-textconv --no-color --no-renames \
    --diff-algorithm=myers --no-indent-heuristic --unified=3 \
    --src-prefix=a/ --dst-prefix=b/ "$JOURNEY_BASE" "$JOURNEY_REPAIR" -- \
    >"$JOURNEY_REVIEW/expected-round-2.diff"
if [ "$JOURNEY_RESUME_RC" -eq 0 ] \
   && cmp -s "$JOURNEY_PATCH" "$JOURNEY_REVIEW/expected-round-2.diff" \
   && grep -Fq 'review repair content' "$JOURNEY_PATCH" \
   && grep -Fq "exec resume $JOURNEY_THREAD" "$PUBLIC_ARGS" \
   && [ "$(json_value "$JOURNEY_RECORD" latest_review_attempt.thread)" = "$JOURNEY_THREAD" ]; then
    ok
else
    bad "same-thread public re-review did not cover the repaired cumulative bytes"
fi

FAKE_CODEX_ARGS="$PUBLIC_ARGS" PATH="$PUBLIC_BIN:$PATH" \
    "$PEER" verify --phase-id "$JOURNEY_PHASE" --thread "$JOURNEY_THREAD" \
    --repo "$JOURNEY" --reviewer codex \
    >"$JOURNEY_REVIEW/verify.out" 2>"$JOURNEY_REVIEW/verify.err"
if [ $? -eq 0 ] && grep -Fq 'CONSENSUS: APPROVED' "$JOURNEY_REVIEW/verify.out"; then
    ok
else
    bad "public peer verification rejected the repaired approved snapshot"
fi
expect_ok "approved public journey did not close" "$JOURNEY" close \
    --phase-id "$JOURNEY_PHASE"
JOURNEY_FINAL_RECEIPT_REL=$(json_value "$JOURNEY_RECORD" closure.receipt.path)
JOURNEY_FINAL_RECEIPT="$(git_dir_of "$JOURNEY")/$JOURNEY_FINAL_RECEIPT_REL"
if [ "$(json_value "$JOURNEY_RECORD" status)" = closed ] \
   && [ "$(json_value "$JOURNEY_RECORD" closure.reviewed.commit)" = "$JOURNEY_REPAIR" ] \
   && [ "$(json_value "$JOURNEY_RECORD" closure.base.commit)" = "$JOURNEY_BASE" ] \
   && [ "$(json_value "$JOURNEY_RECORD" closure.result)" = approved ] \
   && [ "$JOURNEY_FINAL_RECEIPT" != "$JOURNEY_FIRST_RECEIPT" ] \
   && [ "$(file_sha256 "$JOURNEY_FINAL_RECEIPT")" = "$(json_value "$JOURNEY_RECORD" closure.receipt.sha256)" ]; then
    ok
else
    bad "public close did not retain the final reviewed commit and receipt bytes"
fi
expect_ok "retained public closure did not assert" "$JOURNEY" assert-closed \
    --phase-id "$JOURNEY_PHASE" --plan public-journey --shard p5

fi

# A closed phase stays provable after an ordinary commit moves HEAD, and the next
# phase begins from that commit.
printf 'later bookkeeping implementation\n' >"$JOURNEY/bookkeeping.py"
git -C "$JOURNEY" add bookkeeping.py
fixture_commit "$JOURNEY" "later ordinary bookkeeping"
JOURNEY_BOOKKEEPING=$(git -C "$JOURNEY" rev-parse HEAD)
expect_ok "retained closure failed after later ordinary bookkeeping" \
    "$JOURNEY" assert-closed --phase-id "$JOURNEY_PHASE" \
    --plan public-journey --shard p5
expect_ok "next phase could not begin after retained closure" "$JOURNEY" begin \
    --plan public-journey --shard p6
NEXT_PHASE=$(phase_id_from_last)
expect_ok "prior closure became unqueryable after next phase begin" "$JOURNEY" \
    assert-closed --phase-id "$JOURNEY_PHASE" --plan public-journey --shard p5
if [ "$(json_value "$(record_of "$JOURNEY" "$NEXT_PHASE")" base.commit)" \
     = "$JOURNEY_BOOKKEEPING" ]; then
    ok
else
    bad "next phase did not begin from the later bookkeeping HEAD"
fi

printf 'public journey evidence: base=%s checkpoint1=%s checkpoint2=%s reviewed=%s bookkeeping=%s patch-sha256=%s thread=%s\n' \
    "$JOURNEY_BASE" "$JOURNEY_ONE" "$JOURNEY_TWO" "$JOURNEY_REPAIR" \
    "$JOURNEY_BOOKKEEPING" "$(file_sha256 "$JOURNEY_PATCH")" "$JOURNEY_THREAD"
printf 'phase-review fixtures: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
