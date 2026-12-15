#!/usr/bin/env bash
# Checks a built la-toolkit image before it is pushed (Jenkinsfile), the way a
# first-time installer meets it:
#   1. the backend suite, inside the image (it has ttyd and assh), against a
#      throwaway mongo, with the test tools the image does not ship installed
#      in that container;
#   2. docker-compose.yml's checks of the fast deploy's docker client;
#   3. a cold start on an empty mongo:8 initialised by mongo-init.sh, as in
#      docker-compose.yml: the backend answers and reports EXPECTED_VERSION;
#   4. the image's docker client and the MCP server answer;
#   5. the image ships the generator-living-atlas release the Dockerfile pins,
#      and its node and yo run it and the newest one, installed as the backend
#      installs the release a project selects: both write the inventories of a
#      one host portal;
#   6. no security update of Ubuntu is pending in the image.
#   7. what a deploy and the backend's helpers run: the Ansible the Dockerfile
#      pins, on a Python it supports, playing with the image's ansible.cfg and
#      callbacks; the CAS keys, which need no JVM; the nagios plugins and
#      check_by_ssh;
#   8. the tools the image owns (yo, npm) are the releases the
#      Dockerfile pins and run from /usr, outside the volume of the ubuntu
#      user's npm prefix, which in a new installation holds only the generator.
# Usage: docker/ci/smoke.sh IMAGE EXPECTED_VERSION
set -euo pipefail
cd "$(dirname "$0")/../.."

image="$1"
expected="$2"
run="la-toolkit-smoke-$$"
net="$run"
mongo_image="$(sed -n 's/^ *image: *\(mongo:.*\)$/\1/p' docker-compose.yml | head -1)"

pass() { printf '[PASS] %s\n' "$*"; }
fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }
cleanup() {
  docker rm -f "$run-app" "$run-mongo" "$run-testdb" >/dev/null 2>&1 || true
  docker network rm "$net" >/dev/null 2>&1 || true
}
trap cleanup EXIT
docker network create "$net" >/dev/null

# 1. Backend suite.
docker run -d --name "$run-testdb" --network "$net" "$mongo_image" >/dev/null
# LA_TOOLKIT_TEST_PRECMD='': ttyd runs here directly, not in a la-toolkit container.
docker run --rm --network "$net" -e DATABASE_URL="mongodb://$run-testdb:27017/la_toolkit_test" \
  -e LA_TOOLKIT_TEST_PRECMD= --entrypoint /bin/bash "$image" \
  -lc 'cd /home/ubuntu/la-toolkit && npm ci >/tmp/npm-ci.log 2>&1 && npx ava --timeout=2m' ||
  fail "1: the backend suite fails in the image"
pass "the backend suite passes in the image"

# 2. Static checks of the image's docker client and the compose file.
docker run --rm -v "$PWD:/w:ro" -w /w --entrypoint /bin/bash "$image" -c 'bash docker/test-fast-deploy-docker.sh --in-image' ||
  fail "2: docker/test-fast-deploy-docker.sh"
pass "docker-compose.yml and the Dockerfile give the fast deploy a docker client"
want_tar=$(sed -n 's/^ *npm pack tar@\([0-9.]*\) .*/\1/p' docker/image/Dockerfile)
have_tar=$(docker run --rm --entrypoint /bin/bash "$image" -lc 'node -p "require(\"$(dirname "$(readlink -f "$(command -v npm)")")/../node_modules/tar/package.json\").version"')
[ -n "$want_tar" ] && [ "$have_tar" = "$want_tar" ] ||
  fail "2: npm ships tar $have_tar, the Dockerfile swaps in ${want_tar:-nothing}"
pass "npm ships tar $have_tar"
# sudo: ubuntu runs the two commands of /etc/sudoers.d/la-toolkit, nothing else.
docker run --rm --entrypoint /bin/bash "$image" -c '
  sudo -n -l /usr/local/sbin/la-toolkit-own-volumes >/dev/null &&
  sudo -n -l /usr/bin/apt update >/dev/null &&
  ! sudo -n true 2>/dev/null && ! sudo -n /bin/sh -c true 2>/dev/null &&
  ! sudo -n apt install -y less 2>/dev/null && ! sudo -n -u root id 2>/dev/null &&
  ! id -nG | grep -qw sudo' ||
  fail "2: sudo is not limited to la-toolkit-own-volumes and apt update"
pass "sudo only runs la-toolkit-own-volumes and apt update"

# 3. Cold start, as docker-compose.yml wires it.
docker run -d --name "$run-mongo" --network "$net" \
  -e MONGO_INITDB_ROOT_USERNAME=admin -e MONGO_INITDB_ROOT_PASSWORD=smoke \
  -e MONGO_INITDB_DATABASE=la_toolkit -e LA_USER=la_toolkit_user -e LA_PASS=smoke \
  -v "$PWD/mongo-init.sh:/docker-entrypoint-initdb.d/mongo-init.sh:ro" "$mongo_image" >/dev/null
