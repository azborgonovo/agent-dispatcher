source ${0:A:h}/lib.zsh

load_status() { source "$TESTS_DIR/../status.sh"; }
session() { jq -r --arg job "$1" ".[] | select(.job == \$job) | .$2" <<< "$(sessions_json)"; }

test_working_session_shows_working() {
  load_status
  make_job mr-1-1 rebase
  terminal_show '{"connected": true, "exitCause": null}'
  orca_answer terminal-wait '{"ok": false, "error": {"code": "timeout"}}' 1
  assert_eq "$(session mr-1-1 status)" working
}

test_permission_prompt_shows_needs_you() {
  load_status
  make_job mr-1-1 rebase
  terminal_show '{"connected": true, "exitCause": null, "agentWait": "permission"}'
  assert_eq "$(session mr-1-1 status)" "needs you"
}

test_idle_session_that_asked_you_shows_needs_you() {
  load_status
  make_job mr-1-1 rebase "{\"idle_since\": $(( EPOCHSECONDS - 600 )), \"needs_input\": true}"
  idle_terminal
  assert_eq "$(session mr-1-1 status)" "needs you"
  assert_eq "$(session mr-1-1 detail)" "closes in $(( RELEASE_LOCK_AFTER_MIN - 10 )) min without activity"
}

test_answered_session_at_work_shows_working() {
  load_status
  make_job mr-1-1 rebase "{\"idle_since\": $EPOCHSECONDS, \"needs_input\": true}"
  terminal_show '{"connected": true, "exitCause": null}'
  orca_answer terminal-wait '{"ok": false, "error": {"code": "timeout"}}' 1
  assert_eq "$(session mr-1-1 status)" working
}

test_idle_session_before_the_poll_shows_idle() {
  load_status
  make_job mr-1-1 rebase
  idle_terminal
  assert_eq "$(session mr-1-1 status)" idle
}

test_finished_session_shows_when_it_closes() {
  load_status
  make_job mr-1-1 rebase "{\"idle_since\": $(( EPOCHSECONDS - 600 ))}"
  idle_terminal
  assert_eq "$(session mr-1-1 status)" finished
  assert_eq "$(session mr-1-1 detail)" "closes in $(( CLOSE_AFTER_IDLE_MIN - 10 )) min"
}

test_finished_session_of_a_kept_kind_shows_kept_open() {
  load_status
  make_job mr-1-1 address "{\"idle_since\": $EPOCHSECONDS}"
  idle_terminal
  assert_eq "$(session mr-1-1 detail)" "kept open, closes in $RELEASE_LOCK_AFTER_MIN min without activity"
}

test_closed_terminal_shows_gone() {
  load_status
  make_job mr-1-1 rebase
  terminal_show '{"connected": false, "exitCause": {"kind": "operator_close"}}'
  assert_eq "$(session mr-1-1 status)" gone
}

test_no_answer_from_the_runner_shows_unknown() {
  load_status
  make_job mr-1-1 rebase
  assert_eq "$(session mr-1-1 status)" unknown
}

test_session_shows_its_trigger_command_and_target() {
  load_status
  make_job mr-1-1 fix '{"command": "/fix-failing-pipeline x", "trigger": "pipeline 9 failed: lint"}'
  assert_eq "$(session mr-1-1 command)" "/fix-failing-pipeline x"
  assert_eq "$(session mr-1-1 trigger)" "pipeline 9 failed: lint"
  assert_eq "$(session mr-1-1 target)" "p!1"
}

test_job_without_command_or_trigger_shows_a_dash() {
  load_status
  make_job mr-1-1 rebase
  assert_eq "$(session mr-1-1 command)" -
  assert_eq "$(session mr-1-1 trigger)" -
}

test_work_item_target_is_its_key() {
  load_status
  assert_eq "$(target_name https://jira.example/browse/PROJ-7)" PROJ-7
}

test_sessions_are_sorted_by_start() {
  load_status
  make_job mr-2-2 rebase "{\"started\": $(( EPOCHSECONDS - 60 ))}"
  make_job mr-1-1 rebase "{\"started\": $(( EPOCHSECONDS - 120 ))}"
  assert_eq "$(sessions_json | jq -r 'map(.job) | join(",")')" "mr-1-1,mr-2-2"
}

test_session_without_a_tab_shows_hidden() {
  load_status
  make_job mr-1-1 rebase
  terminal_show '{"connected": true, "exitCause": null, "orphaned": true}'
  orca_answer terminal-wait '{"ok": true}'
  assert_eq "$(session mr-1-1 status)" hidden
}

test_untracked_session_shows_not_tracked() {
  load_status
  make_job mr-1-1 rebase
  idle_terminal
  terminals term_1:0 term_9:3
  assert_eq "$(jq -r '[.[] | select(.status == "not tracked") | .target] | join(",")' <<< "$(sessions_json)")" \
    "Title of term_9"
  assert_contains <(print_table "$(sessions_json)") "Title of term_9"
}

test_status_changes_no_job_file() {
  load_status
  make_job mr-1-1 rebase
  idle_terminal
  screen "Done."
  local before=$(<$JOBS/mr-1-1.json)
  sessions_json > /dev/null
  assert_eq "$(<$JOBS/mr-1-1.json)" "$before"
  assert_not_contains "$FAKE_ORCA/calls" "terminal close"
}

test_empty_list_says_no_open_sessions() {
  load_status
  assert_eq "$(print_table "$(sessions_json)")" "No open sessions"
}

test_tail_reads_the_session_of_the_job() {
  load_status
  make_job mr-1-1 rebase
  screen "line one" "line two"
  assert_eq "$(tail_job mr-1-1 50)" $'line one\nline two'
  assert_contains "$FAKE_ORCA/calls" "terminal read --terminal term_1 --limit 50"
}

run_tests
