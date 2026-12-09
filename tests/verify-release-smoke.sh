#!/usr/bin/env bash
# Verify downloaded release-smoke archives: usage verify-release-smoke.sh <dir> <asset-prefix> <off|required>
# The directory must hold only the six native <prefix>-<target> archives and their .sha256 files.
set -euo pipefail
dir="${1:?directory}" prefix="${2:?asset prefix}" mode="${3:?off or required}"
[[ "$mode" == off || "$mode" == required ]] || exit 1
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d ' ' -f 1; }
fail() { echo "::error::$*" >&2; exit 1; }

targets="x86_64-unknown-linux-gnu aarch64-unknown-linux-gnu x86_64-apple-darwin aarch64-apple-darwin x86_64-pc-windows-msvc aarch64-pc-windows-msvc"
for target in $targets; do
  case "$target" in
    *windows*) archive="$prefix-$target.zip" binary=release-smoke.exe;;
    *) archive="$prefix-$target.tar.gz" binary=release-smoke;;
  esac
  path="$dir/$archive"
  [[ -f "$path" && -f "$path.sha256" ]] || fail "Missing $archive or its checksum"
  # Checksum: valid for the final archive, exact "<hash>  <name>\n" and LF-only.
  [[ "$(printf '%s  %s\n' "$(sha256 "$path")" "$archive")" == "$(cat "$path.sha256")" ]] || fail "Invalid checksum for $archive"
  [[ "$(wc -l < "$path.sha256" | tr -d ' ')" == 1 && "$(wc -c < "$path.sha256" | tr -d ' ')" == "$((${#archive} + 67))" ]] || fail "Checksum for $archive is not a single LF-terminated line"
  if grep -q $'\r' "$path.sha256"; then fail "Checksum for $archive contains CR"; fi

  case "$archive" in
    *.zip) names="$(unzip -Z1 "$path")"; extract() { unzip -p "$path" "$1"; };;
    *) names="$(tar -tzf "$path" | sed 's|^\./||')"; extract() { tar -xOzf "$path" "./$1"; };;
  esac
  expected="LICENSE README.md $binary"
  [[ "$mode" == off ]] || expected="$expected THIRD_PARTY_NOTICES.md"
  [[ "$(printf '%s\n' "$names" | grep -v '^$' | sort | tr '\n' ' ')" == "$(printf '%s\n' $expected | sort | tr '\n' ' ')" ]] || fail "Unexpected inventory in $archive: $names"
  # Extra files are copied verbatim; a Windows checkout may have converted them to CRLF, so compare modulo CR.
  [[ "$(extract README.md | tr -d '\r')" == "$(cat "$(dirname "$0")/fixtures/release-smoke/README.md")" ]] || fail "README.md changed in $archive"
  [[ "$(extract LICENSE | tr -d '\r')" == "$(cat "$(dirname "$0")/fixtures/release-smoke/LICENSE")" ]] || fail "LICENSE changed in $archive"
  [[ "$mode" == required ]] || continue

  notice="$(extract THIRD_PARTY_NOTICES.md)"
  [[ "$(head -n 1 <<<"$notice")" == '# Third-party notices for release-smoke' ]] || fail "Notice heading in $archive"
  for expected in '`smoke-dual 1.2.3`' '`smoke-mpl 0.4.1`' '`smoke-mit 2.0.0`' '## License: Apache-2.0' '## License: MIT' \
    '## License: MPL-2.0' 'Version 2.0, January 2004' 'Mozilla Public License Version 2.0' 'Permission is hereby granted, free of charge' \
    'Release smoke NOTICE: attribution text for smoke-dual.' '[MPL Source Code Form](<https://example.test/smoke-mpl/v0.4.1>)' \
    "for \`$target\`"; do
    grep -qF -- "$expected" <<<"$notice" || fail "Notice in $archive lacks: $expected"
  done
  if grep -q $'\r' <<<"$notice"; then fail "Notice in $archive contains CR"; fi
done
[[ "$(find "$dir" -type f | wc -l | tr -d ' ')" == 12 ]] || fail "Unexpected files in $dir"
echo "Verified $prefix ($mode)"
