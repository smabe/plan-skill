# CSV export

## Status
**Approval: APPROVED 2026-08-20**
**Authored at: AUTHORED_SHA**
Verification pass 2026-08-20 — 4/4 claims resolve · 3/3 done criteria covered · coherence clean · 0 fixed

## Goal
Let the exporter write CSV as well as JSON, chosen by the caller.

## Scope contract
- **Requested outcome:** `export` can produce CSV instead of JSON
- **Named semantic boundary:** the export writer
- **Explicit inclusions:** src/export.py, src/cli.py
- **Explicit exclusions:** the report contents, the CLI's other commands
- **Intent class:** bounded outcome

## Non-goals
- No new dependency; the standard library's csv module is enough.
- No change to what the report contains.

## Work
- Scope trace: DIRECT — the goal asks for a second output format
- `src/export.py` — give `save_report(path, data)` a third parameter, `fmt="json"`, and branch on it; the JSON path stays byte-identical
- `src/cli.py` — pass the format through from the caller
- `tests/test_export.py` — one test per format

## Decisions & findings
### Decision: branch inside save_report rather than adding a second writer  *(status: active)*
- **Rationale:** `save_report` is the only writer in the codebase, so one branch keeps one seam
- **Alternatives considered:** a `save_report_csv` sibling; rejected as a second implementation of one responsibility
- **Evidence:** src/export.py:6

## Failure modes to anticipate
- A caller passes a format the writer does not know and gets an empty file rather than an error.

## Test scope
- Seams: `export(data, path, fmt=...)`
- Extend: `tests/test_export.py` — the JSON export test asserts the written rows; make it assert the exact bytes as well
- New: CSV output writes a header row and one row per record
- New: an unknown format raises rather than writing an empty file
- Retire: none
- Runner: `python -m unittest discover tests`

## Done criteria
- `export(data, path, fmt="csv")` writes a header row and one row per record.
- The JSON output is byte-identical to what it was before.
- The suite is green.

## Parking lot
(empty)
