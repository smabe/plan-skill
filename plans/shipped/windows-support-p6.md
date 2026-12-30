# windows-support-p6 — Worktrees and landing on Windows

Phase p6 delivers `land.sh`, and the parts of `plan-worktree.sh` that need no
running session: settings, find, the printed commands, and what create and
remove check and make.

## Current state
Current: done
Next: P7
Blockers: none
Validation: land and worktree suites pass in both checks

## Locked decisions
- Inside `plan-worktree.sh` a path has one spelling, the one Git prints. On Windows that is `C:/…`; elsewhere nothing changes. The recorded path keeps that spelling, so `find` matches Git's list.
- `plan-worktree.root` takes `C:/…`, `C:\…` and `~/…` on Windows.
- On Windows the launcher `orca` is refused with a message that names the two that work, for create, resume and remove (operator's exclusion). Nothing is started or removed.
- The printed commands are for Git Bash, and on Windows the line says so. Pasted there, they start a session with `/plan <slug>` exactly.
- `land.sh` changes the main checkout only through the fast-forward it uses now, on every platform.

## Entry conditions
- P2's launcher is in both scripts.
- P1 question 2: how `/plan <slug>` has to be written in Git Bash so that it arrives unchanged.

## Work
- Scope trace: DIRECT — worktrees on Windows
- `skills/plan/scripts/plan-worktree.sh` — one path spelling for the main checkout, new worktrees, the caller's folder and given paths; the settings above; the refusal of Orca; printed commands
- `skills/commit/scripts/land.sh` — output of its Python part without `\r`; anything else only for a fault the Windows run shows
- `tests/test_land.sh` — run on Windows
- `tests/test_plan_worktree.sh` — run its cases for this phase on Windows, through the `print` launcher and the stand-in `claude`

## Decisions & findings
- `pwd -P` gives `/c/…` and Git's list `C:/…`, so today `remove` would refuse every worktree and `create` would not notice an existing one.
- The lock in `land.sh` stores and tests process numbers of the same bash world, which is consistent on Windows.
- Git Bash turns `/plan demo` into a path under its own folder when it starts a native program; `//plan demo` was converted back correctly by the same function in a test outside Windows. `MSYS_NO_PATHCONV` is not used around a session, which could inherit it and then lose the conversions the helpers need.
- Git replaces files one by one, so a file held open, or a running program, stopped a landing halfway. `land.sh` now asks Windows about each incoming file first and names the one in use.
- The worktree suite was adapted for P6 and P7 together and is committed with P7.

## Failure modes to anticipate
- A drive root: `real_path` climbs until a folder exists and must stop at `C:/`.
- The case of a path typed by hand differs from Git's list.
- A file open in the main checkout stops the fast-forward; `land.sh` must report that and leave the checkout as it was.

## Test scope
- Seams: outcome word, detail lines and exit status of both scripts; the repository's config, branches and worktrees afterwards
- Covered: `tests/test_land.sh` — all outcomes, the lock and its stale owner; `tests/test_plan_worktree.sh` — find, create, remove, printed commands and settings on macOS and Linux
- Extend: `tests/test_plan_worktree.sh` — a `C:/…` root, a path given as `/c/…` and as `C:\…`, the printed command run as printed with a native stand-in, Orca refused on Windows
- New: `land.sh` with a file held open in the main checkout on Windows
- Retire: none
- Runner: the two suites, in P1's Unix check and in its Windows check

## Done criteria
- On Windows, with `print` as the launcher and a folder with a space: the printed create command, run as printed, makes the worktree and hands `/plan <slug>` to a stand-in; `find` then reports it; a commit there lands on the main checkout's branch through `land.sh`.
- On Windows with `orca` set, create, resume and remove refuse and change nothing.
- `tests/test_land.sh` passes in both checks, and `tests/test_plan_worktree.sh` in the Unix check; on Windows its cases for sessions are named as waiting for P7.
