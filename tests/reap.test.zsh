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
  terminal_show '{"connected": true, "exitCause": null}'
  orca_answer terminal-wait '{"ok": true}'
  orca_answer terminal-read '{"ok": true, "result": {"terminal": {"tail": ["Done."]}}}'
  FAKE_CLAUDE_REPLY=DONE reap
  [[ $(job_field mr-1-1 idle_since) != null ]] || fail "idle_since not set"
  assert_contains "$DATA_DIR/notifications" "finished"
}

test_question_needs_you() {
  make_job mr-1-1 rebase
  terminal_show '{"connected": true, "exitCause": null}'
  orca_answer terminal-wait '{"ok": true}'
  orca_answer terminal-read '{"ok": true, "result": {"terminal": {"tail": ["Which one?"]}}}'
  FAKE_CLAUDE_REPLY=INPUT reap
  assert_eq "$(job_field mr-1-1 needs_input)" true
}

test_idle_session_closes_after_the_delay() {
  make_job mr-1-1 rebase "{\"idle_since\": $(( EPOCHSECONDS - CLOSE_AFTER_IDLE_MIN * 60 - 1 ))}"
  terminal_show '{"connected": true, "exitCause": null}'
  orca_answer terminal-wait '{"ok": true}'
  orca_answer terminal-read '{"ok": true, "result": {"terminal": {"tail": ["line one"]}}}'
  orca_answer terminal-close '{"ok": true}'
  reap
  assert_missing "$JOBS/mr-1-1.json"
  assert_contains "$FAKE_ORCA/calls" "terminal close --terminal term_1"
  assert_contains $TRANSCRIPTS/mr-1-1-*.txt "line one"
}

test_kept_open_session_stays_after_the_delay() {
  make_job mr-1-1 address "{\"idle_since\": $(( EPOCHSECONDS - CLOSE_AFTER_IDLE_MIN * 60 - 1 ))}"
  terminal_show '{"connected": true, "exitCause": null}'
  orca_answer terminal-wait '{"ok": true}'
  reap
  assert_exists "$JOBS/mr-1-1.json"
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

run_tests
