#!/bin/zsh
# Writes the launchd job for this clone into ~/Library/LaunchAgents and loads it.
# Run it again after you move the clone or a required tool.
# With --check, it checks the tools, the logins and the runner, and loads nothing.
set -euo pipefail

CODE_DIR=${0:A:h}
DATA_DIR=${AGENT_DISPATCHER_DATA:-$CODE_DIR}
LABEL=local.automations
AGENTS_DIR=${AGENT_DISPATCHER_LAUNCH_AGENTS:-$HOME/Library/LaunchAgents}
PLIST=$AGENTS_DIR/$LABEL.plist
DOMAIN=gui/$(id -u)

source "$CODE_DIR/automations.conf"
[[ -f $DATA_DIR/automations.local.conf ]] && source "$DATA_DIR/automations.local.conf"
source "$CODE_DIR/runner.sh"

typeset -U required=(claude glab jq git $RUNNER_TOOLS)
(( ENABLE_TRIAGE )) && required+=(twg)

# launchd starts the job with a minimal PATH, so the plist names the folder of each tool.
# twg goes on the PATH when it exists, so that the triage watcher can be turned on without a reload.
typeset -U dirs=()
missing=()
for tool in $required twg; do
  if bin=$(command -v $tool); then
    dirs+=(${bin:h})
  elif (( ${required[(Ie)$tool]} )); then
    missing+=($tool)
  fi
done
if (( $#missing )); then
  print -u2 -r -- "Install these tools first, or add them to your PATH: $missing"
  exit 1
fi
dirs+=(/usr/bin /bin /usr/sbin /sbin)

if [[ ${1-} == --check ]]; then
  failed=0
  glab auth status >/dev/null 2>&1 || { print -u2 -r -- "glab is not logged in. Run: glab auth login"; failed=1; }
  if (( ${required[(Ie)twg]} )) && ! twg whoami >/dev/null 2>&1; then
    print -u2 -r -- "twg is not logged in. Run: twg login"
    failed=1
  fi
  reason=$(runner_ready) || { print -u2 -r -- "The runner is not ready: $reason"; failed=1; }
  (( failed )) || print -r -- "The tools, the logins and the runner are ready."
  exit $failed
fi

mkdir -p "$AGENTS_DIR"
rm -f "$PLIST"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$CODE_DIR/dispatcher.sh</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>${(j.:.)dirs}</string>
  </dict>
  <key>StandardOutPath</key>
  <string>$CODE_DIR/logs/automations.log</string>
  <key>StandardErrorPath</key>
  <string>$CODE_DIR/logs/automations.log</string>
  <key>StartInterval</key>
  <integer>300</integer>
  <key>RunAtLoad</key>
  <true/>
</dict>
</plist>
EOF
plutil -lint -s "$PLIST"
mkdir -p "$CODE_DIR/logs"

if launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then
  launchctl bootout "$DOMAIN/$LABEL"
fi
launchctl bootstrap "$DOMAIN" "$PLIST"
print -r -- "Loaded $LABEL from $PLIST. The log is $CODE_DIR/logs/automations.log."
