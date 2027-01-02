#!/usr/bin/env bash
# start.sh <apk>: does the very file that people get install, start and lead to Drime's sign-in? Nobody signs in.
# (The arm64 file runs on this x86_64 emulator through Android's own translation, slowly.)
set -euo pipefail
apk=$(realpath "$1")
cd "$(dirname "$0")"
sdk=${ANDROID_HOME:?}
app=dev.saurabhbansal.fotos
image="system-images;android-35;google_apis;x86_64"
export PATH="$sdk/platform-tools:$sdk/emulator:$sdk/cmdline-tools/latest/bin:$PATH"
export ANDROID_AVD_HOME="$HOME/.android/avd"
rm -rf out && mkdir -p out "$ANDROID_AVD_HOME"
yes 2>/dev/null | sdkmanager --install platform-tools emulator "$image" >/dev/null || true
echo no | avdmanager create avd --force -n start -k "$image" -d pixel_7 >/dev/null
Xvfb :99 -screen 0 1280x800x24 +extension GLX >/dev/null 2>&1 &
export DISPLAY=:99 LIBGL_ALWAYS_SOFTWARE=1
emulator -avd start -no-window -no-audio -no-boot-anim -no-snapshot -gpu host -memory 4096 -cores 4 >out/emulator.log 2>&1 &
trap 'adb emu kill >/dev/null 2>&1 || true; kill $(jobs -p) 2>/dev/null || true' EXIT
timeout 300 adb wait-for-device
timeout 300 bash -c 'until [ "$(adb shell getprop sys.boot_completed | tr -d "\r")" = 1 ]; do sleep 2; done'
sleep 20
echo "processors: $(adb shell getprop ro.product.cpu.abilist)"

failed=0
check() { if [ "$2" = 0 ]; then echo "CHECK $1: ok"; else echo "CHECK $1: FAILED"; failed=1; fi; }
screen() { adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; adb shell cat /sdcard/ui.xml 2>/dev/null || true; }
shows() { for _ in $(seq "$2"); do screen | grep -q "$1" && return 0; sleep 3; done; return 1; }
# a tap on what carries this text, by where it lies on the screen
tap() {
  read -r left top right bottom <<<"$(screen | grep -o "[^<]*$1[^>]*" | head -1 | grep -o 'bounds="[^"]*"' | grep -o '[0-9]*' | tr '\n' ' ')"
  adb shell input tap $(((left + right) / 2)) $(((top + bottom) / 2))
}

result=0; adb install "$apk" || result=$?
check "the file installs" "$result"
adb logcat -c; adb logcat -v time >out/logcat.txt &
adb shell monkey -p "$app" -c android.intent.category.LAUNCHER 1 >/dev/null
result=0; shows "Welcome to Fotos" 60 || result=$?
check "it starts" "$result"
adb exec-out screencap -p >out/start.png
tap "Continue"
result=0; shows "Tap to connect" 20 || result=$?
check "the clouds are listed" "$result"
adb exec-out screencap -p >out/clouds.png
tap "Tap to connect"
result=0; shows "Sign in with Drime" 20 || result=$?
check "Drime can be connected" "$result"
adb exec-out screencap -p >out/connect.png
tap "Sign in with Drime"
sleep 20
adb exec-out screencap -p >out/sign-in.png
result=0; adb shell dumpsys activity activities | grep -m1 -i "topResumedActivity" | grep -qv "$app" || result=$?
check "signing in opens the browser" "$result"
result=0; ! grep -q "FATAL EXCEPTION\|Fatal signal" out/logcat.txt || result=$?
check "no crash" "$result"
exit "$failed"
