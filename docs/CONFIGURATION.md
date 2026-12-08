# Configuration

## Choices and requirements

The project makes these choices. Some of them are fixed, and you can replace the others:

| Part | Choice | Can you replace it? |
|---|---|---|
| Operating system | macOS, with launchd for the schedule and `osascript` for notifications | No. |
| Shell | zsh | No. |
| Code host | GitLab, through `glab`. The watchers read MRs, pipelines, and To-Do items from the GitLab API. | No. |
| Work tracker | Jira, through `twg`. Only the triage watcher uses it. | You can turn the triage watcher off. |
| Session runner | Orca. `runner.sh` holds every call to Orca. | Yes. Write your own `runner.sh`. |
| Agent | Claude Code. The Orca runner starts `claude`, and a `claude -p` call decides whether a session finished. | Partly. Your own runner can start another agent. With `OUTCOME_PATTERN`, the dispatcher does not call `claude -p`. |
| Skills | The defaults name skills from [ai-skills](https://github.com/azborgonovo/ai-skills). This repository does not contain them. | Yes. Set the command keys to your own skills. |
| Clones | Each GitLab project has a clone at `GITLAB_ROOT/<project path>`. | Yes. Set `GITLAB_ROOT` and `GITLAB_GROUP`. |

[Use your own tools](#use-your-own-tools) explains how to replace each part.

You need these tools:

- `claude`, `glab`, `jq`, and `git`.
- The tools of the runner, in `RUNNER_TOOLS` of `runner.sh`. For the Orca runner, this is `orca`.
- `twg`, for the triage watcher only.
- `glab` and `twg` must be logged in.

To check the tools, the logins, and the runner, run `./install.sh --check`. It changes nothing.

## Configuration files

The configuration is in two files:

- `automations.conf` holds the defaults. Git tracks this file.
- `automations.local.conf` holds your own values. Git ignores this file.

The dispatcher reads both files on every poll, so a change applies from the next poll. A key in `automations.local.conf` replaces the same key in `automations.conf`. Put each of your changes in `automations.local.conf`, so that `git pull` does not conflict with them. For example, set `GITLAB_GROUP` there, or one entry such as `STEP_COMMANDS[fix]='/my-fix {url}'`.

To make `automations.local.conf`, copy `automations.local.conf.example`.

## Keys

| Key | Use |
|---|---|
| `ENABLE_*` | `1` turns a watcher on, `0` turns it off. |
| `MAX_RUNNING` | The maximum number of sessions at work at the same time. |
| `CLOSE_AFTER_IDLE_MIN` | The minutes that a finished session stays open in Orca. An untracked session closes after the same number of minutes without output. |
| `KEEP_OPEN` | The kinds of sessions that do not close after `CLOSE_AFTER_IDLE_MIN`: `review`, `rebase`, `fix`, `address`, `triage`, `verify`. |
| `RELEASE_LOCK_AFTER_MIN` | The minutes without activity after which a session that needs you, or a finished session of a kind in `KEEP_OPEN`, closes and releases its lock. `0` keeps it open until you close it. |
| `JOB_TIMEOUT_MIN` | The minutes of work after which a session sends a notification. |
| `ADDRESS_MAX_PER_DAY` | The maximum number of address sessions for one MR in one day. |
| `FIX_MAX_PER_DAY` | The maximum number of pipeline fix sessions for one MR in one day. |
| `REBASE_BEHIND_MIN` | The number of commits that an MR can be behind its target before it gets a rebase, in a project that uses merge commits. `0` turns this off. |
| `BLOCKED_NOTIFY_MIN` | The minutes that an MR waits for your work on its branch before the dispatcher sends a notification. |
| `SETTLE_MIN` | The minutes of silence from a reviewer before the review counts. |
| `REVIEW_MIN_THREADS` | The number of unresolved threads from one person that counts as a review. |
| `BOT_SUMMARY_MARKER` | The text at the start of the bot summary note. |
| `BOT_USERNAME` | The GitLab user name of the review bot. |
| `AUTOMATIONS_WORKTREE` | The worktree where the sessions start. It must be a git checkout whose `origin` has a `main` branch. Before it starts sessions, the dispatcher moves the worktree to `origin/main`. |
| `GITLAB_ROOT` | The folder that holds the GitLab clones. |
| `GITLAB_GROUP` | The top-level GitLab group. The dispatcher removes it from a project path to find the clone in `GITLAB_ROOT`. |
| `TRIAGE_JQL` | The Jira query for the work items to triage. |
| `VERIFY_COMMAND` | The prompt of the session that checks a merged MR in production, for example `'/verify-prod-change {url}'`. Empty by default: then the delivery watcher only sends a notification when the MR reaches production. |
| `PROD_ENVIRONMENT` | The GitLab environment that counts as production. |
| `VERIFY_AFTER_MIN` | The minutes between the deploy and the start of the verify session. |
| `DEPLOY_STUCK_MIN` | The minutes after the merge after which an MR that is not in production goes into the daily notification. |
| `PR_REVIEW_COMMAND`, `TRIAGE_COMMAND`, `STEP_COMMANDS` | The prompt that starts the skill of each watcher. `{url}` is the URL of the MR or work item. |
| `UNCHAINABLE_STEPS` | The MR steps whose skill must run alone, for example because the skill sets `disable-model-invocation`. |
| `TRIAGE_DONE_MARKER` | The text that your triage skill writes in its Jira comment. It must not contain a double quote. |
| `OUTCOME_PATTERN` | An extended regular expression for the status line of your skills. Its first group captures `done`, `needs-input` or `failed`. Empty by default. |
| `OUTCOME_MODEL` | The model of the call that decides whether a session finished. |
| `OUTCOME_PROMPT_FILE` | The instructions for that call. |

The dispatcher starts no session if a command has no `{url}`, or if `VERIFY_COMMAND` is set and has no `{url}`, or if the marker or the prompt file is not usable. It logs the reason.

## Use your own tools

The dispatcher depends on four tools that you can replace. Each one has a contract that the dispatcher owns.

### Runner

`runner.sh` holds every call to Orca. To use another runner, such as tmux, write a `runner.sh` that sets `RUNNER_TOOLS` and has these functions.

`RUNNER_TOOLS` lists the commands that the runner calls, for example `RUNNER_TOOLS=(tmux)`. `install.sh` requires them and puts their folders in the `PATH` of the job.

| Function | Contract |
|---|---|
| `runner_ready` | Returns 0 when the runner works, 1 when it is not reachable, and 2 when its answer has an unknown shape. Prints the reason. |
| `session_start <worktree> <prompt>` | Starts an agent with the prompt and prints a handle. Returns 1 when the start fails, and 2 when it starts without a handle. |
| `session_state <handle>` | Prints `working`, `waiting`, `idle`, `hidden`, `gone` or `unknown`. Print `hidden` when the agent stopped but the user cannot reach the session, for example because the runner lost its tab. The dispatcher then closes it. Print `gone` only when the session no longer exists, because `gone` releases the lock. |
| `session_tail <handle> <limit>` | Prints the last lines of the session, at most `<limit>`. |
| `session_close <handle>` | Closes the session and its tab, so the runner keeps no resumable session. If the runner lost the tab, it closes the session alone. Returns 0 only when the session no longer exists. When the close fails, it returns non-zero, and the dispatcher keeps the job and tries again on the next poll. |
| `session_forget <worktree> <prompt> <dir>` | Moves the saved conversations of the sessions in the worktree that started with the prompt to the folder, so the runner does not offer to resume them. The dispatcher calls it when a job ends. A runner that saves no conversations does nothing. |
| `sessions_in <worktree>` | Prints one line for each agent session in the worktree: its handle, the minutes since its last output, and its title, separated by tabs. When the runner gives no answer, it returns non-zero, and the dispatcher closes no untracked session. |
| `agent_idle_minutes_in <worktree>` | Prints the minutes since the last output of an agent in the worktree, or nothing when no agent runs there. When the runner gives no answer, it returns non-zero, and the dispatcher treats the worktree as free of agents. |

`tests/run.zsh` uses a fake `orca` and the Orca `runner.sh`, so it does not test your runner. To test your runner, call each function once on one test session.

When `runner_ready` returns 2, or `session_start` returns 2, the dispatcher writes `state/runner-broken`, sends one notification, and starts no more sessions. To start sessions again, fix `runner.sh`, then delete the file.

### Skills

Set the command keys to the skills that you use.

If your skills end with a status line, set `OUTCOME_PATTERN`. For example, for a last line `AUTOMATION-STATUS: done`:

```sh
OUTCOME_PATTERN='AUTOMATION-STATUS: (done|needs-input|failed)'
```

Do not anchor the pattern at the start of the line. The terminal shows a marker or spaces before the text of the agent.

If your skills have no status line, edit `outcome-prompt.txt` to fit the final messages of your skills.

### Review bot

The address-comments watcher expects these things from the bot `BOT_USERNAME`:

- The bot posts one summary note for each review.
- The body of the note starts with `BOT_SUMMARY_MARKER`.
- The bot edits the note for less than `SETTLE_MIN` minutes.

If the bot posts notes but no note matches the marker, you get one notification for each MR.

To find the two values, do these steps:

1. Find an MR that the bot reviewed. Note its project path and its number, the `iid`.
2. Print the author and the first line of each note on the MR. Replace each `/` in the project path with `%2F`:

   ```sh
   glab api "projects/my-group%2Fmy-project/merge_requests/42/notes?per_page=100" \
     | jq -r '.[] | select(.system | not) | [.author.username, (.body | split("\n")[0])] | @tsv'
   ```

3. Find the summary note of the bot. Its author is `BOT_USERNAME`.
4. Set `BOT_SUMMARY_MARKER` to the fixed text at the start of that note. Leave out any part that changes from one review to the next.

### Clones

The update-branch, fix-pipeline and address-comments watchers look for your own work on the branch of an MR. They expect the clone of a project at `GITLAB_ROOT/<project path without GITLAB_GROUP>`. If no clone exists, the dispatcher treats the MR as free of your work.
