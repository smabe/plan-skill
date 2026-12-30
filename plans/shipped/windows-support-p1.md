# windows-support-p1 — Test setup and platform answers

Phase p1 delivers the two checks every later phase runs, one in Git Bash and one
on Unix, and the observed answers P5 and P7 are blocked on. It changes no shipped
file.

## Current state
Current: done; question 7 skipped with Codex
Next: none
Blockers: none
Validation: both checks return output and exit status; Unix baseline 11 suites, 0 failed

## Locked decisions
- The plan is executed by a Claude Code session on the operator's own Windows PC, in a clone of this repository there (operator, 2026-12-29). The skills that session runs are an older version, already installed there; it changes them only in P8.
- No GitHub test workflow (operator, 2026-12-29).
- Every phase is committed on the branch `windows-support` of that clone. Nothing goes to `main` before the plan ships, and nothing is pushed unless the operator says so.
- A check always runs the files being checked, uncommitted ones included, because a phase is validated before its commit.
- **Windows check** (used by every later phase): the suite runs in Git for Windows' own bash, by full path, from the clone. `bash` alone can be WSL's on this machine, which would test the wrong system.
- **Unix check** (used by every later phase): the suite runs in WSL on this PC, on a copy of the working tree inside WSL's own file system, with new files that Git does not ignore, without the clone's `.git` being touched. WSL serves only this check. The skills never use it, and nothing a user needs may depend on it.
- The Unix check stands in for macOS until P8, where the suites run on the operator's Mac. bash 3.2 and the BSD tools are only there, so shell code keeps to what the scripts use already.
- Scratch work stays in `%USERPROFILE%\plan-skill-windows-test`, except for one temporary folder on a second drive that P3's test makes and removes. The operator's skill links, settings and other repositories are not changed by P1 to P7, except that Claude Code records its trust in the scratch repositories and that sessions ran in them.

## Entry conditions
- The clone holds the commit with this approved plan, and was made with `git clone -c core.autocrlf=input`: with CRLF files the Unix check fails for a reason that is no fault of the code, and `.gitattributes` comes only in P2. Checked by `git ls-files --eol`, which must show no `w/crlf`. A clone made otherwise is made again.
- The installed skills are recent enough. Find the checkout that `%USERPROFILE%\.claude\skills\plan` leads to and record its commit and which of `plan`, `commit`, `auto-review` and `tdd` are linked. Its history must contain `ce1e968` (2026-11-21), which has the test budget these shards use, and all four skills must be linked. The last version there with all four is `753412f`. When the version is older or a skill is missing, stop before any other work: the operator fetches in that checkout and checks out `753412f` there, not its newest commit, which no longer has these skills, and adds a missing link; and a new session starts P1. An older `/plan` can take the open questions of P5 and P7 for a reason to rewrite this plan.
- Until P2 is committed, a `phase-review.py` that is missing or stops on `fcntl` means that there is no checkpoint state; no phase of this plan uses checkpoints.
- The command that runs Python 3.9 or later in Git Bash is recorded. Where an instruction of the installed skills says `python3` and that name is only a placeholder here, use the recorded one.
- Reviews use the same-family fallback of `/auto-review` while Codex is not installed. The review is not skipped.
- The session was started in a terminal of the operator's desktop, Remote Desktop included, not over SSH: processes started through Windows' SSH server are closed with the connection, which would falsify questions 3 and 5.
- `git`, `jq`, Python 3.9 or later and a logged-in `claude` answer in Git Bash.
- WSL has a Linux distribution with `git`, `jq` and `python3`. If not, the operator decides whether to install one; without it each phase stops for a Unix check on the Mac.
- Codex CLI, installed and logged in, for question 7 and P5. Until then those stay open and block only P5.
- `git config --local --get landing.branch` prints nothing in the clone. If the installed `/plan` asks whether plans should run in worktrees, the answer for this clone is no, because worktrees on Windows are what this plan has yet to build.

## Work
- Scope trace: PREREQUISITE — P2 to P8 cannot prove a result without it
- `plans/windows-support.md` — record the two commands and each answer; copy an answer into the shard it decides
- Branch: make `windows-support` from the commit that holds this plan.
- Session repository: before question 3, make `%USERPROFILE%\plan-skill-windows-test\session-repo` with one commit, then stop for the operator to run `claude` in it once and accept the trust prompt, because a background session is refused in a repository that is not trusted. It stays until P7 is done.

