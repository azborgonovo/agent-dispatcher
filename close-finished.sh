#!/bin/zsh
# Closes the finished sessions now, in place of CLOSE_AFTER_IDLE_MIN minutes after they finish.
# It runs the same step as a poll, with no delay, so it closes only what a poll closes too.
source "${0:A:h}/status.sh"

# The log lines go to the log of the launchd job too.
LOG="$DATA_DIR/logs/automations.log"
functions[dispatcher_log]=$functions[log]
log() { dispatcher_log "$@" | tee -a "$LOG"; }

close_finished() {
  local job=${1:-} before after st detail
  if [[ -n $job && ! -f $JOBS/$job.json ]]; then
    print -u2 -r -- "No open session $job"
    return 1
  fi
  before=$(print -l $JOBS/*.json(N) | wc -l)
  reap 0 "$job"
  UNTRACKED_CLOSED=0
  [[ -z $job ]] && close_untracked 0
  after=$(print -l $JOBS/*.json(N) | wc -l)
  (( before > after || UNTRACKED_CLOSED )) || [[ -n $job ]] || print -r -- "No finished sessions to close"
  if [[ -n $job && -f $JOBS/$job.json ]]; then
    IFS=$'\t' read -r st detail <<< "$(job_status "$JOBS/$job.json")"
    print -u2 -r -- "Did not close $job: $st${detail:+, $detail}"
    return 1
  fi
}

close_main() {
  (( $# <= 1 )) && [[ ${1:-} != (-*|*[^[:alnum:]-]*) ]] || {
    print -u2 -r -- "Usage: close-finished.sh [job]"
    return 2
  }
  take_poll_lock 0 || print -r -- "Waiting for the poll to finish"
  preflight 300 || return 1
  close_finished "$@"
}

# A test sources this file for its functions and must not close sessions.
if [[ $ZSH_EVAL_CONTEXT == toplevel ]]; then
  close_main "$@"
  exit
fi
