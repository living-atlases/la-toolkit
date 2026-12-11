#!/usr/bin/env bash
# What a user does to deploy a portal with a built la-toolkit image, through the
# same API the UI uses, without changing any server:
#   1. a cold start, as in docker-compose.yml, next to a throwaway server
#      (docker/ci/e2e-server: sshd, python3, python3-apt and sudo);
#   2. an ssh key made by the toolkit, authorised on that server;
#   3. a one host portal on that server, made and prepared by the MCP server
#      (the releases it pins checked out, the inventories and the ssh
#      configuration written);
#   4. a deploy of that portal in Ansible's check mode: it must reach the
#      server, end with a recap and record its exit code;
#   5. the terminals open over a websocket through port 2010, as the browser
#      opens them, and ttyd answers nowhere else: the
#      deploy's, until the recap; an ssh one to the server, which answers
#      hostname; and a bash one.
# Tasks that fail in check mode on a bare server (they need what an earlier
# task would have installed) are listed, not counted against the image.
# Usage: docker/ci/e2e.sh IMAGE   (E2E_KEEP=1 leaves the containers up)
set -euo pipefail
cd "$(dirname "$0")/../.."

image="$1"
run="la-toolkit-e2e-$$"
net="$run"
server=e2e-server
mongo_image="$(sed -n 's/^ *image: *\(mongo:.*\)$/\1/p' docker-compose.yml | head -1)"
ttyd_client="$(cat docker/ci/ttyd-client.js)"

