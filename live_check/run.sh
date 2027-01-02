#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

# Only what main.dart needs, found by following the imports: a list by hand went stale with every new file. Fails if one
# of them needs Flutter, which is not here.
lib="$here/../mobile/lib"
queue=("$here/main.dart")
declare -A seen
while [ "${#queue[@]}" -gt 0 ]; do
  file=${queue[0]}
  queue=("${queue[@]:1}")
  [ -z "${seen[$file]:-}" ] || continue
  seen[$file]=yes
  case $file in "$lib"/*) install -D -m 644 "$file" "$work/lib/${file#"$lib"/}" ;; esac
  while read -r path; do
    case $path in
      package:immich_mobile/*) queue+=("$lib/${path#package:immich_mobile/}") ;;
      package:* | dart:*) ;;
      *) queue+=("$(dirname "$file")/$path") ;;
    esac
  done < <(sed -nE "s/^(import|export|part) '([^']+)'.*/\2/p" "$file")
done
cp "$here/main.dart" "$work/bin/"
cat > "$work/pubspec.yaml" <<'Y'
name: immich_mobile
publish_to: none
environment:
  sdk: ^3.12.0
dependencies:
  collection: any
  crypto: ^3.0.6
  ffi: any
  sqlite3: ^3.4.0
Y
cd "$work"
dart pub get >/dev/null
# `compile`: only whether it still builds, which needs no account. The Android build asks that of every change.
if [ "${1:-}" = compile ]; then
  dart analyze --no-fatal-warnings bin lib
else
  dart run bin/main.dart
fi
