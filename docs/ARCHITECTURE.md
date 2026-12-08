# Architecture

This document explains how the dispatcher finds events, starts sessions, and closes them. For the configuration keys that this document names, see [CONFIGURATION.md](CONFIGURATION.md).

## Overview

launchd runs `dispatcher.sh` every 5 minutes. One run is a poll. On each poll, the dispatcher does these steps in this order:

1. It looks at every open session and decides what to do with it. See [Sessions](#sessions).
2. It runs the pr-review watcher.
3. It runs one pass over your MRs for the update-branch, fix-pipeline, and address-comments watchers.
4. It runs the triage watcher.
5. It runs the delivery watcher.

Each session runs in Orca, in the worktree `AUTOMATIONS_WORKTREE`. Before the first session of a poll, the dispatcher moves this worktree to the latest `origin/main`. Each skill then creates its own worktree for the MR.

## Files

| Path | Contents |
|---|---|
| `dispatcher.sh` | The watchers, the launcher, and the cleanup of finished sessions. |
| `runner.sh` | Every call to Orca. You can replace this file to use another runner. |
| `status.sh` | Lists the open sessions with their live status. It changes nothing. |
| `close-finished.sh` | Closes the finished sessions now, in place of `CLOSE_AFTER_IDLE_MIN` minutes after they finish. |
| `outcome-prompt.txt` | The instructions for the model call that decides whether a session finished. |
| `automations.conf` | The configuration. The dispatcher reads it on every poll, so a change applies from the next poll. |
| `automations.local.conf` | Your own values. They replace the empty values in `automations.conf`. Git ignores this file. |
| `install.sh` | Writes the launchd job into `~/Library/LaunchAgents/local.automations.plist`, with the paths of this clone, and loads it. With `--check`, it checks the tools, the logins, and the runner, and loads nothing. |
| `tests/` | The tests, with fake `orca`, `claude`, `glab` and `twg` commands. |
| `logs/automations.log` | The log of the dispatcher. |
| `logs/transcripts/` | The output of each session that the dispatcher closed. |
| `logs/sessions/` | The saved Claude conversation of each session that ended. The dispatcher moves it out of the Claude Code folder, so Orca does not list it as an agent to resume. |

## State

The dispatcher keeps its state in the `state/` folder:

| Path | Contents |
|---|---|
| `jobs/` | One file for each open session. The file is also the lock for its MR or work item. See [Job file](#job-file). |
| `seen/` | One file for each watcher, with the events that the watcher already handled. |
| `runs/` | One file for each day, with the MRs that `/fix-failing-pipeline` and `/address-pr-comments` ran on that day. |
| `blocked/` | One file for each MR that waits for your work on its branch, with the start time of the wait. |
| `delivery/` | One file for each merged MR that the delivery watcher follows, with its merged commit, its merge time and its deploy time. |
| `delivery-digest` | The date of the last notification about MRs that are stuck before production. |
| `poll.lock` | The lock that a poll and `close-finished.sh` take, so that only one of them runs at a time. A poll that finds the lock taken stops, and the next poll runs. |
| `runner-broken` | Exists only when Orca answered in a shape that `runner.sh` does not know. While it exists, no session starts. |

### Job file

When the dispatcher starts a session, it writes these fields:

| Field | Contents |
|---|---|
| `kind` | The kind of the session: `review`, `rebase`, `fix`, `address`, `triage`, or `verify`. |
| `url` | The URL of the MR or work item. |
| `handle` | The handle of the session in the runner. |
| `started` | The start time, in seconds since 1970. |
| `command` | The prompt of the session. |
| `trigger` | The events that started the session, for example `pipeline 9 failed: lint`. A session for more than one step joins its events with `; `. |

On later polls, the dispatcher adds the fields `idle_since`, `needs_input`, and others that track the life of the session.

The first poll of a watcher writes its file in `seen/` with all the current events. As a result, a watcher that you turn on starts no sessions for old events.

## Watchers

A watcher finds one kind of event and starts one skill for it.

| Watcher | Switch | Event | Command key, with its default |
|---|---|---|---|
| pr-review | `ENABLE_PR_REVIEW` | Somebody requests your review on an open MR that is not a draft. | `PR_REVIEW_COMMAND`: `/pr-review {url} comments-only` |
| update-branch | `ENABLE_UPDATE_BRANCH` | An open MR assigned to you, draft or not, needs a rebase, has conflicts, or is far behind its target. See [update-branch](#update-branch). | `STEP_COMMANDS[rebase]`: `/update-branch {url}` |
| fix-pipeline | `ENABLE_FIX_PIPELINE` | The latest pipeline of an open MR assigned to you, draft or not, failed with a `script_failure`. | `STEP_COMMANDS[fix]`: `/fix-failing-pipeline {url}` |
| address-comments | `ENABLE_ADDRESS_COMMENTS` | A person or the review bot comments on an MR assigned to you. See [address-comments](#address-comments). | `STEP_COMMANDS[address]`: `/address-pr-comments {url}` |
| triage | `ENABLE_TRIAGE` | A Jira work item that `TRIAGE_JQL` finds has no comment with `TRIAGE_DONE_MARKER`. The watcher does nothing while `TRIAGE_JQL` is empty. | `TRIAGE_COMMAND`: `/triage-work-item {url}` |
| delivery | `ENABLE_DELIVERY` | An MR assigned to you merged. The watcher follows it until it reaches production. See [delivery](#delivery). | `VERIFY_COMMAND`: empty |

### pr-review

- The watcher ignores a draft MR, and it does not mark the request as handled. When the author marks the MR as ready, the next poll starts the review.
- If you mark the To-Do as done while the MR is a draft, no review starts.

### update-branch

- The watcher handles each commit of an MR one time.
- In a project that uses the `ff` or `rebase_merge` method, the watcher also rebases an MR that is behind its target. GitLab shows `need_rebase` only when no other reason blocks the merge.
- In a project that uses merge commits, the watcher rebases an MR that is `REBASE_BEHIND_MIN` or more commits behind its target. A long-lived branch can conflict with the new code on the target in its behavior, and not only in its text.

### fix-pipeline

- The watcher handles each pipeline one time. It counts only the failed jobs that are not allowed to fail.
- The watcher ignores a job that failed outside the code, such as `runner_system_failure`. It does not retry the job, and it does not notify you.
- If the latest finished pipeline of the target branch fails the same jobs, the watcher starts no session. It sends one notification instead, because the fix belongs on the target branch.
- The watcher starts at most `FIX_MAX_PER_DAY` sessions for one MR in one day.
- The `/fix-failing-pipeline` skill also makes sure that the MR caused the failure. If it did not, the skill stops without a change, and you get a "needs you" notification.

### address-comments

The watcher starts a session for an MR assigned to you when one of these events occurs:

- A person submits a review.
- A person posts `REVIEW_MIN_THREADS` unresolved threads without a submitted review.
- The bot `BOT_USERNAME` posts its summary note.

These limits apply:

- The watcher waits until the bot, or the person who posts threads, posts nothing for `SETTLE_MIN` minutes.
- The threads of a person count only one time. Later threads need `REVIEW_MIN_THREADS` of their own to start a session.
- The watcher ignores draft MRs, and it skips an MR that has no unresolved threads.
- The watcher starts at most `ADDRESS_MAX_PER_DAY` sessions for one MR in one day.

### delivery

The work on an MR does not stop at the merge. The delivery watcher follows each merged MR until a deploy contains it:

- The watcher reads the MRs assigned to you that merged in the last 7 days. It writes one file in `state/delivery/` for each new one.
- On each poll, it reads the latest successful deploy of the project to the GitLab environment `PROD_ENVIRONMENT`. The deploy contains the MR when the merged commit is an ancestor of the deployed commit.
- If the project never deployed to `PROD_ENVIRONMENT`, the watcher stops to follow the MR and logs the reason.
- When the MR reaches production and `VERIFY_COMMAND` is empty, you get one notification, and the watcher stops to follow the MR.
- When `VERIFY_COMMAND` is set, a `verify` session starts `VERIFY_AFTER_MIN` minutes after the deploy, so production has traffic on the change. The session follows the same rules as the other sessions.
- An MR that is not in production `DEPLOY_STUCK_MIN` minutes after its merge is stuck. All the stuck MRs go into one notification per day, and each one goes into the log.

The watcher reads only GitLab. It does not check a feature flag or a Jira status. The verify skill decides whether the change works in production.

### Rules for all MR watchers

These rules apply to update-branch, fix-pipeline, and address-comments:

- A watcher skips an MR with uncommitted changes to tracked files in the clone of its branch. Untracked files, such as `node_modules`, do not count.
- A watcher also skips an MR with an open Claude session in its worktree. An idle session counts too, because it can wait for your answer.
- A skipped MR keeps its events, and the next poll tries again. If an MR waits for `BLOCKED_NOTIFY_MIN` minutes, the dispatcher sends one notification with the reason and the worktree.
- A skill works in a clean worktree that you already have on the branch of the MR. It does not remove that worktree at the end.
- When an MR reaches a daily limit, the dispatcher sends one notification and marks the event as handled.

## Sessions

### Start of a session

Before the dispatcher starts a session, these conditions must be true:

- No other session works on, or waits for you on, the same MR or work item.
- No other session started for the same GitLab project in the same poll. Two skills that fetch into one clone at the same time collide.
- Fewer than `MAX_RUNNING` sessions are still at work.

A finished session that closes on its own gives up its lock. The dispatcher saves its output and closes its tab before the next session starts.

### Prompt of a session

The prompt of a session for one skill is only its command.

One session handles everything that an MR needs in a poll. Its prompt lists the steps in this order: rebase, fix, address. The kind of the session is the kind of its last skill.

A step in `UNCHAINABLE_STEPS` never shares a session. It runs alone, and the steps after it wait for a later poll. A rebase starts a new pipeline, so an MR that needs a rebase gets no pipeline fix in the same session. The next pipeline decides.

### Life of a session

On each poll, the dispatcher looks at every open session:

| State of the session | What the dispatcher does |
|---|---|
| The session is at work. | Nothing. After `JOB_TIMEOUT_MIN` minutes, it sends one notification. |
| A tool of the session waits for you, for example a permission prompt. | It sends one "needs you" notification. The session stays open. |
| The session stopped, and its last message asks you something or says that the task did not finish. | It sends one "needs you" notification. The session stays open. |
| The session stopped, and the task finished. | It sends a "finished" notification. After `CLOSE_AFTER_IDLE_MIN` minutes, it saves the output to `logs/transcripts/` and closes the terminal and its tab. If the close fails, it sends one notification and tries again on every poll. |
| You closed the terminal. | It deletes the job file, and the lock on the MR or work item stops. |
| The session stopped, but Orca lost its tab, so you cannot answer it. | It saves the output to `logs/transcripts/`, closes the session, and sends one "closed" notification. |
| Orca gives no usable answer about the session. | It keeps the job file and the lock, and asks again on the next poll. After `JOB_TIMEOUT_MIN` minutes, it sends one notification. |

The dispatcher does not close a finished session of a kind in `KEEP_OPEN` after `CLOSE_AFTER_IDLE_MIN`. By default, this is the `/address-pr-comments` session, so you can review its changes. When you finish, close the terminal and remove the worktree yourself. Until then, or until `RELEASE_LOCK_AFTER_MIN` passes, no other session starts for that MR.

A session that needs you stays open until you answer or close its terminal. Until then, it keeps the lock on its MR or work item. It does not count toward `MAX_RUNNING`.

A session that needs you, or a finished session of a kind in `KEEP_OPEN`, closes after `RELEASE_LOCK_AFTER_MIN` minutes without activity. The dispatcher saves its output to `logs/transcripts/` and sends one notification. As a result, a forgotten session does not block its MR or work item forever. A poll that sees the session at work starts the time again. Your uncommitted changes in the worktree of the MR stay, and they still keep the MR watchers away from the branch.

Only the dispatcher starts sessions in `AUTOMATIONS_WORKTREE`. But Orca can resume a closed session there on its own, for example after a restart. No job owns such a session, so the dispatcher calls it untracked. A poll saves the output of an untracked session to `logs/transcripts/` and closes it, when the session is idle and has had no output for `CLOSE_AFTER_IDLE_MIN` minutes.

`close-finished.sh` does the same check of the open sessions as a poll, but it closes a finished session at once, in place of after `CLOSE_AFTER_IDLE_MIN` minutes. It also closes a session that finished after the last poll.

### Finished or waiting for you

Claude stops the same way after a question and after a finished task. To tell the two apart, the dispatcher reads the end of the session:

1. If `OUTCOME_PATTERN` is set, the last line that matches it decides: `done`, `needs-input` or `failed`.
2. Otherwise, a short `claude -p` call with `OUTCOME_MODEL` and the instructions in `OUTCOME_PROMPT_FILE` replies `DONE` or `INPUT`. If the call fails, the session needs you.

The log line of each finished session says which of the two decided.
