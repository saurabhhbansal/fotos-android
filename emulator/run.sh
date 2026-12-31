#!/usr/bin/env bash
# run.sh <apk> [versions | folder of free photos]: starts the emulator, the small Drime and drive.py. ANDROID=30 takes
# Android 11. See README.md.
set -euo pipefail
apk=$(realpath "$1")
what=
photos=
if [ "${2:-}" = versions ]; then what=versions; elif [ -n "${2:-}" ]; then photos=$(realpath "$2"); fi
export ANDROID=${ANDROID:-35}
cd "$(dirname "$0")"
sdk=${ANDROID_HOME:?}
image="system-images;android-$ANDROID;google_apis;x86_64"
export PATH="$sdk/platform-tools:$sdk/emulator:$sdk/cmdline-tools/latest/bin:$PATH"
# the tools don't agree on where a device lies unless told
export ANDROID_AVD_HOME="$HOME/.android/avd"
rm -rf out && mkdir -p out "$ANDROID_AVD_HOME"

rm -rf pictures
python3 pictures.py pictures ${photos:+"$photos"}
if [ -n "$photos" ]; then
  export FOTOS_STEPS=store PHOTOS_PER_DAY=7
fi
yes 2>/dev/null | sdkmanager --install platform-tools emulator "$image" >/dev/null || true
echo no | avdmanager create avd --force -n fotos -k "$image" -d pixel_7 >/dev/null
# enough room to bring photos back: the app leaves 10 GB free
sed -i "/^disk.dataPartition.size/d" "$ANDROID_AVD_HOME/fotos.avd/config.ini"
echo "disk.dataPartition.size=24G" >>"$ANDROID_AVD_HOME/fotos.avd/config.ini"
stop() {
  adb emu kill >/dev/null 2>&1 || true
  local running
  running=$(jobs -p | grep -vx "${screen:-none}" || true)
  [ -z "$running" ] || kill $running 2>/dev/null || true
  pkill -f serve_fake_drime 2>/dev/null || true
  [ -z "$running" ] || wait $running 2>/dev/null || true
}
trap 'stop; kill ${screen:-} 2>/dev/null || true' EXIT

# a screen for Mesa
if [ -z "${DISPLAY:-}" ]; then
  Xvfb :99 -screen 0 1280x800x24 +extension GLX >/dev/null 2>&1 &
  screen=$!
  export DISPLAY=:99
fi
export LIBGL_ALWAYS_SOFTWARE=1

# start <what draws>
start() {
  rm -rf out && mkdir -p out
  emulator -avd fotos -no-window -no-audio -no-boot-anim -no-snapshot -wipe-data -gpu "$1" -memory 4096 -cores 4 \
    >out/emulator.log 2>&1 &

  # (not "dart run": that first builds the app's native code for this computer, which takes minutes)
  (cd ../mobile && exec dart --packages=.dart_tool/package_config.json test/drime/serve_fake_drime.dart \
    ../emulator/pictures/drime 18080 18081) >out/drime.log 2>&1 &
  timeout 300 adb wait-for-device || { cat out/emulator.log; exit 1; }
  timeout 300 bash -c 'until [ "$(adb shell getprop sys.boot_completed | tr -d "\r")" = 1 ]; do sleep 2; done'
  timeout 120 bash -c 'until grep -q ready out/drime.log; do sleep 1; done' || { echo "The small Drime does not start:"; cat out/drime.log; exit 1; }
  echo "booted"

  adb reverse tcp:18080 tcp:18080
  adb reverse tcp:18081 tcp:18081
  # Google Play takes no picture that is more than twice as high as wide
  [ -z "$photos" ] || adb shell wm size 1080x1920
  adb shell settings put global window_animation_scale 0
  adb shell settings put global transition_animation_scale 0
  adb shell settings put secure immersive_mode_confirmations confirmed
  # the storage starts a while after the phone, and is swapped once while it does
  timeout 180 bash -c 'until adb shell "mkdir -p /sdcard/DCIM/Camera && touch /sdcard/ready" >/dev/null 2>&1; do sleep 2; done'
  sleep 15
  for try in 1 2 3 4 5; do
    if adb shell mkdir -p /sdcard/DCIM/Camera && adb push pictures/phone/. /sdcard/DCIM/Camera/ >/dev/null; then break; fi
    [ "$try" != 5 ] && adb wait-for-device && sleep 10
  done
  adb shell content call --uri content://media --method scan_volume --arg external_primary >/dev/null
  adb install -g "$apk" >/dev/null
  # now and then it stays on its mobile network, where the backup rightly waits
  for try in $(seq 30); do
    adb shell dumpsys connectivity 2>/dev/null | grep "NetworkAgentInfo" | grep "WIFI" >/dev/null && break
    [ "$try" = 30 ] && echo "No Wi-Fi: nothing will be backed up"
    adb shell svc wifi enable || true
    adb shell cmd wifi connect-network AndroidWifi open >/dev/null 2>&1 || true
    sleep 3
  done
  # the photos are asked for in the app (each version knows only some of these)
  for right in READ_EXTERNAL_STORAGE WRITE_EXTERNAL_STORAGE READ_MEDIA_IMAGES READ_MEDIA_VIDEO READ_MEDIA_VISUAL_USER_SELECTED ACCESS_MEDIA_LOCATION; do
    adb shell pm revoke dev.saurabhbansal.fotos "android.permission.$right" >/dev/null 2>&1 || true
  done
  adb shell appops set dev.saurabhbansal.fotos MANAGE_MEDIA allow || [ "$ANDROID" -lt 31 ] # (Android 11 has no such right)
  adb logcat -c
  adb logcat -v time >out/logcat.txt &
}

# now and then the emulator itself falls over: then once more from the start, drawn by something else
# (SwiftShader, the usual choice, dies of the switch on the backup page. Mesa draws in software too.)
for gpu in host lavapipe host; do
  start "$gpu"
  result=0
  python3 drive.py $what || result=$?
  [ "$result" = 3 ] || exit "$result"
  echo "The emulator ($gpu) fell over. Once more."
  stop
done
exit 3
