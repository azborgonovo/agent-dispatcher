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

run_tests
