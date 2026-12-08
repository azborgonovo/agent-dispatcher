source ${0:A:h}/lib.zsh

load_close() { source "$TESTS_DIR/../close-finished.sh"; }
finished_job() { make_job "$1" "$2" "{\"idle_since\": $EPOCHSECONDS}"; }
waiting_job() { make_job "$1" rebase "{\"idle_since\": $EPOCHSECONDS, \"needs_input\": true}"; }

test_finished_session_closes_before_the_delay() {
  load_close
  finished_job mr-1-1 rebase
  idle_terminal
  screen "line one"
  closing_terminal
  close_finished
  assert_missing "$JOBS/mr-1-1.json"
  assert_contains $TRANSCRIPTS/mr-1-1-*.txt "line one"
  assert_contains "$DATA_DIR/logs/automations.log" "Closed the rebase session"
}

test_session_that_just_finished_closes() {
  load_close
  make_job mr-1-1 rebase
  idle_terminal
  screen "Done."
  closing_terminal
  FAKE_CLAUDE_REPLY=DONE close_finished
  assert_missing "$JOBS/mr-1-1.json"
}

test_session_that_asks_you_stays_open() {
  load_close
  make_job mr-1-1 rebase
  idle_terminal
  screen "Which one?"
  FAKE_CLAUDE_REPLY=INPUT close_finished
  assert_exists "$JOBS/mr-1-1.json"
  assert_not_contains "$FAKE_ORCA/calls" "terminal close"
}

test_session_that_needs_you_stays_open() {
  load_close
  waiting_job mr-1-1
  idle_terminal
  close_finished
  assert_exists "$JOBS/mr-1-1.json"
  assert_not_contains "$FAKE_ORCA/calls" "terminal close"
}

test_kept_kind_stays_open() {
  load_close
  finished_job mr-1-1 address
  idle_terminal
  close_finished
  assert_exists "$JOBS/mr-1-1.json"
}

test_finished_session_at_work_again_stays_open() {
  load_close
  finished_job mr-1-1 rebase
  terminal_show '{"connected": true, "exitCause": null}'
  orca_answer terminal-wait '{"ok": false, "error": {"code": "timeout"}}' 1
  close_finished
  assert_exists "$JOBS/mr-1-1.json"
}

test_named_job_closes_only_that_session() {
  load_close
  finished_job mr-1-1 rebase
  finished_job mr-2-2 rebase
  idle_terminal
  closing_terminal
  close_finished mr-2-2
  assert_exists "$JOBS/mr-1-1.json"
  assert_missing "$JOBS/mr-2-2.json"
}

test_named_job_that_needs_you_says_why() {
  load_close
  waiting_job mr-1-1
  idle_terminal
  ! close_finished mr-1-1 2> "$DATA_DIR/err" || fail "close succeeded"
  assert_contains "$DATA_DIR/err" "Did not close mr-1-1: needs you"
}

test_unknown_job_fails() {
  load_close
  ! close_finished mr-9-9 2> "$DATA_DIR/err" || fail "close succeeded"
  assert_contains "$DATA_DIR/err" "No open session mr-9-9"
}

test_failed_close_keeps_the_job() {
  load_close
  finished_job mr-1-1 rebase
  idle_terminal
  orca_answer terminal-close '{"ok": false}' 1
  close_finished
  assert_exists "$JOBS/mr-1-1.json"
  assert_contains "$DATA_DIR/logs/automations.log" "Could not close the rebase session"
}

test_idle_untracked_session_closes_at_once() {
  load_close
  terminals term_9:0
  idle_terminal
  closing_terminal
  assert_not_contains <(close_finished) "No finished sessions to close"
  assert_contains "$DATA_DIR/logs/automations.log" 'Closed the untracked session "Title of term_9"'
}

test_named_job_leaves_untracked_sessions_open() {
  load_close
  finished_job mr-1-1 rebase
  terminals term_9:0
  idle_terminal
  closing_terminal
  close_finished mr-1-1
  assert_not_contains "$FAKE_ORCA/calls" "terminal close --terminal term_9"
}

test_nothing_to_close_says_so() {
  load_close
  assert_eq "$(close_finished)" "No finished sessions to close"
}

test_poll_skips_while_another_run_holds_the_lock() {
  local pid
  touch "$STATE/poll.lock"
  zsh -c 'zmodload zsh/system; zsystem flock "$1" && touch "$1.held"; sleep 10' _ "$STATE/poll.lock" &
  pid=$!
  while [[ ! -e $STATE/poll.lock.held ]]; do sleep 0.05; done
  main
  kill $pid
  assert_contains "$DATA_DIR/output" "Skipped the run"
}

run_tests
