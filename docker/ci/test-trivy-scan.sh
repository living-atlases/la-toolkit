#!/usr/bin/env bash
# The verdict of docker/ci/trivy-scan.sh over reports written here: what counts
# as something to fix, what the allow list takes out, and that an allow entry
# needs a reason. No scan and no docker.
set -eu
cd "$(dirname "$0")/../.."

pass() { printf '[PASS] %s\n' "$*"; }
fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

vuln() { # id pkg severity fixed path [src]
  printf '{"VulnerabilityID":"%s","PkgName":"%s","Severity":"%s","InstalledVersion":"1.0","FixedVersion":"%s","PkgPath":"%s","SrcName":"%s"}' \
    "$1" "$2" "$3" "$4" "$5" "${6:-$2}"
}
report() { printf '{"Results":[{"Target":"img (ubuntu)","Vulnerabilities":[%s]}]}' "$(IFS=,; echo "$*")"; }
run() { bash docker/ci/trivy-scan.sh --summarize "$1" "$2" >"$T/out" 2>&1; }

echo '[]' >"$T/none.json"
cat >"$T/allow.json" <<'JSON'
[ {"pkg": "linux-libc-dev", "reason": "kernel headers"},
  {"path": "^home/ubuntu/ansible/ala-install/ansible/roles/[^/]+/files/", "reason": "files for the servers"},
  {"id": "CVE-0-ONE", "pkg": "only-this", "reason": "one finding of one package"} ]
JSON

report >"$T/clean.json"
run "$T/clean.json" "$T/none.json" || fail "1: an image with no finding is not clean: $(cat "$T/out")"
pass "an image with nothing to report passes"

report "$(vuln CVE-0-A libfoo HIGH 1.1 '')" >"$T/fixable.json"
rc=0; run "$T/fixable.json" "$T/none.json" || rc=$?
[ "$rc" = 3 ] || fail "2: a HIGH with a fix published gave status $rc, not 3"
grep -q 'libfoo 1.0 -> 1.1 (CVE-0-A)' "$T/out" || fail "2: the verdict does not name what to fix: $(cat "$T/out")"
pass "a HIGH with a fix published is something to fix, and the verdict names it"

report "$(vuln CVE-0-B libbar CRITICAL '' '')" >"$T/unfixed.json"
run "$T/unfixed.json" "$T/none.json" || fail "3: a finding with no fix published stopped the build"
grep -q '1 have no fix published, 0 can be fixed' "$T/out" || fail "3: $(cat "$T/out")"
pass "a finding with no fix published is counted and does not stop the build"

report "$(vuln CVE-0-C linux-libc-dev HIGH 2.0 '' linux)" \
       "$(vuln CVE-0-D log4j CRITICAL 2.0 home/ubuntu/ansible/ala-install/ansible/roles/solr4/files/x.jar)" \
       "$(vuln CVE-0-ONE only-this HIGH 2.0 '')" >"$T/allowed.json"
run "$T/allowed.json" "$T/allow.json" || fail "4: what the allow list names stopped the build: $(cat "$T/out")"
grep -q '3 HIGH or CRITICAL: 3 do not apply' "$T/out" || fail "4: $(cat "$T/out")"
pass "the allow list takes out a package, a path and one finding of one package"

report "$(vuln CVE-0-TWO only-this HIGH 2.0 '')" "$(vuln CVE-0-ONE another HIGH 2.0 '')" >"$T/near.json"
rc=0; run "$T/near.json" "$T/allow.json" || rc=$?
[ "$rc" = 3 ] && grep -q '0 do not apply' "$T/out" || fail "5: an entry with id and pkg allowed more than that pair: $(cat "$T/out")"
pass "an entry with an id and a package allows only that pair"

echo '[{"pkg": "libfoo"}]' >"$T/noreason.json"
rc=0; run "$T/fixable.json" "$T/noreason.json" || rc=$?
[ "$rc" = 2 ] && grep -q 'every entry needs a reason' "$T/out" || fail "6: an allow entry with no reason was taken (status $rc)"
pass "an allow entry with no reason is refused"

echo '{"oops": true}' >"$T/broken.json"
rc=0; run "$T/broken.json" "$T/none.json" || rc=$?
[ "$rc" = 2 ] || fail "7: a file that is not a report gave status $rc, not 2"
pass "a file that is not a Trivy report is an error, not a clean image"

rc=0; bash docker/ci/trivy-scan.sh --summarize "$T/clean.json" >"$T/out" 2>&1 || rc=$?
[ "$rc" = 0 ] || fail "8: docker/ci/trivy-allow.json is not a valid allow list: $(cat "$T/out")"
pass "docker/ci/trivy-allow.json is valid: every entry has a reason"
