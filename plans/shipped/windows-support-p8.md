# windows-support-p8 — README and the acceptance run

Phase p8 delivers instructions a Windows user can follow, proved by following
them.

## Current state
Current: README and acceptance run done; the skill links are back as they were
Next: none
Blockers: none; the operator skipped the Mac check, so that criterion is waived and macOS is untested
Validation: 12 suites pass in the Unix check and in the Windows check with the final code; the Windows run names the cases it leaves out

## Changes for this PC (operator, 2026-12-29)
- `~/.claude/skills` is one link to `abe-skills/skills`. With the operator's yes at the time, it is set aside, a real folder takes its place with links to the operator's other skills, the installer runs, and the old link is put back afterwards. Nothing in `abe-skills` changes.
- The README says that the Codex reviewer is not yet supported on Windows.

## Locked decisions
- The README claims for Windows only what this run or an earlier phase showed.
- Its requirements for Windows: Git for Windows, Python 3.9 or later under any of its usual names, Claude Code; the command line version for background sessions; no WSL.
- Orca is named as not available on Windows.

## Entry conditions
- P2 to P7 are committed on the plan's branch.
- Operator: agree to the change of the skill links on this PC. The links named `plan`, `commit`, `auto-review` and `tdd` that exist lead to another checkout now; for this run they are removed and the installer links this clone instead, so every Claude session on this PC uses the new version meanwhile. Their old targets are written down first. Afterwards the operator chooses between putting the old links back and keeping the links to this clone.
- Before the links change, this plan's progress is committed. The coordinator started with the older skills, so after the change it stops, and a new session resumes this phase with `/plan windows-support`.
- Operator: decide, once every check below has passed, whether `windows-support` is merged into `main` and pushed. The clone has no landing branch, so shipping the plan there only moves its files and brings nothing to `main`.
- Operator: run the macOS check on the Mac. It needs the branch there, so the operator says whether to push `windows-support` or to carry it over as a Git bundle.
- Operator: be at the Windows machine for the interactive session. The run spends the usage of two small plans.

## Work
- Scope trace: DIRECT — the operator's users are told today that it will not work on Windows
- `README.md` — requirements, installation in Git Bash, updating and uninstalling, the desktop app without a `claude` command, `plan-worktree.root` on Windows, and where Windows differs in "Following a plan", "Orca" and "Working on the skills"
- Acceptance run on the Windows machine, following only the README:
  1. Install from this clone, after the old links are gone.
  2. In an interactive Claude session, the desktop app if it is installed on this PC and a terminal otherwise, in a new scratch repository, create and approve a small plan with worktrees on.
  3. The plan runs in its background session, with its review, and is shipped and cleaned up.
  4. In a second scratch repository with worktrees off, run a one-phase plan, and make one `/commit` of a file with CRLF endings beside an uncommitted file of the user's.

- Merge, after the acceptance run and all checks: with the operator's yes, merge `windows-support` into `main` in the clone at `/plan ship`, after the plan files are archived, and push only if the yes covers it. `main` may have moved: bring it into `windows-support` first and repeat the checks its changes affect. When skill links lead to this clone, move `main` forward with `git fetch . windows-support:main` instead of switching to it, because the old `main` would take Windows support out of the running skills. If the operator postpones it, the final report says that Windows support is only on the branch `windows-support`.

## Decisions & findings
- `README.md` says "macOS or Linux, with `bash`" and "as `python3` on your PATH". A session that reads this tells its user that Windows does not work.

Acceptance run, 2026-12-29, Claude Code 2.1.358. The operator asked the executing session to do it, so that session drove real `claude` sessions and gave the approvals itself. A person at the keyboard, and the desktop app, were not tried.
1. Install: `./install.sh` linked the four skills after the old link was set aside; `--uninstall` removed them, and the old link was restored.
2. Worktrees on: `/plan add-mean` was planned, audited and approved in a conversation with `claude -p`, and the one-time question answered with yes. The repository was P1's trusted one, not a new one, because only the operator can accept a trust prompt.
3. Its background session wrote the code test-first, had it reviewed by separate Claude agents, committed, and read `waiting` with the ship question. That was answered in `claude attach`. The plan landed on `main`, its file is in `plans/shipped`, and worktree, branch, record, session entry and log were gone within about a minute.
4. Worktrees off: `/plan add-largest` ran, was reviewed, committed and archived. `/commit` of a CRLF file committed that file alone, stored with LF; the operator's uncommitted `README.md` beside it was unchanged and named as left alone.
5. A session with only the README answered that the skills install on Windows without WSL, and named the requirements.

Found in the run and repaired:
- With `MSYS_NO_PATHCONV` set, as Docker users do, Git and Python did not find the `/c/...` paths from the scripts. The scripts now ignore it, and `plan-worktree.setup` still gets it.
- On Windows the file Claude Code names as a worker's transcript stays empty, and `transcript-order.py` printed nothing and exited 0. It now finds the real transcript, and refuses one without any action.
- `run-tests.sh` did not name what a passing suite had left out.

## Failure modes to anticipate
- A fault found here belongs to the phase that owns the script. Repair it there with its suite, and repeat the step that failed.
- Permission prompts in the background session: `/plan` has to show it as `waiting`.

## Test scope
- Seams: none
- Covered: `tests/test_skill_paths.sh` — documented helper commands run; `tests/test_install.sh` — the installer's outcomes
- Extend: none
- New: none
- Retire: none
- Runner: none for the README, which holds no testable logic; the run itself is the check

## Done criteria
- All four steps of the run are recorded in this shard with what was seen: the plan's commits on the main branch, its files in `plans/shipped`, no worktree or session left, the user's own file untouched and not reported as committed.
- `./run-tests.sh` passes on the operator's Mac, in the Unix check and in the Windows check with the files of the final commit (same tree ID, apart from plan text written afterwards), with the cases left out on Windows named. A fault that only the Mac shows is repaired in the phase that owns the file, and all three are repeated.
- A new Claude session on the Windows machine, asked with only the repository's README whether the skills can be installed there, says that they can and names the requirements.
- The operator's choice about the four links is carried out. Putting the old links back includes removing a link that did not exist before. If the links stay, the clone stays on `windows-support` until that is merged. The scratch folder is removed.
- The operator's decision about merging and pushing is recorded.
