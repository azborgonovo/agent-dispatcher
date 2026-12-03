# CLAUDE.md

agent-dispatcher is a zsh script that launchd runs every 5 minutes. It starts a Claude Code session in Orca for each new GitLab or Jira event. Read `docs/ARCHITECTURE.md` before you change `dispatcher.sh`.

## Rules

- Run `tests/run.zsh` after each change. All tests must pass.
- Add a `test_*` function for each change in behavior. See `docs/CONTRIBUTING.md`.
- Keep every Orca call in `runner.sh`. `dispatcher.sh` calls only the runner functions in `docs/CONFIGURATION.md#runner`.
- If you change a runner function, update its contract table in `docs/CONFIGURATION.md`.
- Put new configuration keys in `automations.conf` with a default value. If the value of a key belongs to one person or one company, put the key in `automations.local.conf.example` with a placeholder value.
- When you change a behavior, update the document that describes it. The table in `docs/CONTRIBUTING.md` shows which document holds each topic.
- Write the documentation in plain English, as `docs/CONTRIBUTING.md` describes.
- Do not write to `state/` or `logs/` in this clone. The live launchd job uses them.

## No personal or company data

This repository is public. Never commit data that belongs to a person, a team, or a company. This rule applies to code, tests, documentation, and commit messages.

- Do not commit real names, user names, email addresses, GitLab groups, project paths, Jira keys, Jira queries, bot names, hostnames, or tokens.
- Do not commit absolute paths that contain a user name or an organization name, such as `/Users/<name>/` or `~/code/<organization>/`.
- Put each real value in `automations.local.conf`. Git ignores this file.
- In tracked files, use placeholders, such as `my-group`, `review-bot`, `PROJ`, `gitlab.example`, and `~/code/agent-dispatcher`.
- Before you commit, read the staged diff. If you find a real value, replace it with a placeholder.

There are two exceptions:

- The copyright line in `LICENSE`.
- Links to the public repositories of the owner on `github.com/azborgonovo`, such as `ai-skills`.
