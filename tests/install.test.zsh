source ${0:A:h}/lib.zsh

install() {
  AGENT_DISPATCHER_LAUNCH_AGENTS=$DATA_DIR/agents "$TESTS_DIR/../install.sh" "$@" > "$DATA_DIR/install-output" 2>&1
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

test_install_requires_twg_only_when_triage_is_on() {
  mkdir -p "$DATA_DIR/bin"
  for tool in orca claude glab jq git launchctl; do ln -s "$(command -v $tool)" "$DATA_DIR/bin/"; done
  PATH="$DATA_DIR/bin:/usr/bin:/bin" install && fail "expected install.sh to fail without twg"
  assert_contains "$DATA_DIR/install-output" "PATH: twg"

  print 'ENABLE_TRIAGE=0' > "$DATA_DIR/automations.local.conf"
  PATH="$DATA_DIR/bin:/usr/bin:/bin" install || fail "install.sh failed: $(<$DATA_DIR/install-output)"
}

test_install_check_loads_nothing_when_all_is_ready() {
  orca_answer status '{"ok": true, "result": {"runtime": {"reachable": true}}}'
  install --check || fail "install.sh --check failed: $(<$DATA_DIR/install-output)"
  assert_missing "$(plist)"
  assert_missing "$FAKE_ORCA/launchctl"
}

test_install_check_reports_a_failed_login_and_an_unreachable_runner() {
  mkdir -p "$DATA_DIR/bin"
  print -l '#!/bin/zsh' 'exit 1' > "$DATA_DIR/bin/glab"
  chmod +x "$DATA_DIR/bin/glab"
  PATH="$DATA_DIR/bin:$PATH" install --check && fail "expected install.sh --check to fail"
  assert_contains "$DATA_DIR/install-output" "glab is not logged in"
  assert_contains "$DATA_DIR/install-output" "The runner is not ready: Orca runtime not reachable"
  assert_missing "$(plist)"
}

run_tests
