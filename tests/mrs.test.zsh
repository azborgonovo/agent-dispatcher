source ${0:A:h}/lib.zsh

test_mr_detail_is_fetched_once_per_poll() {
  ASSIGNED='[{"project_id": 1, "iid": 2, "web_url": "https://gitlab.example/g/p/-/merge_requests/2",
    "references": {"full": "g/p!2"}, "source_branch": "b", "sha": "abc", "has_conflicts": false,
    "detailed_merge_status": "mergeable", "draft": false}]'
  mkdir -p "$FAKE_ORCA/glab"
  print -r -- '{"merge_method": "ff"}' > "$FAKE_ORCA/glab/projects_1.json"
  print -r -- '{"diverged_commits_count": 1, "head_pipeline": {"id": 9, "status": "failed"}}' \
    > "$FAKE_ORCA/glab/projects_1_merge_requests_2.json"

  update_rows
  [[ $ROWS == 1-2-abc$'\t'* ]] || fail "expected a rebase row, got: $ROWS"
  pipeline_rows
  [[ $ROWS == 1-2-9$'\t'* ]] || fail "expected a pipeline row, got: $ROWS"
  assert_eq "$(grep -cx 'projects/1/merge_requests/2' "$FAKE_ORCA/glab-calls")" 1
}

assigned_mr_in_project_with_method() {
  ASSIGNED='[{"project_id": 1, "iid": 2, "web_url": "https://gitlab.example/g/p/-/merge_requests/2",
    "references": {"full": "g/p!2"}, "source_branch": "b", "sha": "abc", "has_conflicts": false,
    "detailed_merge_status": "mergeable", "draft": false}]'
  mkdir -p "$FAKE_ORCA/glab"
  print -r -- "{\"merge_method\": \"$1\"}" > "$FAKE_ORCA/glab/projects_1.json"
  print -r -- "{\"diverged_commits_count\": $2}" > "$FAKE_ORCA/glab/projects_1_merge_requests_2.json"
}

test_merge_commit_project_rebases_an_mr_at_the_threshold() {
  REBASE_BEHIND_MIN=10
  assigned_mr_in_project_with_method merge 10
  update_rows
  [[ $ROWS == 1-2-abc$'\t'* ]] || fail "expected a rebase row, got: $ROWS"
}

test_merge_commit_project_skips_an_mr_below_the_threshold() {
  REBASE_BEHIND_MIN=10
  assigned_mr_in_project_with_method merge 9
  update_rows
  assert_eq "$ROWS" ""
}

test_merge_commit_project_skips_a_behind_mr_when_the_threshold_is_off() {
  REBASE_BEHIND_MIN=0
  assigned_mr_in_project_with_method merge 50
  update_rows
  assert_eq "$ROWS" ""
}

test_ff_project_rebases_an_mr_one_commit_behind_whatever_the_threshold() {
  REBASE_BEHIND_MIN=10
  assigned_mr_in_project_with_method ff 1
  update_rows
  [[ $ROWS == 1-2-abc$'\t'* ]] || fail "expected a rebase row, got: $ROWS"
}

test_trigger_of_a_rebase_names_the_commit() {
  mr_keys[rebase:1-2]=$'1-2-abcdef0123\n'
  assert_eq "$(mr_trigger 1-2 rebase)" "needs rebase at abcdef0"
}

test_trigger_of_a_fix_names_the_pipeline_and_its_jobs() {
  mr_keys[fix:1-2]=$'1-2-9\n'
  FAILED_JOBS=$'lint\ntest'
  assert_eq "$(mr_trigger 1-2 fix)" "pipeline 9 failed: lint, test"
}

test_trigger_of_address_counts_reviews_bot_and_threads() {
  mr_keys[address:1-2]=$'todo-5\nbot-7-2026-01-01T00:00:00Z\nthreads-11,12\nthreads-13\n'
  assert_eq "$(mr_trigger 1-2 address)" "review submitted, bot summary, 3 unresolved threads"
}

test_trigger_of_a_chained_session_joins_its_steps() {
  mr_keys[fix:1-2]=$'1-2-9\n'
  mr_keys[address:1-2]=$'threads-11\n'
  FAILED_JOBS=lint
  assert_eq "$(mr_trigger 1-2 fix address)" "pipeline 9 failed: lint; 1 unresolved thread"
}

run_tests
