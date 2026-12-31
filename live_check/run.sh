#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/lib/drime/smart" "$work/lib/drime/agents" "$work/bin"
cp "$here"/../mobile/lib/drime/drime_{api,details,library,media_details,oauth,place_names,devices,records,server,server_agents,server_categories,server_devices,server_duplicates,server_edits,server_featured,server_library,server_memories,server_shared,server_smart,server_talk,sharing}.dart "$here"/../mobile/lib/drime/{album_talk,album_talk_rules,catalog_rules,category_rules,device_list,edit_recipe,featured_rules,gallery_hearts,memory_rules,shared_albums,shared_hidden,shared_notes,synced_album,trip_rules}.dart "$work/lib/drime/"
cp "$here"/../mobile/lib/drime/smart/*.dart "$work/lib/drime/smart/"
cp "$here"/../mobile/lib/drime/agents/*.dart "$work/lib/drime/agents/"
rm "$work/lib/drime/smart/smart_phone.dart" # needs a phone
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
dart run bin/main.dart
