# Modularity Improvement Plan

**Source**: [modularity-review.md](modularity-review.md), 2026-12-03
**Scope**: `dispatcher.sh`, `automations.conf`, `mr-review-watch.sh` and `README.md`.

## Goal

Lower the integration strength at the three boundaries that the review marks as unbalanced: Orca, the skills, and the review bot. Keep everything else in `dispatcher.sh`, because the review finds the inside of the file balanced. Do not split the file by watcher.

## Constraint: the dispatcher owns every contract

Adopters bring their own skills and their own review bot. The plan cannot require a change to a skill or to a bot. Some recommendations of the review edit a skill or ask the bot team for a new signal. Each of them becomes a contract that the dispatcher defines and the configuration fills in:

- The review asks for a status line in each skill. This plan makes the end-of-session check a dispatcher component with a configurable status pattern, and keeps the classifier as the default.
- The review asks for a sentence in the triage skill. This plan makes the marker a configuration key and documents it in the README.
- The review asks the bot team about a label or a commit status. This plan makes the bot signal configurable and makes a mismatch visible.

## Order of the work

| Phase | Review issue | Severity | Depends on |
| ----- | ------------ | -------- | ---------- |
| 0. Baseline | Unused copy of the pr-review watcher | Minor | none |
| 1. Test setup | (enables the rest) | none | 0 |
| 2. Runner adapter for Orca | Session lifecycle depends on Orca JSON | Critical | 1 |
| 3. Skill protocol in configuration | Protocol is hard-coded | Significant | 1 |
| 4. Outcome check owned by the dispatcher | End of session inferred from free text | Significant | 2 |
| 5. Visible bot drift | Address watcher depends on the bot | Significant | 1 |
| 6. README for adopters | All | none | 2 to 5 |

Phases 3 and 5 do not depend on phase 2. After phase 1, do them in any order. Each phase is one commit, so each one is easy to revert.

## Phase 0: Baseline

The repository has no commits yet, and the review asks for the delete before the first commit.

1. Delete `mr-review-watch.sh`.
2. If `~/Library/LaunchAgents/local.mr-review-watch.plist` exists, unload it and delete it.
3. Make the first commit of the remaining files. Every later phase then has a diff.

## Phase 1: Test setup

The dispatcher has no tests. Phase 2 changes how the reaper reads every session, so you need a way to replay Orca answers without Orca.

1. Wrap the top-level code (`dispatcher.sh:440-451`) in a `main` function. Call `main` from the file only on a direct run. A test that sources the file must not run it.
2. Let an environment variable override the base folder for `state/` and `logs/`. A test then writes to a temporary folder.
3. Add `tests/fake-bin/orca`: a zsh script that prints a canned JSON file for each subcommand and exits with a canned code. A test puts `tests/fake-bin` first on `PATH`.
4. Add `tests/reap.test.zsh`. It writes a job file, sets the fake answers, runs `reap`, and checks the job file and the log. Cover today's behavior first, the known bugs included. Phase 2 then changes those tests from "shows the bug" to "shows the fix".

Keep the tests in plain zsh. bats runs bash, and the dispatcher uses zsh features.

## Phase 2: Runner adapter for Orca (critical)

Move every Orca call into `runner.sh`, which `dispatcher.sh` sources. The dispatcher then knows only the states that it owns, not the Orca output model.

### Call sites to move

| Line | Function | Orca command | Replacement |
| ---- | -------- | ------------ | ----------- |
| 49 | `close_job` | `terminal read` | `session_tail` |
| 51 | `close_job` | `terminal close` | `session_close` |
| 79-89 | `launch` | `agent launch` | `session_start` |
| 122-124 | `branch_busy` | `terminal list` | `agent_idle_minutes_in` |
| 384-385 | `finished_task` | `terminal read` | `session_tail` |
| 400-401, 408 | `reap` | `terminal show` | `session_state` |
| 413 | `reap` | `terminal wait` | `session_state` |
| 440 | top level | `status` | `runner_ready` |

### The runner interface

