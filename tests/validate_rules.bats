#!/usr/bin/env bats
#
# scripts/validate.sh is the supply-chain gate for .github/workflows/. These
# tests feed it small fixture workflows and check the rules that keep third-party
# images, triggers and token permissions out of reach of a change that should not
# have them. Only the rule under test is asserted; actionlint and zizmor are not
# installed in the test container, so their sections fail on their own here.

VALIDATE="${BATS_TEST_DIRNAME}/../scripts/validate.sh"
PIN="sha256:$(printf 'a%.0s' {1..64})"

setup() {
  # Bats before 1.4, which CI runs, has no BATS_TEST_TMPDIR.
  : "${BATS_TEST_TMPDIR:=$(mktemp -d)}"
  ROOT="${BATS_TEST_TMPDIR}/repo"
  WF="${ROOT}/.github/workflows"
  mkdir -p "${WF}" "${BATS_TEST_TMPDIR}/tools"
  export VALIDATE_ROOT="${ROOT}"
  export TOOLS_DIR="${BATS_TEST_TMPDIR}/tools"
}

# job <name> <steps...>: a minimal schedule-triggered workflow with one job.
workflow() {
  local file="$1"; shift
  {
    printf 'name: "%s"\non:\n  workflow_dispatch:\npermissions:\n  contents: read\nconcurrency:\n  group: x\njobs:\n  build:\n    runs-on: ubuntu-latest\n    permissions:\n      contents: read\n    steps:\n' "${file}"
    printf '%s\n' "$@"
  } > "${WF}/${file}"
}

run_gate() {
  run bash "${VALIDATE}"
}

@test "setup-qemu without an image is refused" {
  workflow ci.yml \
    '      - uses: docker/setup-qemu-action@96fe6ef7f33517b61c61be40b68a1882f3264fb8 # v4.2.0'
  run_gate
  grep -qE "FAIL  ci.yml:[0-9]+ setup-qemu without a digest-pinned image" <<< "${output}"
}

@test "setup-qemu with a tag-only image is refused, a digest-pinned one passes" {
  workflow tag.yml \
    '      - uses: docker/setup-qemu-action@96fe6ef7f33517b61c61be40b68a1882f3264fb8 # v4.2.0' \
    '        with:' \
    '          image: docker.io/tonistiigi/binfmt:qemu-v9.2.2'
  workflow pinned.yml \
    '      - uses: docker/setup-qemu-action@96fe6ef7f33517b61c61be40b68a1882f3264fb8 # v4.2.0' \
    '        with:' \
    "          image: docker.io/tonistiigi/binfmt:qemu-v9.2.2@${PIN}"
  run_gate
  grep -qE "FAIL  tag.yml:[0-9]+ setup-qemu without a digest-pinned image" <<< "${output}"
  grep -qE "ok    pinned.yml:[0-9]+ setup-qemu image pinned" <<< "${output}"
}

@test "setup-buildx without a pinned buildkit image is refused" {
  workflow none.yml \
    '      - name: Set up Docker Buildx' \
    '        uses: docker/setup-buildx-action@bb05f3f5519dd87d3ba754cc423b652a5edd6d2c # v4.2.0'
  workflow tag.yml \
    '      - uses: docker/setup-buildx-action@bb05f3f5519dd87d3ba754cc423b652a5edd6d2c # v4.2.0' \
    '        with:' \
    '          driver-opts: image=moby/buildkit:v0.26.2'
  run_gate
  grep -qE "FAIL  none.yml:[0-9]+ setup-buildx without a digest-pinned buildkit image" <<< "${output}"
  grep -qE "FAIL  tag.yml:[0-9]+ setup-buildx without a digest-pinned buildkit image" <<< "${output}"
}

@test "setup-buildx with a digest-pinned buildkit image passes, also as a block" {
  workflow inline.yml \
    '      - uses: docker/setup-buildx-action@bb05f3f5519dd87d3ba754cc423b652a5edd6d2c # v4.2.0' \
    '        with:' \
    "          driver-opts: image=moby/buildkit:v0.26.2@${PIN}"
  workflow block.yml \
    '      - uses: docker/setup-buildx-action@bb05f3f5519dd87d3ba754cc423b652a5edd6d2c # v4.2.0' \
    '        with:' \
    '          driver-opts: |' \
    "            image=moby/buildkit:v0.26.2@${PIN}" \
    '            network=host' \
    '      - run: echo next'
  run_gate
  grep -qE "ok    inline.yml:[0-9]+ setup-buildx buildkit pinned" <<< "${output}"
  grep -qE "ok    block.yml:[0-9]+ setup-buildx buildkit pinned" <<< "${output}"
}

