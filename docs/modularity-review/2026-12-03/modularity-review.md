# Modularity Review

**Scope**: The automations repository: `dispatcher.sh`, `automations.conf`, `local.automations.plist` and `mr-review-watch.sh`. The review also covers the systems that the dispatcher integrates with: the Claude Code skills that the sessions run, the Orca CLI, the review bot, GitLab and Jira.
**Date**: 2026-12-03

## Executive Summary

The dispatcher polls GitLab and Jira every five minutes and starts a Claude Code session in Orca for each new event. Then it watches each session until the session finishes, and closes it. Inside the script, the [modularity](https://coupling.dev/posts/core-concepts/modularity/) is healthy. The watchers, the launcher, the reaper and the state files share a lot of knowledge. They share it at low [distance](https://coupling.dev/posts/dimensions-of-coupling/distance/), in one file, and that is [balanced](https://coupling.dev/posts/core-concepts/balance/). The problems are at the three boundaries to code that other people own and change often: the Orca CLI, the skills, and the review bot. At each boundary, the dispatcher depends on knowledge that no contract states. The plan to publish the repository for other people to adapt increases the distance at all three boundaries. The most important finding: the session lifecycle reads the JSON output of Orca in eight places without one adapter. Several of those reads fail in a way that starts duplicate sessions or releases the lock on an MR without a log line.

## Coupling Overview

| Integration | [Strength](https://coupling.dev/posts/dimensions-of-coupling/integration-strength/) | [Distance](https://coupling.dev/posts/dimensions-of-coupling/distance/) | [Volatility](https://coupling.dev/posts/dimensions-of-coupling/volatility/) | [Balanced?](https://coupling.dev/posts/core-concepts/balance/) |
| ----------- | ----------------------------------------------------------------------------------- | ----------------------------------------------------------------------- | --------------------------------------------------------------------------- | -------------------------------------------------------------- |
| Launcher, reaper, `branch_busy` -> Orca CLI | [Model](https://coupling.dev/posts/dimensions-of-coupling/integration-strength/): JSON shapes of six commands | High: third-party tool with its own releases | High: a young tool, high implementation volatility | No |
| Reaper (`finished_task`) -> final messages of the skills | [Functional](https://coupling.dev/posts/dimensions-of-coupling/integration-strength/), implicit | High: a separate skills repository, and the skills of adopters | High: 25 commits to these five skills in two months | No |
| Watchers and launcher -> skill names, arguments, invocation rules, triage marker | [Model](https://coupling.dev/posts/dimensions-of-coupling/integration-strength/), implicit | High | High | No |
| address-comments watcher -> review bot | [Model](https://coupling.dev/posts/dimensions-of-coupling/integration-strength/), partly implicit | High: a service of another team | Medium | No |
| `branch_busy` -> layout of the local clones and worktrees | [Model](https://coupling.dev/posts/dimensions-of-coupling/integration-strength/) | Medium: a convention of the tool that clones the repositories | Low | Tolerable |
| Watchers -> GitLab REST API, Jira through `twg` | [Contract](https://coupling.dev/posts/dimensions-of-coupling/integration-strength/) | High | Low | Yes |
| Watchers, launcher, reaper -> state files | [Model](https://coupling.dev/posts/dimensions-of-coupling/integration-strength/): key formats | Low: same file | Medium | Yes |
| `mr-review-watch.sh` -> `watch_pr_review` | [Functional](https://coupling.dev/posts/dimensions-of-coupling/integration-strength/): duplicated logic | Low: same repository | Low: no job runs the script | Low cohesion |

## Issue: The session lifecycle depends on the JSON shapes of Orca in eight places

**Integration**: Launcher, reaper and `branch_busy` -> Orca CLI
**Severity**: Critical

### Knowledge Leakage

The dispatcher knows the result shapes of seven Orca commands. The [integration strength](https://coupling.dev/posts/dimensions-of-coupling/integration-strength/) is [model coupling](https://coupling.dev/posts/dimensions-of-coupling/integration-strength/) to the output model of Orca:

- `agent launch`: `.result.outcome.handle`
- `terminal show`: `.result.terminal.connected`, `.exitCause` and `.agentWait`
- `terminal read`: `.result.terminal.tail[]`
- `terminal list`: `.result.terminals[].agentIdentity`, and `.lastOutputAt` in milliseconds
- `status`: `.result.runtime.reachable`
- `terminal wait`: the `tui-idle` state, and the meaning of a non-zero exit

The script also knows behavior that Orca does not document as a contract: "Orca keeps a record of a closed terminal for some time, with an exit cause". These reads are in five functions and in the check at the top level. The functions are `launch`, `close_job`, `branch_busy`, `finished_task` and `reap`.

### Complexity Impact

Each read has its own default for a failure, and the defaults do not agree. The result of a change in Orca is [unpredictable](https://coupling.dev/posts/core-concepts/complexity/) without a reread of the whole reap loop:

- `agent launch` can start a terminal and return no handle, for example after a renamed field. Then `launch` logs "returned no terminal" and returns 1. The event stays new, and the next poll starts one more session, every five minutes.
- If `terminal show` fails one time, for example on a timeout, `reap` treats the session as closed and deletes its job file. The terminal keeps running without a lock and without a transcript. The next event on the same MR can start a second session in the same worktree.
- If `.result.terminal` moves, the jq filter `.connected != false and .exitCause == null` is true for `null`. Every session then counts as alive for ever.
- If `agentWait` changes its name, the dispatcher never reports a permission prompt.

You named the session lifecycle as the main source of trouble. This issue matches that report.

### Cascading Changes

- An Orca upgrade that renames one field changes the behavior of one function, and no error shows which one.
- A new session state in Orca, such as a paused or a detached terminal, needs a change in `reap`, `branch_busy` and `close_job`.
- An adopter who runs a different Orca version, or who wants tmux or another runner, must edit six functions and understand the reap loop first.

### Recommended Improvement

Put an [anti-corruption layer](https://coupling.dev/posts/related-topics/domain-driven-design/) between the dispatcher and Orca. Move every Orca call into one file, `runner.sh`, that the dispatcher sources. Give it functions in the terms of the dispatcher:

- `session_start <prompt>`: prints a handle, or fails
- `session_state <handle>`: prints `working`, `waiting`, `idle`, `gone` or `unknown`
- `session_tail <handle> <lines>`
- `session_close <handle>`
- `agent_active_in <worktree>`

Make `unknown` a separate state. On `unknown`, `reap` keeps the job file and tries again on the next poll. Only `gone` releases the lock. At the start of each poll, make sure that the expected fields exist in `orca status`. If they do not exist, send one notification and stop.

This lowers the strength from model coupling on the Orca output to a [contract](https://coupling.dev/posts/dimensions-of-coupling/integration-strength/) that the dispatcher owns. The distance to Orca stays the same, so the [balance](https://coupling.dev/posts/core-concepts/balance/) improves. The cost is one more file and one level of indirection in a script of about 450 lines. The cost is worth it, because Orca is the most volatile dependency and the main source of trouble. The same seam lets an adopter replace the runner.

## Issue: The end of a session is inferred from free text

**Integration**: Reaper (`finished_task`) -> final messages of the skills
**Severity**: Significant

### Knowledge Leakage

The Haiku system prompt in `dispatcher.sh` holds a rule. By that rule, if the last message asks no question and does not say that the task failed, the session is finished. Its input is the last 60 non-empty lines of the terminal screen, which is the wording that each skill picks for its final report. The skill knows exactly whether it finished. The dispatcher guesses the same fact again from the text. That is [functional coupling](https://coupling.dev/posts/dimensions-of-coupling/integration-strength/), and it is implicit: no skill knows that a classifier reads its last message.

### Complexity Impact

When the model call fails, the default is `INPUT`, which is safe. But a wrong `DONE` closes a session that waits for your answer after `CLOSE_AFTER_IDLE_MIN`, and only the transcript shows what happened. The answer depends on three things outside the repository: the wording of each skill, the model version, and how the terminal renders and wraps the text. The skills changed 25 times in two months, and each change can move the classifier without a change in this repository. Each finished session also costs one model call.

### Cascading Changes

The system prompt already has a clause for one case: a message that lists next steps or open issues for other people, such as the author of a merge request. That clause shows that the wording of a skill already forced a change in the dispatcher. Every new kind of final message can force another one. Adopters bring their own skills, and they inherit a classifier tuned to yours.

### Recommended Improvement

Replace the inference with an explicit [published contract](https://coupling.dev/posts/dimensions-of-coupling/integration-strength/). Each skill ends with one fixed status line, for example `AUTOMATION-STATUS: done`, `needs-input` or `failed`. If the line exists, the dispatcher reads it. If the line does not exist, the dispatcher falls back to the classifier.

Contract coupling across a high distance is balanced. The cost is a change in each skill that the dispatcher starts, and adopters must add the line to their own skills. The fallback lets them adopt it one skill at a time.

## Issue: The protocol for starting skills is hard-coded in the dispatcher

**Integration**: Watchers and launcher -> skills
**Severity**: Significant

### Knowledge Leakage

The dispatcher holds this knowledge about the skills, in code and not in configuration:

- The skill names: `STEP_COMMAND`, `/pr-review` and `/triage-work-item`.
- The argument grammar: `<url> comments-only`.
- The rule that a skill with `disable-model-invocation` starts only from a prompt that is its bare slash command, so `/pr-review` can never be chained.
- The sentence that chains skills: "Run `…`, then run `…`."
- The marker `Triaged with`, which tells the triage watcher that a work item is done. The triage skill writes it from its `SKILL.md` and from two templates. The dispatcher matches it in its JQL.

This is [model coupling](https://coupling.dev/posts/dimensions-of-coupling/integration-strength/), and most of it is implicit. Nothing in the skills repository says that the dispatcher depends on these details.

### Complexity Impact

A new wording for the attribution line in the triage templates is a small text edit of the kind that happens often. It breaks the check without an error: the JQL finds no triaged work items, so the watcher triages again an item that another person already triaged. If `disable-model-invocation` goes on another skill, its chained prompt stops working, and the session waits with no error.

### Cascading Changes

- Each change in the skills repository needs a check against `dispatcher.sh`.
- Adopters use other skill names, other arguments and other markers. They must edit the code of the dispatcher, not its configuration, and then merge each later update by hand.

### Recommended Improvement

Move the protocol into the configuration as an explicit table:

- One command template for each step, for example `STEP_COMMAND_rebase='/update-branch {url}'` and `PR_REVIEW_COMMAND='/pr-review {url} comments-only'`.
- A flag for each command that says whether the dispatcher can chain it.
- `TRIAGE_DONE_MARKER='Triaged with'`.

Keep the order of the steps in code. "A rebase starts a new pipeline" is knowledge about GitLab that belongs to the dispatcher, not to a skill. In the triage skill, add one sentence that names the attribution prefix as an interface that other tools match. Then the knowledge is explicit on both sides.

This lowers the strength to [contract coupling](https://coupling.dev/posts/dimensions-of-coupling/integration-strength/). The cost is more configuration keys. Adopters need those keys in any case.

## Issue: The address watcher depends on the note format and editing habit of the review bot

**Integration**: address-comments watcher -> review bot
**Severity**: Significant

### Knowledge Leakage

The marker and the user name of the bot are now in the configuration, which makes part of the knowledge explicit. Three assumptions stay implicit:

- The bot edits one summary note while it reviews. `SETTLE_MIN` exists for that habit.
- The summary is a note that is not a system note, and its body starts with the marker.
- The latest `updated_at` of that note identifies one review.

The bot belongs to another team, so the [socio-technical distance](https://coupling.dev/posts/dimensions-of-coupling/distance/) is high.

### Complexity Impact

The bot can change its marker, or post a new note for each review. Then the watcher stops its reaction to bot reviews, and it writes no log line. You notice only that review comments stay open.

### Cascading Changes

A change to the bot needs a change to the configuration, or to the jq filter in `address_rows`. Nobody on the bot team knows that this dependency exists. The [volatility](https://coupling.dev/posts/dimensions-of-coupling/volatility/) is medium, because the bot is an in-house AI tool that still evolves.

### Recommended Improvement

Make the failure visible. Look for an MR where the bot posted notes, but no note matches the marker. For that MR, write one log line and send one notification. Ask the owners of the bot whether the marker is a supported interface. If the bot can also set a label or post a commit status, react to that instead, because it is a contract. The cost is a few lines of jq.

## Issue: An unused copy of the pr-review watcher

**Integration**: `mr-review-watch.sh` -> `watch_pr_review`
**Severity**: Minor

### Knowledge Leakage

`mr-review-watch.sh` repeats the logic of `watch_pr_review`: the reachability check for Orca, the To-Do query and the first-run rule for the seen file. It keeps its state in another folder. Its logic is already different from the dispatcher: it reviews draft MRs, and it starts Orca without `--surface terminal`. This is [functional coupling](https://coupling.dev/posts/dimensions-of-coupling/integration-strength/) through duplication.

### Complexity Impact

No job runs the script, so it does no harm on your machine. In a public repository it looks like a supported second entry point, and an adopter can install both and get two reviews for each request.

### Cascading Changes

A fix to `watch_pr_review` does not reach the copy, so the two drift further apart.

### Recommended Improvement

Delete `mr-review-watch.sh` before the first commit. The repository has no history yet, so the delete loses nothing that git tracks.

## Integrations That Are Balanced

- **The parts inside `dispatcher.sh`** share the state key formats, the lock names and the step names. The strength is high, but the distance is low, because one file holds all of it. That is high cohesion, and it is balanced. Split the file only along the seams named above, Orca and the skill protocol. A split by watcher increases distance and does not lower strength.
- **`branch_busy`** assumes that a clone sits at `GITLAB_ROOT/<project path without GITLAB_GROUP>`. That is model coupling to the layout of the clone tool, but the layout rarely changes, and the check fails open: without a clone, the MR counts as not busy. This is tolerable. Mention the layout in the README for adopters.
- **GitLab and Jira** are documented, versioned APIs. This is contract coupling with low volatility.

---

_This analysis was performed using the [Balanced Coupling](https://coupling.dev) model by [Vlad Khononov](https://vladikk.com)._
