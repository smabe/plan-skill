# plan-skill

Four [Claude Code](https://code.claude.com/docs/en/overview) skills that carry a
change from an idea to reviewed commits:

- `/plan` researches a change, writes the plan as Markdown files in your
  repository, asks for your approval, and then has a fresh agent implement each
  phase. The plan files hold the progress, so a new session can always continue.
- `/commit` commits the files the session changed, after checking and reviewing
  them, and leaves your other uncommitted files alone. If you edited one of the
  same files, your edits to it are committed too, and the report says so.
- `/auto-review` reviews a change with a second model, or with separate agents
  when there is none, and fixes what it finds before the commit.
- `tdd` is the test-first method that plan workers follow.

Nothing here pushes, deploys or opens issues unless you ask for it.

## What you need

- macOS or Linux, with `bash`, or Windows with [Git for Windows](https://gitforwindows.org),
  which brings the Bash that the skills use. WSL is not needed.
- Claude Code, logged in
- Git 2.31 or later
- Python 3.9 or later, as `python3` on your PATH; on Windows `python` and `py` do as
  well

## Install

On Windows, type the commands on this page in Git Bash, not in PowerShell.

```bash
git clone https://github.com/smabe/plan-skill.git
cd plan-skill
./install.sh
```

The installer links the four skill folders into `~/.claude/skills`. It replaces
nothing: if you already have a skill with one of these names, it lists the
conflict and installs none of them. A Claude folder that you moved with
`CLAUDE_CONFIG_DIR` is not supported. Start a new Claude Code session afterwards.

The links lead to your clone, so `git pull` there updates the skills, and moving
or deleting the folder breaks them. After moving it, delete the four broken links
and run `./install.sh` again. On Windows the links are junctions, which need no
administrator rights.

## Your first plan

In a Git repository with at least one commit, start `claude` and type:

```text
/plan add-csv-export  Let users export the report as CSV
```

The first word names the plan. Claude looks into the code, asks about choices
only you can make, writes `plans/add-csv-export.md`, has it checked by another
agent, and shows you a summary to approve.

With your first approval in a repository it also asks one question: should plans
here run in their own worktrees? A
[worktree](https://git-scm.com/docs/git-worktree) is a second folder of the same
repository on its own branch, so a plan can run while you keep working.

- **Yes** means that each approved plan starts by itself in a worktree of its own
  and lands on the branch you have checked out, once you ship it. It also means that
  `/commit` in any linked worktree of this repository puts its commits on that
  local branch.
- **No** means that plans run in the folder you are in, on the branch you are on.
  Tell Claude to start when you are ready, or type `/plan add-csv-export` again.

Each phase is implemented, tested, reviewed and committed before the next one
starts. Approving the plan is also your permission for these commits. With
worktrees on they go on the plan's own branch, and nothing lands on yours before
you say yes to shipping the plan, which the session asks when all phases are
done. Without worktrees they go straight onto the branch you are on. These
commands help along the way:

| Command | What it does |
|---|---|
| `/plan` | lists the active plans and how their sessions are doing |
| `/plan <name>` | continues a plan |
| `/plan ship <name>` | finishes a plan: archives its files and lands its worktree |
| `/plan abandon <name>` | archives a plan without finishing it |

## Following a plan that runs by itself

With worktrees on, an approved plan runs in a background session of Claude Code.
`claude agents` lists it, `claude attach <id>` opens it, and Ctrl+Z leaves it
running. Claude Code starts background sessions only in repositories you trust, so
run `claude` once in the repository's main folder and accept its trust prompt.

On Windows this needs the `claude` command line. With only the desktop app, you get
one command for each plan instead, to paste into Git Bash once the command line is
installed.

Type `/plan` in the repository to see how each plan is doing:

| Word | Meaning | What to do |
|---|---|---|
| `running` | the session is working | nothing |
| `waiting` | it needs your answer or permission | `claude attach <id>`, and answer there |
| `idle` | it is open and does nothing | look at it; it may have stopped at a question |
| `restarting` | it crashed; Claude Code usually restarts it within about 30 seconds | look again in a minute |
| `stopped` | no session is there | `/plan <name>` starts a new one |

None of these words means that a plan is finished. It is finished when its files
have moved to `plans/shipped` or `plans/archive`.

- **Nothing watches the sessions for you.** You see that one is waiting when you
  type `/plan` or `claude agents`. A phone alert comes only from Claude Code
  itself, if you use its Remote Control and have turned on its push setting.
- **After a restart of the computer** nothing continues by itself. Type `/plan` to
  see which plans are stopped, and `/plan <name>` to continue one. The new session
  goes on from the plan's files, not from the old conversation. A session that was
  waiting for your answer still reads `waiting`; attach to it to answer. Claude
  Code may also stop a finished session that nobody has looked at for about an
  hour, which loses nothing.
- **A `claude` you leave open in a plan's worktree**, or in a folder of it, counts
  as a session of that plan. While it is open, the plan reads `idle` even if its
  own session has stopped, and no new one is started. Close it first.
- **After you ship or abandon**, the session and its worktree are removed about a
  minute later, in the background. If that fails, for example because a file was
  changed in the meantime, the worktree stays and `/plan` says why. If only a
  branch, an entry in `claude agents` or some files could not be removed, ask
  Claude for the status of that plan by name. If you opened the plan's session in a terminal
  yourself, you get the commands to run instead.

## Optional: a second reviewer

If the [Codex CLI](https://github.com/openai/codex) is installed and logged in,
and `jq` is installed, `/auto-review` has Codex review what Claude wrote. Without
them, or when Codex has reached a usage limit, separate Claude agents review it
instead. You do not have to set anything up for that.

On Windows, Codex is not supported as a reviewer yet, so separate Claude agents
always review there.

## Optional: Orca

Orca is not available on Windows.

To run plans in terminals of [Orca](https://orca.dev) instead of background
sessions, set `git config --global plan-worktree.launcher orca`. Orca has to be
running and have your repository; otherwise you get one command that creates the
worktree and starts Claude there, for you to run in a terminal. Without this
setting Orca is not used, even when it is running.

A plan stays with the launcher that started it. For one started by Orca:

- You answer its questions in its terminal in Orca. Plans ask with Claude Code's
  question tool, which shows as `waiting`. A question asked in plain text shows
  only as `idle`, so look at an idle session.
- Orca brings a workspace's sessions back when you open the workspace again. So
  when such a plan is `stopped`, open its workspace first. If no session returns,
  type `/plan <name>` in the repository's main folder and say so. The new session
  starts after **every** terminal in that workspace is closed, including shells and
  other agents such as Codex.

## Settings

All settings are Git config values, and none is needed. Set one for a single
repository with `git config --local`. Those marked "global too" can also be set
for all your repositories with `git config --global`; a value in the repository
wins, except that `auto-review.docs` adds the two together.

| Setting | Meaning | When unset | Global too |
|---|---|---|---|
| `landing.branch` | the local branch that plans and `/commit` in a linked worktree land on; setting it turns worktrees on | worktrees are off | no |
| `plan-worktree.enabled` | `false` stops the question about worktrees; it does not turn them off | the first approval asks | yes |
| `plan-worktree.launcher` | what starts a plan's session: `claude` for a background session, `orca`, or `print` to only show the commands | `claude` | yes |
| `plan-worktree.model` | the model of a plan's session, such as `opus` | your default model | yes |
| `plan-worktree.effort` | its effort, such as `medium`; with Orca, set the model too | your default effort | yes |
| `plan-worktree.permission-mode` | its permission mode, such as `acceptEdits`; not available with Orca | your default mode | yes |
| `plan-worktree.setup` | a shell command that prepares a new worktree before the session starts, such as `npm ci`; it should change only files that Git ignores, and it runs again if it did not finish | nothing runs | yes |
| `plan-worktree.root` | the folder for worktrees, as `<root>/<repo>/<plan>`; Orca uses its own; on Windows as `C:/...` or `~/...` | `<repo>-worktrees` beside the repository | yes |
| `landing.captureOnly` | paths whose changes on the landing branch need no new test run before landing | every change needs one | no |
| `auto-review.docs` | a folder of documentation that reviewers may read | none | yes |

`landing.captureOnly` and `auto-review.docs` can hold several values; add each
with `git config --add`. A `landing.captureOnly` value is a pattern counted from
the top of the repository, such as `generated/**`. Name only paths that no test
or build depends on.

To turn worktrees off again, run `git config --local --unset landing.branch` and
`git config --local plan-worktree.enabled false`.

## What is not included

There is no Git hook that refuses an unreviewed commit. The skills follow the
review step themselves, but nothing stops you, or a session that ignores them,
from running `git commit` directly.

## Uninstall

```bash
./install.sh --uninstall
```

This removes the links that lead to this folder and nothing else. Your plans stay
in your repositories. So do the Git settings above and the review records under
`.git/auto-review`.

## Working on the skills

`./run-tests.sh` runs every test suite in scratch folders. It takes about a minute
on a fast computer and a few on a slow one, and prints nothing until the first
suite is done. It needs `jq` as well as the tools above. On Windows, run it in Git
Bash, where it takes several minutes and names each case it leaves out.

Nothing runs the tests on GitHub, so run them before you push or open a pull
request.

## License

[MIT](LICENSE). [NOTICE.md](NOTICE.md) credits the people and projects whose work
is in here.
