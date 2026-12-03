# agent-dispatcher

The dispatcher starts a Claude session in Orca for each new event in GitLab or Jira. launchd runs it every 5 minutes. Each session works on one MR or one Jira work item, in the Orca worktree `~/code/gitlab.automations`. A session for an MR can run more than one skill.

## Files

| Path | Contents |
|---|---|
| `dispatcher.sh` | The watchers, the launcher, and the cleanup of finished sessions. |
| `automations.conf` | The configuration. The dispatcher reads it on every poll, so a change applies from the next poll. |
| `automations.local.conf` | Your values for `GITLAB_GROUP`, `BOT_USERNAME`, `BOT_SUMMARY_MARKER` and `TRIAGE_JQL`. They replace the empty values in `automations.conf`. Git ignores this file. Copy `automations.local.conf.example` to start it. |
| `local.automations.plist` | The launchd job. A symlink in `~/Library/LaunchAgents/` points to it. |
| `logs/automations.log` | The log of the dispatcher. |
| `logs/transcripts/` | The output of each session that the dispatcher closed. |

The dispatcher keeps its state in the `state/` folder:

| Path | Contents |
|---|---|
| `jobs/` | One file for each open session. The file is also the lock for its MR or work item. |
| `seen/` | One file for each watcher, with the events that the watcher already handled. |
| `runs/` | One file for each day, with the MRs that `/fix-failing-pipeline` and `/address-pr-comments` ran on that day. |
| `blocked/` | One file for each MR that waits for your work on its branch, with the start time of the wait. |

## Watchers

A watcher finds one kind of event and starts one skill for it.

| Watcher | Switch | Event | Command |
|---|---|---|---|
| pr-review | `ENABLE_PR_REVIEW` | Somebody requests your review on an open MR that is not a draft. | `/pr-review <url> comments-only` |
| update-branch | `ENABLE_UPDATE_BRANCH` | An open MR assigned to you, draft or not, needs a rebase or has conflicts. | `/update-branch <url>` |
| fix-pipeline | `ENABLE_FIX_PIPELINE` | The latest pipeline of an open MR assigned to you, draft or not, failed with a `script_failure`. | `/fix-failing-pipeline <url>` |
| address-comments | `ENABLE_ADDRESS_COMMENTS` | On an MR assigned to you, a person submits a review, a person posts `REVIEW_MIN_THREADS` unresolved threads without a submitted review, or the bot `BOT_USERNAME` posts its summary note. | `/address-pr-comments <url>` |
| triage | `ENABLE_TRIAGE` | A Jira work item that `TRIAGE_JQL` finds has no comment that starts with "Triaged with". The watcher does nothing while `TRIAGE_JQL` is empty. | `/triage-work-item <url>` |

The dispatcher runs pr-review first, then one pass over your MRs for update-branch, fix-pipeline, and address-comments, then triage.

Each watcher has these limits:

- The pr-review watcher ignores a draft MR, and it does not mark the request as handled. When the author marks the MR as ready, the next poll starts the review. If you mark the To-Do as done while the MR is a draft, no review starts.
- The update-branch watcher handles each commit of an MR one time.
- In a project that uses the `ff` or `rebase_merge` method, the update-branch watcher also rebases an MR that is behind its target. GitLab shows `need_rebase` only when no other reason blocks the merge. A project that uses merge commits gets a rebase only for `need_rebase` or conflicts.
- The three MR watchers skip an MR with changes to tracked files that are not committed in its branch. Untracked files, such as `node_modules`, do not count.
- They also skip an MR with an open Claude session in its worktree. An idle session counts too, because it can wait for your answer.
- A skipped MR keeps its events, and the next poll tries again. If an MR waits for `BLOCKED_NOTIFY_MIN` minutes, the dispatcher sends one notification with the reason and the worktree.
- A skill works in a clean worktree that you already have on the branch of the MR. It does not remove that worktree at the end.
- The fix-pipeline watcher handles each pipeline one time. It counts only the failed jobs that are not allowed to fail.
- The fix-pipeline watcher ignores a job that failed outside the code, such as `runner_system_failure`. It does not retry the job, and it does not notify you.
- If the latest finished pipeline of the target branch fails the same jobs, the fix-pipeline watcher starts no session. It sends one notification instead, because the fix belongs on the target branch.
- The fix-pipeline watcher starts at most `FIX_MAX_PER_DAY` sessions for one MR in one day.
- The `/fix-failing-pipeline` skill also makes sure that the MR caused the failure. If it did not, the skill stops without a change, and you get a "needs you" notification.
- The address-comments watcher waits until the bot, or the person who posts threads, posts nothing for `SETTLE_MIN` minutes.
- The threads of a person count only one time. Later threads need `REVIEW_MIN_THREADS` of their own to start a session.
- The address-comments watcher ignores draft MRs, and it skips an MR that has no unresolved threads.
- The address-comments watcher starts at most `ADDRESS_MAX_PER_DAY` sessions for one MR in one day.
- When an MR reaches a daily limit, the dispatcher sends one notification and marks the event as handled.

## Sessions

Before the dispatcher starts a session, these conditions must be true:

- No other session works on, or waits for you on, the same MR or work item. A finished session that closes on its own gives up its lock. The dispatcher saves its output and closes its tab before the next session starts.
- No other session started for the same GitLab project in the same poll. Two skills that fetch into one clone at the same time collide.
- Fewer than `MAX_RUNNING` sessions are still at work.

