# agent-dispatcher

agent-dispatcher is a macOS tool. It watches GitLab and Jira, and starts a Claude Code session in Orca for each new event. Each session runs one of your skills on one merge request (MR) or one Jira work item. A skill is a saved prompt that Claude runs as a slash command. You find the sessions in Orca, and you read or answer them there.

## What it does

The dispatcher is a zsh script. launchd runs it every 5 minutes on macOS. On each run, it looks for these events:

| Event | Default skill |
|---|---|
| Somebody requests your review on an MR. | `/pr-review` |
| An MR assigned to you needs a rebase, has conflicts, or is far behind its target. | `/update-branch` |
| The latest pipeline of an MR assigned to you failed. | `/fix-failing-pipeline` |
| A person or a review bot leaves review comments on an MR assigned to you. | `/address-pr-comments` |
| A Jira work item that your query finds has no triage comment. | `/triage-work-item` |
| An MR assigned to you merged. The dispatcher follows it until it reaches production, and tells you when it is stuck before production. | None. Set `VERIFY_COMMAND` to check the change in production. |

The default skills come from [ai-skills](https://github.com/azborgonovo/ai-skills). The dispatcher only starts the sessions, and the skills do the work. Without these skills, or your own skills in their place, the sessions do nothing useful.

For each new event, the dispatcher starts a session with the skill. When the session finishes, the dispatcher sends a macOS notification. Some time later, it closes the session. When the session asks you a question, the dispatcher sends a "needs you" notification and keeps the session open.

An MR or a work item has at most one session at a time. The dispatcher does not start a session for an MR that has your own uncommitted work.

To see the open sessions, run `/dispatched-sessions` in Claude Code, or `./status.sh` in a terminal. To close the finished sessions now, run `/close-finished-sessions`, or `./close-finished.sh`.

## Get started

You need macOS and the tools in [Choices and requirements](docs/CONFIGURATION.md#choices-and-requirements).

To let Claude Code do the setup, start Claude Code in your clone and run `/setup-dispatcher`. The skill checks the tools and finds your values. It also writes the configuration, and it asks before it loads the launchd job. Use the same skill later to adapt the dispatcher, for example to use your own skills or another runner.

To do the setup yourself, follow these steps:

1. Clone this repository to any folder, for example `~/code/agent-dispatcher`.

2. Make a local configuration file:

   ```sh
   cp automations.local.conf.example automations.local.conf
   ```

3. In `automations.local.conf`, set your GitLab group, your review bot, and your Jira query.
4. Install the skills. For the defaults, install the `code-review`, `git-workflow`, and `planning` plugins from [ai-skills](https://github.com/azborgonovo/ai-skills#as-claude-code-plugins). For your own skills, set the command keys in `automations.local.conf`.
5. In `automations.local.conf`, set `ENABLE_*` to `0` for each watcher that you do not want.
6. Create the Orca worktree at `~/code/gitlab.automations`, or set `AUTOMATIONS_WORKTREE` to another worktree.
7. Install the launchd job, as [Install the launchd job](docs/OPERATIONS.md#install-the-launchd-job) describes. First run `./install.sh --check`, then `./install.sh`.

The first run of each watcher records the current events as handled, and it starts no session. From the second run, each new event starts a session.

## Documentation

- [Configuration](docs/CONFIGURATION.md): the choices and requirements, every configuration key, and how to use your own runner, skills, and review bot.
- [Operations](docs/OPERATIONS.md): how to turn watchers on and off, run an event again, stop the job, and fix problems.
- [Architecture](docs/ARCHITECTURE.md): how the watchers, sessions, locks, and state files work.
- [Contributing](docs/CONTRIBUTING.md): how to run the tests and change the code.

## License

MIT. See [LICENSE](LICENSE).
