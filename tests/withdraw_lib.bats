#!/usr/bin/env bats
#
# scripts/withdraw/lib.sh's other_releases picks the release that a rollback or
# a withdrawal goes back to: its Docker Hub page is put back and latest moves to
# its image. gh and git are stand-ins here: gh lists the releases, newest first,
# and git tells whether a tag is in the default branch's history.

LIB="${BATS_TEST_DIRNAME}/../scripts/withdraw/lib.sh"

setup() {
  # Bats before 1.4, which CI runs, has no BATS_TEST_TMPDIR.
  : "${BATS_TEST_TMPDIR:=$(mktemp -d)}"
  BIN="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${BIN}"
  cat > "${BIN}/gh" <<'EOF'
#!/bin/sh
[ -z "${GH_FAIL:-}" ] || exit 1
cat "${RELEASES}"
EOF
  # git merge-base --is-ancestor refs/tags/<tag>^{commit} HEAD
  cat > "${BIN}/git" <<'EOF'
#!/bin/sh
t=${3#refs/tags/}
grep -qxF "${t%"^{commit}"}" "${ON_MASTER}"
EOF
  chmod +x "${BIN}/gh" "${BIN}/git"
  export PATH="${BIN}:${PATH}"
  export RELEASES="${BATS_TEST_TMPDIR}/releases" ON_MASTER="${BATS_TEST_TMPDIR}/on-master"
  export REPO=owner/repo TAG=lego5.6.0-nginx1.31.10
}

others() {
  run bash -c '. "$1"; other_releases 2>/dev/null' _ "${LIB}"
}

@test "the other releases on the default branch, newest first, without TAG" {
  printf '%s\n' lego5.6.0-nginx1.31.10 lego5.6.0-nginx1.31.9 lego5.4.1-nginx1.31.8 > "${RELEASES}"
  cp "${RELEASES}" "${ON_MASTER}"
  others
  [ "$status" -eq 0 ]
  [ "$output" = $'lego5.6.0-nginx1.31.9\nlego5.4.1-nginx1.31.8' ]
}

@test "a release whose tag is not in the default branch's history is left out, with a warning" {
  printf '%s\n' lego9.9.9-nginx9.9.9 lego5.6.0-nginx1.31.9 > "${RELEASES}"
  printf '%s\n' lego5.6.0-nginx1.31.9 > "${ON_MASTER}"
  others
  [ "$status" -eq 0 ]
  [ "$output" = lego5.6.0-nginx1.31.9 ]
  run bash -c '. "$1"; other_releases 2>&1 >/dev/null' _ "${LIB}"
  [[ "$output" == *"::warning::release lego9.9.9-nginx9.9.9 is left out"* ]]
}

@test "a tag not in the release form is never listed" {
  printf '%s\n' "lego5.6.0-nginx1.31.9\$(id)" 'lego5.6.0-nginx1.31.9-evil' v1.0 lego5.4.1-nginx1.31.8 > "${RELEASES}"
  cp "${RELEASES}" "${ON_MASTER}"
  others
  [ "$status" -eq 0 ]
  [ "$output" = lego5.4.1-nginx1.31.8 ]
}

@test "no other release is an empty answer, a failed listing a failure" {
  printf '%s\n' lego5.6.0-nginx1.31.10 > "${RELEASES}"
  : > "${ON_MASTER}"
  others
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  export GH_FAIL=1
  others
  [ "$status" -ne 0 ]
}