@test "release and withdraw workflows accept no trigger but workflow_dispatch" {
  printf 'on:\n  workflow_dispatch:\n  workflow_run:\n    workflows: [x]\njobs: {}\n' > "${WF}/release.yml"
  printf 'on:\n  pull_request_target:\n  workflow_dispatch:\njobs: {}\n' > "${WF}/withdraw_release.yml"
  run_gate
  grep -qE "FAIL  release.yml: triggers other than workflow_dispatch: workflow_run" <<< "${output}"
  grep -qE "FAIL  withdraw_release.yml: triggers other than workflow_dispatch: pull_request_target" <<< "${output}"
}

@test "a release workflow with only workflow_dispatch passes the trigger rule" {
  printf 'on:\n  workflow_dispatch:\n    inputs:\n      notes:\n        type: string\njobs: {}\n' > "${WF}/release.yml"
  run_gate
  grep -qE "ok    release.yml: workflow_dispatch only" <<< "${output}"
}

@test "a pull_request workflow may not ask for id-token, attestations or contents write" {
  printf 'on:\n  pull_request:\njobs:\n  a:\n    permissions:\n      id-token: write\n  b:\n    permissions:\n      "attestations": write\n  c:\n    permissions:\n      contents: write\n' > "${WF}/pr.yml"
  printf 'on:\n  schedule:\n    - cron: "0 0 * * 1"\njobs:\n  a:\n    permissions:\n      contents: write\n' > "${WF}/cron.yml"
  run_gate
  grep -qE "FAIL  pr.yml:6 PR-triggered job asks for id-token: write" <<< "${output}"
  grep -qE "FAIL  pr.yml:9 PR-triggered job asks for attestations: write" <<< "${output}"
  grep -qE "FAIL  pr.yml:12 PR-triggered job asks for contents: write" <<< "${output}"
  ! grep -qE "FAIL  cron.yml.*asks for" <<< "${output}"
}

@test "zizmor runs without the repository's config, and a crash fails the gate" {
  cat > "${TOOLS_DIR}/zizmor" <<EOF
#!/bin/bash
echo "\$*" > "${BATS_TEST_TMPDIR}/zizmor-args"
exit 1
EOF
  chmod +x "${TOOLS_DIR}/zizmor"
  workflow ci.yml '      - run: echo hi'
  run_gate
  grep -q -- "--no-config" "${BATS_TEST_TMPDIR}/zizmor-args"
  grep -qE "FAIL  zizmor did not complete \(exit 1\)" <<< "${output}"
}

@test "zizmor reporting findings is judged by the findings, not as a crash" {
  cat > "${TOOLS_DIR}/zizmor" <<'EOF'
#!/bin/bash
echo "warning[unpinned-images]: something"
exit 12
EOF
  chmod +x "${TOOLS_DIR}/zizmor"
  workflow ci.yml '      - run: echo hi'
  run_gate
  ! grep -qE "zizmor did not complete" <<< "${output}"
  grep -qE "warning-level findings" <<< "${output}"
}

# ── forms that once slipped past the rules: each must still be refused ───────

@test "a quoted uses: key does not hide an unpinned setup-qemu" {
  workflow q.yml \
    '      - "uses": docker/setup-qemu-action@96fe6ef7f33517b61c61be40b68a1882f3264fb8 # v4.2.0'
  run_gate
  grep -qE "FAIL  q.yml:[0-9]+ setup-qemu without a digest-pinned image" <<< "${output}"
}

@test "a pinned image in a comment does not count" {
  workflow c.yml \
    '      - uses: docker/setup-buildx-action@bb05f3f5519dd87d3ba754cc423b652a5edd6d2c # v4.2.0' \
    "        # was: image=moby/buildkit:v0.26.2@${PIN}"
  run_gate
  grep -qE "FAIL  c.yml:[0-9]+ setup-buildx without a digest-pinned buildkit image" <<< "${output}"
}

