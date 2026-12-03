---
name: setup-dispatcher
description: >
  Installs agent-dispatcher on the macOS machine of the user, or adapts an installation that exists.
  It checks the required tools and logins, finds the values of the user from GitLab and from the disk,
  writes automations.local.conf, and runs install.sh to load the launchd job after the user agrees.
  It also adapts the dispatcher: it turns watchers on and off, points the commands at other skills,
  sets the outcome detection, and writes a runner.sh for another session runner.
  Use when the user asks to install, set up, configure, or get started with agent-dispatcher, or asks
  "how do I make this work on my machine". Use it also when the user wants to change which skill a watcher
  runs, turn a watcher off, move the clone, use tmux or another runner in place of Orca, or make the
  dispatcher see when their own skills finish.
---

Use this skill from the root of a clone of agent-dispatcher. Before any step, read `docs/CONFIGURATION.md`. It holds the requirements, every key, and the contracts, and the links below point into it. Read the other documents only at the section that a step links.

## Choose the mode

Run `launchctl print gui/$(id -u)/local.automations` and check whether `automations.local.conf` exists.

- **Install**: the local file does not exist, or the job is not loaded.
- **Adapt**: the job runs, and the user asks for a change. Go to [Adapt an installation](#adapt-an-installation).

## Install

### Check the requirements

In one command, run `command -v` for each tool from [Choices and requirements](../../../docs/CONFIGURATION.md#choices-and-requirements), and `glab auth status`. Then source `runner.sh` in zsh and call `runner_ready`. That checks Orca, or the runner of the user.

Ask the user whether they want the triage watcher. If they do, `twg` must be installed and logged in. If they do not, set `ENABLE_TRIAGE=0`.

If a tool is missing or a login fails, tell the user what to install or which login to run, and stop. Suggest that they run an interactive login as `! <command>`.

### Find the values

Each value varies across users. Discover it first. When discovery finds nothing or finds more than one candidate, ask the user. Do not use a value from your own context or from an example as the answer.

| Key | How to find it |
|---|---|
| `GITLAB_ROOT`, `GITLAB_GROUP` | In one command, find the `.git` folders two or three levels under the usual code folders in `~`, and print the `origin` URL of each. `GITLAB_ROOT` is the folder that holds the clones on the GitLab host of `glab`. `GITLAB_GROUP` is the first path segment that they share. The clones must match [Clones](../../../docs/CONFIGURATION.md#clones). |
| `AUTOMATIONS_WORKTREE` | Run `orca worktree list`. The worktree must be a git checkout with an `origin/main`. If none fits, ask the user which repository the sessions start in. Then read `orca worktree create --help`, and create it after the user agrees. |
| `BOT_USERNAME`, `BOT_SUMMARY_MARKER` | Ask for the URL of an MR that the review bot reviewed. Then follow the steps in [Review bot](../../../docs/CONFIGURATION.md#review-bot). |
| `TRIAGE_JQL` | Ask the user for the query. Run it once with `twg`, with a small result limit, and show the number of work items. The first run marks these work items as handled. |

### Check the skills

Each command key starts a skill in `AUTOMATIONS_WORKTREE`. For each command that an enabled watcher uses, make sure that the skill is installed for that worktree. Look in `~/.claude/skills/`, in `.claude/skills/` of the worktree, and in the `skills/` folder of each `installPath` in `~/.claude/plugins/installed_plugins.json`.

- If the default skills are missing, tell the user which plugins to install, as step 4 of the [README](../../../README.md#get-started) gives.
- If the user has their own skills, set the command keys as [Adapt an installation](#adapt-an-installation) describes.

### Write the configuration

Write the values of the user only to `automations.local.conf`, and never to `automations.conf`. A key in the local file replaces the same key in `automations.conf`, so `git pull` never conflicts with the configuration of the user.

Start from `automations.local.conf.example`. Add only the keys that differ from `automations.conf`. Show the file to the user, with how you found each value, before you write it.

### Load the job

Ask the user before you run `./install.sh`, because it loads a launchd job in their login session. The script writes the plist with the paths of the clone and loads the job, as [Install the launchd job](../../../docs/OPERATIONS.md#install-the-launchd-job) describes. If it names a missing tool, go back to [Check the requirements](#check-the-requirements).

### Make sure that the job runs

The job runs once at load. Do not run `dispatcher.sh` yourself, because it writes the state of the live job.

1. Read `last exit code` from `launchctl print gui/$(id -u)/local.automations`.
2. Read the end of `logs/automations.log`. Expect one `First run of <watcher>` line for each enabled watcher.

If the exit code is not 0 or the log shows an error, use [Troubleshooting](../../../docs/OPERATIONS.md#troubleshooting). Otherwise, tell the user that sessions start from the next new event, as [Turn on a watcher](../../../docs/OPERATIONS.md#turn-on-a-watcher) describes.

## Adapt an installation

Put each change in `automations.local.conf`.

- **Watcher on or off**: set its `ENABLE_*` key. To turn a watcher on after a pause, follow [Turn a watcher on again after a pause](../../../docs/OPERATIONS.md#turn-a-watcher-on-again-after-a-pause). That deletes a file in `state/seen/`, so ask the user first.
- **Other skills**: set `PR_REVIEW_COMMAND`, `TRIAGE_COMMAND`, or one entry such as `STEP_COMMANDS[fix]='/my-fix {url}'`. Read the frontmatter of each new skill to set `UNCHAINABLE_STEPS`. For a new triage skill, read the Jira comment that it writes to set `TRIAGE_DONE_MARKER`.
- **Outcome detection**: read the last message of a session of each skill, then follow [Skills](../../../docs/CONFIGURATION.md#skills). Test an `OUTCOME_PATTERN` with `grep -E` against a real last line.
- **Paths**: for a moved clone, ask the user, then run `./install.sh` from the new clone. For `GITLAB_ROOT`, `GITLAB_GROUP`, or `AUTOMATIONS_WORKTREE`, find the value as in [Find the values](#find-the-values).

### Write a runner for another tool

Write `runner.sh` against the contract table in [Runner](../../../docs/CONFIGURATION.md#runner). Read the current `runner.sh` first, because it shows the return codes and the output format of each function.

To check the new runner, call each function once on one test session. Then run `tests/run.zsh`. The tests use a fake `orca`, so a failure there means that `dispatcher.sh` changed, and not the runner.

## Report

At the end, give the user a short list:

- The files that you changed. Name the tracked files among them, because they show in `git status`.
- The value of each key that you set, and how you found it.
- The watchers that are on.
- Anything that the user must still do, such as installing a plugin.
