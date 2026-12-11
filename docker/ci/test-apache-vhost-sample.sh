#!/usr/bin/env bash
# Checks apache-vhost-sample.conf:
#   1. Apache accepts it (httpd -t), with the modules it names and throwaway
#      stand-ins for the certificate files it includes;
#   2. it proxies everything to the toolkit's single port, 127.0.0.1:2010,
#      websockets included, and has no per-terminal port left;
#   3. it asks for a login.
set -euo pipefail
cd "$(dirname "$0")/../.."

conf=apache-vhost-sample.conf
pass() { printf '[PASS] %s\n' "$*"; }
fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }

docker run --rm -i -v "$PWD/$conf:/sample.conf:ro" --entrypoint sh httpd:2.4 -s <<'EOF' >/tmp/apache-sample-$$.log 2>&1 || { cat /tmp/apache-sample-$$.log >&2; rm -f /tmp/apache-sample-$$.log; fail "1: Apache does not accept $conf"; }
set -e
cd /usr/local/apache2
mkdir -p /etc/letsencrypt/live/toolkit.example.org /var/log/apache2
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=toolkit.example.org \
  -keyout /etc/letsencrypt/live/toolkit.example.org/privkey.pem \
  -out /etc/letsencrypt/live/toolkit.example.org/fullchain.pem 2>/dev/null
echo 'SSLProtocol all' > /etc/letsencrypt/options-ssl-apache.conf
for m in ssl proxy proxy_http proxy_wstunnel rewrite auth_basic authn_file socache_shmcb; do
  sed -i "s/^#\(LoadModule ${m}_module\)/\1/" conf/httpd.conf
done
printf 'Define APACHE_LOG_DIR /var/log/apache2\nListen 443\nInclude /sample.conf\n' >> conf/httpd.conf
bin/httpd -t
EOF
rm -f "/tmp/apache-sample-$$.log"
pass "Apache accepts $conf"

grep -q '^RewriteRule .* ws://127.0.0.1:2010/' "$conf" || fail "2: no websocket rule to 127.0.0.1:2010"
grep -q '^ProxyPass  *\/ http://127.0.0.1:2010/' "$conf" || fail "2: no ProxyPass of / to 127.0.0.1:2010"
! grep -qE ':(201[1-9]|20[2-9][0-9]|2100)\b|ttyd[0-9]' "$conf" || fail "2: a per-terminal port is still there"
pass "everything goes to the single port 127.0.0.1:2010, websockets included"

grep -q '^ *Require valid-user' "$conf" || fail "3: no login"
pass "it asks for a login"
