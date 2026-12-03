# CLAUDE.md

agent-dispatcher is a zsh script that launchd runs every 5 minutes. It starts a Claude Code session in Orca for each new GitLab or Jira event. Read `docs/ARCHITECTURE.md` before you change `dispatcher.sh`.

## Rules

- Run `tests/run.zsh` after each change. All tests must pass.
- Add a `test_*` function for each change in behavior. See `docs/CONTRIBUTING.md`.
- Keep every Orca call in `runner.sh`. `dispatcher.sh` calls only the runner functions in `docs/CONFIGURATION.md#runner`.
- If you change a runner function, update its contract table in `docs/CONFIGURATION.md`.
- Put new configuration keys in `automations.conf` with a default value. Put values that are specific to one person only in `automations.local.conf.example`.
- When you change a behavior, update the document that describes it. The table in `docs/CONTRIBUTING.md` shows which document holds each topic.
- Write the documentation in plain English, as `docs/CONTRIBUTING.md` describes.
- Do not write to `state/` or `logs/` in this clone. The live launchd job uses them.
