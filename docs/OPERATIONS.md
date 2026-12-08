# Operations

This document gives the procedures to run the dispatcher day to day. For the first installation, see the [README](../README.md#get-started).

## See the open sessions

1. In Claude Code, from the root of your clone, run `/dispatched-sessions`.

The skill shows each open session with its trigger, its command, its status, its age, and a summary of its work.

To see the list without Claude, run `./status.sh` in your clone. Add `--json` for JSON. Use `--tail <job> [lines]` for the last lines of one session. `<job>` is the name of the job file without `.json`, for example `mr-12-34`.

The list shows the sessions that the dispatcher started and did not close. It also shows each agent session in `AUTOMATIONS_WORKTREE` that no job owns, with the status `not tracked`. Orca can resume a closed session on its own, and a poll closes it when it has had no output for `CLOSE_AFTER_IDLE_MIN` minutes. The output of a closed session is in `logs/transcripts/`, and its saved Claude conversation is in `logs/sessions/`.

## Close the finished sessions now

A finished session closes `CLOSE_AFTER_IDLE_MIN` minutes after it finishes. To close it before that time, run `/close-finished-sessions` in Claude Code, from the root of your clone.

To close them without Claude, run `./close-finished.sh` in your clone. To close one session, add its job, for example `./close-finished.sh mr-12-34`.

The script saves the output of each session to `logs/transcripts/`, as the poll does. Without a job, it also closes every idle untracked session at once. It does not close a session that needs you, or a session of a kind in `KEEP_OPEN`, before `RELEASE_LOCK_AFTER_MIN` minutes without activity. Close these sessions in Orca. If a poll runs, the script waits for at most 5 minutes.

## Turn on a watcher

1. Set its `ENABLE_*` key to `1` in `automations.local.conf`.

The first poll after that records the current events as handled and starts no sessions. From the second poll, the watcher starts a session for each new event.

## Turn a watcher on again after a pause

1. Delete the file of the watcher in `state/seen/`.
2. Set its `ENABLE_*` key to `1` in `automations.local.conf`.

If you keep the file, the watcher starts sessions for all the events from the pause.

## Run a watcher again on one event

1. Open the file of the watcher in `state/seen/`.
2. Delete the line of the event.

   For update-branch, the line is `<project id>-<MR iid>-<commit sha>`. For fix-pipeline, the line is `<project id>-<MR iid>-<pipeline id>`.

3. Wait for the next poll, or run `./dispatcher.sh`.

## Stop following a merged MR

The delivery watcher follows a merged MR until it reaches production. To stop it for one MR, for example an MR that never ships:

1. Delete `state/delivery/<project id>-<MR iid>.json`.

## Install the launchd job

1. In your clone, check the tools, the logins, and the runner:

   ```sh
   ./install.sh --check
   ```

2. If the check names a problem, fix it and run the check again.
3. Run the install script:

   ```sh
   ./install.sh
   ```

4. Make sure that the job runs, as [Make sure that the job runs](#make-sure-that-the-job-runs) describes.

The script writes `~/Library/LaunchAgents/local.automations.plist` and loads the job. The plist runs `dispatcher.sh` from your clone, with a `PATH` that holds the folder of each required tool. If a tool is missing, the script stops and names it.

If the job is already loaded, the script stops it and loads it again. If the plist is a symlink from an older installation, the script replaces it.

## Make sure that the job runs

The job runs once when it loads, and then every 5 minutes.

1. Run `launchctl print gui/$(id -u)/local.automations`, and read `last exit code`. Expect `0`.
2. Read the end of `logs/automations.log`. After the first run, expect one `First run of <watcher>` line for each enabled watcher.

If the exit code is not `0`, or the log shows an error, see [Troubleshooting](#troubleshooting).

## Apply a change to the job

1. Run `./install.sh` again.

Do this after you move the clone, or after you install a required tool in another folder. A change to the configuration or to `dispatcher.sh` needs no reload.

## Stop all the automations

1. Stop the job:

   ```sh
   launchctl bootout gui/$(id -u)/local.automations
   ```

The open sessions stay in Orca.

## Troubleshooting

An empty log is normal. The dispatcher writes a log line only for these events:

- A session starts, finishes, needs you, or closes.
- The dispatcher skips an event.
- An MR waits too long.
- A watcher runs for the first time.
- An error occurs.

If the dispatcher does not work as you expect, use these points:

- If Orca does not run, the dispatcher stops and tries again on the next poll.
- If no session starts and `state/runner-broken` exists, read the file. It holds the Orca answer that `runner.sh` did not understand.
- To see the result of the last run, use `launchctl print gui/$(id -u)/local.automations`, and read `last exit code`.
- If the log shows `command not found`, run `./install.sh` again. It writes the folders of the tools in [Choices and requirements](CONFIGURATION.md#choices-and-requirements) into the `PATH` of the job.
