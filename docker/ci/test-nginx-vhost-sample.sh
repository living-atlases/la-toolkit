#!/usr/bin/env bash
# Checks nginx-vhost-sample.conf:
#   1. nginx accepts it (nginx -t) inside its http block, with throwaway
#      stand-ins for the certificate files it includes;
#   2. it proxies everything to the toolkit's single port, 127.0.0.1:2010,
#      websockets included, and has no per-terminal port left;
#   3. it asks for a login.
set -euo pipefail
cd "$(dirname "$0")/../.."

conf=nginx-vhost-sample.conf
pass() { printf '[PASS] %s\n' "$*"; }
fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }

log=$(mktemp)
trap 'rm -f "$log"' EXIT
docker run --rm -i -v "$PWD/$conf:/etc/nginx/conf.d/default.conf:ro" --entrypoint sh nginx:stable -s <<'EOF' >"$log" 2>&1 || { cat "$log" >&2; fail "1: nginx does not accept $conf"; }
set -e
d=/etc/letsencrypt/live/toolkit.example.org
mkdir -p "$d"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=toolkit.example.org \
  -keyout "$d/privkey.pem" -out "$d/fullchain.pem" 2>/dev/null
echo 'ssl_protocols TLSv1.2 TLSv1.3;' > /etc/letsencrypt/options-ssl-nginx.conf
nginx -t
EOF
pass "nginx accepts $conf"

grep -qE '^ *proxy_pass +http://127\.0\.0\.1:2010;' "$conf" || fail "2: no proxy_pass to 127.0.0.1:2010"
grep -qE '^ *proxy_set_header +Upgrade +\$http_upgrade;' "$conf" || fail "2: websockets are not passed on"
[ "$(grep -cE '^ *location ' "$conf")" = 1 ] || fail "2: more than one location"
! grep -qE ':(201[1-9]|20[2-9][0-9]|2100)\b|ttyd[0-9]' "$conf" || fail "2: a per-terminal port is still there"
pass "everything goes to the single port 127.0.0.1:2010, websockets included"

grep -qE '^ *auth_basic_user_file ' "$conf" || fail "3: no login"
! grep -qE '^ *auth_basic +off' "$conf" || fail "3: the login is turned off somewhere"
pass "it asks for a login"
