source ${0:A:h}/lib.zsh

test_idle_untracked_session_closes_after_the_delay() {
  terminals "term_9:$CLOSE_AFTER_IDLE_MIN"
  idle_terminal
  closing_terminal
  screen "old output"
  close_untracked $CLOSE_AFTER_IDLE_MIN
  assert_contains "$FAKE_ORCA/calls" "terminal close --terminal term_9"
  assert_contains $TRANSCRIPTS/untracked-*.txt "old output"
  assert_contains "$DATA_DIR/output" 'Closed the untracked session "Title of term_9"'
}

test_untracked_session_with_recent_output_stays() {
  terminals "term_9:$(( CLOSE_AFTER_IDLE_MIN - 1 ))"
  idle_terminal
  close_untracked $CLOSE_AFTER_IDLE_MIN
  assert_not_contains "$FAKE_ORCA/calls" "terminal close"
}

test_untracked_session_at_work_stays() {
  terminals "term_9:$CLOSE_AFTER_IDLE_MIN"
  terminal_show '{"connected": true, "exitCause": null}'
  orca_answer terminal-wait '{"ok": false, "error": {"code": "timeout"}}' 1
  close_untracked 0
  assert_not_contains "$FAKE_ORCA/calls" "terminal close"
}

test_tracked_session_is_not_untracked() {
  make_job mr-1-1 rebase
  terminals "term_1:$CLOSE_AFTER_IDLE_MIN"
  idle_terminal
  close_untracked $CLOSE_AFTER_IDLE_MIN
  assert_not_contains "$FAKE_ORCA/calls" "terminal close"
}

test_no_answer_from_the_runner_closes_nothing() {
  close_untracked 0
  assert_not_contains "$FAKE_ORCA/calls" "terminal close"
}

test_poll_closes_idle_untracked_sessions() {
  terminals "term_9:$CLOSE_AFTER_IDLE_MIN"
  idle_terminal
  closing_terminal
  orca_answer status '{"ok": true, "result": {"runtime": {"reachable": true}}}'
  ENABLE_PR_REVIEW=0 ENABLE_TRIAGE=0 ENABLE_DELIVERY=0 MR_WATCHERS=()
  watch_mrs() { :; }
  main
  assert_contains "$DATA_DIR/output" 'Closed the untracked session'
}

test_session_without_a_tab_that_stopped_closes_and_notifies() {
  make_job mr-1-1 review '{"needs_input": true}'
  terminal_show '{"connected": true, "exitCause": null, "orphaned": true}'
  orca_answer terminal-wait '{"ok": true}'
  closing_terminal
  reap
  assert_missing "$JOBS/mr-1-1.json"
  assert_contains "$DATA_DIR/output" "Orca lost the tab of the review session"
  assert_contains "$DATA_DIR/notifications" "Claude review closed"
}

test_session_without_a_tab_at_work_stays() {
  make_job mr-1-1 review
  terminal_show '{"connected": true, "exitCause": null, "orphaned": true}'
  orca_answer terminal-wait '{"ok": false, "error": {"code": "timeout"}}' 1
  reap
  assert_exists "$JOBS/mr-1-1.json"
}

run_tests