pass() { printf '[PASS] %s\n' "$*"; }
info() { printf '[INFO] %s\n' "$*"; }
fail() {
  printf '[FAIL] %s\n' "$*" >&2
  docker logs --tail 40 "$run-app" >&2 2>&1 || true
  exit 1
}
cleanup() {
  # E2E_KEEP=1 leaves everything up, to look into a failure.
  [ -z "${E2E_KEEP:-}" ] || { echo "kept: $run-app $run-mongo $run-server, network $net" >&2; return; }
  docker rm -f "$run-app" "$run-mongo" "$run-server" >/dev/null 2>&1 || true
  docker network rm "$net" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# POST to the backend from inside the app container, where it listens.
api() {
  docker exec "$run-app" curl -fsS -X POST -H 'Content-Type: application/json' \
    --data "$2" "http://localhost:2010/api/v1/$1"
}
# One MCP tool call, as an agent makes it: the result's text, which is JSON.
# The server stops when its input ends, even with a call still running, so the
# input stays open until the answer is in.
mcp() {
  local out args
  out="$(mktemp)"
  args="$(jq -c . <<<"$2")"
  {
    printf '%s\n' \
      '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"e2e","version":"0"}}}' \
      '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"$1\",\"arguments\":$args}}"
    for _ in $(seq 1 900); do
      grep -q '"id":2\|"error"' "$out" && break
      sleep 1
    done
  } | docker exec -i "$run-app" la_toolkit_mcp --backend http://localhost:2010 2>/dev/null >"$out" || true
  jq -c 'select(.id == 2 or .error != null)' "$out" | head -1
  rm -f "$out"
}
# A terminal as the browser opens it, through the backend's port:
# PORT REGEX [TEXT] [TIMEOUT_S], see docker/ci/ttyd-client.js.
term() {
  local port="$1"
  shift
  docker exec -e NODE_PATH=/home/ubuntu/la-toolkit/node_modules "$run-app" \
    node -e "$ttyd_client" -- "ws://localhost:2010/ttyd$port/ws" "$@"
}

docker network create "$net" >/dev/null

# 1. The server and a cold start.
docker build -q -t la-toolkit-e2e-server docker/ci/e2e-server >/dev/null
docker run -d --name "$run-server" --hostname "$server" --network "$net" la-toolkit-e2e-server >/dev/null
server_ip="$(docker inspect -f "{{(index .NetworkSettings.Networks \"$net\").IPAddress}}" "$run-server")"
docker run -d --name "$run-mongo" --network "$net" \
  -e MONGO_INITDB_ROOT_USERNAME=admin -e MONGO_INITDB_ROOT_PASSWORD=e2e \
  -e MONGO_INITDB_DATABASE=la_toolkit -e LA_USER=la_toolkit_user -e LA_PASS=e2e \
  -v "$PWD/mongo-init.sh:/docker-entrypoint-initdb.d/mongo-init.sh:ro" "$mongo_image" >/dev/null
docker run -d --name "$run-app" --network "$net" -e NODE_ENV=production \
  -e DATABASE_URL="mongodb://la_toolkit_user:e2e@$run-mongo:27017/la_toolkit" "$image" >/dev/null
up=""
for _ in $(seq 1 60); do
  docker exec "$run-app" curl -fsS http://localhost:2010/api/v1/get-backend-version >/dev/null 2>&1 && up=1 && break
  [ "$(docker inspect -f '{{.State.Running}}' "$run-app")" = true ] || break
  sleep 5
done
[ -n "$up" ] || fail "1: the backend did not answer on a cold start"
pass "a cold start answers, next to a bare server at $server_ip"

# 2. The ssh key.
docker exec "$run-app" curl -fsS http://localhost:2010/api/v1/ssh-key-gen/e2e >/dev/null ||
  fail "2: the toolkit did not make an ssh key"
docker exec "$run-app" cat /home/ubuntu/.ssh/e2e.pub |
  docker exec -i -u ubuntu "$run-server" sh -c 'cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys'
pass "the toolkit made an ssh key, authorised on the server"

# 3. The portal, made and prepared as an agent does. The la-docker-compose
# release is given, the newest tag by git: without it the MCP server asks
# GitHub's API, which allows an address without a token 60 calls an hour.
compose_release="$(git ls-remote --tags --refs https://github.com/living-atlases/la-docker-compose.git |
  sed 's#.*refs/tags/##' | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -1)"
[ -n "$compose_release" ] || fail "3: no la-docker-compose release found"
created="$(mcp la_create_project "{\"domain\":\"e2e.test\",\"name\":\"E2E Portal\",\"shortName\":\"E2E\",
  \"hostName\":\"$server\",\"ip\":\"$server_ip\",\"sshKey\":\"e2e\",\"ssl\":false,\"dockerComposeRelease\":\"$compose_release\",\"save\":true,\"confirm\":true}")"
jq -e '.result and (.result.isError | not)' <<<"$created" >/dev/null ||
  fail "3: la_create_project: $(jq -r '.result.content[0].text // .error.message // "no answer"' <<<"$created")"
project="$(docker exec "$run-app" curl -fsS http://localhost:2010/api/v1/get-conf |
  jq -c '[.projects[] | select(.shortName == "E2E")][0]')"
id="$(jq -r .id <<<"$project")"
[ -n "$id" ] && [ "$id" != null ] || fail "3: the saved portal is not in the toolkit"
prepared="$(mcp la_deploy "{\"project\":\"$id\",\"dryRun\":true,\"prepare\":true}")"
jq -e '.result and (.result.isError | not)' <<<"$prepared" >/dev/null ||
  fail "3: la_deploy prepare: $(jq -r '.result.content[0].text // .error.message // "no answer"' <<<"$prepared")"
docker_compose="$(jq -r '.result.content[0].text' <<<"$prepared" | jq -r '.command' | grep -c -- '--ladocker' || true)"
pass "the MCP server made the portal and prepared it (releases, inventories, ssh configuration)"

# 4. The deploy, in check mode.
cmd="$(jq -nc --argjson dc "$([ "$docker_compose" -gt 0 ] && echo true || echo false)" '{
  deployServices: ["all"], limitToServers: [], skipTags: [], tags: [], skipServices: [],
  advanced: true, onlyProperties: false, continueEvenIfFails: true, allowServiceRemoval: false,
  debug: false, dryRun: true, check: true, dockerCompose: $dc}')"
started="$(api ansiblew "$(jq -nc --arg id "$id" --argjson cmd "$cmd" '{id: $id, desc: "e2e check", cmd: $cmd}')")" ||
  fail "4: the backend did not start the deploy"
