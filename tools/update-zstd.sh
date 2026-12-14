#!/usr/bin/env bash
# Replace the zstd compiled into this package (vendor/zstd) with another release.
#
#   tools/update-zstd.sh 1.5.7
#
# What it does, in this order, and stops with a non-zero exit at the first
# failure without touching vendor/zstd:
#   1. downloads zstd-<version>.tar.gz and its .sha256 from the GitHub release
#      into a new empty temporary directory, and checks the SHA-256 against the
#      published one;
#   2. unpacks it and builds the single file with the archive's own
#      build/single_file_libs/combine.py (python3 -I, standard library only).
#      That script is run only if its SHA-256 is the one pinned below, the
#      version whose text was read; if it changed, read the new text and run
#      again with ZSTD_COMBINE_SHA256=<its SHA-256>;
#   3. writes vendor/zstd/zstd.c and vendor/zstd/LICENSE, and the version,
#      date, archive, SHA-256 lines of NOTICE.
# It does not commit. Read `jj diff --stat`, then run the tests.
#
# Needs: bash, curl, tar, awk, shasum or sha256sum, python3 (standard library).
set -euo pipefail

# combine.py of zstd 1.5.7, read in full on 2026-10-17: it only reads the C
# files named on its command line and writes the output file.
COMBINE_SHA256="${ZSTD_COMBINE_SHA256:-4fd5e30ab95f558cb46159abe81a620878b53c0aeba7ebd20f0c23d12ae8bff5}"

die() { echo "update-zstd: $*" >&2; exit 1; }

[ "$#" -eq 1 ] || die "usage: $0 VERSION   (for example 1.5.7)"
VERSION="$1"
case "$VERSION" in
  [0-9]*.[0-9]*.[0-9]*) ;;
  *) die "VERSION must look like 1.5.7, not '$VERSION'" ;;
esac
case "$VERSION" in
  *[!0-9.]*) die "VERSION must look like 1.5.7, not '$VERSION'" ;;
esac

HERE="$(cd "$(dirname "$0")" && pwd -P)"
REPO="$(cd "$HERE/.." && pwd -P)"
VENDOR="$REPO/vendor/zstd"
NOTICE="$REPO/NOTICE"
for f in "$VENDOR/zstd.c" "$VENDOR/LICENSE" "$NOTICE"; do
  [ -e "$f" ] || die "not found: $f"
done

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'
  else shasum -a 256 "$1" | awk '{print $1}'; fi
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/update-zstd.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
echo "work directory: $WORK"

# --- 1. download and check --------------------------------------------------
TARBALL="zstd-$VERSION.tar.gz"
BASE="https://github.com/facebook/zstd/releases/download/v$VERSION"
mkdir "$WORK/dl"
curl -fsSL -o "$WORK/dl/$TARBALL" "$BASE/$TARBALL"
curl -fsSL -o "$WORK/dl/$TARBALL.sha256" "$BASE/$TARBALL.sha256"
SHA="$(sha256 "$WORK/dl/$TARBALL")"
PUBLISHED="$(awk -v n="$TARBALL" '$2 == n {print $1; exit}' "$WORK/dl/$TARBALL.sha256")"
[ -n "$PUBLISHED" ] || die "$TARBALL.sha256 does not name $TARBALL"
[ "$SHA" = "$PUBLISHED" ] || die "SHA-256 of $TARBALL is $SHA, the release publishes $PUBLISHED"
echo "sha256 of $TARBALL: $SHA (the same as the published one)"

# The release date for NOTICE.
curl -fsSL -o "$WORK/dl/release.json" "https://api.github.com/repos/facebook/zstd/releases/tags/v$VERSION"
RELEASED="$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["published_at"][:10])' "$WORK/dl/release.json")"
echo "released: $RELEASED"

# --- 2. build the single file -----------------------------------------------
mkdir "$WORK/src"
tar -xzf "$WORK/dl/$TARBALL" -C "$WORK/src"
ROOT="$WORK/src/zstd-$VERSION"
COMBINE="$ROOT/build/single_file_libs/combine.py"
for f in "$COMBINE" "$ROOT/build/single_file_libs/zstd-in.c" "$ROOT/LICENSE"; do
  [ -f "$f" ] || die "the archive has no ${f#"$ROOT"/}"
done
[ "$(sha256 "$COMBINE")" = "$COMBINE_SHA256" ] \
  || die "combine.py is not the version that was read (SHA-256 $(sha256 "$COMBINE")); read it, then run again with ZSTD_COMBINE_SHA256=<that SHA-256>"
(cd "$ROOT" && python3 -I build/single_file_libs/combine.py -r lib \
   -x legacy/zstd_legacy.h -o "$WORK/zstd.c" build/single_file_libs/zstd-in.c) 2> "$WORK/combine.log"
if grep -qE '^(Error|Warning)|Unable to find' "$WORK/combine.log"; then
  cat "$WORK/combine.log" >&2; die "combine.py reported a problem"
fi
# The "#error Using excluded file: legacy/zstd_legacy.h" lines are meant (-x); a
# missing include is not.
if grep -q '^#error Unable to find' "$WORK/zstd.c"; then die "zstd.c has an include that combine.py could not find"; fi
CSHA="$(sha256 "$WORK/zstd.c")"
echo "sha256 of zstd.c: $CSHA"

# --- 3. write ---------------------------------------------------------------
awk -v version="$VERSION" -v released="$RELEASED" -v url="$BASE/$TARBALL" -v sha="$SHA" -v csha="$CSHA" '
  /^  Version:/ { print "  Version:  v" version " (released " released ")"; next }
  /^  Archive:/ { print "  Archive:  " url; next }
  /^            SHA-256 / { print "            SHA-256 " sha; next }
  /^  SHA-256 of zstd.c:/ { print; getline; print "    " csha; next }
  { print }
' "$NOTICE" > "$WORK/NOTICE.new"
OLD_VERSION="$(awk '/^  Version:/ {sub(/^v/, "", $2); print $2; exit}' "$NOTICE")"

cat "$WORK/zstd.c" > "$VENDOR/zstd.c"
cat "$ROOT/LICENSE" > "$VENDOR/LICENSE"
cat "$WORK/NOTICE.new" > "$NOTICE"

echo
echo "Changed: vendor/zstd/zstd.c, vendor/zstd/LICENSE, NOTICE."
if [ "$OLD_VERSION" != "$VERSION" ]; then
  echo "Still naming $OLD_VERSION (change by hand, then update the expected version in the tests):"
  (cd "$REPO" && { grep -rnF "$OLD_VERSION" --exclude-dir=vendor --exclude-dir=nimcache --exclude-dir=.git --exclude-dir=.jj . | grep -v '^./NOTICE'; } || [ $? -eq 1 ])
fi
echo
echo "Next: jj diff --stat; nimble --useSystemNim test; run advisory_check (see AGENTS.md)."
echo "Nothing was committed. Work directory kept: $WORK"
