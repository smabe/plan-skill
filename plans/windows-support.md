# Native Windows support

## Status & cold-start
**Approval: APPROVED 2026-12-29**
**Authored at: 4bb18775671300e3a554f5b169fc6a47f5236272**
Current: P1 to P6 done, except P1 questions 3, 4 and 6; P7 written, its live check open
Read: `plans/windows-support-p7.md`
Next: the operator accepts the trust prompt in `session-repo`, then P7's live check
Blockers: that trust prompt
Validation: 12 suites pass in the Unix check and in the Windows check
Audit: cycles 1 and 2 closed clean, each in round 3; A1 to A16 closed.
Approval provenance: asked to approve the plan, the operator answered that they would run it on their own Windows PC and asked for it to be committed and pushed, and then chose to push `main`. The changes that followed from running it there were made and audited after that answer.

## Execution decisions (operator, 2026-12-29)
- Run every phase from the text of these files. The installed skills are too old and are not updated; `abe-skills` and the global configuration are not touched. P1's entry condition about installed skills is waived.
- Ubuntu was installed in WSL for the Unix check only.
- Codex is skipped. P5 keeps only the fallback: on Windows without Codex `peer-review.sh start` fails as unavailable. Its path and jq work and the real Codex review are deferred.
- On this PC `~/.claude/skills` is one link to `abe-skills/skills`, not a link for each skill; P8 has to set that link aside.

## Check commands
Run from Git Bash. The scripts are in `%USERPROFILE%\plan-skill-windows-test\bin`, outside the repository.
- **Windows check:** `bash win-check.sh [suite...]` starts `/c/Program Files/Git/bin/bash.exe` on each suite in the clone, or on `run-tests.sh`.
- **Unix check:** `bash unix-check.sh [suite...]` pipes `git ls-files -co --exclude-standard` as a tar into Ubuntu, where a user without root rights unpacks it in its own home, makes a fresh repository of it and runs the suites.
- Both were shown to see an uncommitted edit and a new file, and to leave branch, index and status unchanged.

## Goal
Somebody on Windows with Git for Windows, Python 3.9 or later and Claude Code
installs these skills without WSL and uses `/plan`, `/commit`, `/auto-review`
and `tdd` there, worktrees and the Codex reviewer included. macOS and Linux
behave as before.