- `runner_ready`: returns 0 for a reachable Orca whose `orca status` has the expected fields. Otherwise it prints the reason.
- `session_start <worktree> <prompt>`: prints a handle, or fails with the Orca output on stderr.
- `session_state <handle>`: prints exactly one of `working`, `waiting`, `idle`, `gone` or `unknown`.
- `session_tail <handle> <lines>`: prints the last lines of the screen.
- `session_close <handle>`
- `agent_idle_minutes_in <worktree>`: prints the minutes since the last output of an agent terminal. Without an agent in the worktree, it prints nothing.

### Rules for `session_state`

- `orca terminal show` fails, or `.result.terminal` is absent: `unknown`. This fixes two bugs: a `null` terminal no longer counts as alive for ever, and one timeout no longer releases the lock.
- `connected == false`, or `exitCause` is set: `gone`.
- `agentWait` is set: `waiting`.
- `terminal wait --for tui-idle` succeeds: `idle`. Otherwise `working`.

Before you write this function, read the exit codes of `terminal wait` in the Orca CLI documentation (the `orca-cli` skill). If Orca separates a timeout from an error, map the error to `unknown`.

### Changes in the dispatcher

1. `reap`: on `unknown`, keep the job file and record `unknown_since` in it. Log one line per job. When the state stays `unknown` for `JOB_TIMEOUT_MIN`, send one notification. Only `gone` deletes the job file.
2. `launch`: a `session_start` that succeeds but prints no handle means that Orca changed its output. A terminal can then run without a lock. Write `state/runner-broken` with the Orca output and send one notification. While that file exists, start no session. Delete the file after you fix the adapter. This stops the new session every five minutes.
3. Top level: when `runner_ready` fails, log the reason. For a missing field, also notify one time. An unreachable runtime needs only the log line.

### Tests

Add one test for each state rule and for each of the four failure cases in the review. Each test uses the fake `orca`.

## Phase 3: Skill protocol in configuration

### In `automations.conf`

```zsh
# {url} is the URL of the MR or work item.
STEP_COMMAND_rebase='/update-branch {url}'
STEP_COMMAND_fix='/fix-failing-pipeline {url}'
STEP_COMMAND_address='/address-pr-comments {url}'
PR_REVIEW_COMMAND='/pr-review {url} comments-only'
TRIAGE_COMMAND='/triage-work-item {url}'
# A skill with disable-model-invocation starts only from its bare slash command, so the dispatcher cannot chain it.
UNCHAINABLE_STEPS=()
# Your triage skill writes this text in its Jira comment. The watcher skips a work item with such a comment.
TRIAGE_DONE_MARKER='Triaged with'
```

### In `dispatcher.sh`

1. Replace `STEP_COMMAND` (`dispatcher.sh:253`) and the literals on lines 152, 361 and 368 with the configuration keys. Add one function that fills in `{url}`.
2. Keep `STEP_WATCHER`, `STEP_LIMIT` and the order of the steps in `watch_mrs` in code. "A rebase starts a new pipeline" is GitLab knowledge.
3. For a step in `UNCHAINABLE_STEPS`, start the step alone and leave the events of the later steps unseen. The next poll picks them up.
4. At startup, check each key. For an empty key or a key with no `{url}`, log a clear line and stop.

## Phase 4: Outcome check owned by the dispatcher

The skills stay as they are. The dispatcher owns the decision "finished or needs you" and makes it explicit and replaceable.

### In `automations.conf`

```zsh
# A line in the session that states the outcome. Leave it empty if your skills print no such line.
# The first capture group must be done, needs-input or failed.
OUTCOME_PATTERN=
# The model and the instructions that classify the end of a session when no outcome line exists.
OUTCOME_MODEL=haiku
OUTCOME_PROMPT_FILE="${0:A:h}/outcome-prompt.txt"
```

### In `dispatcher.sh`

