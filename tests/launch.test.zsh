source ${0:A:h}/lib.zsh

test_launch_writes_the_job_file() {
  orca_answer agent-launch '{"ok": true, "result": {"outcome": {"handle": "term_9"}}}'
  launch review mr-1-1 1 https://gitlab.example/p/-/merge_requests/1 "/pr-review x" || fail "launch failed"
  assert_eq "$(job_field mr-1-1 handle)" term_9
  assert_eq "$(job_field mr-1-1 kind)" review
}

test_launch_writes_the_command_and_the_trigger() {
  orca_answer agent-launch '{"ok": true, "result": {"outcome": {"handle": "term_9"}}}'
  launch review mr-1-1 1 https://gitlab.example/p/-/merge_requests/1 "/pr-review x" "review requested" \
    || fail "launch failed"
  assert_eq "$(job_field mr-1-1 command)" "/pr-review x"
  assert_eq "$(job_field mr-1-1 trigger)" "review requested"
}

test_failed_launch_writes_no_job() {
  orca_answer agent-launch '{"ok": false}' 1
  ! launch review mr-1-1 1 https://gitlab.example/p/-/merge_requests/1 "/pr-review x" || fail "launch succeeded"
  assert_missing "$JOBS/mr-1-1.json"
}

test_launch_without_handle_stops_all_launches() {
  orca_answer agent-launch '{"ok": true, "result": {}}'
  ! launch review mr-1-1 1 https://gitlab.example/p/-/merge_requests/1 "/pr-review x" || fail "launch succeeded"
  assert_missing "$JOBS/mr-1-1.json"
  assert_exists "$STATE/runner-broken"
  assert_contains "$DATA_DIR/notifications" "stopped"

  orca_answer agent-launch '{"ok": true, "result": {"outcome": {"handle": "term_9"}}}'
  ! launch review mr-2-2 2 https://gitlab.example/p/-/merge_requests/2 "/pr-review y" || fail "second launch ran"
  assert_eq "$(grep -c 'agent launch' "$FAKE_ORCA/calls")" 1
}

test_status_without_expected_field_stops_launches() {
  orca_answer status '{"ok": true, "result": {"runtime": {}}}'
  main
  assert_exists "$STATE/runner-broken"
}

test_unreachable_runtime_only_logs() {
  orca_answer status '{"ok": true, "result": {"runtime": {"reachable": false}}}'
  main
  assert_missing "$STATE/runner-broken"
  assert_contains "$DATA_DIR/output" "not reachable"
}

run_tests
