source ${0:A:h}/lib.zsh

test_launch_writes_the_job_file() {
  orca_answer agent-launch '{"ok": true, "result": {"outcome": {"handle": "term_9"}}}'
  launch review mr-1-1 1 https://gitlab.example/p/-/merge_requests/1 "/pr-review x" || fail "launch failed"
  assert_eq "$(job_field mr-1-1 handle)" term_9
  assert_eq "$(job_field mr-1-1 kind)" review
}

test_failed_launch_writes_no_job() {
  orca_answer agent-launch '{"ok": false}' 1
  ! launch review mr-1-1 1 https://gitlab.example/p/-/merge_requests/1 "/pr-review x" || fail "launch succeeded"
  assert_missing "$JOBS/mr-1-1.json"
}

# Known bug: a launch without a handle can leave a terminal running, and the next poll launches again.
test_launch_without_handle_writes_no_job() {
  orca_answer agent-launch '{"ok": true, "result": {}}'
  ! launch review mr-1-1 1 https://gitlab.example/p/-/merge_requests/1 "/pr-review x" || fail "launch succeeded"
  assert_missing "$JOBS/mr-1-1.json"
  assert_contains "$DATA_DIR/output" "returned no terminal"
}

run_tests