Before the first session of a poll, the dispatcher moves the `automations` worktree to the latest `origin/main`. Each skill then creates its own worktree for the MR.

The prompt of a session for one skill is only its slash command, because `/pr-review` turns off model calls.

One session handles everything that an MR needs in a poll. Its prompt lists the skills in this order: `/update-branch`, `/fix-failing-pipeline`, `/address-pr-comments`. A rebase starts a new pipeline, so an MR that needs a rebase gets no pipeline fix in the same session. The next pipeline decides. The kind of the session is the kind of its last skill.

On each poll, the dispatcher looks at every open session:

| State of the session | What the dispatcher does |
|---|---|
| The session is at work. | Nothing. After `JOB_TIMEOUT_MIN` minutes, it sends one notification. |
| A tool of the session waits for you, for example a permission prompt. | It sends one "needs you" notification. The session stays open. |
| The session stopped, and its last message asks you something or says that the task did not finish. | It sends one "needs you" notification. The session stays open. |
| The session stopped, and the task finished. | It sends a "finished" notification. After `CLOSE_AFTER_IDLE_MIN` minutes, it saves the output to `logs/transcripts/` and closes the terminal. |
| You closed the terminal. | It deletes the job file, and the lock on the MR or work item stops. |

The dispatcher never closes a session of a kind in `KEEP_OPEN`. By default, this is the `/address-pr-comments` session, so you can review its changes. When you finish, close the terminal and remove the worktree yourself. Until then, no other session starts for that MR.

Claude stops the same way after a question and after a finished task. To tell them apart, the dispatcher sends the end of the session to a short `claude -p` call with the Haiku model. The call replies `DONE` or `INPUT`. If the call fails, the dispatcher treats the session as `INPUT`.

A session that needs you stays open until you close its terminal. Until then, it keeps the lock on its MR or work item, and it does not count toward `MAX_RUNNING`.

## Configuration

| Key | Use |
|---|---|
| `ENABLE_*` | `1` turns a watcher on, `0` turns it off. |
| `MAX_RUNNING` | The maximum number of sessions at work at the same time. |
| `CLOSE_AFTER_IDLE_MIN` | The minutes that a finished session stays open in Orca. |
| `KEEP_OPEN` | The kinds of sessions that never close: `review`, `rebase`, `fix`, `address`, `triage`. |
| `JOB_TIMEOUT_MIN` | The minutes of work after which a session sends a notification. |
| `ADDRESS_MAX_PER_DAY` | The maximum number of address sessions for one MR in one day. |
| `FIX_MAX_PER_DAY` | The maximum number of pipeline fix sessions for one MR in one day. |
| `BLOCKED_NOTIFY_MIN` | The minutes that an MR waits for your work on its branch before the dispatcher sends a notification. |
| `SETTLE_MIN` | The minutes of silence from a reviewer before the review counts. |
| `REVIEW_MIN_THREADS` | The number of unresolved threads from one person that counts as a review. |
| `BOT_SUMMARY_MARKER` | The text at the start of the bot summary note. |
| `BOT_USERNAME` | The GitLab user name of the review bot. |
| `AUTOMATIONS_WORKTREE` | The worktree where the sessions start. |
| `GITLAB_ROOT` | The folder that holds the GitLab clones. |
| `GITLAB_GROUP` | The top-level GitLab group. The dispatcher removes it from a project path to find the clone in `GITLAB_ROOT`. |
| `TRIAGE_JQL` | The Jira query for the work items to triage. |

## Procedures

### Turn on a watcher

1. Set its `ENABLE_*` key to `1` in `automations.conf`.

The first poll after that records the current events as handled and starts no sessions. From the second poll, the watcher starts a session for each new event.

### Turn a watcher on again after a pause

1. Delete the file of the watcher in `state/seen/`.
2. Set its `ENABLE_*` key to `1`.

If you keep the file, the watcher starts sessions for all the events from the pause.

### Run a watcher again on one event

1. Open the file of the watcher in `state/seen/`.
2. Delete the line of the event. For update-branch, the line is `<project id>-<MR iid>-<commit sha>`. For fix-pipeline, it is `<project id>-<MR iid>-<pipeline id>`.
3. Wait for the next poll, or run `./dispatcher.sh`.

### Install the launchd job

1. Link the plist into `~/Library/LaunchAgents/`:

   ```sh
   ln -s ~/code/github-azborgonovo/agent-dispatcher/local.automations.plist ~/Library/LaunchAgents/
   ```

2. Load the job:

   ```sh
   launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/local.automations.plist
   ```

### Apply a change to the plist

1. Stop the job:

   ```sh
   launchctl bootout gui/$(id -u)/local.automations
   ```

2. Load the job again with the `bootstrap` command from the previous procedure.

A change to `automations.conf` or `dispatcher.sh` needs no reload.

### Stop all the automations

1. Stop the job with the `bootout` command.

The open sessions stay in Orca.

## Troubleshooting

- The dispatcher writes a log line only for a session, a skipped event, an MR that waits too long, the first run of a watcher, or an error. An empty log is normal.
- If Orca does not run, the dispatcher stops and tries again on the next poll.
- To see the result of the last run, use `launchctl print gui/$(id -u)/local.automations`, and read `last exit code`.
- The dispatcher needs `orca`, `glab`, `twg`, `jq`, `git`, and `claude` in the `PATH` of the plist.
