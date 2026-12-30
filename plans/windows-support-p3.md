# windows-support-p3 — Commit ownership and transcript evidence

Phase p3 delivers `session-files.py` answers that are right on Windows, and
transcript output that does not fail there.

## Current state
Current: done
Next: P4
Blockers: none
Validation: review: 2 findings, both repaired; suites pass in both checks (session-files 51 on Windows)

## Locked decisions
- `mine` keeps its meaning: the session's recorded edits account for everything Git would commit for that file. A difference that Git's own conversion removes on commit is not somebody else's change.
- A file whose recorded edits cannot be placed stays `mixed`; nothing is guessed to be `mine`.
- An edited file on another drive is outside the repository and does not stop the others from being classified.

## Entry conditions
- P2's launcher exists and gives Python UTF-8 output on Windows.
- Observed on Windows: `file_path` is `C:\…`, the recorded text has LF, and the edited file keeps CRLF.

## Work
- Scope trace: DIRECT — `/commit` and the test-order check on Windows
- `skills/commit/scripts/session-files.py` — in `classify`, when the bytes differ, compare the worktree file after Git's filters for its path (`git hash-object`) with the replayed text, but only when neither HEAD's nor the index's version of it holds a CRLF; in `repo_relative`, treat a different drive as outside the repository
- `skills/plan/scripts/transcript-order.py` — write UTF-8 with LF whatever the locale, also when it is started without the launcher
- `tests/test_session_files.sh` — run on Windows, with fixture transcripts that name files as Windows does
- `tests/test_transcript_order.sh` — run on Windows

## Decisions & findings
- Reproduced on macOS with `core.autocrlf=true`: a file only the session edited reads `mixed`, so this repairs macOS and Linux too.
- `git hash-object` is not always what `git add` stores: when the index already holds a CRLF version, `git add` keeps the CRLF under `core.autocrlf=true` and `git hash-object` removes it (tried on macOS). Such a file keeps today's exact comparison and can read `mixed`.
- `os.path.relpath` raises `ValueError` across drives, and `/commit` has no rule for the traceback that follows.
- Review: Git on Windows lists a file by the case it was added with, and one behind a junction as the repository's own, while the real path has neither. Such a file read `other` and would have been left out of a commit; edits are now matched to Git's names.

## Failure modes to anticipate
- A hash of the wrong path applies the wrong attributes. The path given to Git is the one relative to the repository's top.
- Another person's edit in a CRLF file must still read `mixed`.

## Test scope
- Seams: the records `session-files.py` prints for a scratch repository and transcript; the output of `transcript-order.py`
- Covered: `tests/test_session_files.sh` — replay, renames, undatable edits, commits as boundary
- Extend: `tests/test_session_files.sh` — a CRLF worktree edited only by the session, one somebody else edited as well, and one committed with CRLF of which somebody else changed only the line endings, which reads `mixed`; `tests/test_transcript_order.sh` — text outside cp1252 through a cp1252 pipe
- New: an edited file on another drive is left out and the rest is classified (through the path function with Windows path rules in the Unix check, and through the command in the Windows check, with a file in a temporary folder on a second drive, which the test removes, also when it fails. With one drive the suite names the case as left out)
- Retire: none
- Runner: the two suites, in P1's Unix check and in its Windows check

## Done criteria
- With `core.autocrlf=true`, a file only the session edited reads `mine`, and one with a further edit by somebody else reads `mixed`, in both checks.
- `transcript-order.py` prints `✓` through a cp1252 pipe without an error.
- Both suites pass in both checks.
