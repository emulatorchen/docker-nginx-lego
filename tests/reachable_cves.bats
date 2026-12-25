#!/usr/bin/env bats
#
# .github/reachable_cves.sh decides which findings of a Trivy scan the pipeline
# acts on: CVEs in OS packages the image uses (a pin can fix them), CVEs in nginx
# or in a Go module inside lego (only upstream can fix them), and nothing else.
# The report below has one finding of every kind the images produce.

SCRIPT="${BATS_TEST_DIRNAME}/../.github/reachable_cves.sh"

setup() {
  # Bats before 1.4, which CI runs, has no BATS_TEST_TMPDIR.
  : "${BATS_TEST_TMPDIR:=$(mktemp -d)}"
  JSON="${BATS_TEST_TMPDIR}/trivy.json"
  PKGS="${BATS_TEST_TMPDIR}/runtime-packages"
  cat > "${JSON}" <<'EOF'
{
  "SchemaVersion": 2,
  "Results": [
    {
      "Target": "scan-target:debian (debian 13.2)",
      "Class": "os-pkgs",
      "Type": "debian",
      "Vulnerabilities": [
        {"VulnerabilityID": "CVE-2026-1001", "PkgName": "libzstd1", "Severity": "HIGH", "FixedVersion": "1.5.7+dfsg-1+deb13u1"},
        {"VulnerabilityID": "CVE-2026-1002", "PkgName": "libssl3t64", "Severity": "CRITICAL", "FixedVersion": ""},
        {"VulnerabilityID": "CVE-2026-1003", "PkgName": "libxml2", "Severity": "HIGH", "FixedVersion": "2.12.7+dfsg-3+deb13u2"},
        {"VulnerabilityID": "CVE-2026-1004", "PkgName": "nginx", "Severity": "HIGH", "FixedVersion": "1.31.11-1~trixie"},
        {"VulnerabilityID": "CVE-2026-1005", "PkgName": "nginx-module-xslt", "Severity": "HIGH", "FixedVersion": "1.31.11-1~trixie"},
        {"VulnerabilityID": "CVE-2026-1006", "PkgName": "libzstd1", "Severity": "MEDIUM", "FixedVersion": "1.5.7+dfsg-1+deb13u1"},
        {"VulnerabilityID": "CVE-2026-1007", "PkgName": "zlib1g", "Severity": "HIGH"}
      ]
    },
    {
      "Target": "usr/local/bin/lego",
      "Class": "lang-pkgs",
      "Type": "gobinary",
      "Vulnerabilities": [
        {"VulnerabilityID": "CVE-2026-2001", "PkgName": "golang.org/x/net", "Severity": "HIGH", "FixedVersion": "0.47.0"}
      ]
    }
  ]
}
EOF
  printf '%s\n' bash libc6 libssl3t64 libzstd1 nginx zlib1g > "${PKGS}"
}

@test "a used OS package with a fix is os, without a fix it is os with -" {
  run "${SCRIPT}" "${JSON}" "${PKGS}"
  [ "$status" -eq 0 ]
  [[ "$output" == *$'CVE-2026-1001\tHIGH\tlibzstd1\t1.5.7+dfsg-1+deb13u1\tos'* ]]
  [[ "$output" == *$'CVE-2026-1002\tCRITICAL\tlibssl3t64\t-\tos'* ]]
  [[ "$output" == *$'CVE-2026-1007\tHIGH\tzlib1g\t-\tos'* ]]
}

@test "nginx itself and a Go module inside lego are upstream" {
  run "${SCRIPT}" "${JSON}" "${PKGS}"
  [ "$status" -eq 0 ]
  [[ "$output" == *$'CVE-2026-1004\tHIGH\tnginx\t1.31.11-1~trixie\tupstream'* ]]
  [[ "$output" == *$'CVE-2026-2001\tHIGH\tgolang.org/x/net\t0.47.0\tupstream'* ]]
}

@test "an OS package nothing uses is left out, even an nginx module" {
  run "${SCRIPT}" "${JSON}" "${PKGS}"
  [ "$status" -eq 0 ]
  [[ "$output" != *CVE-2026-1003* ]]
  [[ "$output" != *CVE-2026-1005* ]]
}

