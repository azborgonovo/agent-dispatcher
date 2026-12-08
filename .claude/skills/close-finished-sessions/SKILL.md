---
name: close-finished-sessions
description: >
  Closes the finished Claude sessions that agent-dispatcher started, now, in place of
  CLOSE_AFTER_IDLE_MIN minutes after they finish. It saves the output of each session to
  logs/transcripts/ first, as the poll does. It never closes a session that needs the user or a
  session of a KEEP_OPEN kind. Use when the user asks to close, clear, or clean up finished
  dispatcher sessions, or the Orca tabs that the automations left open. The user does not have
  to say "dispatcher", as in "close the done sessions" or "clear out Orca".
---

Run every command from the root of the clone of agent-dispatcher. Close sessions only with `./close-finished.sh`. Do not call `orca` or change a file in `state/`, because the launchd job owns them.

## Close the sessions

1. If the user names one session, find its job in `./status.sh --json`, for example `mr-12-34`. Run `./close-finished.sh <job>`.
2. Otherwise, run `./close-finished.sh`. It closes every finished session, and every idle session in the automations worktree that no job owns.

The script prints one `Closed the <kind> session for <url>` or `Closed the untracked session "<title>"` line for each closed session, or `No finished sessions to close`. If it prints `Waiting for the poll to finish`, it waits for at most 5 minutes.

## Report

1. Give the number of closed sessions, with the target of each one.
2. Run `./status.sh` and show the sessions that stay open, with their status.
3. Some sessions stay open because they need the user, or their kind is in `KEEP_OPEN`. Tell the user to close these in Orca.
