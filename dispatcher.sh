#!/bin/zsh
# Starts one Claude session in the Orca `automations` worktree per GitLab or Jira event,
# and closes each session some time after it finishes. Runs from the launchd job that install.sh writes.
set -uo pipefail
zmodload zsh/datetime zsh/system

CODE_DIR=${0:A:h}
# The folder for automations.local.conf, state/ and logs/. Tests point it to a temporary folder.
DATA_DIR=${AGENT_DISPATCHER_DATA:-$CODE_DIR}

source "$CODE_DIR/automations.conf"
[[ -f $DATA_DIR/automations.local.conf ]] && source "$DATA_DIR/automations.local.conf"
source "$CODE_DIR/runner.sh"

STATE="$DATA_DIR/state"
JOBS="$STATE/jobs"
SEEN="$STATE/seen"
TRANSCRIPTS="$DATA_DIR/logs/transcripts"
SESSIONS="$DATA_DIR/logs/sessions"
RUNS="$STATE/runs"
BLOCKED="$STATE/blocked"
DELIVERY="$STATE/delivery"
mkdir -p "$JOBS" "$SEEN" "$TRANSCRIPTS" "$SESSIONS" "$RUNS" "$BLOCKED" "$DELIVERY"

# A poll and close-finished.sh both close sessions, so only one of them runs at a time.
# The lock stops when the process exits.
take_poll_lock() { : >> "$STATE/poll.lock" && zsystem flock -t "$1" "$STATE/poll.lock" 2>/dev/null; }

now() { strftime "$1" $EPOCHSECONDS; }
log() { local ts; strftime -s ts '%F %T' $EPOCHSECONDS; print -r -- "$ts $*"; }
notify() {
  osascript -e 'on run argv' -e 'display notification (item 2 of argv) with title (item 1 of argv)' -e 'end run' \
    "$1" "$2" >/dev/null 2>&1 || true
}
mark_seen() { print -rl -- "${@:2}" >> "$SEEN/$1"; }

# The runner answered in a shape that runner.sh does not know. No session starts until you fix
# runner.sh and delete the file, because a launch without a handle can leave an untracked session.
RUNNER_BROKEN="$STATE/runner-broken"
runner_broken() {
  [[ -e $RUNNER_BROKEN ]] && return
  print -r -- "$1" > "$RUNNER_BROKEN"
  log "Stopped all launches: $1. Fix runner.sh, then delete $RUNNER_BROKEN"
  notify "Claude automations stopped" "$1"
}

# Prints the rows whose key (first column) the watcher has not handled yet. Without a seen
# file, enabling a watcher would start a session for every old event, so the first call
# records the current rows as handled instead.
new_rows() {
  local watcher=$1 rows=$2
  if [[ ! -f $SEEN/$watcher ]]; then
    cut -f1 <<< "$rows" | sed '/^$/d' > "$SEEN/$watcher"
    log "First run of $watcher: marked $(wc -l < "$SEEN/$watcher" | tr -d ' ') existing events as handled" >&2
    return
  fi
  awk -F'\t' 'FILENAME == ARGV[1] { seen[$0]; next } $1 != "" && !($1 in seen)' "$SEEN/$watcher" - <<< "$rows"
}

fill_url() { print -r -- "${1//\{url\}/$2}"; }

# Prints the reason when a skill command or the triage marker cannot work.
config_error() {
  local name value
  for name value in PR_REVIEW_COMMAND "$PR_REVIEW_COMMAND" TRIAGE_COMMAND "$TRIAGE_COMMAND" \
      "${(@kv)STEP_COMMANDS}"; do
    [[ $value == *'{url}'* ]] || { print -r -- "the command for $name has no {url}"; return; }
  done
  for name in ${(k)STEP_WATCHER}; do
    [[ -n ${STEP_COMMANDS[$name]:-} ]] || { print -r -- "STEP_COMMANDS has no command for $name"; return; }
  done
  [[ -z $VERIFY_COMMAND || $VERIFY_COMMAND == *'{url}'* ]] || { print -r -- "VERIFY_COMMAND has no {url}"; return; }
  [[ -n $TRIAGE_DONE_MARKER && $TRIAGE_DONE_MARKER != *'"'* ]] \
    || { print -r -- "TRIAGE_DONE_MARKER is empty or contains a double quote"; return; }
  [[ -r $OUTCOME_PROMPT_FILE ]] || print -r -- "OUTCOME_PROMPT_FILE $OUTCOME_PROMPT_FILE cannot be read"
}

update_job() { jq --argjson now $EPOCHSECONDS "$2" "$1" > "$1.tmp" && mv "$1.tmp" "$1"; }

# A job file is also the lock for its MR or work item: one session per target at a time.
# A finished session that closes on its own gives up the lock to the next job.
closable() {
  local kind
  kind=$(jq -r 'select(.idle_since != null and (.needs_input | not)) | .kind' "$1") && [[ -n $kind ]] \
    && (( ! ${KEEP_OPEN[(Ie)$kind]} ))
}

