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
#   hidden    the agent stopped, but Orca lost its tab, so the user cannot reach it
#   gone      the terminal no longer exists
#   unknown   Orca gave no usable answer; ask again on the next poll
session_state() {
  local out state
  out=$(orca terminal show --terminal "$1" --json 2>/dev/null)
  # Orca keeps a record of a closed terminal for some time, with an exit cause.
  state=$(jq -r 'if .error.code == "terminal_handle_stale" then "gone"
    else .result.terminal // empty
      | if .connected == false or .exitCause != null then "gone"
        elif .agentWait != null then (if .orphaned == true then "hidden" else "waiting" end)
        elif .orphaned == true then "alive-hidden"
        else "alive" end
    end' <<< "$out" 2>/dev/null)
  if [[ $state != alive* ]]; then
    print -r -- "${state:-unknown}"
    return
  fi

  if out=$(orca terminal wait --terminal "$1" --for tui-idle --timeout-ms 1500 --json 2>/dev/null); then
    [[ $state == alive-hidden ]] && print hidden || print idle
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
# A terminal whose tab Orca lost fails with --tab, or succeeds and keeps running. The plain close
# stops it but still reports tab_not_found.
session_close() {
  orca terminal close --terminal "$1" --tab --json >/dev/null 2>&1 && [[ $(session_state "$1") == gone ]] && return
  orca terminal close --terminal "$1" --json >/dev/null 2>&1
  [[ $(session_state "$1") == gone ]]
}

# Prints one line per agent terminal in the worktree: its handle, the minutes since its last output,
# and its title, separated by tabs. Fails when Orca gives no answer.
sessions_in() {
  orca terminal list --worktree "path:$1" --json 2>/dev/null | jq -r --argjson now $EPOCHSECONDS '
    .result.terminals // error("no terminals") | .[] | select(.agentIdentity != null)
    | [.handle, (($now - .lastOutputAt / 1000) / 60 | floor), .title] | @tsv'
}

# Prints the minutes since the last output of an agent terminal in the worktree, or nothing
# when no agent terminal is open there. Fails when Orca gives no answer.
agent_idle_minutes_in() {
  orca terminal list --worktree "path:$1" --json 2>/dev/null | jq -er --argjson now $EPOCHSECONDS '
    [.result.terminals[]? | select(.agentIdentity != null) | .lastOutputAt] | max
    | if . == null then "" else ($now - . / 1000) / 60 | floor end'
}

# Claude Code saves each conversation under its configuration folder, and Orca lists the recent
# ones of a worktree as agents to resume, even after their terminal closed.
session_forget() {
  local project=${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/${1//[^A-Za-z0-9]/-} prompt=$2 f
  local -a candidates
  candidates=(${(f)"$(grep -lF -- "${prompt#/* }" $project/*.jsonl(N) /dev/null)"})
  for f in ${candidates:#/dev/null}; do
    [[ $(first_prompt "$f") == "$prompt" ]] || continue
    mv "$f" "$3/"
    [[ -d ${f:r} ]] && mv "${f:r}" "$3/"
  done
}

# Prints the first prompt of a saved conversation, with a slash command rebuilt as the user typed it.
first_prompt() {
  jq -rn 'first(inputs | select(.type == "user" and (.message.content | type) == "string")
    | .message.content)
    | if test("<command-name>") then
        [capture("<command-name>(?<n>[^<]*)</command-name>").n,
         (capture("<command-args>(?<a>[^<]*)</command-args>").a // empty)]
        | map(select(. != "")) | join(" ")
      else . end' "$1" 2>/dev/null
}
