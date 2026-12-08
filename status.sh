#!/bin/zsh
# Lists the open sessions of the dispatcher with their live state. Writes nothing to state/,
# so it is safe to run while the launchd job polls.
source "${0:A:h}/dispatcher.sh"

# Prints the status and its detail, separated by a tab. The live state of the runner comes first,
# because a session that needed you can be at work again after you answer it.
job_status() {
  local f=$1 kind handle idle_since needs_input state left
  IFS=$'\t' read -r kind handle idle_since needs_input \
    < <(jq -r '[.kind, .handle, (.idle_since // 0), (.needs_input // false)] | @tsv' "$f")
  state=$(session_state "$handle")
  case $state in
    gone) print -r -- $'gone\tthe next poll removes the job' ;;
    unknown) print -r -- $'unknown\tthe runner gave no usable answer' ;;
    waiting) print -r -- $'needs you\ta tool waits for you' ;;
    hidden) print -r -- $'hidden\tOrca lost its tab, the next poll closes it' ;;
    working) print -r -- working ;;
    *)
      if [[ $needs_input == true ]]; then
        print -r -- "needs you$(release_detail "$idle_since")"
      elif (( ! idle_since )); then
        print -r -- $'idle\tthe next poll decides whether it finished'
      elif (( ${KEEP_OPEN[(Ie)$kind]} )); then
        print -r -- $'finished\tkept open'"$(release_detail "$idle_since" ', ')"
      else
        left=$(( CLOSE_AFTER_IDLE_MIN - (EPOCHSECONDS - idle_since) / 60 ))
        if (( left > 0 )); then
          print -r -- $'finished\t'"closes in $left min"
        else
          print -r -- $'finished\tcloses on the next poll'
        fi
      fi ;;
  esac
}

# Prints when a session that holds its lock closes for lack of activity, after the given separator.
release_detail() {
  (( RELEASE_LOCK_AFTER_MIN > 0 )) || return 0
  local left=$(( RELEASE_LOCK_AFTER_MIN - (EPOCHSECONDS - $1) / 60 )) sep=${2-$'\t'}
  print -r -- "${sep}closes in $(( left > 0 ? left : 0 )) min without activity"
}

target_name() {
  case $1 in
    */-/merge_requests/*) print -r -- "${${1%%/-/*}:t}!${1##*/}" ;;
    */browse/*) print -r -- "${1##*/}" ;;
    *) print -r -- "$1" ;;
  esac
}

age() {
  local m=$(( (EPOCHSECONDS - $1) / 60 ))
  if (( m < 60 )); then
    print -r -- "$m min"
  else
    print -r -- "$(( m / 60 )) h $(( m % 60 )) min"
  fi
}

# Lists the agent sessions in the worktree that no job owns, for example one that Orca resumed on its own.
untracked_json() {
  local handle idle title
  local -a tracked
  tracked=(${(f)"$(jq -r '.handle' $JOBS/*.json(N) < /dev/null)"})
  sessions_in "$AUTOMATIONS_WORKTREE" 2>/dev/null | while IFS=$'\t' read -r handle idle title; do
    (( ${tracked[(Ie)$handle]} )) && continue
    jq -nc --arg target "$title" --arg idle "$idle" --argjson after "$CLOSE_AFTER_IDLE_MIN" '
      {job: null, target: $target, url: null, kind: "untracked", trigger: "-", command: "-",
       status: "not tracked", detail: "a poll closes it after \($after) min without output",
       started: 0, age: "no output for \($idle) min"}'
  done
}

sessions_json() {
  local f url started st detail
  {
    untracked_json
    for f in $JOBS/*.json(N); do
      IFS=$'\t' read -r url started < <(jq -r '[.url, .started] | @tsv' "$f")
      IFS=$'\t' read -r st detail <<< "$(job_status "$f")"
      jq -c --arg job "${f:t:r}" --arg target "$(target_name "$url")" --arg age "$(age "$started")" \
          --arg status "$st" --arg detail "${detail:-}" '
        def text: if (. // "") == "" then "-" else . end;
        {job: $job, target: $target, url, kind, trigger: (.trigger | text), command: (.command | text),
         status: $status, detail: $detail, started, age: $age}' "$f"
    done
  } | jq -sc 'sort_by(.started)'
}

print_table() {
  local sessions=$1
  if [[ $(jq length <<< "$sessions") == 0 ]]; then
    print -r -- "No open sessions"
    return
  fi
  jq -r '["TARGET", "TRIGGER", "COMMAND", "STATUS", "AGE"],
    (.[] | [.target, .trigger, .command, ([.status, .detail] | map(select(. != "")) | join(", ")), .age])
    | @tsv' <<< "$sessions" | column -t -s $'\t'
}

tail_job() {
  local f=$JOBS/$1.json
  [[ -f $f ]] || { print -r -- "No open session $1" >&2; return 1; }
  session_tail "$(jq -r '.handle' "$f")" "$2"
}

usage() {
  print -r -- "Usage: status.sh [--json | --tail <job> [lines]]" >&2
  return 2
}

status_main() {
  local reason
  case ${1:-} in
    --tail) [[ -n ${2:-} ]] || { usage; return; }
            tail_job "$2" "${3:-200}"
            return ;;
    --json|'') ;;
    *) usage; return ;;
  esac
  # Without the runner, every session shows unknown, so the reason goes to stderr.
  reason=$(runner_ready) || print -r -- "$reason" >&2
  if [[ ${1:-} == --json ]]; then
    sessions_json
  else
    print_table "$(sessions_json)"
  fi
}

# A test sources this file for its functions and must not print the sessions.
if [[ $ZSH_EVAL_CONTEXT == toplevel ]]; then
  status_main "$@"
  exit
fi
