#!/bin/zsh
# Starts one Claude session in the Orca `automations` worktree per GitLab or Jira event,
# and closes each session some time after it finishes. Runs from local.automations.plist.
set -uo pipefail
zmodload zsh/datetime

CODE_DIR=${0:A:h}
# The folder for automations.local.conf, state/ and logs/. Tests point it to a temporary folder.
DATA_DIR=${AGENT_DISPATCHER_DATA:-$CODE_DIR}

source "$CODE_DIR/automations.conf"
[[ -f $DATA_DIR/automations.local.conf ]] && source "$DATA_DIR/automations.local.conf"

STATE="$DATA_DIR/state"
JOBS="$STATE/jobs"
SEEN="$STATE/seen"
TRANSCRIPTS="$DATA_DIR/logs/transcripts"
RUNS="$STATE/runs"
BLOCKED="$STATE/blocked"
mkdir -p "$JOBS" "$SEEN" "$TRANSCRIPTS" "$RUNS" "$BLOCKED"

now() { strftime "$1" $EPOCHSECONDS; }
log() { print -r -- "$(now '%F %T') $*"; }
notify() { osascript -e "display notification \"$2\" with title \"$1\"" >/dev/null 2>&1 || true; }
mark_seen() { print -rl -- "${@:2}" >> "$SEEN/$1"; }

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

set_field() { jq --arg k "$2" --argjson v "$3" '.[$k] = $v' "$1" > "$1.tmp" && mv "$1.tmp" "$1"; }

# A job file is also the lock for its MR or work item: one session per target at a time.
# A finished session that closes on its own gives up the lock to the next job.
closable() {
  local kind
  kind=$(jq -r 'select(.idle_since != null and (.needs_input | not)) | .kind' "$1") && [[ -n $kind ]] \
    && (( ! ${KEEP_OPEN[(Ie)$kind]} ))
}

close_job() {
  local f=$1 lock=${1:t:r} kind url handle
  IFS=$'\t' read -r kind url handle < <(jq -r '[.kind, .url, .handle] | @tsv' "$f")
  orca terminal read --terminal "$handle" --limit 5000 --json 2>/dev/null \
    | jq -r '.result.terminal.tail[]?' > "$TRANSCRIPTS/$lock-$(now %Y%m%d-%H%M).txt"
  orca terminal close --terminal "$handle" --json >/dev/null 2>&1 || return 1
  rm -f "$f"
  log "Closed the $kind session for $url"
}

typeset -A launched_repo
can_launch() {
  local lock=$1 repo=$2
  # Skills fetch into the clone while they set up their worktree, and parallel fetches collide.
  { [[ ! -e $JOBS/$lock.json ]] || closable "$JOBS/$lock.json"; } \
    && [[ -z ${launched_repo[$repo]:-} ]] && (( RUNNING < MAX_RUNNING ))
}

refresh_worktree() {
  (( ${REFRESHED:-0} )) && return
  REFRESHED=1
  git -C "$AUTOMATIONS_WORKTREE" fetch -q origin main \
    && git -C "$AUTOMATIONS_WORKTREE" checkout -q --detach origin/main \
    || log "Could not move $AUTOMATIONS_WORKTREE to origin/main"
}

launch() {
  local kind=$1 lock=$2 repo=$3 url=$4 command=$5 out handle
  can_launch "$lock" "$repo" || return 1
  [[ -e $JOBS/$lock.json ]] && { close_job "$JOBS/$lock.json" || return 1; }
  refresh_worktree

  # A skill with disable-model-invocation starts only from a prompt that is its bare slash command.
  if ! out=$(orca agent launch --agent claude --surface terminal --worktree "path:$AUTOMATIONS_WORKTREE" \
      --prompt "$command" \
      --json 2>&1); then
    log "Launch failed for $url: ${out//$'\n'/ }"
    return 1
  fi
  handle=$(jq -r '.result.outcome.handle // empty' <<< "$out")
  if [[ -z $handle ]]; then
    log "Launch for $url returned no terminal: ${out//$'\n'/ }"
    return 1
  fi

  jq -n --arg kind "$kind" --arg url "$url" --arg handle "$handle" --argjson started $EPOCHSECONDS \
    '{kind: $kind, url: $url, handle: $handle, started: $started, idle_since: null, notified: false}' > "$JOBS/$lock.json"
  launched_repo[$repo]=1
  (( RUNNING += 1 ))
  log "Started $kind for $url"
  notify "Claude $kind started" "$url"
}