@test "an image under env: is not an input and does not count" {
  workflow e.yml \
    '      - uses: docker/setup-qemu-action@96fe6ef7f33517b61c61be40b68a1882f3264fb8 # v4.2.0' \
    '        env:' \
    "          image: docker.io/tonistiigi/binfmt:x@${PIN}"
  run_gate
  grep -qE "FAIL  e.yml:[0-9]+ setup-qemu without a digest-pinned image" <<< "${output}"
}

@test "the next job's pinned container image does not count for the last step" {
  {
    printf 'on:\n  workflow_dispatch:\njobs:\n  a:\n    runs-on: x\n    steps:\n'
    printf '      - uses: docker/setup-qemu-action@96fe6ef7f33517b61c61be40b68a1882f3264fb8 # v4.2.0\n'
    printf '  b:\n    runs-on: x\n    container:\n      image: alpine@%s\n    steps:\n      - run: true\n' "${PIN}"
  } > "${WF}/last.yml"
  run_gate
  grep -qE "FAIL  last.yml:[0-9]+ setup-qemu without a digest-pinned image" <<< "${output}"
}

@test "one unpinned image= in driver-opts fails even next to a pinned one" {
  workflow two.yml \
    '      - uses: docker/setup-buildx-action@bb05f3f5519dd87d3ba754cc423b652a5edd6d2c # v4.2.0' \
    '        with:' \
    '          driver-opts: |' \
    "            image=moby/buildkit:v0.26.2@${PIN}" \
    '            image=moby/buildkit:latest'
  run_gate
  grep -qE "FAIL  two.yml:[0-9]+ setup-buildx without a digest-pinned buildkit image" <<< "${output}"
}

@test "a flow-style with: carrying a pinned image passes" {
  workflow flow.yml \
    "      - { uses: docker/setup-qemu-action@96fe6ef7f33517b61c61be40b68a1882f3264fb8, with: { image: tonistiigi/binfmt:x@${PIN} } }"
  run_gate
  grep -qE "ok    flow.yml:[0-9]+ setup-qemu image pinned" <<< "${output}"
}

@test "an action that sets up QEMU or buildx itself is refused" {
  workflow wrap.yml \
    '      - uses: someone/checkout-qemu-buildx@1ef57f66f3e2960c64983b9ee94e155d466500e1 # v2.0.0'
  run_gate
  grep -qE "FAIL  wrap.yml:[0-9]+ someone/checkout-qemu-buildx@[0-9a-f]+ sets up QEMU or buildx itself" <<< "${output}"
}

@test "quoted trigger keys and a split inline list are still read as triggers" {
  printf 'on:\n  workflow_dispatch:\n  "push":\n    branches: [main]\njobs: {}\n' > "${WF}/release.yml"
  printf 'on: [workflow_dispatch,\n  repository_dispatch]\njobs: {}\n' > "${WF}/withdraw_release.yml"
  run_gate
  grep -qE "FAIL  release.yml: triggers other than workflow_dispatch: push" <<< "${output}"
  grep -qE "FAIL  withdraw_release.yml: triggers other than workflow_dispatch: repository_dispatch" <<< "${output}"
}

@test "quoted permission keys, inline maps and a quoted on: are still read" {
  local q="'"
  printf '"on":\n  pull_request:\njobs:\n  a:\n    permissions:\n      %sid-token%s: write\n  b:\n    permissions: { contents: write }\n  c:\n    permissions: write-all\n' "${q}" "${q}" > "${WF}/pr2.yml"
  run_gate
  grep -qE "FAIL  pr2.yml:6 PR-triggered job asks for id-token: write" <<< "${output}"
  grep -qE "FAIL  pr2.yml:8 PR-triggered job asks for contents: write" <<< "${output}"
  grep -qE "FAIL  pr2.yml:10 PR-triggered job asks for write-all" <<< "${output}"
}

@test "a pinned composite action that calls another action by tag is refused" {
  local loose good
  loose=$(printf 'runs:\n  using: "composite"\n  steps:\n    - uses: actions/checkout@v3.0.2\n' | base64 | tr -d '\n')
  good=$(printf 'runs:\n  using: composite\n  steps:\n    - uses: actions/checkout@9c091bb21b7c1c1d1991bb908d89e4e9dddfe3e0\n' | base64 | tr -d '\n')
  cat > "${TOOLS_DIR}/gh" <<EOF
#!/bin/bash
[ "\$1 \$2" = "auth status" ] && exit 0
case "\$2" in
  repos/acme/wrap/contents/action.yml*) echo "${loose}" ;;
  repos/acme/good/contents/action.yml*) echo "${good}" ;;
  *) exit 1 ;;
