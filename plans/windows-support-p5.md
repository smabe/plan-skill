# windows-support-p5 — The peer reviewer on Windows

Phase p5 delivers a review by Codex of what Claude wrote on Windows, in ordinary
and phase mode, and the fallback when Codex cannot run.

## Current state
Current: reduced scope done
Next: the deferred Codex work, only when the operator asks for it
Blockers: none
Validation: selftest 220 on Unix, 12 on Windows

## Reduced scope (operator, 2026-12-29)
Codex is skipped. This phase delivers only that `start` fails as unavailable on Windows without Codex, so that `/auto-review` uses its fallback, and that the suites name the peer cases they leave out there. The rest of this shard is deferred.

## Locked decisions
- Paths given to the reviewer, in arguments and inside the prompt, are in the form a native program opens (`C:/…`), because Git Bash converts an argument that is a path but not a path within a sentence.
- When the reviewer cannot be used on this machine, the script fails as unavailable, which leads to the fallback. It must not end as BLOCKED for a path the script itself wrote wrongly, because BLOCKED stops the review.
- The reviewer stays read-only.

## Entry conditions
- P4: phase mode calls `phase-review.py` commands that need its lock.
- P1 question 7: whether Codex is a native program, keeps line breaks in its prompt, and reads a `C:/…` file in its read-only sandbox. Unresolved until then: how the prompt is handed over, which is the worker's choice from P1's answer, not a change of this plan. If Codex cannot read the diff there, stop and ask the operator.
- Codex and jq are installed on the Windows machine and Codex is logged in (operator). The real review spends a little of the operator's Codex usage.

## Work
- Scope trace: DIRECT — the Codex reviewer was chosen for Windows
- `skills/auto-review/scripts/peer-review.sh` — accept `C:/…` and `C:\…` as absolute; give the reviewer native paths for the repository, the diff, the contract, the documentation folders and the output; read jq's and Codex's output without `\r`, the thread id and the model name chosen from `codex debug models` included
- `skills/auto-review/scripts/selftest.sh` — run on Windows
- `tests/test_phase_review.sh` — run the peer part of its public journey on Windows, which P4 left waiting

## Decisions & findings
- Native jq writes CRLF unless told otherwise, so the thread id would fail its own pattern. `--binary` is refused by old jq versions on other systems; removing `\r` works with all.
- `absolute_path` puts the current folder before anything that does not begin with `/`.
- Receipt names reach about 215 characters. Only a native program that opens one can meet the 260-character limit; the scripts' own reads were not seen to fail.

## Failure modes to anticipate
- A receipt is compared with paths and hashes written earlier: write and compare one spelling.
- A path with a space, and a user name outside ASCII.

## Test scope
- Seams: the arguments and prompt a stand-in reviewer receives; receipts; exit status
- Covered: `skills/auto-review/scripts/selftest.sh` — host selection, scopes, receipts, verify, stamp, resume, BLOCKED
- Extend: `skills/auto-review/scripts/selftest.sh` — a native stand-in on Windows opens each path in its arguments and prompt; a thread id that arrives with `\r`; `tests/test_phase_review.sh` — the peer part of the public journey, on Windows
- New: none
- Retire: none
- Runner: `bash skills/auto-review/scripts/selftest.sh` and `bash tests/test_phase_review.sh`, in P1's Unix check and in its Windows check

## Done criteria
- On Windows a real Codex review of a small change in a scratch repository returns a verdict that names something from the diff, `resume` continues its thread, and `verify` accepts the receipt.
- With Codex off PATH there, `start` fails as unavailable.
- The self-test and `tests/test_phase_review.sh` pass in both checks; on Windows only the hook assertions P4 names are left out.
