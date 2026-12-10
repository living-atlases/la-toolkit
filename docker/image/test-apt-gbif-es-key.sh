#!/usr/bin/env bash
# Checks docker/image/apt-gbif-es.asc, the key of the apt.gbif.es repository:
#   1. it is the key the Dockerfile expects, by fingerprint;
#   2. the Dockerfile trusts it for that repository only (signed-by, no apt-key);
#   3. it does sign what apt.gbif.es serves today (skipped when offline).
# Needs gpg and gpgv.
set -euo pipefail
cd "$(dirname "$0")/../.."

key=docker/image/apt-gbif-es.asc
dockerfile=docker/image/Dockerfile
pass() { printf '[PASS] %s\n' "$*"; }
fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }

expected="$(grep -A2 'show-keys --with-colons /etc/apt/keyrings/apt-gbif-es.asc' "$dockerfile" |
  sed -n "s/.*grep -q '\^fpr:::::::::\([0-9A-F]\{40\}\):'.*/\1/p" | head -1)"
[ -n "$expected" ] || fail "1: $dockerfile checks no fingerprint for the apt.gbif.es key"
actual="$(gpg --show-keys --with-colons "$key" 2>/dev/null | sed -n 's/^fpr:::::::::\([0-9A-F]*\):$/\1/p' | head -1)"
[ "$actual" = "$expected" ] || fail "1: $key is $actual, $dockerfile expects $expected"
pass "$key is the key the Dockerfile expects ($expected)"

grep -q "signed-by=/etc/apt/keyrings/apt-gbif-es.asc\] https://apt.gbif.es/" "$dockerfile" ||
  fail "2: the apt.gbif.es repository is not tied to its key with signed-by"
if grep -v '^\s*#' "$dockerfile" | grep -q 'apt-key'; then
  fail "2: $dockerfile still uses apt-key, which trusts a key for every repository"
fi
pass "the key is trusted for apt.gbif.es only"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
if curl -fsS --max-time 30 -o "$tmp/InRelease" https://apt.gbif.es/dists/bionic/InRelease 2>/dev/null; then
  gpg --dearmor <"$key" >"$tmp/key.gpg" 2>/dev/null
  gpgv --keyring "$tmp/key.gpg" "$tmp/InRelease" >"$tmp/gpgv.log" 2>&1 ||
    { cat "$tmp/gpgv.log" >&2; fail "3: the key does not verify apt.gbif.es's InRelease"; }
  pass "the key verifies the InRelease apt.gbif.es serves"
else
  printf '[SKIP] %s\n' "3: apt.gbif.es is not reachable, signature not checked"
fi