raw="$(jq -r .cmdEntry.rawCmd <<<"$started")"
# A backend without check mode would only print the commands: say so, do not pass.
grep -q -- '--nodryrun --check' <<<"$raw" || fail "4: the backend did not run a check: $raw"
port="$(jq -r .port <<<"$started")"
info "deploy: $raw"

# 5a. Its terminal: its page through the backend's port, ttyd itself on the
# loopback only (the server, on the same network, cannot reach it, but it
# reaches the backend), and its output until the recap.
docker exec "$run-app" curl -fsS "http://localhost:2010/ttyd$port/" | grep -qi '<html' ||
  fail "5: the backend does not serve the deploy's terminal at /ttyd$port/"
app_ip="$(docker inspect -f "{{(index .NetworkSettings.Networks \"$net\").IPAddress}}" "$run-app")"
docker exec "$run-server" python3 -c "import socket; socket.create_connection(('$app_ip', 2010), 5)" ||
  fail "5: the server cannot reach the backend's port, so the next check proves nothing"
! docker exec "$run-server" python3 -c "import socket; socket.create_connection(('$app_ip', $port), 5)" 2>/dev/null ||
  fail "5: ttyd answers on port $port from outside the container"
pass "the terminal is served through port 2010; ttyd listens on the container's loopback only"
term "$port" 'PLAY RECAP' '' 3600 >/dev/null || fail "5: the deploy's terminal (port $port) never showed the recap"
pass "the deploy's terminal followed the run until its recap"
api term-close "{\"port\":$port,\"pid\":$(jq -r .ttydPid <<<"$started")}" >/dev/null || true

entry="$(jq -c .cmdEntry <<<"$started")"
results=""
for _ in $(seq 1 30); do
  results="$(api cmd-results "$(jq -c '{cmdHistoryEntryId: .id, logsPrefix: .logsPrefix, logsSuffix: .logsSuffix}' <<<"$entry")")"
  [ "$(jq -r .code <<<"$results")" != 100 ] && break
  sleep 5
done
code="$(jq -r .code <<<"$results")"
[ "$code" != 100 ] || fail "4: the deploy recorded no exit code"
stats="$(jq -c '[.results[].stats // {} | to_entries[] | .value] | {
  ok: (map(.ok) | add), failures: (map(.failures) | add), unreachable: (map(.unreachable) | add)}' <<<"$results")"
[ "$(jq -r .unreachable <<<"$stats")" = 0 ] || fail "4: the server was unreachable: $stats"
[ "$(jq -r .ok <<<"$stats")" -gt 0 ] || fail "4: no task ran on the server: $stats"
pass "the check reached the server and ended with exit code $code: $stats"
if [ "$(jq -r .failures <<<"$stats")" != 0 ]; then
  info "tasks that fail in check mode on a bare server:"
  jq -r '.logs' <<<"$results" | base64 -d | sed 's/\x1b\[[0-9;]*m//g' | grep -E '^(fatal|failed):' | sed 's/^/       /' | head -20 || true
fi

# 5b. An ssh terminal to the server, as the Servers page opens it.
ssh_term="$(api term "{\"id\":\"$id\",\"server\":\"$server\"}")" || fail "5: the backend did not open an ssh terminal"
term "$(jq -r .port <<<"$ssh_term")" "\n$server\n" hostname 60 >/dev/null ||
  fail "5: the ssh terminal did not reach $server"
pass "an ssh terminal reaches the server"
api term-close "$(jq -c '{port: .port, pid: .ttydPid}' <<<"$ssh_term")" >/dev/null || true

# 5c. A bash terminal in the toolkit.
bash_term="$(api term '{}')" || fail "5: the backend did not open a bash terminal"
term "$(jq -r .port <<<"$bash_term")" 'e2e-42' 'echo e2e-$((6*7))' 60 >/dev/null ||
  fail "5: the bash terminal did not run a command"
pass "a bash terminal runs commands"
api term-close "$(jq -c '{port: .port, pid: .ttydPid}' <<<"$bash_term")" >/dev/null || true
