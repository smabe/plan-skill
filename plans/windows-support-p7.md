# windows-support-p7 — Background sessions on Windows

Phase p7 delivers `create`, `status`, `resume` and `remove` with a real
background session on Windows.

## Current state
Current: done, except that `session-repo` stays until P8, because the operator has a session open in it
Next: P8
Blockers: none
Validation: 12 suites pass in both checks. Live, with Claude Code 2.1.358: `create` and `resume` said launched, `status` running, a second `resume` was refused, after `claude stop` it read stopped; a removal asked for from inside the session was scheduled and took worktree, branch, record, session entry, process and temporary copy away, and left a junction's target alone

## Locked decisions
- A plan has one session. When the script cannot tell whether one is there, or is being started, it starts none.
- `launched` means what it means on macOS: seen working for 15 seconds, or waiting for a person.
- The scheduled removal outlives the session that asked for it, runs in Git for Windows' own bash by full path, and leaves no process behind.
- A worktree with uncommitted or unlanded work is never removed. Files that Windows keeps in use are reported as left, as on macOS.
- Removing a worktree never deletes files outside it. If P1 question 9 shows that Git follows a junction there, the helper unlinks junctions inside the worktree before it removes it, or refuses and names them; the printed removal does the same.
- On macOS and Linux the cleanup keeps running from memory; the temporary copy is for Windows only.
- `os.kill(pid, 0)` is never called on Windows.
- When no `claude` command is on PATH, as with only the desktop app, the commands are printed, and on Windows the reason says that background sessions need the Claude Code command line.

## Entry conditions
- P6's path spelling, and its form of the `/plan <slug>` prompt.
- The session runs in a terminal of the operator's desktop, as in P1. If P1 found that a check of survival works only from a separate Git Bash window, the operator starts it there, and this phase stops for that.
- `%USERPROFILE%\plan-skill-windows-test\session-repo` from P1 is there and the operator has accepted its trust prompt.
- P1 questions 1, 3 to 6 and 9. Unresolved until then: how the cleanup process is started, and how long to wait for a folder in use. The process flags and waiting time are the worker's choice from P1's answers, not a change of this plan. If no background session or no cleanup process can survive on Windows, stop and ask the operator whether Windows should print the commands instead.

## Work
- Scope trace: DIRECT — background sessions were chosen for Windows
- `skills/plan/scripts/plan-worktree.sh` — session rows and JSON values without `\r`, read as UTF-8; `being_started` asks bash's own process list on Windows; the launch prompt; the cleanup from a temporary copy of the script, since its text is longer than a Windows command line may be, with the copy deleted at the end; a bounded wait for a folder still in use; junctions inside a worktree, as question 9 decides, also where a failed create removes the worktree it made
- `skills/plan/SKILL.md` — that Orca is not available on Windows
- `skills/plan/references/CREATE.md` — the one-time worktree question says on Windows without a `claude` command what that means: each plan is started by hand until the command line is installed
- `tests/test_plan_worktree.sh` — run its session cases on Windows; its Python stand-ins start Git Bash by full path

## Decisions & findings
- With `\r` on the last field, `blocked` and `failed` match nothing: a waiting session reads idle, and one to be restarted reads stopped, which would let `resume` start a second one beside it.
- `$$` in Git Bash is not a Windows process number, so native Python cannot test it.
- The script is over 63,000 bytes; Windows allows 32,767 characters on a command line. `bash` without a path can start WSL's.
- What the cleanup copies has to be the script as it was when the removal was asked for: the worktree that holds it may be the one removed.

- P1 question 9: Git 2.53.0 empties the target of an ignored junction in a worktree it removes, without `--force` too, and exits 0. So the helper unlinks junctions before any removal, and the printed removal does the same.
- P1 question 5: `CREATE_BREAKAWAY_FROM_JOB` is refused inside a session. `CREATE_NO_WINDOW` with `CREATE_NEW_PROCESS_GROUP` outlives the shell; WMI's `Win32_Process.Create` leaves the job altogether and is the fallback if `claude stop` ends the first.
- Live: `CREATE_NO_WINDOW` with `CREATE_NEW_PROCESS_GROUP` outlives `claude stop` of the session that asked, so the WMI fallback is not needed.
- Live: `//plan demo` arrives in the real session as `/plan demo`.
- Live: a session that ends its turn within seconds is reported as undelivered, since it was not seen working, and one that asks for its removal while `resume` still watches the launch is refused. Both start and remove nothing.
- A removal unlinks junctions only after its own checks pass, and Git is called only when that succeeded: Git's own check follows `status.showUntrackedFiles` and can miss files that ours sees.

## Failure modes to anticipate
- The Python launcher can lie in the worktree being removed: the cleanup calls Python only before the removal.
- The caller's own session has the worktree as its current folder, which blocks the removal on Windows until that session ends.
- The machine sleeps or restarts before the cleanup ran: `status` already reports an unfinished one.
- The temporary copy stays behind after a cleanup that is cut short.

## Test scope
- Seams: outcome lines and exit status with a stand-in `claude`; processes and folders afterwards
- Covered: `tests/test_plan_worktree.sh` — launch sampling, every status word, resume refusals, cleanup and its failures on macOS and Linux
- Extend: `tests/test_plan_worktree.sh` — the same on Windows, with a stand-in that is a native program and writes CRLF; a folder held open during removal
- New: a worktree with an ignored junction is removed, or refused, without losing a file in the junction's target, on Windows; the cleanup outlives the process that scheduled it, on Windows
- Retire: none
- Runner: `bash tests/test_plan_worktree.sh`, in P1's Unix check and in its Windows check

## Done criteria
- On Windows, in `session-repo` with a harmless prompt: `create` reports `launched`; `status` reads `running` or `idle` as the session does; a second `resume` is refused while it is there; after `claude stop`, `status` reads `stopped` and `resume` starts one.
- `remove`, asked for from inside that session, is `scheduled`, and afterwards the worktree, its branch, its record, the session entry, the process and the temporary copy are gone. `session-repo` is removed at the end of this phase.
- The suite passes in both checks, with cases that need chmod or Orca named as left out on Windows.
