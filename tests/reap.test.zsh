source ${0:A:h}/lib.zsh

test_closed_terminal_releases_the_lock() {
  make_job mr-1-1 rebase
  terminal_show '{"connected": false, "exitCause": {"kind": "operator_close"}}'
  reap
  assert_missing "$JOBS/mr-1-1.json"
  assert_contains "$DATA_DIR/output" "was closed"
}

test_working_session_keeps_its_lock() {
  make_job mr-1-1 rebase
  terminal_show '{"connected": true, "exitCause": null}'
  orca_answer terminal-wait '{"ok": false, "error": {"code": "timeout"}}' 1
  reap
  assert_eq "$(job_field mr-1-1 idle_since)" null
}

test_permission_prompt_needs_you() {
  make_job mr-1-1 rebase
  terminal_show '{"connected": true, "exitCause": null, "agentWait": "permission"}'
  reap
  assert_eq "$(job_field mr-1-1 needs_input)" true
  assert_contains "$DATA_DIR/notifications" "needs you"
}

test_finished_session_becomes_idle() {
  make_job mr-1-1 rebase
  idle_terminal
  screen "Done."
  FAKE_CLAUDE_REPLY=DONE reap
  [[ $(job_field mr-1-1 idle_since) != null ]] || fail "idle_since not set"
  assert_contains "$DATA_DIR/notifications" "finished"
}

test_question_needs_you() {
  make_job mr-1-1 rebase
  idle_terminal
  screen "Which one?"
  FAKE_CLAUDE_REPLY=INPUT reap
  assert_eq "$(job_field mr-1-1 needs_input)" true
}

test_idle_session_closes_after_the_delay() {
  make_job mr-1-1 rebase "{\"idle_since\": $(( EPOCHSECONDS - CLOSE_AFTER_IDLE_MIN * 60 - 1 ))}"
  idle_terminal
  screen "line one"
  closing_terminal
  reap
  assert_missing "$JOBS/mr-1-1.json"
  assert_contains $TRANSCRIPTS/mr-1-1-*.txt "line one"
}

test_closing_a_session_closes_its_whole_tab() {
  make_job mr-1-1 rebase "{\"idle_since\": $(( EPOCHSECONDS - CLOSE_AFTER_IDLE_MIN * 60 - 1 ))}"
  idle_terminal
  closing_terminal
  reap
  assert_contains "$FAKE_ORCA/calls" "terminal close --terminal term_1 --tab"
}

test_terminal_without_a_tab_closes_without_the_tab_flag() {
  make_job mr-1-1 rebase "{\"idle_since\": $(( EPOCHSECONDS - CLOSE_AFTER_IDLE_MIN * 60 - 1 ))}"
  idle_terminal
  orca_answer terminal-show.1 '{"ok": true, "result": {"terminal": {"connected": true, "exitCause": null}}}'
  terminal_show '{"connected": false, "exitCause": {"kind": "operator_close"}}'
  orca_answer terminal-close '{"ok": false, "error": {"code": "runtime_error", "message": "tab_not_found"}}' 1
  reap
  assert_contains "$FAKE_ORCA/calls" "terminal close --terminal term_1 --json"
  assert_missing "$JOBS/mr-1-1.json"
  assert_contains "$DATA_DIR/output" "Closed the rebase session"
}

test_tab_close_that_leaves_the_terminal_running_falls_back_to_a_plain_close() {
  make_job mr-1-1 rebase "{\"idle_since\": $(( EPOCHSECONDS - CLOSE_AFTER_IDLE_MIN * 60 - 1 ))}"
  idle_terminal
  orca_answer terminal-close '{"ok": true}'
  orca_answer terminal-show.3 '{"ok": true, "result": {"terminal": {"connected": false, "exitCause": {"kind": "operator_close"}}}}'
  reap
  assert_contains "$FAKE_ORCA/calls" "terminal close --terminal term_1 --json"
  assert_missing "$JOBS/mr-1-1.json"
}