docker run -d --name "$run-app" --network "$net" -e NODE_ENV=production \
  -e DATABASE_URL="mongodb://la_toolkit_user:smoke@$run-mongo:27017/la_toolkit" "$image" >/dev/null
version=""
for _ in $(seq 1 60); do
  version="$(docker exec "$run-app" bash -c 'set -o pipefail;
    curl -fsS http://localhost:2010/api/v1/get-backend-version | jq -er .version' 2>/dev/null)" || version=""
  [ -n "$version" ] && break
  [ "$(docker inspect -f '{{.State.Running}}' "$run-app")" = true ] || break
  sleep 5
done
if [ -z "$version" ]; then
  docker logs --tail 60 "$run-app" >&2
  fail "3: the backend did not answer on a cold start"
fi
[ "$version" = "$expected" ] || fail "3: the backend reports $version, expected $expected"
if docker logs "$run-app" 2>&1 | grep -qi 'authentication failed'; then
  fail "3: authentication failed against the fresh mongo"
fi
pass "a cold start answers and reports $version"
docker exec "$run-app" curl -fsS http://localhost:2010/ | grep -qi '<html' ||
  fail "3: the backend does not serve the frontend"
pass "the backend serves the frontend"

# 4. The fast deploy's docker client and the MCP server.
docker exec "$run-app" docker --version >/dev/null || fail "4: no docker client in the image"
docker exec "$run-app" docker buildx version >/dev/null || fail "4: no docker buildx in the image"
pass "the image has docker and buildx"
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"smoke","version":"0"}}}' |
  timeout 30 docker exec -i "$run-app" la_toolkit_mcp --backend http://localhost:2010 2>/dev/null |
  grep -q '"serverInfo":{"name":"la-toolkit"' || fail "4: la_toolkit_mcp did not answer initialize"
pass "la_toolkit_mcp answers an MCP initialize"

# 5. The generator, with the image's node and yo.
fixture=packages/la_toolkit_core/test/fixtures/la-docker-compose-1host.yo-rc.json
generator_version() {
  docker exec "$run-app" bash -lc 'npm ls -g --depth=0 2>/dev/null | sed -n "s/.*generator-living-atlas@//p"'
}
generate() {
  docker exec -i "$run-app" bash -lc 'rm -rf /tmp/smoke-gen && mkdir /tmp/smoke-gen && cat >/tmp/smoke-gen/.yo-rc.json' <"$fixture" &&
    docker exec "$run-app" bash -lc 'cd /tmp/smoke-gen &&
      yo living-atlas --replay-dont-ask --force >/tmp/smoke-gen.log 2>&1 &&
      ls ./*-inventories/*-inventory.ini >/dev/null'
}
dockerfile="${DOCKERFILE:-docker/image/Dockerfile}"
pinned="$(sed -n 's/.*npm install -g generator-living-atlas@\([0-9][0-9.]*\).*/\1/p' "$dockerfile" | head -1)"
[ -n "$pinned" ] || fail "5: $dockerfile does not pin a generator-living-atlas release"
shipped="$(generator_version)"
[ "$shipped" = "$pinned" ] || fail "5: the image ships generator-living-atlas $shipped, $dockerfile pins $pinned"
pass "the image ships generator-living-atlas $pinned, as $dockerfile pins"
generate || {
  docker exec "$run-app" tail -20 /tmp/smoke-gen.log >&2
  fail "5: the generator the image ships ($(generator_version)) does not run"
}
pass "the generator the image ships ($(generator_version)) writes inventories"
docker exec "$run-app" bash -lc 'npm install -g generator-living-atlas@latest >/tmp/smoke-gen-install.log 2>&1' || {
  docker exec "$run-app" tail -20 /tmp/smoke-gen-install.log >&2
  fail "5: npm cannot install the newest generator-living-atlas in the image"
}
generate || {
  docker exec "$run-app" tail -20 /tmp/smoke-gen.log >&2
  fail "5: the newest generator-living-atlas ($(generator_version)) does not run with the image's node and yo"
}
pass "the newest generator-living-atlas ($(generator_version)) writes inventories"


# 6. Ubuntu's security updates. The Dockerfile applies them in a layer that is
#    rebuilt on every CI build; a cached image would still have some pending.
pending="$(docker exec -u root "$run-app" bash -c 'apt-get update -qq >/dev/null 2>&1 || exit 9
  apt list --upgradable 2>/dev/null | grep -c -- "-security"' || true)"
[ "$pending" = 0 ] || {
  docker exec -u root "$run-app" bash -c 'apt list --upgradable 2>/dev/null | grep -- "-security"' >&2 || true
  fail "6: security updates of Ubuntu not applied in the image: ${pending:-apt-get update failed}"
}
pass "no security update of Ubuntu is pending in the image"

# 7. The deploy tooling. A new base image changes Python and the plugin
#    packages under it without the backend suite noticing.
core="$(sed -n 's/.*ansible-core==\([0-9][0-9.]*\).*/\1/p' "$dockerfile" | head -1)"
[ -n "$core" ] || fail "7: $dockerfile does not pin ansible-core"
docker exec "$run-app" bash -lc 'ansible-playbook --version' >"/tmp/$run-ansible.txt" 2>&1 ||
  { cat "/tmp/$run-ansible.txt" >&2; fail "7: ansible-playbook does not run in the image"; }
grep -q "core $core\]" "/tmp/$run-ansible.txt" ||
  { cat "/tmp/$run-ansible.txt" >&2; fail "7: the image's ansible-core is not $core, as $dockerfile pins"; }
# ansible-core 2.17 supports Python 3.10 to 3.12 (its package metadata).
grep -q -E 'python version = 3\.1[0-2]\.' "/tmp/$run-ansible.txt" ||
  { cat "/tmp/$run-ansible.txt" >&2; fail "7: ansible-core $core runs on a Python it does not support"; }
rm -f "/tmp/$run-ansible.txt"
docker exec "$run-app" bash -lc 'cd /tmp &&
  printf -- "- hosts: localhost\n  tasks:\n    - ansible.builtin.ping:\n" >smoke-play.yml &&
  ansible-playbook -i localhost, -c local smoke-play.yml >smoke-play.log 2>&1 &&
  grep -q "ok=2 .*failed=0" smoke-play.log &&
  ! grep -q -i -E "skipping (callback )?plugin|traceback" smoke-play.log' || {
  docker exec "$run-app" tail -30 /tmp/smoke-play.log >&2
  fail "7: a local play with the image's ansible.cfg and callbacks does not run clean"
}
pass "ansible-core $core plays on the image's Python with its ansible.cfg and callbacks"
# The CAS keys: the lengths of 512, 256, 512 and 128 random bits in base64url.
docker exec "$run-app" bash -c 'set -o pipefail
  curl -fsS http://localhost:2010/api/v1/cas-gen |
    jq -e "[.pac4j_cookie_signing_key, .pac4j_cookie_encryption_key, .cas_webflow_signing_key, .cas_webflow_encryption_key]
           | map(length) == [86, 43, 86, 22]" >/dev/null &&
  curl -fsS http://localhost:2010/api/v1/cas-gen/256 | jq -e ".value | test(\"^[A-Za-z0-9_-]{43}$\")" >/dev/null &&
  [ "$(curl -s -o /dev/null -w "%{http_code}" http://localhost:2010/api/v1/cas-gen/7)" = 400 ]' ||
  fail "7: the backend does not write the CAS keys, or takes a size that is not one"
