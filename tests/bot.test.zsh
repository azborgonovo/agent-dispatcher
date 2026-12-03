source ${0:A:h}/lib.zsh

old=2026-01-01T10:00:00.000Z

setup_mr() {
  BOT_USERNAME=bot BOT_SUMMARY_MARKER='<!-- summary -->'
  ASSIGNED='[{"project_id": 1, "iid": 2, "web_url": "https://gitlab.example/g/p/-/merge_requests/2",
    "references": {"full": "g/p!2"}, "source_branch": "b", "draft": false}]'
  mkdir -p "$FAKE_ORCA/glab"
}

bot_note() {
  print -r -- "[{\"notes\": [{\"id\": 7, \"system\": false, \"resolvable\": false, \"author\": {\"username\": \"bot\"},
    \"body\": \"$1\", \"created_at\": \"$2\", \"updated_at\": \"$2\"}]}]" \
    > "$FAKE_ORCA/glab/projects_1_merge_requests_2_discussions.json"
}

test_bot_note_without_marker_is_reported_once() {
  setup_mr
  bot_note "A new summary format" $old
  report_bot_drift "$(address_rows me)"
  report_bot_drift "$(address_rows me)"
  assert_eq "$(grep -c 'ignores the review bot' "$DATA_DIR/notifications")" 1
}

test_bot_note_with_marker_starts_a_review_row() {
  setup_mr
  bot_note "<!-- summary --> Looks good" $old
  rows=$(address_rows me)
  [[ $rows == bot-7-* ]] || fail "expected a bot row, got: $rows"
  report_bot_drift "$rows"
  assert_missing "$DATA_DIR/notifications"
}

test_bot_that_still_posts_is_not_reported() {
  setup_mr
  bot_note "Reviewing" $(TZ=UTC strftime '%Y-%m-%dT%H:%M:%S.000Z' $EPOCHSECONDS)
  assert_eq "$(address_rows me)" ""
}

run_tests