load_assigned() {
  [[ -n ${ASSIGNED:-} ]] && return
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
    idle=$(orca terminal list --worktree "path:$wt" --json 2>/dev/null | jq -r --argjson now $EPOCHSECONDS '
      [.result.terminals[]? | select(.agentIdentity != null) | .lastOutputAt] | max
      | select(. != null) | ($now - . / 1000) / 60 | floor') || continue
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
  local mr=$1 url=$2 file="$BLOCKED/$1" since notified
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
    launch review "mr-$pid-$iid" "$pid" "$url" "/pr-review $url comments-only" && mark_seen pr-review "$key"
  done 3< <(new_rows pr-review "$rows")
}

typeset -A merge_method
# An ff or rebase_merge project merges an MR only when it is not behind its target. GitLab hides
# need_rebase behind any other blocking reason, so the watcher asks for the diverged count.
behind_target() {
  local pid=$1 iid=$2
  [[ -n ${merge_method[$pid]:-} ]] || merge_method[$pid]=$(glab api "projects/$pid" | jq -r '.merge_method') || return 1
  [[ ${merge_method[$pid]} == (ff|rebase_merge) ]] || return 1
  mr_detail "$pid" "$iid" && jq -e '.diverged_commits_count > 0' <<< "${detail[$pid-$iid]}" >/dev/null
}

# Each row: key, project id, iid, url, project path, source branch.
row() { print -r -- ${(pj:\t:)@}; }
mr_fields='[.project_id, .iid, .web_url, (.references.full | sub("!.*"; "")), .source_branch]'

update_rows() {
  local sha flagged pid iid url project branch
  while IFS=$'\t' read -r -u 3 sha flagged pid iid url project branch; do
    [[ $flagged == true ]] || behind_target "$pid" "$iid" || continue
    row "$pid-$iid-$sha" "$pid" "$iid" "$url" "$project" "$branch"
  done 3< <(jq -r ".[] | [.sha, (.detailed_merge_status == \"need_rebase\" or .has_conflicts)] + $mr_fields | @tsv" <<< "$ASSIGNED")
}

pipeline_rows() {
  local pid iid url project branch pipeline
  while IFS=$'\t' read -r -u 3 pid iid url project branch; do
    mr_detail "$pid" "$iid" || continue
    pipeline=$(jq -r 'select(.head_pipeline.status == "failed") | .head_pipeline.id' <<< "${detail[$pid-$iid]}")
    [[ -z $pipeline ]] || row "$pid-$iid-$pipeline" "$pid" "$iid" "$url" "$project" "$branch"
  done 3< <(jq -r ".[] | $mr_fields | @tsv" <<< "$ASSIGNED")
}

failed_jobs() {
  glab api "projects/$1/pipelines/$2/jobs?scope[]=failed&per_page=100" \
    | jq -r ".[] | select((.allow_failure | not) ${3:+and $3}) | .name" | sort -u
}

# Sets CAUSE to own, shared, or none. Only a script failure comes from the code. A failure is
# shared when the latest finished pipeline of the target branch fails the same jobs.
typeset -A target_failures
pipeline_cause() {
  local pid=$1 iid=$2 pipeline=$3 failed target base
  failed=$(failed_jobs "$pid" "$pipeline" '.failure_reason == "script_failure"') || return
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
        | ($notes | map(select(.author.username == $bot and (.body | startswith($marker)))) | max_by(.updated_at)
            | select(. != null and (.updated_at | quiet)) | row("bot-\(.id)-\(.updated_at)")),
          ($threads | map(.notes[0] | select(.resolvable and (.resolved | not) and (.system | not)
                and .author.username != $bot and .author.username != $me and ($seen[.id | tostring] | not)))
            | group_by(.author.username)[]
            | select(length >= $min)
            | .[0].author.username as $author
            | select($notes | map(select(.author.username == $author) | .created_at) | max | quiet)
            | row("threads-\(map(.id | tostring) | join(","))"))'
  done 3< <(jq -r ".[] | select(.draft | not) | $mr_fields | @tsv" <<< "$ASSIGNED")
}

typeset -A STEP_WATCHER=(rebase update-branch fix fix-pipeline address address-comments)
typeset -A STEP_COMMAND=(rebase /update-branch fix /fix-failing-pipeline address /address-pr-comments)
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

# One session per MR runs every step that the MR needs, in a fixed order. A rebase starts a
# new pipeline, so a rebase replaces the pipeline fix, and the next pipeline decides.
watch_mrs() {
  local me rows pid iid url project branch mr step command threads
  local -a steps
  # A skipped event stays new, so a later poll picks it up.
  (( RUNNING < MAX_RUNNING )) || return
  load_assigned || return

  if (( ENABLE_UPDATE_BRANCH )); then
    rows=$(update_rows) && collect rebase "$rows"
  fi
  if (( ENABLE_FIX_PIPELINE )); then
    rows=$(pipeline_rows) && collect fix "$rows"
  fi
  if (( ENABLE_ADDRESS_COMMENTS )); then
    me=$(glab api user | jq -r '.username') && rows=$(address_rows "$me") && collect address "$rows"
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

    command="${STEP_COMMAND[$steps[1]]} $url"
    if (( $#steps > 1 )); then
      command="Run \`$command\`"
      for step in ${steps[2,-1]}; do command+=", then run \`${STEP_COMMAND[$step]} $url\`"; done
      command+="."
    fi

    launch "$steps[-1]" "mr-$mr" "$pid" "$url" "$command" || continue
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
  local rows triaged key url
  rows=$(jira_issues "$TRIAGE_JQL") || return
  # Every /triage-work-item comment starts with "Triaged with". JQL cannot exclude comment
  # text, because `!~` matches any issue with one comment that lacks it.
  triaged=$(jira_issues "($TRIAGE_JQL) AND comment ~ \"\\\"Triaged with\\\"\"" | cut -f1) || return

  while IFS=$'\t' read -r -u 3 key url; do
    if grep -qxF -- "$key" <<< "$triaged"; then
      mark_seen triage "$key"
      continue
    fi
    launch triage "jira-$key" "jira-$key" "$url" "/triage-work-item $url" && mark_seen triage "$key"
  done 3< <(new_rows triage "$rows")
}

# A session that needs you stays open until you close its terminal, and it holds the lock
# on its MR or work item until then. It does not count toward MAX_RUNNING.
needs_you() {
  local f=$1 kind=$2 url=$3
  jq --argjson now $EPOCHSECONDS '.needs_input = true | .idle_since //= $now' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  log "The $kind session for $url needs you"
  notify "Claude $kind needs you" "$url"
}

# Claude ends its turn the same way after a question and after a finished task, so a short
# model call reads the end of the session to tell the two apart. A failed call counts as INPUT.
finished_task() {
  orca terminal read --terminal "$1" --limit 300 --json 2>/dev/null \
    | jq -r '.result.terminal.tail[]?' | grep -v '^[[:space:]]*$' | tail -n 60 \
    | claude -p --model haiku --tools "" --strict-mcp-config --setting-sources "" \
        --disable-slash-commands --no-session-persistence \
        --system-prompt 'You read the end of a Claude Code session that ran a task with nobody watching. Decide whether the session now waits for a reply from its user. Reply with one word. Reply INPUT if the last message asks the user a question, asks the user to choose or approve something before the session goes on, or says that the session could not do its task. Reply DONE if the session did its task, even when the message lists next steps or open issues for other people, such as the author of a merge request.' \
        2>/dev/null | grep -qx 'DONE'
}

reap() {
  local f kind url handle started idle_since notified needs_input show
  for f in $JOBS/*.json(N); do
    # Every field must be non-empty, because read merges empty fields between tabs.
    IFS=$'\t' read -r kind url handle started idle_since notified needs_input \
      < <(jq -r '[.kind, .url, .handle, .started, (.idle_since // 0), .notified, (.needs_input // false)] | @tsv' "$f")

    # Orca keeps a record of a closed terminal for some time, with an exit cause.
    if ! show=$(orca terminal show --terminal "$handle" --json 2>/dev/null) \
        || ! jq -e '.result.terminal | .connected != false and .exitCause == null' <<< "$show" >/dev/null; then
      log "The $kind session for $url was closed"
      rm -f "$f"
      continue
    fi
    [[ $needs_input == true ]] && continue

    if [[ -n $(jq -r '.result.terminal.agentWait // empty' <<< "$show") ]]; then
      needs_you "$f" "$kind" "$url"
      continue
    fi

    if ! orca terminal wait --terminal "$handle" --for tui-idle --timeout-ms 1500 --json >/dev/null 2>&1; then
      (( idle_since )) && set_field "$f" idle_since null
      if (( EPOCHSECONDS - started > JOB_TIMEOUT_MIN * 60 )) && [[ $notified == false ]]; then
        notify "Claude $kind still running" "$url"
        set_field "$f" notified true
      fi
      continue
    fi

    if (( ! idle_since )); then
      if ! finished_task "$handle"; then
        needs_you "$f" "$kind" "$url"
        continue
      fi
      set_field "$f" idle_since $EPOCHSECONDS
      log "The $kind session for $url finished"
      notify "Claude $kind finished" "$url"
      continue
    fi
    # The job file stays until you close the terminal, so it keeps the MR locked while you review.
    (( ${KEEP_OPEN[(Ie)$kind]} )) && continue
    (( EPOCHSECONDS - idle_since < CLOSE_AFTER_IDLE_MIN * 60 )) && continue

    close_job "$f"
  done
}

main() {
  if ! orca status --json 2>/dev/null | jq -e '.result.runtime.reachable == true' >/dev/null; then
    log "Orca runtime not reachable, retrying on the next poll"
    return 0
  fi

  reap
  RUNNING=$(jq -s 'map(select(.idle_since == null)) | length' $JOBS/*.json(N) < /dev/null)

  (( ENABLE_PR_REVIEW )) && watch_pr_review
  watch_mrs
  (( ENABLE_TRIAGE )) && [[ -n $TRIAGE_JQL ]] && watch_triage
  return 0
}

# A test sources this file for its functions and must not start a poll.
if [[ $ZSH_EVAL_CONTEXT == toplevel ]]; then
  main
  exit 0
fi
