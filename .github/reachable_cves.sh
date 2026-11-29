#!/bin/bash
# The CRITICAL and HIGH findings of one Trivy scan that this project acts on.
#
# Usage: reachable_cves.sh <trivy-json> <runtime-packages> [--all]
#
# One finding per line, tab-separated: <CVE> <severity> <package> <fixed version
# or -> <kind>. The kind decides what the pipeline does with it:
#   os        an OS package the image's features use (the image lists them in
#             /usr/local/share/nginx-lego/runtime-packages): a pin can fix it,
#             so the weekly scan may open a pull request, and it gets an issue
#   upstream  nginx itself, or a Go module inside lego: only an upstream release
#             fixes it, so it gets an issue and never a pull request; the version
#             bumpers open the pull request once that release exists
#   unused    (only with --all) an OS package nothing in the image uses: no
#             pull request and no issue
# Exit status: 0, or 2 when an input is missing or not what it should be.
set -euo pipefail

json=${1:-}
pkgs=${2:-}
mode=${3:-}
if [ ! -s "$json" ] || ! jq -e .SchemaVersion "$json" > /dev/null 2>&1; then
    echo "reachable_cves.sh: ${json:-<none>} is not a Trivy JSON report" >&2
    exit 2
fi
if [ ! -s "$pkgs" ]; then
    echo "reachable_cves.sh: ${pkgs:-<none>} is missing or empty" >&2
    exit 2
fi

jq -r --rawfile used "$pkgs" --arg mode "$mode" '
  ($used | split("\n") | map(select(length > 0) | {(.): true}) | add) as $u
  | .Results[]? as $r
  | $r.Vulnerabilities[]?
  | select(.Severity == "CRITICAL" or .Severity == "HIGH")
  | (if $r.Class == "os-pkgs" then
       (if $u[.PkgName] then (if (.PkgName | test("^nginx")) then "upstream" else "os" end)
        else "unused" end)
     else "upstream" end) as $kind
  | select($kind != "unused" or $mode == "--all")
  | [.VulnerabilityID, .Severity, .PkgName,
     (if (.FixedVersion // "") == "" then "-" else .FixedVersion end), $kind]
  | @tsv
' "$json" | LC_ALL=C sort -u
