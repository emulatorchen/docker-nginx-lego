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
# The pipeline writes the package and the fixed version into a Dockerfile RUN
# line and the rest into issues, so a finding with a character no CVE ID,
# package name or version has is refused, never passed on.
# Exit status: 0, 2 when an input is missing or not what it should be, 3 when a
# finding has such a character.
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

if ! found=$(jq -r --rawfile used "$pkgs" --arg mode "$mode" '
  def ok($re): if type == "string" then test($re) else false end;
  # An OS package name is lowercase (Debian, Alpine); a Go module path has capitals
  # and slashes, and its fixed version can be a list ("0.33.0, 0.36.0").
  def safe($kind):
    (.[0] | ok("^[A-Za-z0-9][A-Za-z0-9._:-]*$"))
    and (.[2] | ok(if $kind == "upstream" then "^[A-Za-z0-9][A-Za-z0-9._+/~-]*$"
                   else "^[a-z0-9][a-z0-9._+-]*$" end))
    and (.[3] == "-" or (.[3] | ok(if $kind == "upstream" then "^[A-Za-z0-9][A-Za-z0-9._+~:, -]*$"
                                   else "^[A-Za-z0-9][A-Za-z0-9._+~:-]*$" end)));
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
  | if safe($kind) then @tsv
    else error("a finding with a character no CVE ID, package or version has: \(tojson)") end
' "$json"); then
    echo "reachable_cves.sh: refused the findings of ${json}" >&2
    exit 3
fi
[ -z "$found" ] || printf '%s\n' "$found" | LC_ALL=C sort -u