test_tab_close_that_leaves_the_terminal_running_keeps_the_job() {
  make_job mr-1-1 rebase "{\"idle_since\": $(( EPOCHSECONDS - CLOSE_AFTER_IDLE_MIN * 60 - 1 ))}"
  idle_terminal
  orca_answer terminal-close '{"ok": true}'
  reap
  assert_exists "$JOBS/mr-1-1.json"
  assert_contains "$DATA_DIR/output" "Could not close the rebase session"
}

test_failed_close_keeps_the_job_and_reports_once() {
  make_job mr-1-1 rebase "{\"idle_since\": $(( EPOCHSECONDS - CLOSE_AFTER_IDLE_MIN * 60 - 1 ))}"
  idle_terminal
  screen "line one"
  orca_answer terminal-close '{"ok": false, "error": {"code": "runtime_error", "message": "tab_not_found"}}' 1
  reap
  reap
  assert_exists "$JOBS/mr-1-1.json"
  assert_eq "$(command grep -c 'Could not close the rebase session' "$DATA_DIR/output")" 1
  assert_eq "$(wc -l < "$DATA_DIR/notifications" | tr -d ' ')" 1
  assert_eq "$(print -r -- $TRANSCRIPTS/*(N) | wc -w | tr -d ' ')" 0
}

test_kept_open_session_stays_after_the_delay() {
  make_job mr-1-1 address "{\"idle_since\": $(( EPOCHSECONDS - CLOSE_AFTER_IDLE_MIN * 60 - 1 ))}"
  idle_terminal
  reap
  assert_exists "$JOBS/mr-1-1.json"
}

test_closed_session_moves_its_saved_conversation_to_the_logs() {
  make_job mr-1-1 rebase "{\"idle_since\": $(( EPOCHSECONDS - CLOSE_AFTER_IDLE_MIN * 60 - 1 )),
    \"command\": \"/update-branch https://gitlab.example/p/-/merge_requests/1\"}"
  idle_terminal
  closing_terminal
  claude_session this '<command-message>update-branch</command-message>
<command-name>/update-branch</command-name>
<command-args>https://gitlab.example/p/-/merge_requests/1</command-args>'
  claude_session other '<command-name>/update-branch</command-name>
<command-args>https://gitlab.example/p/-/merge_requests/12</command-args>'
  mkdir -p "${$(saved_session this):r}/subagents"
  reap
  assert_exists "$DATA_DIR/logs/sessions/this.jsonl"
  assert_exists "$DATA_DIR/logs/sessions/this/subagents"
  assert_missing "$(saved_session this)"
  assert_exists "$(saved_session other)"
}

test_failed_close_keeps_the_saved_conversation() {
  make_job mr-1-1 rebase "{\"idle_since\": $(( EPOCHSECONDS - CLOSE_AFTER_IDLE_MIN * 60 - 1 )),
    \"command\": \"/update-branch https://gitlab.example/p/-/merge_requests/1\"}"
  idle_terminal
  orca_answer terminal-close '{"ok": false}' 1
  claude_session this '<command-name>/update-branch</command-name>
<command-args>https://gitlab.example/p/-/merge_requests/1</command-args>'
  reap
  assert_exists "$(saved_session this)"
}

test_session_you_closed_moves_its_saved_conversation_to_the_logs() {
  make_job mr-1-1 review '{"command": "review the change"}'
  orca_answer terminal-show '{"ok": false, "error": {"code": "terminal_handle_stale"}}' 1
  claude_session this 'review the change'
  reap
  assert_exists "$DATA_DIR/logs/sessions/this.jsonl"
}

test_stale_handle_releases_the_lock() {
  make_job mr-1-1 rebase
  orca_answer terminal-show '{"ok": false, "error": {"code": "terminal_handle_stale"}}' 1
  reap
  assert_missing "$JOBS/mr-1-1.json"
}

