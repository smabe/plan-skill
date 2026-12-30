# windows-support-p2 — Installation and start on Windows

Phase p2 delivers an installer that works in Git Bash, and helpers that start
there under whichever name Python has.

## Current state
Current: done
Next: P3
Blockers: none
Validation: review: 3 findings, all repaired; suites pass in both checks

## Locked decisions
- Git for Windows' bash is the shell on Windows. The skills say that their commands run with the Bash tool, because Claude Code can treat PowerShell as the primary shell there. Observed to be followed in one desktop session.
- One launcher finds Python for both the instructions and the scripts, because a sentence telling the model to substitute a name cannot reach the calls inside the bash scripts.
- On macOS and Linux the launcher runs `python3` with the arguments unchanged and does nothing else, so behaviour and error status there stay as they are.
- On Windows it takes the first of `python3`, `python` and `py -3` that runs and is 3.9 or later, and adds `-X utf8`, because piped output is cp1252 there and `python3 -I` ignores `PYTHONUTF8`. Being on PATH is no proof: Windows can have a placeholder under that name.
- The installer links with junctions on Windows, which need no administrator, keep `git pull` as the update, and keep `<skill-dir>/../auto-review` reachable.
- Uninstalling removes only a link that leads to this checkout and never deletes through it.
- Windows is recognised by the platform, not by `MSYSTEM` or a `MINGW64` prompt: a default install reports `UCRT64`.

## Entry conditions
- P1 recorded the commands of its Windows check and its Unix check.

## Work
- Scope trace: DIRECT — installing and starting on Windows; PREREQUISITE — line endings and tests that can run there
- `.gitattributes` — `* text=auto eol=lf`, so a clone with `core.autocrlf=true` keeps the scripts as they are tested
- `skills/auto-review/scripts/python.sh` — the launcher, committed as executable like the scripts beside it; it says in one line when no usable Python exists, and exits 127
- `install.sh` — junctions on Windows through `cmd`'s `mklink /J` with Windows paths, and the skills folder under `USERPROFILE`, which Claude Code uses, not a changed `HOME`; conflicts, repeat runs and `--uninstall` as on macOS
- `skills/auto-review/scripts/phase-review.py` — load `fcntl` only where it exists, so `status` answers on Windows; until P4 a command that needs the lock is refused there with a named error
- `skills/auto-review/scripts/peer-review.sh` — call Python through the launcher
- `skills/commit/scripts/land.sh` — the same; its error keeps the words `failed: python3`
- `skills/plan/scripts/plan-worktree.sh` — the same, its error included. The scheduled cleanup runs this script from text, where `$0` is not its path, so the launcher's path has to be handed to it
- `skills/commit/SKILL.md` — documented Python commands through the launcher; the shell rule
- `skills/auto-review/SKILL.md` — the same
- `skills/plan/SKILL.md` — the shell rule
- `skills/plan/references/EXECUTION.md` — documented Python commands through the launcher; the same rule for comparing its folder with a recorded path as in CREATE.md
- `skills/plan/references/CHECKPOINTS.md` — the same
- `skills/plan/references/CREATE.md` — the sentence about a `failed` line that names `python3` also says that Windows accepts `python` and `py`; and a session compares its folder with a recorded path in Git's spelling (`git rev-parse --show-toplevel`)
- `skills/plan/scripts/plan-check.sh` — only for a fault its suite shows on Windows
- `skills/plan/scripts/fixtures/run.sh` — run on Windows, with a valid plan in CRLF among its cases
- `run-tests.sh` — an empty home on Windows too, where native Python reads `USERPROFILE`
- `tests/test_install.sh` — run on Windows
- `tests/test_run_tests.sh` — run on Windows
- `tests/test_skill_paths.sh` — run on Windows, where Python has to start Git Bash by its full path because `bash` can be WSL's; match the new command form and still check the Python helper behind the launcher, not only the launcher
- `tests/test_commit_skill.sh` — the same for its literal commands
- `tests/test_python_launcher.sh` — new; it also holds the case that `phase-review.py` starts without `fcntl` and refuses by name what needs the lock

Documented form (binding, because three skills and two suites share it):

```bash
bash "<skill-dir>/../auto-review/scripts/python.sh" "<skill-dir>/scripts/session-files.py" --repo <repo> -z
```

## Decisions & findings
- `ln -s` in Git Bash copies by default, so today's installer reports links it did not make, and uninstall then removes nothing.
- Hooks on the operator's other machines run `phase-review.py` and `session-files.py` directly by path. Both keep their path and stay ordinary Python programs.

## Failure modes to anticipate
- Several callers give Python its program on standard input. A version probe in the launcher reads from `/dev/null`, or it would swallow that program.
- `tests/test_land.sh` and `tests/test_plan_worktree.sh` run with a small PATH that has no `dirname` or `uname`. Finding the launcher and recognising the platform use only what bash has built in.
- Git Bash rewrites `/J` and `/c` as paths. Check the arguments `cmd` receives, with a space in the path.
- `bash -c "$(cat "$0")"` in `schedule_cleanup` loses the script's folder, so a launcher found through `$0` works in every command but the cleanup.
- A skill reached through a link on macOS: the launcher is found beside the real skill, and beside a copied one. `tests/test_skill_paths.sh` runs both.

## Test scope
- Seams: the exit status and output of `install.sh`, of `python.sh`, and of each documented command
- Covered: `tests/test_land.sh`, `tests/test_plan_worktree.sh` — a Python that is missing or does not run is reported before anything is changed
- Extend: `tests/test_install.sh` — the same outcomes with junctions on Windows, and that uninstall leaves the checkout's files; `tests/test_skill_paths.sh` — commands through the launcher; `tests/test_commit_skill.sh` — the new spelling in its flag check
- New: a valid plan in CRLF passes `plan-check.sh`; the launcher skips a candidate that fails or is too old; it takes `py -3` when that is all there is; on macOS it passes arguments and exit status through unchanged; `phase-review.py status` answers without `fcntl`, and a command that needs the lock is refused by name
- Retire: none
- Runner: `bash tests/<suite>.sh` in P1's Unix check and in its Windows check

## Done criteria
- On Windows, from a fresh clone with `core.autocrlf=true` into a folder with a space and with a scratch `USERPROFILE`: install, install again, and uninstall succeed; after a new commit is pulled in the clone, the linked skill shows it; uninstall leaves the clone's `git status` clean.
- On Windows, `tests/test_skill_paths.sh` runs every documented command through linked and copied skills. A command whose Windows work belongs to a later phase may be listed there as waiting for that phase, by name.
- On Windows, `tests/test_install.sh`, `tests/test_run_tests.sh`, `tests/test_commit_skill.sh`, `tests/test_python_launcher.sh` and `skills/plan/scripts/fixtures/run.sh` pass.
- `./run-tests.sh` passes in the Unix check.