Questions, each answered by an observation and its command:
1. Do `claude --version` and `claude auth status` work from Git Bash, and is `claude` a native program or a script?
2. Does an argument `/plan demo` reach a native program changed, and does `//plan demo` arrive as `/plan demo`? Use a small program that prints its arguments, not a session.
3. Does `claude --bg` start a harmless prompt in `session-repo` from Git Bash, and does the session outlive the shell that started it?
4. How does `claude agents --json --all` spell `cwd`, and do `pid`, `status`, `state`, `id` and `startedAt` have the meaning `claude_rows` in `skills/plan/scripts/plan-worktree.sh` relies on? Do `claude stop` and `claude rm` work?
5. Which way of starting a process lets it outlive both the shell and a Claude session that started it, for the delayed cleanup? Try creation flags `DETACHED_PROCESS` or `CREATE_NO_WINDOW` with `CREATE_NEW_PROCESS_GROUP`, with and without `CREATE_BREAKAWAY_FROM_JOB`.
6. After `claude stop`, how long does the worktree folder stay in use, and does `git worktree remove` then succeed?
7. Is `codex` a native program or a script, does it keep a prompt with line breaks whole, and can `codex exec --sandbox read-only` read a file in the user's temporary folder named as `C:/…`?
8. Which suites of `./run-tests.sh` pass already in the Windows check, and do all pass in the Unix check?
9. Does `git worktree remove`, with and without `--force`, delete files outside the worktree through a junction inside it that Git ignores? Use a scratch worktree with a junction to a scratch folder. Claude Code had to repair this fault in its own worktree removal.

## Decisions & findings
Observed 2026-12-29: Windows build 26300, Git 2.53.0 (`MSYSTEM=MINGW64`), jq 1.8.1, Claude Code 2.1.268. `python3` is a working Store Python 3.13, `python` 3.12, `py -3` 3.13.
1. `claude` is a native program; `--version` and `auth status` work from Git Bash.
2. `/plan demo` reaches a native program as `C:/Program Files/Git/plan demo`; `//plan demo` arrives as `/plan demo`.
3. Yes, once the repository is trusted and the command line is logged in; the session outlives the shell that started it.
4. `claude_rows` reads real sessions correctly: running, idle, waiting and stopped were each reported as the session was. `claude stop` works, and the entry is gone after a removal.
5. A process started by native Python outlives its shell plainly, with `DETACHED_PROCESS` and with `CREATE_NO_WINDOW`, the last two with `CREATE_NEW_PROCESS_GROUP`. `CREATE_BREAKAWAY_FROM_JOB` is refused (access denied): the session runs in a job. A process started through WMI (`Win32_Process.Create`, hidden window) is outside that job and survives too. Survival of `claude stop` is still to be tested.
6. Short: a removal with a delay of 3 or 5 seconds took the folder away at its first try, within about 7 seconds in all.
7. Skipped with Codex.
8. Unix: all 11 suites pass. Windows: 8 of the 11 fail before any change; each later phase records its own suites.
9. **Yes, it deletes them.** `git worktree remove`, with and without `--force`, emptied the target of an ignored junction inside the worktree and exited 0. P7 has to unlink junctions first.

## Failure modes to anticipate
- When 3 or 5 fails from inside this session, repeat it once from a Git Bash window with the operator before concluding: a program started by a Claude session may be ended with it.
- A scratch session spends the operator's usage: use a one-line prompt and stop each session at the end. Never stop a session the probes did not start.

## Test scope
- Seams: none
- Covered: none
- Extend: none
- New: none
- Retire: none
- Runner: none; this phase only observes, and changes no testable logic

## Done criteria
- The two commands are recorded in the master. Each returns a suite's output and exit status, and each is shown to see an uncommitted edit and a new file, with branch, index and status unchanged afterwards. The Windows check prints a `uname -s` that is not Linux's.
- Questions 1 to 6, 8 and 9 have a recorded observation. Question 7 has one, or is recorded as waiting for Codex and blocking P5. A suite that fails in the Unix check before any change is reported to the operator.
- `plans/windows-support-p5.md` and `plans/windows-support-p7.md` name the mechanism each answer selects. An answer that rules out their approved result (no background session survives, or Codex cannot read the diff) stops that phase for the operator.
- No session or process of the probes is left, and no scratch repository except `session-repo`, which is trusted and clean.