docker exec "$run-app" bash -lc '! command -v java >/dev/null' ||
  fail "7: the image has a JVM again: nothing in it needs one"
# By their output: a nagios plugin answers --version with status 3 (UNKNOWN).
docker exec "$run-app" bash -lc '/usr/lib/nagios/plugins/check_tcp --version | grep -q "^check_tcp v" &&
  /usr/local/bin/check_by_ssh --version | grep -q "^check_by_ssh v"' ||
  fail "7: the nagios plugins or check_by_ssh do not run in the image"
pass "the backend writes the CAS keys without a JVM; the nagios plugins and check_by_ssh run"

# 8. The tools the image owns.
pin() { sed -n "s/^RUN npm install -g .*\\b$1@\\([0-9][0-9.]*\\).*/\\1/p" "$dockerfile" | head -1; }
yo_pin="$(jq -r .dependencies.yo docker/image/yo/package.json)"
for tool in yo npm; do
  want="$(pin "$tool")"
  [ "$tool" != yo ] || want="$yo_pin"
  [ -n "$want" ] || fail "8: $dockerfile does not pin $tool"
  has="$(docker exec "$run-app" bash -lc "$tool --version 2>/dev/null | tail -1 | sed 's/^v//'")"
  [ "$has" = "$want" ] || fail "8: the image runs $tool $has, the image pins $want"
  where="$(docker exec "$run-app" bash -lc "command -v $tool")"
  [ "$where" = "/usr/bin/$tool" ] || fail "8: $tool runs from $where, not from /usr/bin"
done
# yo's overrides (docker/image/yo/package.json) are what the image installed.
docker exec "$run-app" bash -c 'cd /opt/yo && npm ls --all --omit=dev >/dev/null 2>&1' ||
  fail "8: /opt/yo does not match its lockfile"
! docker exec "$run-app" bash -lc 'command -v forever' >/dev/null 2>&1 ||
  fail "8: the image still has forever; launch.sh keeps the backend up itself"
docker exec "$run-app" bash -lc 'ls "$NPM_PACKAGES/lib/node_modules"' >"/tmp/$run-prefix.txt"
[ "$(cat "/tmp/$run-prefix.txt")" = generator-living-atlas ] || {
  cat "/tmp/$run-prefix.txt" >&2
  rm -f "/tmp/$run-prefix.txt"
  fail "8: the ubuntu user's npm prefix (a volume in docker-compose.yml) holds more than the generator"
}
rm -f "/tmp/$run-prefix.txt"
pass "yo and npm are the pinned releases, in /usr; no forever; the npm volume holds only the generator"
