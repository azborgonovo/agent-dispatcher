source ${0:A:h}/lib.zsh

test_notification_keeps_double_quotes_in_its_text() {
  source "$TESTS_DIR/../dispatcher.sh"
  notify 'Claude "fix" started' 'wt has "uncommitted" changes'
  assert_eq "$(<$FAKE_ORCA/osascript)" $'Claude "fix" started\nwt has "uncommitted" changes'
}

run_tests
