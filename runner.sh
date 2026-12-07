# The only file that calls Orca. dispatcher.sh depends on these functions and the states that
# session_state prints, so another runner, such as tmux, can replace this file.

RUNNER_TOOLS=(orca)

# Returns 1 when the runtime is unreachable, and 2 when `orca status` lacks a field that this file reads.
runner_ready() {
  local out reachable
  out=$(orca status --json 2>/dev/null) || { print -r -- "Orca runtime not reachable"; return 1; }
  reachable=$(jq -r '.result.runtime | if has("reachable") then .reachable == true else "missing" end' <<< "$out" 2>/dev/null)
  case $reachable in
    true) ;;
    false) print -r -- "Orca runtime not reachable"; return 1 ;;
    *) print -r -- "orca status has no .result.runtime.reachable"; return 2 ;;
  esac
}

# Prints the handle of the new session. Returns 1 when the launch fails, and 2 when it succeeds
# without a handle: then a terminal can run that the dispatcher does not know.
session_start() {
  local worktree=$1 prompt=$2 out handle
  if ! out=$(orca agent launch --agent claude --surface terminal --worktree "path:$worktree" \
      --prompt "$prompt" --json 2>&1); then
    print -r -- "${out//$'\n'/ }" >&2
    return 1
  fi
  handle=$(jq -r '.result.outcome.handle // empty' <<< "$out" 2>/dev/null)
  if [[ -z $handle ]]; then
    print -r -- "${out//$'\n'/ }" >&2
    return 2
  fi
  print -r -- "$handle"
}

# Prints one of:
#   working   the agent produces output
#   waiting   a tool of the agent waits for the user, for example a permission prompt
#   idle      the agent ended its turn
#   gone      the terminal no longer exists
#   unknown   Orca gave no usable answer; ask again on the next poll
session_state() {
  local out state
  out=$(orca terminal show --terminal "$1" --json 2>/dev/null)
  # Orca keeps a record of a closed terminal for some time, with an exit cause.
  state=$(jq -r 'if .error.code == "terminal_handle_stale" then "gone"
    else .result.terminal // empty
      | if .connected == false or .exitCause != null then "gone"
        elif .agentWait != null then "waiting"
        else "alive" end
    end' <<< "$out" 2>/dev/null)
  if [[ $state != alive ]]; then
    print -r -- "${state:-unknown}"
    return
  fi

  if out=$(orca terminal wait --terminal "$1" --for tui-idle --timeout-ms 1500 --json 2>/dev/null); then
    print idle
    return
  fi
  case $(jq -r '.error.code // empty' <<< "$out" 2>/dev/null) in
    timeout) print working ;;
    terminal_handle_stale) print gone ;;
    *) print unknown ;;
  esac
}

# Prints the last lines of the screen and of the scrollback, at most <limit> lines.
session_tail() {
  orca terminal read --terminal "$1" --limit "$2" --json 2>/dev/null | jq -r '.result.terminal.tail[]?'
}

# Without --tab, Orca keeps the tab and a resumable agent session after the terminal stops.
# A terminal whose tab Orca lost fails with --tab. The plain close stops it but still reports tab_not_found.
session_close() {
  orca terminal close --terminal "$1" --tab --json >/dev/null 2>&1 && return
  orca terminal close --terminal "$1" --json >/dev/null 2>&1
  [[ $(session_state "$1") == gone ]]
}

# Prints the minutes since the last output of an agent terminal in the worktree, or nothing
# when no agent terminal is open there. Fails when Orca gives no answer.
agent_idle_minutes_in() {
  orca terminal list --worktree "path:$1" --json 2>/dev/null | jq -er --argjson now $EPOCHSECONDS '
    [.result.terminals[]? | select(.agentIdentity != null) | .lastOutputAt] | max
    | if . == null then "" else ($now - . / 1000) / 60 | floor end'
}