test_failed_show_keeps_the_lock() {
  make_job mr-1-1 rebase
  reap
  assert_exists "$JOBS/mr-1-1.json"
  [[ $(job_field mr-1-1 unknown_since) != null ]] || fail "unknown_since not set"
  assert_contains "$DATA_DIR/output" "Could not read the state"
}

test_missing_terminal_is_unknown() {
  make_job mr-1-1 rebase
  orca_answer terminal-show '{"ok": true, "result": {}}'
  reap
  assert_exists "$JOBS/mr-1-1.json"
  assert_not_contains "$FAKE_ORCA/calls" "terminal wait"
}

test_wait_error_is_unknown() {
  make_job mr-1-1 rebase
  terminal_show '{"connected": true, "exitCause": null}'
  orca_answer terminal-wait '{"ok": false, "error": {"code": "internal"}}' 1
  reap
  [[ $(job_field mr-1-1 unknown_since) != null ]] || fail "unknown_since not set"
}

test_long_unknown_state_notifies_once() {
  make_job mr-1-1 rebase "{\"unknown_since\": $(( EPOCHSECONDS - JOB_TIMEOUT_MIN * 60 - 1 ))}"
  reap
  reap
  assert_eq "$(grep -c 'unknown' "$DATA_DIR/notifications")" 1
}

test_known_state_clears_unknown() {
  make_job mr-1-1 rebase "{\"unknown_since\": $EPOCHSECONDS}"
  terminal_show '{"connected": true, "exitCause": null}'
  orca_answer terminal-wait '{"ok": false, "error": {"code": "timeout"}}' 1
  reap
  assert_eq "$(job_field mr-1-1 unknown_since)" null
}

test_session_that_needs_you_closes_after_the_release_time() {
  make_job mr-1-1 rebase "{\"needs_input\": true, \"idle_since\": $(( EPOCHSECONDS - RELEASE_LOCK_AFTER_MIN * 60 - 1 ))}"
  idle_terminal
  screen "Which one?"
  closing_terminal
  reap
  assert_missing "$JOBS/mr-1-1.json"
  assert_contains $TRANSCRIPTS/mr-1-1-*.txt "Which one?"
  assert_contains "$DATA_DIR/notifications" "no activity for $RELEASE_LOCK_AFTER_MIN min"
}

test_session_that_needs_you_keeps_its_lock_before_the_release_time() {
  make_job mr-1-1 rebase "{\"needs_input\": true, \"idle_since\": $(( EPOCHSECONDS - 60 ))}"
  idle_terminal
  reap
  assert_exists "$JOBS/mr-1-1.json"
  assert_not_contains "$FAKE_ORCA/calls" "terminal close"
}

test_answered_session_at_work_restarts_the_release_time() {
  make_job mr-1-1 rebase "{\"needs_input\": true, \"idle_since\": $(( EPOCHSECONDS - RELEASE_LOCK_AFTER_MIN * 60 - 1 ))}"
  terminal_show '{"connected": true, "exitCause": null}'
  orca_answer terminal-wait '{"ok": false, "error": {"code": "timeout"}}' 1
  reap
  assert_exists "$JOBS/mr-1-1.json"
  (( $(job_field mr-1-1 idle_since) >= EPOCHSECONDS - 5 )) || fail "idle_since not reset"
}

test_kept_open_session_closes_after_the_release_time() {
  make_job mr-1-1 address "{\"idle_since\": $(( EPOCHSECONDS - RELEASE_LOCK_AFTER_MIN * 60 - 1 ))}"
  idle_terminal
  closing_terminal
  reap
  assert_missing "$JOBS/mr-1-1.json"
  assert_contains "$DATA_DIR/output" "Released the lock of the address session"
}

test_release_time_of_zero_keeps_the_lock() {
  RELEASE_LOCK_AFTER_MIN=0
  make_job mr-1-1 rebase "{\"needs_input\": true, \"idle_since\": 1}"
  idle_terminal
  reap
  assert_exists "$JOBS/mr-1-1.json"
}

run_tests