## Scope contract
- **Requested outcome:** a Windows version of the skills that runs without the user installing WSL (operator, 2026-12-29).
- **Named semantic boundary:** the four shipped skills, their scripts, the installer, the instructions that call the scripts, and the README.
- **Explicit inclusions:** the basic workflow, worktrees, background sessions, checkpoint phases, and the Codex reviewer (operator's choice of "Everything except Orca", 2026-12-29).
- **Explicit exclusions:** Orca on Windows; any test workflow on GitHub (operator, 2026-12-29).
- **Intent class:** bounded outcome

## Non-goals
- Running the skills' commands in PowerShell. Git for Windows is required, because six of the programs are written in bash.
- Windows versions of hooks a user adds, such as a commit gate. None ships here.
- `CLAUDE_CONFIG_DIR`, which the README already calls unsupported.

## Phase map
**Phase p1 — both checks run and the open platform questions are answered**
- Enters when: start here, in a session on the operator's Windows PC
- Done signal: `plans/windows-support-p1.md`, Done criteria
- If it fails: stop; no later phase can prove its Windows results without them
- Shard: `plans/windows-support-p1.md`

**Phase p2 — the skills install on Windows and every helper starts**
- Enters when: P1 has recorded both checks
- Done signal: `plans/windows-support-p2.md`, Done criteria
- If it fails: repair before P3; every later phase uses the Python launcher
- Shard: `plans/windows-support-p2.md`

**Phase p3 — commit ownership and transcript evidence are right on Windows**
- Enters when: P2 is committed
- Done signal: `plans/windows-support-p3.md`, Done criteria
- If it fails: repair; P4 to P7 do not depend on it
- Shard: `plans/windows-support-p3.md`

**Phase p4 — checkpoint phases work on Windows**
- Enters when: P2 is committed
- Done signal: `plans/windows-support-p4.md`, Done criteria
- If it fails: stop and report which guarantee cannot be kept
- Shard: `plans/windows-support-p4.md`

**Phase p5 — the peer reviewer works on Windows**
- Enters when: P4 is committed and P1 answered its Codex questions
- Done signal: `plans/windows-support-p5.md`, Done criteria
- If it fails: stop and ask whether Windows should always use the fallback reviewers
- Shard: `plans/windows-support-p5.md`

**Phase p6 — worktrees can be made, found, landed and handed over on Windows**
- Enters when: P2 is committed
- Done signal: `plans/windows-support-p6.md`, Done criteria
- If it fails: stop; P7 needs its path handling
- Shard: `plans/windows-support-p6.md`

**Phase p7 — a plan's background session starts, is watched and is removed on Windows**
- Enters when: P6 is committed and P1 answered its background-session questions
- Done signal: `plans/windows-support-p7.md`, Done criteria
- If it fails: stop and ask whether Windows should print the commands instead
- Shard: `plans/windows-support-p7.md`

**Phase p8 — the README says so, and a real plan has run on Windows**
- Enters when: P2 to P7 are committed
- Done signal: `plans/windows-support-p8.md`, Done criteria
- If it fails: repair the phase that owns the fault, then repeat the run
- Shard: `plans/windows-support-p8.md`

## Files touched
- `plans/windows-support.md` — P1 to P8 — progress, and P1's findings copied into the shards they decide
- `.gitattributes` — P2 — new
- `install.sh` — P2 — junctions on Windows
- `run-tests.sh` — P2 — suites that run on Windows
- `skills/auto-review/scripts/python.sh` — P2 — new launcher; every later phase uses it
- `skills/auto-review/scripts/phase-review.py` — P2, P4 — starts on Windows; then its Windows mechanisms
- `skills/commit/scripts/session-files.py` — P3 — comparison and drives
- `skills/plan/scripts/transcript-order.py` — P3 — line endings of its output
- `skills/auto-review/scripts/peer-review.sh` — P2, P5 — launcher; then paths and jq
- `skills/commit/scripts/land.sh` — P2, P6 — launcher; then its Windows check
- `skills/plan/scripts/plan-check.sh` — P2 — only for a fault seen on Windows
- `skills/plan/scripts/fixtures/run.sh` — P2 — runs on Windows
- `skills/plan/scripts/plan-worktree.sh` — P2, P6, P7 — launcher; then paths; then sessions
- `skills/commit/SKILL.md` — P2 — commands and the shell rule
- `skills/auto-review/SKILL.md` — P2 — commands and the shell rule
- `skills/plan/SKILL.md` — P2, P7 — shell rule; Orca on Windows
- `skills/plan/references/EXECUTION.md` — P2 — commands
- `skills/plan/references/CHECKPOINTS.md` — P2 — commands
- `skills/plan/references/CREATE.md` — P2, P7 — error text; what the worktree question says on Windows
- `tests/test_install.sh` — P2 — Windows cases
- `tests/test_run_tests.sh` — P2 — runs on Windows
- `tests/test_skill_paths.sh` — P2 — the launcher's command form
- `tests/test_commit_skill.sh` — P2 — the launcher's command form
- `tests/test_python_launcher.sh` — P2, P4 — new; P4 drops one case
- `tests/test_session_files.sh` — P3 — CRLF and drives
- `tests/test_transcript_order.sh` — P3 — encoding
- `tests/test_phase_review.sh` — P4, P5 — runs on Windows
- `skills/auto-review/scripts/selftest.sh` — P5 — runs on Windows
- `tests/test_land.sh` — P6 — runs on Windows
- `tests/test_plan_worktree.sh` — P6, P7 — paths; then sessions
- `README.md` — P8 — requirements, install, limits

## Background findings
Seen on a Windows 11 PC at the operator's work on 2026-12-29, through a probe script
in Git Bash and one session in the Claude desktop app:

- Git for Windows 2.56.1 installed with its defaults opens a shell whose
  `MSYSTEM` is `UCRT64`; `uname -s` still begins with `MINGW64_NT`.
- `core.autocrlf` is `true`. A bash script with CRLF endings, a heredoc in
  `$(…)` included, ran correctly.
- `python3`, `python` and `py` all run Python 3.14; piped output uses cp1252.
- `mklink /J` needs no administrator. Git Bash sees a junction as a link
  (`[ -L ]`, `readlink`, `pwd -P`), and `rm` without `-r` removes it and leaves
  the target's files.
- A skill behind a junction loaded in the desktop app when typed as a slash
  command. Told to use the Bash tool, Claude ran both of its scripts in bash,
  one of them by its path alone and one through `..`.
- Git and Claude Code write `C:/…` and `C:\…`; bash's `pwd -P` writes `/c/…`.
  One transcript held `cwd` in both the `C:\…` and `/c/…` forms, and `file_path`
  only as `C:\…`.
- The transcript recorded the edited file's text with LF although the file
  has, and kept, CRLF.
- No `claude`, `codex` or `jq` command is on PATH there: the desktop app does not
  bring one.
- `plan`, `commit`, `auto-review` and `tdd` are linked there to another checkout,
  so the installer would report a conflict until they are moved.

The plan runs on a second PC of the operator's, looked at on the same day over
SSH: Windows build 26300, Git for Windows with `MSYSTEM` `MINGW64`, Python 3.12,
`claude` as a native program, jq, two drives, no Codex. There `bash` on PATH is
WSL's, and `python3` leads into the Windows apps folder, where it may be only a
placeholder; it was not run. Its `plan`, `commit` and `tdd` lead to another
checkout as well. So the two PCs differ in the shell's name and in Python, and
a result from one is not proof for the other.

The rest of the research, with file and line for each fault, came from source and
documentation. What a worker needs from it is in the shards.

## Done criteria
- P8's acceptance run is recorded: a plan was created, approved, executed in its own worktree by a background session, shipped and cleaned up on the Windows machine without WSL.
- `./run-tests.sh` passes on macOS, and passes in Git Bash on Windows with each case it leaves out there named in its output with the reason.

## Parking lot
- For a file committed with CRLF, whatever `core.autocrlf` is, a multi-line edit reads `mixed` on every platform, because the transcript holds LF. The commit is still right; only the ownership line is wrong. Left alone: ignoring line endings there would hide somebody else's line-ending change.
- `notify-clu.yml` starts clu's refresh on a push, so clu receives the launcher and the changed commands. clu's own tests check that; it is no work here.
