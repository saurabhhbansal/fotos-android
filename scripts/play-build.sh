#!/usr/bin/env bash
# Builds the file for Google Play (an app bundle) and looks into it. Uploads nothing.
#   scripts/play-build.sh            with the real key: mobile/android/key.jks and the variables below
#   FOTOS_UNSIGNED=yes scripts/play-build.sh   a try without the key. Google Play refuses that file.
# Before it: scripts/models.py and scripts/codegen.sh (as in .github/workflows/android.yml).
# Variables for the key: ALIAS, ANDROID_KEY_PASSWORD, ANDROID_STORE_PASSWORD.
set -euo pipefail
cd "$(dirname "$0")/.."
# SHA-256 of the certificate of every Fotos so far (the same as in android.yml)
certificate=01999c38f33c98edb06af179c7817c1550703ad4d8d070daff74205c2cac8b67
export FOTOS_STORE=play

if [ "${FOTOS_UNSIGNED:-}" != yes ] && [ ! -s mobile/android/key.jks ]; then
  echo "mobile/android/key.jks is missing. To try it without the key: FOTOS_UNSIGNED=yes" >&2
  exit 1
fi
[ -d mobile/android/app/src/main/assets/models ] || { echo "The models are missing: scripts/models.py" >&2; exit 1; }

# The file from GitHub is split by processor, and for that Flutter adds 2000 to the number. Google Play has to count on from
# there, or nobody who has that file could update from the store.
number=$(($(sed -n 's/^version: .*+//p' mobile/pubspec.yaml) + 2000))
cd mobile
flutter build appbundle --release --target-platform android-arm64 --build-number "$number" --dart-define=FOTOS_STORE=play
cd ..

bundle=mobile/build/app/outputs/bundle/release/app-release.aab
python3 scripts/play_check.py "$bundle"
if [ "${FOTOS_UNSIGNED:-}" != yes ]; then
  found=$(keytool -printcert -jarfile "$bundle" | sed -n 's/.*SHA256: //p' | head -1 | tr -d ':' | tr 'A-F' 'a-f')
  [ "$found" = "$certificate" ] || { echo "Signed with another key than every Fotos so far." >&2; exit 1; }
  echo "ok   signed with the key of every Fotos so far"
fi
echo "$bundle (version number $number)"
