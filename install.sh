#!/bin/zsh
# Writes the launchd job for this clone into ~/Library/LaunchAgents and loads it.
# Run it again after you move the clone or a required tool.
set -euo pipefail

CODE_DIR=${0:A:h}
LABEL=local.automations
AGENTS_DIR=${AGENT_DISPATCHER_LAUNCH_AGENTS:-$HOME/Library/LaunchAgents}
PLIST=$AGENTS_DIR/$LABEL.plist
DOMAIN=gui/$(id -u)

# launchd starts the job with a minimal PATH, so the plist names the folder of each tool.
typeset -U dirs=()
missing=()
for tool in orca claude glab jq git twg; do
  if bin=$(command -v $tool); then
    dirs+=(${bin:h})
  elif [[ $tool != twg ]]; then
    missing+=($tool)
  fi
done
if (( $#missing )); then
  print -u2 -r -- "Install these tools first, or add them to your PATH: $missing"
  exit 1
fi
dirs+=(/usr/bin /bin /usr/sbin /sbin)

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