esac
EOF
  chmod +x "${TOOLS_DIR}/gh"
  workflow comp.yml \
    '      - uses: acme/wrap@1111111111111111111111111111111111111111 # v1.0.0' \
    '      - uses: acme/good@2222222222222222222222222222222222222222 # v1.0.0'
  run_gate
  grep -qE "FAIL  acme/wrap runs actions/checkout@v3.0.2 by tag" <<< "${output}"
  grep -qE "ok    acme/good pins its steps" <<< "${output}"
}

# ── the workflow directory: only files the text rules can read ───────────────

@test "a hidden workflow file is refused" {
  workflow ci.yml '      - run: echo hi'
  workflow .sneaky.yml '      - run: echo hi'
  run_gate
  grep -qE "FAIL  \.sneaky\.yml: hidden, so the rules would not read it" <<< "${output}"
}

@test "a .gitignore or any other non-workflow file in the directory is refused" {
  workflow ci.yml '      - run: echo hi'
  echo ci.yml > "${WF}/.gitignore"
  echo notes > "${WF}/README.md"
  run_gate
  grep -qE "FAIL  \.gitignore: not a workflow file" <<< "${output}"
  grep -qE "FAIL  README\.md: not a workflow file" <<< "${output}"
}

@test "carriage returns or a byte-order mark in a workflow are refused" {
  workflow crlf.yml '      - run: echo hi'
  awk '{ printf "%s\r\n", $0 }' "${WF}/crlf.yml" > "${WF}/crlf.tmp" && mv "${WF}/crlf.tmp" "${WF}/crlf.yml"
  workflow bom.yml '      - run: echo hi'
  { printf '\357\273\277'; cat "${WF}/bom.yml"; } > "${WF}/bom.tmp" && mv "${WF}/bom.tmp" "${WF}/bom.yml"
  run_gate
  grep -qE "FAIL  crlf\.yml: carriage returns" <<< "${output}"
  grep -qE "FAIL  bom\.yml: byte-order mark" <<< "${output}"
}

@test "a symlink in the directory is refused" {
  workflow ci.yml '      - run: echo hi'
  ln -s ci.yml "${WF}/link.yml"
  run_gate
  grep -qE "FAIL  link\.yml: not a regular file" <<< "${output}"
}

@test "plain workflow files pass the directory rule" {
  workflow ci.yml '      - run: echo hi'
  workflow other.yaml '      - run: echo hi'
  run_gate
  grep -qE "ok    only plain \.yml/\.yaml files" <<< "${output}"
}

@test "zizmor is given the workflow files, not the directory, with strict collection" {
  cat > "${TOOLS_DIR}/zizmor" <<EOF
#!/bin/bash
echo "\$*" > "${BATS_TEST_TMPDIR}/zizmor-args"
exit 0
EOF
  chmod +x "${TOOLS_DIR}/zizmor"
  workflow ci.yml '      - run: echo hi'
  run_gate
  grep -q -- "--strict-collection" "${BATS_TEST_TMPDIR}/zizmor-args"
  grep -q -- ".github/workflows/ci.yml" "${BATS_TEST_TMPDIR}/zizmor-args"
  ! grep -qE -- "(^| )\.github/workflows/?( |$)" "${BATS_TEST_TMPDIR}/zizmor-args"
}

# release <file> <publish job's needs: value> [<publish job's if: value>] [<approval job line>]:
# a workflow whose job "publish" reads the release environment, and whose job
# release_approval is the approval.
release() {
  {
    printf 'name: r\non:\n  workflow_dispatch:\npermissions:\n  contents: read\nconcurrency:\n  group: r\njobs:\n'
    printf '  release_approval:\n    runs-on: ubuntu-latest\n    permissions:\n      contents: read\n    environment: release-approval\n'
    [ -z "${4:-}" ] || printf '    %s\n' "$4"
    printf '    steps:\n      - run: echo approved\n'
    printf '  release_approval_x:\n    runs-on: ubuntu-latest\n    permissions:\n      contents: read\n    steps:\n      - run: echo not an approval\n'
    printf '  publish:\n    needs: %s\n' "$2"
    [ -z "${3:-}" ] || printf '    if: %s\n' "$3"
    printf '    runs-on: ubuntu-latest\n    permissions:\n      contents: read\n    environment: release\n    steps:\n      - run: echo publish\n'
  } > "${WF}/$1"
}

