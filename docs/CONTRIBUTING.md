# Contributing

This document explains how to change the code and the documentation of agent-dispatcher.

## Run the tests

```sh
tests/run.zsh
```

The command runs every `tests/*.test.zsh` file. If a test fails, the command exits with 1.

The tests use fake `orca`, `claude`, `glab` and `twg` commands from `tests/fake-bin/`. As a result, the tests need no network and start no session.

## How the tests work

Each test file sources `tests/lib.zsh` and ends with `run_tests`. `run_tests` runs each `test_*` function in its own subshell, with these conditions:

- `AGENT_DISPATCHER_DATA` points to a new temporary folder. The dispatcher writes its state and logs there.
- The fake commands come first in the `PATH`.
- `dispatcher.sh` is sourced, so the test can call its functions. A sourced dispatcher does not poll.
- The output of the dispatcher goes to `$DATA_DIR/output`, and notifications go to `$DATA_DIR/notifications`.

The fake `orca` prints a canned answer from `$FAKE_ORCA/<command>.json`, for example `terminal-show.json`. An answer in `<command>.<n>.json`, for example `terminal-show.1.json`, replaces it for the nth call of the command. Use `orca_answer` in `tests/lib.zsh` to write an answer. Each call to the fake `orca` is added to `$FAKE_ORCA/calls`.

`tests/lib.zsh` also has assertion functions, such as `assert_eq`, `assert_exists` and `assert_contains`.

## Add a test

1. Find the test file for the part that you change, for example `tests/launch.test.zsh`.
2. Add a function whose name starts with `test_` and says what it proves.
3. Run `tests/run.zsh`.

## Change the runner contract

`runner.sh` is the only file that calls Orca. If you change a function that `dispatcher.sh` calls, update the contract table in [CONFIGURATION.md](CONFIGURATION.md#runner). Other people write their own `runner.sh` against that table.

## Commits

Use [Conventional Commits](https://www.conventionalcommits.org/). Write the description in the past tense, and say why you made the change:

```
fix: removed redundant token refresh to prevent race condition on concurrent requests
```

## Documentation

Write the documentation in plain English:

- Keep each sentence short: at most 20 words in a procedure, and 25 words in a description.
- Use the imperative in a procedure: "Delete the file."
- Use simple tenses and the active voice.
- Use one word for one thing in all the documents. For example, the documents call the files `automations.conf` and `automations.local.conf` "the configuration".

Put each topic in its document:

| Topic | Document |
|---|---|
| What the tool is, and how to start | `README.md` |
| How the dispatcher works | `docs/ARCHITECTURE.md` |
| Choices, requirements, configuration keys, and replaceable tools | `docs/CONFIGURATION.md` |
| Procedures and troubleshooting | `docs/OPERATIONS.md` |
| Tests and conventions | `docs/CONTRIBUTING.md` |

When you change a behavior, update the document that describes it in the same commit.
