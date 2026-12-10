#!/usr/bin/env bash
# Scans a built la-toolkit image for known vulnerabilities (Trivy) before it is
# pushed (Jenkinsfile), and says whether it has any that can be fixed today:
# HIGH or CRITICAL, with a fixed version published, and not in
# docker/ci/trivy-allow.json. That file lists what does not apply, each entry
# with its reason; one without a reason is an error.
#
#   docker/ci/trivy-scan.sh IMAGE OUT_DIR
#       writes OUT_DIR/trivy.json (the full report) and OUT_DIR/summary.json
#   docker/ci/trivy-scan.sh --summarize REPORT.json [ALLOW.json]
#       only the verdict of a report that exists (docker/ci/test-trivy-scan.sh)
#
# Exit status: 0 nothing to fix, 3 something to fix, 2 the scan did not run.
# The report stays in the CI workspace and in its archive, which need a login.
set -euo pipefail
cd "$(dirname "$0")/../.."

# By digest: the scanner reads the local images through the Docker socket.
TRIVY_IMAGE="${TRIVY_IMAGE:-aquasec/trivy:0.74.0@sha256:62b1e65e8869bc4b4c6aa4fa2b21595256c7c2f6018a9d9ad61caf87187c1969}"
TRIVY_CACHE_DIR="${TRIVY_CACHE_DIR:-$HOME/.cache/trivy-la-toolkit}"
allow_default=docker/ci/trivy-allow.json

summarize() { # report allow -> summary on stdout, status 0 or 3
  local report="$1" allow="$2"
  jq -e 'type == "array" and all(.[]; (.reason // "") | length > 0)' "$allow" >/dev/null ||
    { echo "trivy-scan: $allow: every entry needs a reason" >&2; return 2; }
  jq -e '.Results | type == "array"' "$report" >/dev/null ||
    { echo "trivy-scan: $report is not a Trivy report" >&2; return 2; }
  jq --slurpfile allow "$allow" '
    def allowed($v): any($allow[0][];
      . as $a
      | ($a.id == null or $a.id == $v.id)
        and ($a.pkg == null or $a.pkg == $v.pkg or $a.pkg == $v.src)
        and ($a.path == null or ($v.path | test($a.path))));
    [ .Results[]? | .Target as $t | .Vulnerabilities[]?
      | select(.Severity == "HIGH" or .Severity == "CRITICAL")
      | { id: .VulnerabilityID, pkg: .PkgName, src: (.SrcName // .PkgName), severity: .Severity,
          installed: .InstalledVersion, fixed: (.FixedVersion // ""), path: (.PkgPath // $t) } ]
    | unique as $all
    | [ $all[] | select(allowed(.) | not) ] as $open
    | { total: ($all | length),
        allowed: (($all | length) - ($open | length)),
        unfixed: ([ $open[] | select(.fixed == "") ] | length),
        to_fix: [ $open[] | select(.fixed != "") ] }
    | .critical_to_fix = ([ .to_fix[] | select(.severity == "CRITICAL") ] | length)
  ' "$report"
}

verdict() { # summary file
  jq -r '"trivy-scan: \(.total) HIGH or CRITICAL: \(.allowed) do not apply (trivy-allow.json), \(.unfixed) have no fix published, \(.to_fix | length) can be fixed (\(.critical_to_fix) CRITICAL)"' "$1"
  jq -r '.to_fix | group_by(.path)[] | "  \(.[0].path): " + ([ .[] | "\(.pkg) \(.installed) -> \(.fixed) (\(.id))" ] | unique | .[:6] | join("; ")) + (if length > 6 then "; and \(length - 6) more" else "" end)' "$1"
  [ "$(jq -r '.to_fix | length' "$1")" = 0 ] || return 3
}

if [ "${1:-}" = --summarize ]; then
  tmp="$(mktemp)"; trap 'rm -f "$tmp"' EXIT
  summarize "$2" "${3:-$allow_default}" >"$tmp" || exit 2
  verdict "$tmp"
  exit $?
fi

image="$1"
out="$2"
# A report left by an earlier build is not this build's.
rm -rf "$out"
mkdir -p "$out" "$TRIVY_CACHE_DIR"
out="$(cd "$out" && pwd)"
# As the user of the build, so the report and the cache are not root's, with the
# group of the Docker socket to read the image.
docker run --rm --user "$(id -u):$(id -g)" --group-add "$(stat -c %g /var/run/docker.sock)" \
  -e HOME=/tmp -e TRIVY_CACHE_DIR=/cache \
  -v /var/run/docker.sock:/var/run/docker.sock:ro \
  -v "$TRIVY_CACHE_DIR:/cache" -v "$out:/out" \
  "$TRIVY_IMAGE" image --quiet --scanners vuln --severity HIGH,CRITICAL --timeout 30m \
  --format json -o /out/trivy.json "$image" ||
  { echo "trivy-scan: the scan of $image did not run" >&2; exit 2; }
summarize "$out/trivy.json" "$allow_default" >"$out/summary.json" || exit 2
verdict "$out/summary.json"