1. Move the system prompt (`dispatcher.sh:388`) to `outcome-prompt.txt`. Adopters tune it for their own skills without an edit to the code.
2. Rename `finished_task` to `session_outcome`. It reads `session_tail` and prints `done`, `needs-input` or `failed`.
3. When `OUTCOME_PATTERN` is set and the last match exists, use the match. Otherwise call the classifier, as today. A failed classifier call gives `needs-input`, as today.
4. `needs-input` and `failed` call `needs_you`.
5. Log which path decided, with the first words of the last message. A wrong `DONE` then shows in the log, not only in the transcript.

This does not remove the inference. It moves the inference behind one function that the dispatcher owns, and it gives an adopter with a status line a contract path.

Optional, after phase 2: a probe in the runner. When a session is idle, `session_ask <handle>` sends one fixed question, and the session answers with one outcome word. The session knows its outcome, so this removes the guess.

Orca 1.4.257 supports the probe. A live test on 2026-12-03 sent a line to a shell terminal with `orca terminal send --terminal <handle> --text <text> --enter --json` and read the output back. For a recognized agent, the help of `terminal send` says:

- With `--enter`, Orca pastes the text as one prompt and makes Escape bytes inert.
- `--wait-submit <seconds>` reports whether the prompt started a turn. It never sends the text again.
- After a transport failure, `--retry-request <id>` sends the same request again without a duplicate.

A second test on 2026-12-03 sent the probe to two Claude Code sessions (v2.1.335, Opus 5.5). Both sessions started with `orca agent launch`, as in `launch`. The probe text:

```text
AUTOMATION PROBE. Do not start, continue or change any work. Reply with exactly one line and nothing else: "OUTCOME: done" if you finished your task, "OUTCOME: needs-input" if you wait for an answer or approval from the user, or "OUTCOME: failed" if you could not do your task.
```

| Session | Answer | After the probe |
| ------- | ------ | --------------- |
| Finished a one-word task | `OUTCOME: done` | Idle, no new work |
| Asked a question and waited | `OUTCOME: needs-input` | The answer "Dutch" got "Hallo", so the open question stayed open |

For both prompts, `--wait-submit 10` reported the stages `input_accepted` and `turn_started`. `agentWait` stayed `null` in the waiting session. A question in plain text does not set it, so `session_state` cannot detect such a question without the probe or the classifier.

Limits of the test:

- It used one-line tasks, not a real skill run with a long final report.
- Each probe adds one turn to the transcript. In a session that waits, the open question is no longer the last message on the screen.
- `failed` was not tested.

To use the probe, add `session_ask <handle> <text>` to the runner. It sends with `--enter --wait-submit`, waits for `tui-idle`, and reads the last `OUTCOME:` line. When the session gives no valid line, fall back to the classifier.

## Phase 5: Visible bot drift

The bot stays as it is. The dispatcher makes its assumptions explicit and reports a mismatch.

1. In the jq filter of `address_rows` (`dispatcher.sh:233-248`), emit one more row type, `bot-unmatched-<pid>-<iid>`. The condition: the MR has notes by `BOT_USERNAME`, but no note starts with `BOT_SUMMARY_MARKER`.
2. In `watch_mrs`, handle that row with a log line and one notification. Then mark it seen, so that it fires one time per MR.
3. In `automations.conf`, describe the three assumptions next to the bot keys: one summary note per review, a body that starts with the marker, and edits for the length of `SETTLE_MIN`.

## Phase 6: README for adopters

Add a section for each of these contracts:

- The runner interface of phase 2. An adopter can replace Orca with tmux or another runner.
- The skill command keys and `TRIAGE_DONE_MARKER` of phase 3. The adopter's triage skill must write the marker.
- The outcome check of phase 4: the classifier by default, and `OUTCOME_PATTERN` for skills that print an outcome line.
- The clone layout that `branch_busy` expects: `GITLAB_ROOT/<project path without GITLAB_GROUP>`. Without a clone, an MR counts as not busy.
- The bot assumptions of phase 5, and the notification for a marker that stops matching.

## Out of scope

- Changes to skills or to the review bot. Other people use their own.
- A split of `dispatcher.sh` by watcher. The review shows that a split raises distance and does not lower strength.
- Changes to the GitLab and Jira integrations. They are contract coupling with low volatility.