@test "a job reads the release environment only after the approval succeeded" {
  release plain.yml '[release_approval]'
  release wrapped.yml '[release_approval]' "\${{ !cancelled() && needs.release_approval.result == 'success' }}"
  release bare.yml '[release_approval, release_approval_x]' "always() && needs.release_approval.result == 'success'"
  run_gate
  grep -qF "ok    plain.yml:publish (release) behind release-approval" <<< "${output}"
  grep -qF "ok    wrapped.yml:publish (release) behind release-approval" <<< "${output}"
  grep -qF "ok    bare.yml:publish (release) behind release-approval" <<< "${output}"
}

@test "a job named like the approval, or one that runs whatever the approval did, is no way through" {
  release prefix.yml '[release_approval_x]'
  release always.yml '[release_approval]' 'always()'
  release either.yml '[release_approval]' "always() || needs.release_approval.result == 'success'"
  release comment.yml '[release_approval]' "always() # && needs.release_approval.result == 'success'"
  release string.yml '[release_approval]' "\${{ always() }} && needs.release_approval.result == 'success'"
  release lenient.yml '[release_approval]' '' 'continue-on-error: true'
  run_gate
  for f in prefix always either comment string lenient; do
    grep -qF "FAIL  ${f}.yml:publish reads the release environment without passing release-approval" <<< "${output}"
  done
  grep -qF "FAIL  lenient.yml:release_approval is the approval with continue-on-error" <<< "${output}"
}

@test "an environment, a job or a key the rules cannot read is refused" {
  printf 'name: x\non:\n  workflow_dispatch:\njobs:\n  a:\n    environment: "release"\n    runs-on: ubuntu-latest\n' > "${WF}/quoted.yml"
  printf 'name: x\non:\n  workflow_dispatch:\njobs:\n  a:\n    environment:\n      name: release\n    runs-on: ubuntu-latest\n' > "${WF}/map.yml"
  printf 'name: x\non:\n  workflow_dispatch:\njobs:\n  a:\n    environment: Release\n    runs-on: ubuntu-latest\n' > "${WF}/case.yml"
  printf 'name: x\non:\n  workflow_dispatch:\njobs:\n  "a":\n    runs-on: ubuntu-latest\n' > "${WF}/qjob.yml"
  printf 'name: x\non:\n  workflow_dispatch:\njobs:\n  a:\n     environment: release\n     runs-on: ubuntu-latest\n' > "${WF}/indent.yml"
  printf 'name: x\non:\n  workflow_dispatch:\njobs:\n  a: {runs-on: ubuntu-latest, environment: release}\n' > "${WF}/flow.yml"
  printf 'name: x\non:\n  workflow_dispatch:\nenv:\n  E: &e release\njobs:\n  a:\n    environment: *e\n    runs-on: ubuntu-latest\n' > "${WF}/alias.yml"
  printf 'name: x\non:\n  workflow_dispatch:\njobs:\n  a:\n    "environment": release\n    runs-on: ubuntu-latest\n' > "${WF}/qkey.yml"
  run_gate
  grep -qE "FAIL  quoted\.yml:[0-9]+ an environment not named plainly in lowercase" <<< "${output}"
  grep -qE "FAIL  map\.yml:[0-9]+ an environment not named plainly in lowercase" <<< "${output}"
  grep -qE "FAIL  case\.yml:[0-9]+ an environment not named plainly in lowercase" <<< "${output}"
  grep -qE "FAIL  qjob\.yml:[0-9]+ a job not written as" <<< "${output}"
  grep -qE "FAIL  indent\.yml:[0-9]+ expected 4 spaces of indentation here, not 5" <<< "${output}"
  grep -qE "FAIL  flow\.yml:[0-9]+ a job not written as" <<< "${output}"
  grep -qE "FAIL  alias\.yml:[0-9]+ a YAML anchor, alias, tag or merge key" <<< "${output}"
  grep -qE "FAIL  qkey\.yml:[0-9]+ a job key not written as" <<< "${output}"
}

