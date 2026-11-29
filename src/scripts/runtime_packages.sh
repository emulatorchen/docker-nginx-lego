#!/bin/sh
# FORK: not present upstream. Do not drop when syncing this file; see UPSTREAM_SYNC.md.
#
# Prints the OS packages this image's features use: every package that ships a
# program the image runs, or a shared library such a program loads. The programs
# are nginx (with any module nginx.conf loads), lego, the shells, and every
# command named in the scripts the image runs (ours and the base image's
# entrypoint scripts). A name counts wherever it appears as a word in those
# scripts, so a word in a comment counts too: the list errs on the side of more.
#
# The weekly scan and the release pin packages and open CVE issues only for the
# packages listed here; a CVE in any other package is not reachable through what
# this image does. It runs as the last build step, after cve_mitigations.sh.
#
# Usage: runtime_packages.sh <debian|ubuntu|alpine>   (as root, at build time)
set -eu
variant=${1:-}
case "$variant" in debian|ubuntu|alpine) ;; *) echo "usage: runtime_packages.sh <debian|ubuntu|alpine>" >&2; exit 2 ;; esac
[ "$(id -u)" = 0 ] || { echo "runtime_packages.sh must run as root" >&2; exit 2; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Every word in the scripts the image runs, one per line. The two build-time
# scripts are left out: they run once while the image is built, never after.
for s in /scripts/*.sh /docker-entrypoint.sh /docker-entrypoint.d/*.sh; do
    case "$s" in */cve_mitigations.sh|*/runtime_packages.sh) continue ;; esac
    if [ -f "$s" ]; then cat "$s"; fi
done | tr -c 'A-Za-z0-9._+-' '\n' | sort -u > "$work/words"

# Programs: those always run, plus every executable named in the scripts.
{
    for p in /usr/sbin/nginx /bin/sh /bin/bash; do [ -e "$p" ] && echo "$p"; done
    command -v lego || true
    for d in /usr/local/sbin /usr/local/bin /usr/sbin /usr/bin /sbin /bin; do
        [ -d "$d" ] || continue
        for f in "$d"/*; do [ -f "$f" ] && [ -x "$f" ] && echo "$f"; done
    done | awk -v w="$work/words" 'BEGIN { while ((getline x < w) > 0) word[x] = 1 }
        { n = $0; sub(/.*\//, "", n); if (n in word) print }'
    # Modules nginx.conf loads (none by default).
    sed -n 's/^[[:space:]]*load_module[[:space:]]*\([^;[:space:]]*\).*/\1/p' /etc/nginx/nginx.conf 2>/dev/null \
        | while read -r m; do case "$m" in /*) echo "$m" ;; *) echo "/etc/nginx/$m" ;; esac; done
} | sort -u > "$work/programs"

# Each program's real file and every shared library it loads.
while read -r p; do
    [ -e "$p" ] || continue
    readlink -f "$p"
    ldd "$p" 2>/dev/null | awk '{ for (i = 1; i <= NF; i++) if ($i == "=>") { if ($(i+1) ~ /^\//) print $(i+1); next } }
                                $1 ~ /^\// { print $1 }' || true
done < "$work/programs" | while read -r f; do
    echo "$f"
    readlink -f "$f"
done | sort -u > "$work/files"

# The package that owns each file. A file no package owns (lego, these scripts)
# adds nothing: it is not an OS package.
owner() {
    if [ "$variant" = alpine ]; then
        apk info --who-owns "$1" 2>/dev/null | sed -n 's/.* is owned by \(.*\)-[^-]*-r[0-9]*$/\1/p'
    else
        # usr-merge: dpkg may know a file under /bin, /sbin or /lib by its other name.
        for c in "$1" "$(echo "$1" | sed -n 's#^/usr/\(bin\|sbin\|lib\)/#/\1/#p')" \
                 "$(echo "$1" | sed -n 's#^/\(bin\|sbin\|lib\)/#/usr/\1/#p')"; do
            [ -n "$c" ] || continue
            out=$(dpkg -S "$c" 2>/dev/null) || continue
            printf '%s\n' "$out" | grep -v '^diversion ' | sed 's/: .*//' | tr ',' '\n' \
                | sed 's/^ *//; s/:.*//'
            return 0
        done
    fi
}
while read -r f; do owner "$f"; done < "$work/files" | grep -v '^$' | sort -u
