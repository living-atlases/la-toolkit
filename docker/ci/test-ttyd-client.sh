#!/usr/bin/env bash
# Checks docker/ci/ttyd-client.js, the terminal client of docker/ci/e2e.sh,
# against the ttyd and the ws module of a la-toolkit image:
#   1. it types a command into a bash terminal and sees its output;
#   2. it fails, with what the terminal showed, when the output never comes;
#   3. it fails when nothing listens on the port.
# Usage: docker/ci/test-ttyd-client.sh IMAGE
set -euo pipefail
cd "$(dirname "$0")/../.."

image="$1"
run="la-toolkit-ttyd-client-$$"
client="$(cat docker/ci/ttyd-client.js)"

pass() { printf '[PASS] %s\n' "$*"; }
fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }
trap 'docker rm -f "$run" >/dev/null 2>&1 || true' EXIT

docker run -d --name "$run" --entrypoint bash "$image" \
  -c 'ttyd --check-origin -p 7681 bash >/dev/null 2>&1' >/dev/null
sleep 2
term() {
  docker exec -e NODE_PATH=/home/ubuntu/la-toolkit/node_modules "$run" node -e "$client" -- "$@"
}

term 7681 'client-42' 'echo client-$((6*7))' 20 >/dev/null || fail "1: no output from a bash terminal"
pass "the client types into a terminal and sees the output"

out="$(term 7681 'never-shown' '' 5 2>&1)" && fail "2: it passed without the output"
grep -q 'no match for' <<<"$out" || fail "2: it did not say what failed: $out"
pass "the client fails when the output does not come"

out="$(term 7699 'x' '' 5 2>&1)" && fail "3: it passed with nothing on the port"
grep -q 'websocket to' <<<"$out" || fail "3: it did not name the websocket: $out"
pass "the client fails when no terminal listens"