end_job() {
  local command
  command=$(jq -r '.command // empty' "$1")
  [[ -n $command ]] && session_forget "$AUTOMATIONS_WORKTREE" "$command" "$SESSIONS"
  rm -f "$1"
}

close_job() {
  local f=$1 lock=${1:t:r} kind url handle
  IFS=$'\t' read -r kind url handle < <(jq -r '[.kind, .url, .handle] | @tsv' "$f")
  local transcript=$TRANSCRIPTS/$lock-$(now %Y%m%d-%H%M).txt
  session_tail "$handle" 5000 > "$transcript"
  if ! session_close "$handle"; then
    rm -f "$transcript"
    if [[ $(jq -r '.close_failed // false' "$f") == false ]]; then
      log "Could not close the $kind session for $url, trying again on every poll"
      notify "Claude $kind session not closed" "$url"
      update_job "$f" '.close_failed = true'
    fi
    return 1
  fi
  end_job "$f"
  log "Closed the $kind session for $url"
}

typeset -A launched_repo
can_launch() {
  local lock=$1 repo=$2
  # Skills fetch into the clone while they set up their worktree, and parallel fetches collide.
  { [[ ! -e $JOBS/$lock.json ]] || closable "$JOBS/$lock.json"; } \
    && [[ -z $repo || -z ${launched_repo[$repo]:-} ]] && (( RUNNING < MAX_RUNNING ))
}

refresh_worktree() {
  (( ${REFRESHED:-0} )) && return
  REFRESHED=1
  git -C "$AUTOMATIONS_WORKTREE" fetch -q origin main \
    && git -C "$AUTOMATIONS_WORKTREE" checkout -q --detach origin/main \
    || log "Could not move $AUTOMATIONS_WORKTREE to origin/main"
}

launch() {
  local kind=$1 lock=$2 repo=$3 url=$4 command=$5 trigger=${6:-} handle err=$STATE/launch-error
  [[ ! -e $RUNNER_BROKEN ]] && can_launch "$lock" "$repo" || return 1
  [[ -e $JOBS/$lock.json ]] && { close_job "$JOBS/$lock.json" || return 1; }
  refresh_worktree

  handle=$(session_start "$AUTOMATIONS_WORKTREE" "$command" 2> "$err")
  case $? in
    0) ;;
    2) runner_broken "the launch for $url returned no handle: $(<$err)"; return 1 ;;
    *) log "Launch failed for $url: $(<$err)"; return 1 ;;
  esac

  jq -n --arg kind "$kind" --arg url "$url" --arg handle "$handle" --argjson started $EPOCHSECONDS \
    --arg command "$command" --arg trigger "$trigger" \
    '{kind: $kind, url: $url, handle: $handle, started: $started, idle_since: null, notified: false,
      command: $command, trigger: $trigger}' > "$JOBS/$lock.json"
  [[ -n $repo ]] && launched_repo[$repo]=1
  (( RUNNING += 1 ))
  log "Started $kind for $url"
  notify "Claude $kind started" "$url"
}

load_assigned() {
  ASSIGNED=$(glab api --paginate "merge_requests?scope=assigned_to_me&state=opened&per_page=100" \
    | jq -s -c 'add // []')
}

typeset -A detail
mr_detail() {
  [[ -n ${detail[$1-$2]:-} ]] && return
  detail[$1-$2]=$(glab api "projects/$1/merge_requests/$2?include_diverged_commits_count=true")
}

# True when someone works on the branch: uncommitted changes to tracked files, or a live agent in
# its worktree. An idle agent still counts, because it can wait for an answer in the middle of a task.
# Sets BUSY_REASON.
branch_busy() {
  local clone="$GITLAB_ROOT/${1#$GITLAB_GROUP/}" branch=$2 wt idle
  [[ -e $clone/.git ]] || return 1
  for wt in ${(f)"$(git -C "$clone" worktree list --porcelain | awk -v b="branch refs/heads/$branch" '/^worktree /{p=substr($0,10)} $0==b{print p}')"}; do
    if [[ -n $(git -C "$wt" status --porcelain --untracked-files=no 2>/dev/null) ]]; then
      BUSY_REASON="${wt:t} has uncommitted changes"
      return 0
    fi
    idle=$(agent_idle_minutes_in "$wt") || continue
    if [[ -n $idle ]]; then
      BUSY_REASON="an agent terminal is open in ${wt:t}, with no output for $idle min"
      return 0
    fi
  done
  return 1
}

# Notifies one time when an MR with new events stays blocked by branch_busy for BLOCKED_NOTIFY_MIN.
# The file of the MR holds the time that the block started and whether the notification went out.
waiting() {
  local url=$2 file="$BLOCKED/$1" since notified
  [[ -f $file ]] || print -r -- "$EPOCHSECONDS 0" > "$file"
  read -r since notified < "$file"
  (( ! notified && EPOCHSECONDS - since >= BLOCKED_NOTIFY_MIN * 60 )) || return 0
  log "Waiting to run on $url: $BUSY_REASON"
  notify "Claude waits for you" "$url: $BUSY_REASON"
  print -r -- "$since 1" > "$file"
}

