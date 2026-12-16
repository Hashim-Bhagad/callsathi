#!/usr/bin/env bash
# Starts CallSathi's call audio helper on the one connected phone, for phones
# where Shizuku does not work. See README.md.
set -euo pipefail

app=com.callsathi.app
name=callsathi_callaudio
main=$app.callaudio.CallAudioMain

adb get-state >/dev/null # One phone, connected and allowed, or adb says why.

apk=$(adb shell pm path "$app" | tr -d '\r' | sed -n 's/^package://p' | grep 'base\.apk$' | head -n 1 || true)
if [[ -z $apk ]]; then
  echo "CallSathi is not installed on this phone." >&2
  exit 1
fi

# Stop an older helper, so the check below can only see the new one.
adb shell "pid=\$(pidof $name) && kill \$pid" >/dev/null 2>&1 || true

# setsid: it keeps running after the cable is out. It ends with the app.
adb shell "CLASSPATH='$apk' setsid app_process / --nice-name=$name $main >/dev/null 2>&1 </dev/null &"

# The helper exits by itself unless the app takes it.
sleep 4
if adb shell pidof "$name" >/dev/null 2>&1; then
  echo "Ready: CallSathi took the helper. It runs until CallSathi stops or the phone restarts."
else
  echo "The helper did not start. Look at: adb logcat -d -s CallAudio:V AndroidRuntime:E" >&2
  exit 1
fi
