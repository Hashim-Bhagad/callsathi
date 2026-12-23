#!/usr/bin/env bash
# Runs the evals: starts the lab server, asks every question (or, with
# ASK_FLOW=digest, sends every test call), prints a pass table and keeps the
# full results in out/.
#
#   FIREWORKS_KEY_FILE=/path/to/key ./run_evals.sh
#   ./run_evals.sh --filter-pattern '^hi-'          # any promptfoo option works
#   ./run_evals.sh --filter-metadata category=date
#   ASK_FLOW=digest ./run_evals.sh                  # score the after-call summary
#   ASK_LAB_REUSE=1 ./run_evals.sh                  # score a server you started
#
# Needs the Fireworks key in FIREWORKS_API_KEY, or in the file that
# FIREWORKS_KEY_FILE names (only the key, on its first line).
# Exit code: 0 all passed, 100 some failed, anything else is an error.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

readonly PORT=3401
die() { echo "run_evals: $*" >&2; exit 1; }

# The key only ever travels in the environment, never in an argument or a log.
if [[ -z "${FIREWORKS_API_KEY:-}" ]]; then
  [[ -n "${FIREWORKS_KEY_FILE:-}" ]] || die "set FIREWORKS_API_KEY or FIREWORKS_KEY_FILE"
  [[ -r "$FIREWORKS_KEY_FILE" ]] || die "cannot read the file in FIREWORKS_KEY_FILE"
  IFS= read -r FIREWORKS_API_KEY <"$FIREWORKS_KEY_FILE" || true
  FIREWORKS_API_KEY="${FIREWORKS_API_KEY//[$' \t\r']/}"
fi
[[ -n "$FIREWORKS_API_KEY" ]] || die "the Fireworks key is empty"
[[ "$FIREWORKS_API_KEY" != *=* ]] || die "the key file must hold only the key, not NAME=value"
export FIREWORKS_API_KEY

export ASK_FLOW="${ASK_FLOW:-ask}"
case "$ASK_FLOW" in
  ask) config=evals/promptfooconfig.yaml ;;
  digest) config=evals/digest_config.yaml ;;
  *) die "ASK_FLOW must be ask or digest" ;;
esac

export TZ=Asia/Kolkata
export PROMPTFOO_CONFIG_DIR="$PWD/.promptfoo"
export PROMPTFOO_LOG_DIR="$PWD/.promptfoo/logs"
export PROMPTFOO_DISABLE_TELEMETRY=1
export PROMPTFOO_DISABLE_UPDATE=1
export PROMPTFOO_DISABLE_REMOTE_GENERATION=true
export PROMPTFOO_DISABLE_SHARING=1

[[ -x node_modules/.bin/promptfoo ]] || die "run 'npm ci' in tools/ask_lab first"
mkdir -p out

server_pid=""
stop_server() {
  [[ -n "$server_pid" ]] || return 0
  # The server runs in its own process group, so its children stop too.
  kill -- "-$server_pid" 2>/dev/null || true
  for _ in {1..20}; do
    kill -0 -- "-$server_pid" 2>/dev/null || break
    sleep 0.1
  done
  kill -9 -- "-$server_pid" 2>/dev/null || true
  wait "$server_pid" 2>/dev/null || true
  server_pid=""
}
trap stop_server EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

listening() { (exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null; }

if listening; then
  # A server left over from another version would be scored in place of this one.
  [[ "${ASK_LAB_REUSE:-}" == 1 ]] || die "port $PORT is in use; stop that server, or set ASK_LAB_REUSE=1 to score it"
  echo "Scoring the server already on port $PORT."
else
  dart="$(command -v dart || true)"
  [[ -n "$dart" ]] || dart="$HOME/development/flutter/bin/dart"
  [[ -x "$dart" ]] || die "dart not found"
  ASK_LAB_BUILD="$(git describe --always --dirty 2>/dev/null || true)"
  export ASK_LAB_BUILD
  echo "Starting the lab server (log: out/server.log)..."
  setsid "$dart" run bin/serve.dart >out/server.log 2>&1 &
  server_pid=$!
  for ((i = 0; ; i++)); do
    grep -q "^ask_lab ready on " out/server.log && break
    if ! kill -0 "$server_pid" 2>/dev/null; then
      tail -n 20 out/server.log >&2
      die "the lab server stopped before it was ready"
    fi
    ((i < 360)) || die "the lab server was not ready after 3 minutes (see out/server.log)"
    sleep 0.5
  done
fi

results="out/$ASK_FLOW.json"
rm -f "$results"
status=0
# Extra options come after ours, so they win.
node_modules/.bin/promptfoo eval -c "$config" --no-cache --no-table --no-share \
  --max-concurrency 2 -o "$results" "$@" || status=$?
[[ -s "$results" ]] || die "promptfoo wrote no results (exit code $status)"
node evals/summary.cjs "$results"
exit "$status"