watch_pr_review() {
  local rows key pid iid url
  # A draft stays out of the seen file, so its review starts on the first poll after it is ready.
  rows=$(glab api --paginate "todos?action=review_requested&state=pending&type=MergeRequest" \
    | jq -s -r 'add // [] | .[] | select(.target.state == "opened" and (.target.draft | not)) | [.id, .project.id, .target.iid, .target_url] | @tsv') || return

  while IFS=$'\t' read -r -u 3 key pid iid url; do
    launch review "mr-$pid-$iid" "$pid" "$url" "$(fill_url "$PR_REVIEW_COMMAND" "$url")" "review requested" \
      && mark_seen pr-review "$key"
  done 3< <(new_rows pr-review "$rows")
}

typeset -A merge_method
# An ff or rebase_merge project merges an MR only when it is not behind its target. GitLab hides
# need_rebase behind any other blocking reason, so the watcher asks for the diverged count.
behind_target() {
  local pid=$1 iid=$2 min
  [[ -n ${merge_method[$pid]:-} ]] || merge_method[$pid]=$(glab api "projects/$pid" | jq -r '.merge_method') || return 1
  if [[ ${merge_method[$pid]} == (ff|rebase_merge) ]]; then
    min=1
  else
    (( REBASE_BEHIND_MIN > 0 )) || return 1
    min=$REBASE_BEHIND_MIN
  fi
  mr_detail "$pid" "$iid" && jq -e --argjson min "$min" '.diverged_commits_count >= $min' <<< "${detail[$pid-$iid]}" >/dev/null
}

# Each row: key, project id, iid, url, project path, source branch.
row() { print -r -- ${(pj:\t:)@}; }
add_row() { ROWS+=${(pj:\t:)@}$'\n'; }
mr_fields='[.project_id, .iid, .web_url, (.references.full | sub("!.*"; "")), .source_branch]'

# update_rows and pipeline_rows put their rows in ROWS, not on stdout: in a subshell, the
# detail and merge_method caches would not last until the next call.
update_rows() {
  local sha flagged pid iid url project branch
  ROWS=
  while IFS=$'\t' read -r -u 3 sha flagged pid iid url project branch; do
    [[ $flagged == true ]] || behind_target "$pid" "$iid" || continue
    add_row "$pid-$iid-$sha" "$pid" "$iid" "$url" "$project" "$branch"
  done 3< <(jq -r ".[] | [.sha, (.detailed_merge_status == \"need_rebase\" or .has_conflicts)] + $mr_fields | @tsv" <<< "$ASSIGNED")
}

pipeline_rows() {
  local pid iid url project branch pipeline
  ROWS=
  while IFS=$'\t' read -r -u 3 pid iid url project branch; do
    mr_detail "$pid" "$iid" || continue
    pipeline=$(jq -r 'select(.head_pipeline.status == "failed") | .head_pipeline.id' <<< "${detail[$pid-$iid]}")
    [[ -z $pipeline ]] || add_row "$pid-$iid-$pipeline" "$pid" "$iid" "$url" "$project" "$branch"
  done 3< <(jq -r ".[] | $mr_fields | @tsv" <<< "$ASSIGNED")
}

failed_jobs() {
  glab api "projects/$1/pipelines/$2/jobs?scope[]=failed&per_page=100" \
    | jq -r ".[] | select((.allow_failure | not) ${3:+and $3}) | .name" | sort -u
}

# Sets CAUSE to own, shared, or none, and FAILED_JOBS to the failed jobs of the MR pipeline.
# Only a script failure comes from the code. A failure is shared when the latest finished
# pipeline of the target branch fails the same jobs.
typeset -A target_failures
pipeline_cause() {
  local pid=$1 iid=$2 pipeline=$3 failed target base
  failed=$(failed_jobs "$pid" "$pipeline" '.failure_reason == "script_failure"') || return
  FAILED_JOBS=$failed
  CAUSE=none
  [[ -n $failed ]] || return 0
  mr_detail "$pid" "$iid" || return
  target=$(jq -r '.target_branch' <<< "${detail[$pid-$iid]}")
  if [[ -z ${target_failures[$pid:$target]+x} ]]; then
    base=$(glab api "projects/$pid/pipelines?ref=$(jq -rn --arg b "$target" '$b | @uri')&scope=finished&per_page=1" \
      | jq -r '.[0].id // empty') || return
    target_failures[$pid:$target]=
    [[ -n $base ]] && { target_failures[$pid:$target]=$(failed_jobs "$pid" "$base") || return; }
  fi
  CAUSE=own
  [[ -z $(comm -23 <(print -r -- "$failed") <(print -r -- "${target_failures[$pid:$target]}")) ]] && CAUSE=shared
  return 0
}

