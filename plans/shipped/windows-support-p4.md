# windows-support-p4 — Checkpoint phases on Windows

Phase p4 delivers every `phase-review.py` command on Windows.

## Current state
Current: done
Next: P5
Blockers: none
Validation: review: 4 findings, 3 repaired, 1 recorded below; suite passes in both checks (227 Unix, 217 Windows)

## Locked decisions
- The record format does not change, and records made on macOS and Linux stay byte for byte what they are.
- Kept on Windows: one writer at a time, with a lock the system frees when its holder dies; a reader sees the old record or the new one; Git starts only after its process is recorded; `recover` never takes a live committer for a dead one, and says `ambiguous` when it cannot tell.
- On Windows the recorded process is a parent of Git, and ending a parent does not end its children. So the end of the recorded process has to end Git and its hooks. Where that link could not be set up, a recorded process that ended without recording Git's exit reads `ambiguous`, never `dead`.
- Not kept on Windows, and said in the code: private mode bits (the folder's permissions apply), a rename that survives a power loss, and several readers at once (a second reader waits briefly, then reports busy).
- `os.kill(pid, 0)` is never called on Windows, where signal 0 sends Ctrl+C instead of asking whether the process exists.
- macOS and Linux keep `flock`, `fork` and process groups as they are.

## Entry conditions
- P2 made the script start on Windows and refuse commands that need the lock. This phase replaces that refusal.

## Work
- Scope trace: DIRECT — checkpoint phases were chosen for Windows
- `skills/auto-review/scripts/phase-review.py` — Windows forms of the lock, the atomic write, the held Git child and the process check; stored relative paths always with `/`; Git's text read as UTF-8 there
- `tests/test_phase_review.sh` — run on Windows
- `tests/test_python_launcher.sh` — drop the refusal case on Windows; elsewhere, where neither lock exists once `fcntl` is blocked, it stays

Illustrative mechanisms, open to the worker:

```text
lock           msvcrt.locking, non-blocking, on one byte far past the owner text,
               because a locked byte cannot be read and the owner must be
atomic write   os.replace with a short bounded retry while a reader has the file open;
               no directory handle, which Windows refuses to open
held child     a small Python child in its own process group that waits for one byte
               and then runs git commit; its PID goes in both git_pid and
               git_process_group, which the validator needs equal
link to Git    a job object that only the child holds and that ends its processes
               when it is closed
process check  OpenProcess and GetExitCodeProcess through ctypes
```

## Decisions & findings
- Opening the folder fails on Windows after the replace has happened, so a plain port would report a successful write as failed.
- `os.fspath` on a relative path gives `auto-review\rounds\…`, which the record's own validator refuses.
- With a Python child between, the recorded process is Git's parent. If somebody ends only that child, Git could still land its commit; the second locked rule for Windows is about this.
- The children of a Python from the Microsoft Store leave their parent's job, so Git is started suspended and put into the job before it runs. A program that a hook starts through such a Python still outlives the recorded process; Git, which would make the commit, does not.
- Review: `reconcile --disposition failed` could retire a commit that landed between its reading of HEAD and the process check, on every platform. HEAD is now read again.

## Failure modes to anticipate
- Windows can free a dead process's lock a moment late: the test waits, with a bound.
- The wrapper is killed while Git commits: the child must finish or be seen as live, never be reported dead with a commit still to come.
- A process number can be used again; a live process under it is `ambiguous`, as on macOS.

## Test scope
- Seams: the command line of `phase-review.py`, its records and its exit codes
- Covered: `tests/test_phase_review.sh` — lifecycle, schema, receipts, lock conflicts and crash points on macOS and Linux
- Extend: `tests/test_phase_review.sh` — the same cases on Windows, in this form:
  - atomic-write kill and lock-holder kill: as they are.
  - held child, held failure, post-commit crash and operator reconcile, which kill the wrapper: with plain hooks that only block or fail, instead of `install_phase_hooks`, whose hooks ask for `$PPID`.
  - checkpoint and failing `commit-msg`: likewise with plain hooks.
  - left out and named: hook injection, which only the authorization hook refuses; and the assertions about hook authorization and post-commit notification (`gate-authorized`, post-notify), which test a commit gate this repository does not ship and compare Windows with bash process numbers.
  - named as waiting for P5: the part of the public journey that runs `peer-review.sh` with a stand-in Codex, because its thread id fails on jq's CRLF until P5.
- New: a reader that has the record open does not make a write fail; on Windows a killed wrapper is recovered without a false `dead`; on Windows, ending only the recorded child while `commit-msg` is held
- Retire: `tests/test_python_launcher.sh` — on Windows only, its case that a command needing the lock is refused; the lifecycle cases of `tests/test_phase_review.sh` cover those commands after it
- Runner: `bash tests/test_phase_review.sh`, in P1's Unix check and in its Windows check

## Done criteria
- On Windows: begin, two checkpoints, fallback approval, close and `assert-closed` complete in a scratch repository; a second writer is refused with `LOCK_BUSY`; the lock is free after its holder is killed.
- On Windows: a wrapper killed at each crash point listed under Extend is recovered to the outcome the suite expects on macOS.
- On Windows: with only the recorded child ended while `commit-msg` is held, `recover` says `dead` only if Git is gone, and no commit lands afterwards.
- The suite passes in the Unix check, and in the Windows check with the omissions above named in its output.
