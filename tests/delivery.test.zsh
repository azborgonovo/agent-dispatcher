source ${0:A:h}/lib.zsh

glab_answer() { mkdir -p "$FAKE_ORCA/glab"; print -r -- "$2" > "$FAKE_ORCA/glab/$1.json"; }

iso() { jq -rn --argjson t "$1" '$t | todate'; }

merged_mr() {
  glab_answer merge_requests "[{\"project_id\": 1, \"iid\": 2, \"web_url\": \"https://gitlab.example/g/p/-/merge_requests/2\",
    \"merge_commit_sha\": \"m1\", \"squash_commit_sha\": null, \"sha\": \"h1\", \"merged_at\": \"$(iso ${1:-$EPOCHSECONDS})\"}]"
}

followed_mr() {
  : >> "$SEEN/delivery"
  merged_mr "$@"
}

prod_deploy() {
  glab_answer projects_1_deployments "[{\"sha\": \"d1\", \"updated_at\": \"$(iso ${2:-$EPOCHSECONDS})\", \"deployable\": {\"finished_at\": \"$(iso ${2:-$EPOCHSECONDS})\"}}]"
  glab_answer projects_1_repository_merge_base "{\"id\": \"$1\"}"
}

test_first_run_follows_no_merged_mr() {
  merged_mr
  watch_delivery
  assert_contains "$SEEN/delivery" "1-2"
  assert_missing "$DELIVERY/1-2.json"
}

test_merged_mr_waits_until_the_deploy_contains_it() {
  followed_mr
  prod_deploy other
  watch_delivery
  assert_eq "$(jq -r .deployed_at "$DELIVERY/1-2.json")" null
  assert_eq "$(jq -r .sha "$DELIVERY/1-2.json")" m1
}

test_deployed_mr_without_a_verify_command_notifies_and_stops() {
  followed_mr
  prod_deploy m1
  VERIFY_COMMAND=
  watch_delivery
  assert_missing "$DELIVERY/1-2.json"
  assert_contains "$DATA_DIR/notifications" "MR in production: https://gitlab.example/g/p/-/merge_requests/2"
}

test_verify_session_waits_for_traffic_after_the_deploy() {
  followed_mr
  prod_deploy m1
  VERIFY_COMMAND='/verify {url}'
  watch_delivery
  assert_missing "$JOBS/mr-1-2.json"
  [[ $(jq -r .deployed_at "$DELIVERY/1-2.json") != null ]] || fail "deployed_at not set"
}

test_verify_session_starts_after_the_wait() {
  followed_mr $(( EPOCHSECONDS - 7200 ))
  prod_deploy m1 $(( EPOCHSECONDS - VERIFY_AFTER_MIN * 60 - 1 ))
  orca_answer agent-launch '{"ok": true, "result": {"outcome": {"handle": "term_9"}}}'
  VERIFY_COMMAND='/verify {url}'
  watch_delivery
  assert_eq "$(job_field mr-1-2 kind)" verify
  assert_eq "$(job_field mr-1-2 command)" "/verify https://gitlab.example/g/p/-/merge_requests/2"
  assert_missing "$DELIVERY/1-2.json"
}

test_project_without_production_deploys_is_not_followed() {
  followed_mr
  glab_answer projects_1_deployments '[]'
  watch_delivery
  assert_missing "$DELIVERY/1-2.json"
  assert_contains "$DATA_DIR/output" "has no deploy to production"
}

test_stuck_mrs_notify_once_a_day() {
  followed_mr $(( EPOCHSECONDS - DEPLOY_STUCK_MIN * 60 - 1 ))
  prod_deploy other
  watch_delivery
  watch_delivery
  assert_eq "$(grep -c 'not in production' "$DATA_DIR/notifications")" 1
  assert_exists "$DELIVERY/1-2.json"
}

test_verify_command_without_url_is_a_configuration_error() {
  VERIFY_COMMAND='/verify'
  assert_eq "$(config_error)" "VERIFY_COMMAND has no {url}"
}

run_tests