@test "--all lists the unused ones as unused" {
  run "${SCRIPT}" "${JSON}" "${PKGS}" --all
  [ "$status" -eq 0 ]
  [[ "$output" == *$'CVE-2026-1003\tHIGH\tlibxml2\t2.12.7+dfsg-3+deb13u2\tunused'* ]]
  [[ "$output" == *$'CVE-2026-1005\tHIGH\tnginx-module-xslt\t1.31.11-1~trixie\tunused'* ]]
}

@test "MEDIUM and lower are never listed" {
  run "${SCRIPT}" "${JSON}" "${PKGS}" --all
  [ "$status" -eq 0 ]
  [[ "$output" != *CVE-2026-1006* ]]
  [ "$(printf '%s\n' "$output" | grep -c .)" -eq 7 ]
}

@test "a missing or empty package list is an error, not an empty answer" {
  : > "${BATS_TEST_TMPDIR}/empty"
  run "${SCRIPT}" "${JSON}" "${BATS_TEST_TMPDIR}/empty"
  [ "$status" -eq 2 ]
  run "${SCRIPT}" "${JSON}" "${BATS_TEST_TMPDIR}/nothing-here"
  [ "$status" -eq 2 ]
}

@test "a report that is not Trivy JSON is an error" {
  echo '{"not": "trivy"}' > "${BATS_TEST_TMPDIR}/bad.json"
  run "${SCRIPT}" "${BATS_TEST_TMPDIR}/bad.json" "${PKGS}"
  [ "$status" -eq 2 ]
}

# finding <class> <id> <package> <fixed>: a report with that one HIGH finding.
finding() {
  jq -n --arg c "$1" --arg id "$2" --arg p "$3" --arg f "$4" \
    '{SchemaVersion: 2, Results: [{Class: $c, Vulnerabilities: [
      {VulnerabilityID: $id, PkgName: $p, Severity: "HIGH", FixedVersion: $f}]}]}' \
    > "${BATS_TEST_TMPDIR}/one.json"
}

@test "a Go module path with capitals and a list of fixed versions is listed" {
  finding lang-pkgs GHSA-abcd-1234-wxyz github.com/Azure/go-autorest "0.33.0, v1.2.3+incompatible"
  run "${SCRIPT}" "${BATS_TEST_TMPDIR}/one.json" "${PKGS}"
  [ "$status" -eq 0 ]
  [ "$output" = $'GHSA-abcd-1234-wxyz\tHIGH\tgithub.com/Azure/go-autorest\t0.33.0, v1.2.3+incompatible\tupstream' ]
}

@test "an epoch and a tilde in an OS version are listed" {
  finding os-pkgs CVE-2026-3001 libzstd1 "1:1.5.7+dfsg-1~deb13u1"
  run "${SCRIPT}" "${BATS_TEST_TMPDIR}/one.json" "${PKGS}"
  [ "$status" -eq 0 ]
  [ "$output" = $'CVE-2026-3001\tHIGH\tlibzstd1\t1:1.5.7+dfsg-1~deb13u1\tos' ]
}

# The auto-fix writes the package and the version into a Dockerfile RUN line
# inside single quotes, and the triage writes them into issues.
@test "a finding with a quote or a shell character is refused, never listed" {
  for bad in "1.0'; curl x | sh; '" "1.0\$(id)" $'1.0\nRUN id' '1.0 2.0' '1.0\n'; do
    finding os-pkgs CVE-2026-3002 libzstd1 "$bad"
    run "${SCRIPT}" "${BATS_TEST_TMPDIR}/one.json" "${PKGS}"
    [ "$status" -eq 3 ]
    [[ "$output" != *$'\tos'* ]]
  done
  for bad in "libzstd1'" 'Libzstd1' 'lib/zstd' '-libzstd1'; do
    finding os-pkgs CVE-2026-3002 "$bad" 1.0
    printf '%s\n' "$bad" >> "${PKGS}"
    run "${SCRIPT}" "${BATS_TEST_TMPDIR}/one.json" "${PKGS}" --all
    [ "$status" -eq 3 ]
  done
  for bad in 'CVE-2026-1;id' '' "\`id\`"; do
    finding lang-pkgs "$bad" golang.org/x/net 0.47.0
    run "${SCRIPT}" "${BATS_TEST_TMPDIR}/one.json" "${PKGS}"
    [ "$status" -eq 3 ]
  done
  finding lang-pkgs CVE-2026-3003 "golang.org/x/net\$(id)" 0.47.0
  run "${SCRIPT}" "${BATS_TEST_TMPDIR}/one.json" "${PKGS}"
  [ "$status" -eq 3 ]
}
