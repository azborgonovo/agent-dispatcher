source ${0:A:h}/lib.zsh

install() {
  AGENT_DISPATCHER_LAUNCH_AGENTS=$DATA_DIR/agents "$TESTS_DIR/../install.sh" > "$DATA_DIR/install-output" 2>&1
}
plist() { print -r -- "$DATA_DIR/agents/local.automations.plist"; }

test_install_writes_a_plist_that_runs_this_clone() {
  install || fail "install.sh failed: $(<$DATA_DIR/install-output)"
  plutil -lint -s "$(plist)" || fail "the plist is not valid"
  assert_contains "$(plist)" "<string>${TESTS_DIR:h}/dispatcher.sh</string>"
  assert_contains "$(plist)" "${TESTS_DIR}/fake-bin:"
  assert_contains "$FAKE_ORCA/launchctl" "bootstrap gui/$(id -u) $(plist)"
  assert_not_contains "$FAKE_ORCA/launchctl" bootout
}

test_install_reloads_a_loaded_job() {
  touch "$FAKE_ORCA/launchctl-loaded"
  install || fail "install.sh failed"
  assert_eq "$(grep -v '^print' "$FAKE_ORCA/launchctl" | cut -d' ' -f1 | tr '\n' ' ')" "bootout bootstrap "
}

test_install_replaces_a_symlinked_plist() {
  mkdir -p "$DATA_DIR/agents"
  print old > "$DATA_DIR/old.plist"
  ln -s "$DATA_DIR/old.plist" "$(plist)"
  install || fail "install.sh failed"
  [[ ! -L $(plist) ]] || fail "expected a file, not a symlink"
  assert_eq "$(<$DATA_DIR/old.plist)" old
}

test_install_stops_when_a_tool_is_missing() {
  mkdir -p "$DATA_DIR/bin"
  ln -s "$TESTS_DIR/fake-bin/orca" "$TESTS_DIR/fake-bin/launchctl" "$(command -v jq)" "$DATA_DIR/bin/"
  PATH="$DATA_DIR/bin:/usr/bin:/bin" install && fail "expected install.sh to fail"
  assert_contains "$DATA_DIR/install-output" "claude glab"
  assert_missing "$(plist)"
  assert_missing "$FAKE_ORCA/launchctl"
}

run_tests
