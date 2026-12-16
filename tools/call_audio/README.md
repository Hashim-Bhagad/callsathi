# Call audio with the speaker off

CallSathi can hear both voices of a call with the speaker off, through a small helper that runs as Android's shell user. The helper only answers CallSathi, sends the sound straight to it, and writes nothing to disk. It needs Android 12 or later.

Turn it on in the app first: Settings, During calls, "Hear both voices without the speaker". Keep "Use call audio" on too.

There are two ways to start the helper.

## With Shizuku (no computer after setup)

1. Tap the same row in Settings. It opens the next step each time: install Shizuku, start it, allow CallSathi.
2. The row says "Ready".

Shizuku must be started again after the phone restarts.

## With a computer (when Shizuku does not work)

1. Turn on USB debugging, connect one phone, and open CallSathi.
2. Run `tools/call_audio/start.sh`.
3. The row in Settings says "Ready". You can unplug the cable.

Run it again after the phone restarts, or after CallSathi is stopped or updated.

## Check it

- Debug shows "Active mic: Call audio (Shizuku)" or "Call audio (adb)" during a call.
- `adb logcat -s CallAudio` shows the sample rate it opened, or why it could not.
- If it fails during a call, CallSathi goes back to the mic, and the speaker matters again.
- If the Trust check judges your own voice, turn on "Swap the two sides" in Debug.