@test "text blocks, a quoted key one level down and an empty permissions map pass the layout rule" {
  printf '%s\n' 'name: x' 'on:' '  workflow_dispatch:' 'jobs:' '  a:' '    permissions:' \
    '      contents: read' '      "id-token": write' '    runs-on: ubuntu-latest' '    steps:' \
    '      - uses: peter-evans/create-pull-request@c0f553fe549906ede9cf27b5156039d195d2ece0 # v8.1.0' \
    '        with:' '          body: |' '            - **From:** 1' '            * item &more' > "${WF}/ci.yml"
  printf 'name: x\non:\n  workflow_dispatch:\njobs:\n  a:\n    permissions: {}\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo hi\n' > "${WF}/empty.yml"
  run_gate
  grep -qF "ok    every job in the plain layout" <<< "${output}"
}

@test "a secret read other than by name, or outside a job, is refused" {
  workflow index.yml "      - run: echo \"\${{ secrets['DOCKERHUB_RELEASE_TOKEN'] }}\""
  workflow all.yml "      - run: echo \"\${{ toJSON(secrets) }}\""
  workflow spaced.yml "      - run: echo \"\${{ secrets .X }}\""
  printf 'name: x\non:\n  workflow_dispatch:\nenv:\n  T: %s\njobs:\n  a:\n    runs-on: ubuntu-latest\n' \
    "\${{ secrets.CVE_AUTOFIX_TOKEN }}" > "${WF}/top.yml"
  workflow named.yml "      - run: echo \"\${{ secrets.GITHUB_TOKEN }}\""
  run_gate
  grep -qE "FAIL  index\.yml:[0-9]+ reads secrets other than as secrets.<NAME>" <<< "${output}"
  grep -qE "FAIL  all\.yml:[0-9]+ reads secrets other than as secrets.<NAME>" <<< "${output}"
  grep -qE "FAIL  spaced\.yml:[0-9]+ reads secrets other than as secrets.<NAME>" <<< "${output}"
  grep -qE "FAIL  top\.yml:[0-9]+ reads a secret outside a job" <<< "${output}"
  [[ "${output}" != *"FAIL  named.yml"* ]]
}

@test "a secret name in lowercase is still that secret" {
  workflow lower.yml "      - run: echo \"\${{ secrets.dockerhub_release_token }}\""
  run_gate
  grep -qF "FAIL  lower.yml:build uses Docker Hub credentials outside a gated environment" <<< "${output}"
  grep -qF "FAIL  lower.yml:build reads a privileged secret without an environment" <<< "${output}"
}

@test "only the listed jobs reach an environment that holds the app's key" {
  printf 'name: x\non:\n  workflow_dispatch:\njobs:\n  verdict:\n    environment: rules-gate\n    runs-on: ubuntu-latest\n  other:\n    environment: cve-autofix\n    runs-on: ubuntu-latest\n' > "${WF}/rules_gate.yml"
  run_gate
  grep -qF "ok    rules_gate.yml:verdict (rules-gate) listed" <<< "${output}"
  grep -qF "FAIL  rules_gate.yml:other is in the cve-autofix environment and not listed" <<< "${output}"
}

@test "write-all and quoted write permissions count as write" {
  printf 'name: x\non:\n  workflow_dispatch:\npermissions: write-all\njobs:\n  a:\n    runs-on: ubuntu-latest\n' > "${WF}/top.yml"
  printf 'name: x\non:\n  workflow_dispatch:\njobs:\n  a:\n    permissions: write-all\n    runs-on: ubuntu-latest\n  b:\n    permissions:\n      "packages": "write"\n    runs-on: ubuntu-latest\n' > "${WF}/job.yml"
  run_gate
  grep -qF "FAIL  top.yml: workflow-level write permission" <<< "${output}"
  grep -qF "FAIL  job.yml:a asks for packages: write without passing release-approval" <<< "${output}"
  grep -qF "FAIL  job.yml:b asks for packages: write without passing release-approval" <<< "${output}"
  grep -qE "FAIL  jobs that can start workflows: .*job\.yml:a" <<< "${output}"
}