unresolved_threads() {
  glab api --paginate "projects/$1/merge_requests/$2/discussions?per_page=100" \
    | jq -s '[add // [] | .[] | select(.notes[0].resolvable and (.notes[0].resolved | not))] | length'
}

address_rows() {
  local me=$1 pid iid url project branch

  # A review that a person submits on an MR assigned to me.
  glab api --paginate "todos?action=review_submitted&state=pending&type=MergeRequest" \
    | jq -s -r --arg me "$me" 'add // [] | .[]
        | select(.target.state == "opened" and (.target.draft | not) and any(.target.assignees[]?; .username == $me))
        | ["todo-\(.id)", .project.id, .target.iid, .target_url, .project.path_with_namespace, .target.source_branch] | @tsv' || return

  # The bot and people who post their comments one by one never submit a review, so these
  # come from the discussions of each MR. A thread key holds the ids of its threads.
  local seen_threads=$(grep -h '^threads-' "$SEEN/address-comments" 2>/dev/null | cut -d- -f2 | tr ',' '\n' \
    | jq -R -s 'split("\n") | map(select(. != "") | {(.): true}) | add // {}')
  while IFS=$'\t' read -r -u 3 pid iid url project branch; do
    glab api --paginate "projects/$pid/merge_requests/$iid/discussions?per_page=100" \
      | jq -s -r --arg bot "$BOT_USERNAME" --arg marker "$BOT_SUMMARY_MARKER" --arg me "$me" \
          --argjson settle $(( SETTLE_MIN * 60 )) --argjson min "$REVIEW_MIN_THREADS" --argjson seen "$seen_threads" \
          --arg pid "$pid" --arg iid "$iid" --arg url "$url" --arg project "$project" --arg branch "$branch" '
        def quiet: now - (sub("\\.[0-9]+"; "") | fromdateiso8601) > $settle;
        def row(key): [key, $pid, $iid, $url, $project, $branch] | @tsv;
        (add // []) as $threads
        | ($threads | map(.notes[] | select(.system | not))) as $notes
        | ($notes | map(select(.author.username == $bot))) as $bot_notes
        | ($bot_notes | map(select(.body | startswith($marker))) | max_by(.updated_at)
            | select(. != null and (.updated_at | quiet)) | row("bot-\(.id)-\(.updated_at)")),
          ($threads | map(.notes[0] | select(.resolvable and (.resolved | not) and (.system | not)
                and .author.username != $bot and .author.username != $me and ($seen[.id | tostring] | not)))
            | group_by(.author.username)[]
            | select(length >= $min)
            | .[0].author.username as $author
            | select($notes | map(select(.author.username == $author) | .created_at) | max | quiet)
            | row("threads-\(map(.id | tostring) | join(","))")),
          ($bot_notes | select(length > 0 and all(.body | startswith($marker) | not)
                and (map(.updated_at) | max | quiet))
            | row("bot-unmatched-\($pid)-\($iid)"))'
  done 3< <(jq -r ".[] | select(.draft | not) | $mr_fields | @tsv" <<< "$ASSIGNED")
}

# The bot posted on an MR and went quiet, but none of its notes starts with BOT_SUMMARY_MARKER.
# Then the bot changed its format, and its reviews no longer start sessions. Reports each MR one time.
report_bot_drift() {
  local key pid iid url
  while IFS=$'\t' read -r -u 3 key pid iid url; do
    grep -qxF -- "$key" "$SEEN/bot-drift" 2>/dev/null && continue
    log "The bot $BOT_USERNAME posted on $url, but none of its notes starts with BOT_SUMMARY_MARKER"
    notify "Claude ignores the review bot" "$url: no note of the bot matches BOT_SUMMARY_MARKER"
    mark_seen bot-drift "$key"
  done 3< <(grep '^bot-unmatched-' <<< "$1")
}

typeset -A STEP_WATCHER=(rebase update-branch fix fix-pipeline address address-comments)
typeset -A STEP_LIMIT=(fix FIX_MAX_PER_DAY address ADDRESS_MAX_PER_DAY)

# Collects the new events of each MR: mr_info holds the MR, mr_keys the event keys per step.
typeset -A mr_info mr_keys
collect() {
  local step=$1 key pid iid url project branch
  while IFS=$'\t' read -r -u 3 key pid iid url project branch; do
    mr_info[$pid-$iid]=$(row "$pid" "$iid" "$url" "$project" "$branch")
    mr_keys[$step:$pid-$iid]+="$key"$'\n'
  done 3< <(new_rows "${STEP_WATCHER[$step]}" "$2")
}

# Marks the events of a step as handled without a session. A reason also goes to the log
# and to a notification.
skip() {
  local step=$1 mr=$2 reason=${3:-} url=${${(ps:\t:)mr_info[$2]}[3]}
  if [[ -n $reason ]]; then
    log "Skipped $step for $url: $reason"
    notify "Claude skipped $step" "$url: $reason"
  fi
  mark_seen "${STEP_WATCHER[$step]}" ${(f)mr_keys[$step:$mr]}
}

under_limit() {
  local step=$1 mr=$2 limit runs=0 today="$RUNS/$(now %F)"
  limit=${(P)STEP_LIMIT[$step]}
  [[ -f $today ]] && runs=$(grep -cxF -- "$step $mr" "$today")
  (( runs < limit )) && return
  skip "$step" "$mr" "it reached $limit runs today"
  return 1
}

# Prints the steps that can share one session: the first step, and the steps after it up to the
# first unchainable one. An unchainable first step runs alone. The other steps wait for a later poll.
chain() {
  local step
  print -r -- $1
  (( ${UNCHAINABLE_STEPS[(Ie)$1]} )) && return
  for step in ${@:2}; do
    (( ${UNCHAINABLE_STEPS[(Ie)$step]} )) && return
    print -r -- $step
  done
}

mr_prompt() {
  local url=$1 step
  local -a commands
  for step in ${@:2}; do commands+=("$(fill_url "${STEP_COMMANDS[$step]}" "$url")"); done
  if (( $#commands == 1 )); then
    print -r -- $commands[1]
  else
    print -r -- "Run \`${(pj:\`, then run \`:)commands}\`."
  fi
}

# Prints why each step of a session runs, from the event keys of the step. The fix step reads
# FAILED_JOBS, so pipeline_cause must run first.
mr_trigger() {
  local mr=$1 step key reviews threads bot
  local -a keys parts texts ids
  for step in ${@:2}; do
    keys=(${(f)mr_keys[$step:$mr]})
    case $step in
      rebase) texts+=("needs rebase at ${${keys[-1]##*-}[1,7]}") ;;
      fix) texts+=("pipeline ${keys[-1]##*-} failed: ${(pj:, :)${(f)FAILED_JOBS:-}}") ;;
      address)
        reviews=0 threads=0 bot=0 parts=()
        for key in $keys; do
          case $key in
            todo-*) (( reviews += 1 )) ;;
            bot-*) (( bot += 1 )) ;;
            threads-*) ids=(${(s:,:)key#threads-}); (( threads += $#ids )) ;;
          esac
        done
        (( reviews )) && parts+=("review submitted")
        (( bot )) && parts+=("bot summary")
        (( threads == 1 )) && parts+=("1 unresolved thread")
        (( threads > 1 )) && parts+=("$threads unresolved threads")
        texts+=("${(pj:, :)parts}") ;;
    esac
  done
  print -r -- "${(pj:; :)texts}"
}

# One session per MR runs every step that the MR needs, in a fixed order. A rebase starts a
# new pipeline, so a rebase replaces the pipeline fix, and the next pipeline decides.
watch_mrs() {
  local me rows pid iid url project branch mr step command trigger threads
  local -a steps
  # A skipped event stays new, so a later poll picks it up.
  (( RUNNING < MAX_RUNNING )) || return
  load_assigned || return

  if (( ENABLE_UPDATE_BRANCH )); then
    update_rows && collect rebase "$ROWS"
  fi
  if (( ENABLE_FIX_PIPELINE )); then
    pipeline_rows && collect fix "$ROWS"
  fi
  if (( ENABLE_ADDRESS_COMMENTS )); then
    if me=$(glab api user | jq -r '.username') && rows=$(address_rows "$me"); then
      report_bot_drift "$rows"
      collect address "$(grep -v '^bot-unmatched-' <<< "$rows")"
    fi
  fi

  for mr in ${(k)mr_info}; do
    IFS=$'\t' read -r pid iid url project branch <<< "${mr_info[$mr]}"
    can_launch "mr-$mr" "$pid" || continue

    steps=()
    [[ -n ${mr_keys[rebase:$mr]:-} ]] && steps+=(rebase)
    if [[ -n ${mr_keys[fix:$mr]:-} ]] && (( ! $#steps )) && under_limit fix "$mr"; then
      pipeline_cause "$pid" "$iid" "${${mr_keys[fix:$mr]%$'\n'}##*-}" || continue
      case $CAUSE in
        own) steps+=(fix) ;;
        shared) skip fix "$mr" "the target branch fails the same jobs" ;;
        none) skip fix "$mr" ;;
      esac
    fi
    if [[ -n ${mr_keys[address:$mr]:-} ]] && under_limit address "$mr"; then
      threads=$(unresolved_threads "$pid" "$iid") || continue
      (( threads )) && steps+=(address) || skip address "$mr"
    fi
    (( $#steps )) || continue
    if branch_busy "$project" "$branch"; then
      waiting "$mr" "$url"
      continue
    fi

    steps=($(chain $steps))
    command=$(mr_prompt "$url" $steps)
    trigger=$(mr_trigger "$mr" $steps)

    launch "$steps[-1]" "mr-$mr" "$pid" "$url" "$command" "$trigger" || continue
    rm -f "$BLOCKED/$mr"
    for step in $steps; do
      mark_seen "${STEP_WATCHER[$step]}" ${(f)mr_keys[$step:$mr]}
      [[ -n ${STEP_LIMIT[$step]:-} ]] && print -r -- "$step $mr" >> "$RUNS/$(now %F)"
    done
  done

  # An MR without new events no longer waits.
  local file
  for file in $BLOCKED/*(N); do
    [[ -n ${mr_info[${file:t}]:-} ]] || rm -f "$file"
  done
}

jira_issues() {
  twg jira workitem query --jql "$1 ORDER BY created DESC" --limit 50 -o json --output-summary none \
    | jq -r '.data.issues[] | [.key, .url] | @tsv'
}

watch_triage() {
  local rows key url
  local -a triaged
  rows=$(jira_issues "$TRIAGE_JQL") || return
  # JQL cannot exclude comment text, because `!~` matches any issue with one comment that lacks it.
  triaged=(${(f)"$(jira_issues "($TRIAGE_JQL) AND comment ~ \"\\\"$TRIAGE_DONE_MARKER\\\"\"" | cut -f1)"}) || return

  while IFS=$'\t' read -r -u 3 key url; do
    if (( ${triaged[(Ie)$key]} )); then
      mark_seen triage "$key"
      continue
    fi
    launch triage "jira-$key" "" "$url" "$(fill_url "$TRIAGE_COMMAND" "$url")" "matched TRIAGE_JQL" \
      && mark_seen triage "$key"
  done 3< <(new_rows triage "$rows")
}

# Starts to follow each MR assigned to you that merged. A file in DELIVERY holds the MR until it
# reaches production. The merged list covers 7 days, so an MR merged while the job was stopped still counts.
track_merged() {
  local rows key pid iid url sha merged
  rows=$(glab api --paginate "merge_requests?scope=assigned_to_me&state=merged&updated_after=$(jq -rn 'now - 604800 | todate')&per_page=100" \
    | jq -s -r 'add // [] | .[] | select(.merged_at != null)
        | ["\(.project_id)-\(.iid)", .project_id, .iid, .web_url,
           ([.merge_commit_sha, .squash_commit_sha, .sha] | map(select(. != null and . != "")) | first),
           (.merged_at | sub("\\.[0-9]+"; "") | fromdateiso8601)] | @tsv') || return

  while IFS=$'\t' read -r -u 3 key pid iid url sha merged; do
    jq -n --argjson pid "$pid" --argjson iid "$iid" --arg url "$url" --arg sha "$sha" --argjson merged "$merged" \
      '{pid: $pid, iid: $iid, url: $url, sha: $sha, merged_at: $merged, deployed_at: null}' > "$DELIVERY/$key.json"
    mark_seen delivery "$key"
  done 3< <(new_rows delivery "$rows")
}

# Sets PROD to the sha and the finish time of the latest successful deploy of the project to
# PROD_ENVIRONMENT, or to none when the project never deployed there.
typeset -A prod_deploy
latest_deploy() {
  local pid=$1
  if [[ -z ${prod_deploy[$pid]:-} ]]; then
    prod_deploy[$pid]=$(glab api "projects/$pid/deployments?environment=$(jq -rn --arg e "$PROD_ENVIRONMENT" '$e | @uri')&status=success&order_by=finished_at&sort=desc&per_page=1" \
      | jq -r '.[0] | if . == null then "none"
          else [.sha, ((.deployable.finished_at // .updated_at) | sub("\\.[0-9]+"; "") | fromdateiso8601)] | @tsv end') \
      || { unset "prod_deploy[$pid]"; return 1; }
  fi
  PROD=${prod_deploy[$pid]}
}

# A deploy contains the MR when the merged commit is an ancestor of the deployed commit.
deployed() {
  [[ $(glab api "projects/$1/repository/merge_base?refs[]=$2&refs[]=$3" | jq -r '.id // empty') == "$2" ]]
}

# Follows each merged MR to production. A verify session starts VERIFY_AFTER_MIN after the deploy,
# so production has traffic on the change. An MR that stays out of production for DEPLOY_STUCK_MIN
# goes into one notification per day.
watch_delivery() {
  local f pid iid url sha merged deployed_at prod_sha prod_at
  local -a stuck
  track_merged
  for f in $DELIVERY/*.json(N); do
    IFS=$'\t' read -r pid iid url sha merged deployed_at \
      < <(jq -r '[.pid, .iid, .url, .sha, .merged_at, (.deployed_at // 0)] | @tsv' "$f")
    if (( ! deployed_at )); then
      latest_deploy "$pid" || continue
      if [[ $PROD == none ]]; then
        log "Stopped following $url: the project has no deploy to $PROD_ENVIRONMENT"
        rm -f "$f"
        continue
      fi
      IFS=$'\t' read -r prod_sha prod_at <<< "$PROD"
      if ! deployed "$pid" "$sha" "$prod_sha"; then
        (( EPOCHSECONDS - merged >= DEPLOY_STUCK_MIN * 60 )) && stuck+=("$url")
        continue
      fi
      deployed_at=$prod_at
      update_job "$f" ".deployed_at = $deployed_at"
      log "$url reached $PROD_ENVIRONMENT"
      if [[ -z $VERIFY_COMMAND ]]; then
        notify "MR in $PROD_ENVIRONMENT" "$url"
        rm -f "$f"
        continue
      fi
    fi
    (( EPOCHSECONDS - deployed_at >= VERIFY_AFTER_MIN * 60 )) || continue
    launch verify "mr-$pid-$iid" "$pid" "$url" "$(fill_url "$VERIFY_COMMAND" "$url")" \
        "in $PROD_ENVIRONMENT since $(strftime '%F %H:%M' $deployed_at)" \
      && rm -f "$f"
  done
  report_stuck $stuck
}

report_stuck() {
  local today=$(now %F) last= url
  (( $# )) || return 0
  [[ -f $STATE/delivery-digest ]] && last=$(<$STATE/delivery-digest)
  [[ $last == $today ]] && return 0
  for url in $@; do log "Merged but not in $PROD_ENVIRONMENT after $DEPLOY_STUCK_MIN min: $url"; done
  notify "$# merged MRs not in $PROD_ENVIRONMENT" "${(j:, :)@}"
  print -r -- "$today" > "$STATE/delivery-digest"
}

# A session that needs you stays open until you close its terminal, and it holds the lock
# on its MR or work item until then. It does not count toward MAX_RUNNING.
needs_you() {
  local f=$1 kind=$2 url=$3 reason=${4:-a tool waits for you}
  update_job "$f" '.needs_input = true | .idle_since //= $now'
  log "The $kind session for $url needs you: $reason"
  notify "Claude $kind needs you" "$url"
}

# Prints the outcome (done, needs-input or failed) and what decided it (status-line or classifier).
# Claude ends its turn the same way after a question and after a finished task. Without a status
# line, a short model call tells the two apart, and a failed call counts as needs-input.
session_outcome() {
  local tail line
  tail=$(session_tail "$1" 300 | grep -v '^[[:space:]]*$' | tail -n 60)
  if [[ -n $OUTCOME_PATTERN ]]; then
    for line in ${(Oaf)tail}; do
      if [[ $line =~ $OUTCOME_PATTERN && ${match[1]:-} == (done|needs-input|failed) ]]; then
        print -r -- "$match[1] status-line"
        return
      fi
    done
  fi
  if print -r -- "$tail" | claude -p --model "$OUTCOME_MODEL" --tools "" --strict-mcp-config --setting-sources "" \
      --disable-slash-commands --no-session-persistence --system-prompt "$(<$OUTCOME_PROMPT_FILE)" \
      2>/dev/null | grep -qx 'DONE'; then
    print -r -- "done classifier"
  else
    print -r -- "needs-input classifier"
  fi
}

# Unknown keeps the job file, so a runner that does not answer never releases a lock.
unknown_state() {
  local f=$1 kind=$2 url=$3 since=$4 notified=$5
  if (( ! since )); then
    update_job "$f" '.unknown_since = $now'
    log "Could not read the state of the $kind session for $url, trying again on the next poll"
  elif (( EPOCHSECONDS - since > JOB_TIMEOUT_MIN * 60 )) && [[ $notified == false ]]; then
    notify "Claude $kind session unknown" "$url: the runner gave no state for $JOB_TIMEOUT_MIN min"
    update_job "$f" '.unknown_notified = true'
  fi
}

# A session that needs you, or a finished session of a KEEP_OPEN kind, holds the lock on its MR or
# work item. After RELEASE_LOCK_AFTER_MIN without activity, it closes, so a forgotten session does not
# block its MR forever. Activity that a poll sees resets the time.
release_stale_lock() {
  local f=$1 kind=$2 url=$3 idle_since=$4
  (( RELEASE_LOCK_AFTER_MIN > 0 && EPOCHSECONDS - idle_since >= RELEASE_LOCK_AFTER_MIN * 60 )) || return 0
  close_job "$f" || return 0
  log "Released the lock of the $kind session for $url after $RELEASE_LOCK_AFTER_MIN min without activity"
  notify "Claude $kind closed" "$url: no activity for $RELEASE_LOCK_AFTER_MIN min, transcript saved"
}

# Takes the minutes that a finished session stays open, and a job to look at in place of all of them.
reap() {
  local close_after_min=${1:-$CLOSE_AFTER_IDLE_MIN} job=${2:-*}
  local f kind url handle started idle_since notified needs_input unknown_since unknown_notified state
  local outcome decided_by
  for f in $JOBS/${~job}.json(N); do
    # Every field must be non-empty, because read merges empty fields between tabs.
    IFS=$'\t' read -r kind url handle started idle_since notified needs_input unknown_since unknown_notified \
      < <(jq -r '[.kind, .url, .handle, .started, (.idle_since // 0), .notified, (.needs_input // false),
                  (.unknown_since // 0), (.unknown_notified // false)] | @tsv' "$f")

    state=$(session_state "$handle")
    case $state in
      gone)
        log "The $kind session for $url was closed"
        end_job "$f"
        continue ;;
      hidden)
        log "Orca lost the tab of the $kind session for $url, so nobody can answer it"
        close_job "$f" && notify "Claude $kind closed" "$url: Orca lost its tab, transcript saved"
        continue ;;
      unknown)
        unknown_state "$f" "$kind" "$url" "$unknown_since" "$unknown_notified"
        continue ;;
    esac
    (( unknown_since )) && update_job "$f" '.unknown_since = null | .unknown_notified = false'
    if [[ $needs_input == true ]]; then
      if [[ $state == working ]]; then
        update_job "$f" '.idle_since = $now'
      else
        release_stale_lock "$f" "$kind" "$url" "$idle_since"
      fi
      continue
    fi

    if [[ $state == waiting ]]; then
      needs_you "$f" "$kind" "$url"
      continue
    fi

    if [[ $state == working ]]; then
      (( idle_since )) && update_job "$f" '.idle_since = null'
      if (( EPOCHSECONDS - started > JOB_TIMEOUT_MIN * 60 )) && [[ $notified == false ]]; then
        notify "Claude $kind still running" "$url"
        update_job "$f" '.notified = true'
      fi
      continue
    fi

    if (( ! idle_since )); then
      read -r outcome decided_by <<< "$(session_outcome "$handle")"
      if [[ $outcome != done ]]; then
        needs_you "$f" "$kind" "$url" "$outcome, by the $decided_by"
        continue
      fi
      update_job "$f" '.idle_since = $now'
      idle_since=$EPOCHSECONDS
      log "The $kind session for $url finished, by the $decided_by"
      notify "Claude $kind finished" "$url"
    fi
    # The job file of a KEEP_OPEN kind stays until you close the terminal, so it keeps the MR locked while you review.
    if ! closable "$f"; then
      release_stale_lock "$f" "$kind" "$url" "$idle_since"
      continue
    fi
    (( EPOCHSECONDS - idle_since < close_after_min * 60 )) && continue

    close_job "$f"
  done
}

# Orca can resume a closed session on its own. No job owns that session, so only this step closes it.
# Takes the minutes without output after which an idle untracked session closes.
close_untracked() {
  local close_after_min=$1 handle idle title transcript state
  local -a tracked
  UNTRACKED_CLOSED=0
  tracked=(${(f)"$(jq -r '.handle' $JOBS/*.json(N) < /dev/null)"})
  while IFS=$'\t' read -r handle idle title; do
    [[ -n $handle ]] && (( ! ${tracked[(Ie)$handle]} && idle >= close_after_min )) || continue
    state=$(session_state "$handle")
    [[ $state == (idle|hidden) ]] || continue
    transcript=$TRANSCRIPTS/untracked-${handle#term_}-$(now %Y%m%d-%H%M).txt
    session_tail "$handle" 5000 > "$transcript"
    if session_close "$handle"; then
      log "Closed the untracked session \"$title\""
      (( UNTRACKED_CLOSED++ ))
    else
      rm -f "$transcript"
      log "Could not close the untracked session \"$title\""
    fi
  done < <(sessions_in "$AUTOMATIONS_WORKTREE")
}

# Takes the seconds to wait for the lock. Returns non-zero, and logs the reason, when the run must stop.
preflight() {
  local reason
  if ! take_poll_lock "$1"; then
    log "Skipped the run: another run of the dispatcher or close-finished.sh holds the lock"
    return 1
  fi
  reason=$(config_error)
  if [[ -n $reason ]]; then
    log "Stopped: $reason in automations.conf"
    return 1
  fi
  reason=$(runner_ready)
  case $? in
    0) ;;
    2) runner_broken "$reason"; return 1 ;;
    *) log "$reason, retrying on the next poll"; return 1 ;;
  esac
}

main() {
  preflight 0 || return 0
  reap
  close_untracked "$CLOSE_AFTER_IDLE_MIN"
  [[ -e $RUNNER_BROKEN ]] && return 0
  RUNNING=$(jq -s 'map(select(.idle_since == null)) | length' $JOBS/*.json(N) < /dev/null)

  (( ENABLE_PR_REVIEW )) && watch_pr_review
  watch_mrs
  (( ENABLE_TRIAGE )) && [[ -n $TRIAGE_JQL ]] && watch_triage
  (( ENABLE_DELIVERY )) && watch_delivery
  return 0
}

# A test sources this file for its functions and must not start a poll.
if [[ $ZSH_EVAL_CONTEXT == toplevel ]]; then
  main
  exit 0
fi
