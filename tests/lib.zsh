TESTS_DIR=${0:A:h}

orca_answer() {
  print -r -- "$2" > "$FAKE_ORCA/$1.json"
  print -r -- "${3:-0}" > "$FAKE_ORCA/$1.exit"
}

terminal_show() {
  orca_answer terminal-show "{\"ok\": true, \"result\": {\"terminal\": $1}}"
}

idle_terminal() {
  terminal_show '{"connected": true, "exitCause": null}'
  orca_answer terminal-wait '{"ok": true}'
}

closing_terminal() {
  orca_answer terminal-close '{"ok": true}'
  touch "$FAKE_ORCA/close-stops-terminal"
}

# Writes a saved Claude session of the automations worktree that starts with the prompt.
claude_session() {
  local dir=$CLAUDE_CONFIG_DIR/projects/${AUTOMATIONS_WORKTREE//[^A-Za-z0-9]/-}
  mkdir -p "$dir"
  { print -r -- '{"type": "permission-mode"}'
    jq -nc --arg c "$2" '{type: "user", message: {role: "user", content: $c}}'
    jq -nc '{type: "user", message: {role: "user", content: [{type: "text", text: "skill body"}]}}'
  } > "$dir/$1.jsonl"
}

saved_session() { print -r -- "$CLAUDE_CONFIG_DIR/projects/${AUTOMATIONS_WORKTREE//[^A-Za-z0-9]/-}/$1.jsonl"; }

# Answers `orca terminal list` with one agent terminal per argument, given as <handle>:<idle minutes>.
terminals() {
  local t list=()
  for t in "$@"; do
    list+=("$(jq -nc --arg h "${t%%:*}" --argjson at $(( (EPOCHSECONDS - ${t##*:} * 60) * 1000 )) \
      '{handle: $h, title: ("Title of " + $h), agentIdentity: "claude", lastOutputAt: $at}')")
  done
  orca_answer terminal-list "{\"ok\": true, \"result\": {\"terminals\": [${(j:,:)list}]}}"
}

screen() {
  local lines=$(jq -nc '$ARGS.positional' --args "$@")
  orca_answer terminal-read "{\"ok\": true, \"result\": {\"terminal\": {\"tail\": $lines}}}"
}

make_job() {
  local lock=$1 kind=$2 extra=${3:-'{}'}
  jq -n --arg kind "$kind" --argjson started $EPOCHSECONDS --argjson extra "$extra" \
    '{kind: $kind, url: "https://gitlab.example/p/-/merge_requests/1", handle: "term_1",
      started: $started, idle_since: null, notified: false} + $extra' > "$JOBS/$lock.json"
}

# The output of the dispatcher goes to $DATA_DIR/output, so a test can check its log lines.
fail() { print -r -- "    $*" >&3; exit 1; }
assert_exists() { [[ -e $1 ]] || fail "expected $1 to exist"; }
assert_missing() { [[ ! -e $1 ]] || fail "expected $1 not to exist"; }
assert_eq() { [[ $1 == "$2" ]] || fail "expected '$2', got '$1'"; }
assert_contains() { grep -qF -- "$2" "$1" 2>/dev/null || fail "expected $1 to contain '$2'"; }
assert_not_contains() { ! grep -qF -- "$2" "$1" 2>/dev/null || fail "expected $1 not to contain '$2'"; }
job_field() { jq -r ".$2" "$JOBS/$1.json"; }

# Runs each test_* function in its own subshell, with fresh state and the fake tools first on PATH.
run_tests() {
  local t failed=0 tmp
  for t in ${(ok)functions[(I)test_*]}; do
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/agent-dispatcher-test.XXXXXX")
    if (
      export AGENT_DISPATCHER_DATA=$tmp FAKE_ORCA=$tmp/orca CLAUDE_CONFIG_DIR=$tmp/claude
      mkdir -p "$FAKE_ORCA"
      path=("$TESTS_DIR/fake-bin" $path)
      source "$TESTS_DIR/../dispatcher.sh"
      notify() { print -r -- "$1: $2" >> "$DATA_DIR/notifications"; }
      REFRESHED=1 RUNNING=0
      exec 3>&1 > "$tmp/output" 2>&1
      $t
    ); then
      print -r -- "ok   $t"
    else
      print -r -- "FAIL $t"
      failed=1
    fi
    rm -rf "$tmp"
  done
  return $failed
}
