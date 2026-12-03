source ${0:A:h}/lib.zsh

screen() {
  local lines=$(jq -nc '$ARGS.positional' --args "$@")
  orca_answer terminal-read "{\"ok\": true, \"result\": {\"terminal\": {\"tail\": $lines}}}"
}

test_status_line_decides_without_a_model_call() {
  OUTCOME_PATTERN='^STATUS: ([a-z-]+)$'
  screen "Rebased the branch." "STATUS: done" "❯"
  assert_eq "$(session_outcome term_1)" "done status-line"
  assert_missing "$FAKE_ORCA/claude-args"
}

test_last_status_line_wins() {
  OUTCOME_PATTERN='^STATUS: ([a-z-]+)$'
  screen "STATUS: done" "Which branch do you mean?" "STATUS: needs-input"
  assert_eq "$(session_outcome term_1)" "needs-input status-line"
}

test_status_line_with_another_word_falls_back_to_the_classifier() {
  OUTCOME_PATTERN='^STATUS: ([a-z-]+)$'
  screen "STATUS: maybe"
  assert_eq "$(session_outcome term_1)" "done classifier"
}

test_classifier_gets_the_configured_model_and_prompt() {
  print -r -- "Custom instructions." > "$DATA_DIR/prompt.txt"
  OUTCOME_MODEL=sonnet OUTCOME_PROMPT_FILE="$DATA_DIR/prompt.txt"
  screen "All done."
  session_outcome term_1 > /dev/null
  assert_contains "$FAKE_ORCA/claude-args" sonnet
  assert_contains "$FAKE_ORCA/claude-args" "Custom instructions."
  assert_contains "$FAKE_ORCA/claude-input" "All done."
}

test_failed_classifier_call_needs_input() {
  screen "All done."
  assert_eq "$(FAKE_CLAUDE_REPLY= session_outcome term_1)" "needs-input classifier"
}

test_reap_logs_what_decided() {
  OUTCOME_PATTERN='^STATUS: ([a-z-]+)$'
  make_job mr-1-1 rebase
  terminal_show '{"connected": true, "exitCause": null}'
  orca_answer terminal-wait '{"ok": true}'
  screen "STATUS: failed"
  reap
  assert_eq "$(job_field mr-1-1 needs_input)" true
  assert_contains "$DATA_DIR/output" "failed, by the status-line"
}

run_tests
