source ${0:A:h}/lib.zsh

url=https://gitlab.example/p/-/merge_requests/1

test_single_step_prompt_is_the_bare_command() {
  assert_eq "$(mr_prompt $url fix)" "/fix-failing-pipeline $url"
}

test_steps_chain_in_one_prompt() {
  assert_eq "$(mr_prompt $url rebase address)" \
    "Run \`/update-branch $url\`, then run \`/address-pr-comments $url\`."
}

test_command_template_comes_from_configuration() {
  STEP_COMMANDS[fix]='/my-fix --mr {url} --quiet'
  assert_eq "$(mr_prompt $url fix)" "/my-fix --mr $url --quiet"
}

test_unchainable_first_step_runs_alone() {
  UNCHAINABLE_STEPS=(rebase)
  assert_eq "$(chain rebase fix address | paste -sd' ' -)" "rebase"
}

test_chain_stops_before_an_unchainable_step() {
  UNCHAINABLE_STEPS=(address)
  assert_eq "$(chain rebase address | paste -sd' ' -)" "rebase"
}

test_default_configuration_is_valid() {
  assert_eq "$(config_error)" ""
}

test_command_without_url_is_a_configuration_error() {
  STEP_COMMANDS[address]='/address-pr-comments'
  [[ $(config_error) == *address* ]] || fail "no error for address"
}

test_marker_with_a_quote_is_a_configuration_error() {
  TRIAGE_DONE_MARKER='say "done"'
  [[ -n $(config_error) ]] || fail "no error for the marker"
}

test_triage_query_uses_the_configured_marker() {
  TRIAGE_JQL='project = X' TRIAGE_DONE_MARKER='Checked by bot'
  watch_triage
  assert_contains "$FAKE_ORCA/jql" '(project = X) AND comment ~ "\"Checked by bot\""'
}

run_tests
