#!/bin/bash
# Make a simulator boot without the services of iOS that the tests do not need (simulator-services-off.txt says why).
# Argument: UDID of a simulator that is not booted.
# launchd of the simulator reads this file at every boot (it is what `simctl spawn launchctl disable` writes)
set -euo pipefail

dir="/private/var/tmp/com.apple.CoreSimulator.SimDevice.${1:?Pass the UDID of a simulator}"
mkdir -p "$dir"
{
  echo '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>'
  grep -E '^com\.' "$(dirname "$0")/simulator-services-off.txt" | while read -r label; do echo "<key>$label</key><true/>"; done
  echo '</dict></plist>'
} > "$dir/disabled.plist"
plutil -lint "$dir/disabled.plist"
