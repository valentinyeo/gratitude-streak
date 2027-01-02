# Plays one round of the built app on the Android emulator or the iPhone simulator and keeps a picture of every step:
# start, say how he feels, one statement, close the app hard, and everything is still there.
# It taps by position. The usual test tools wait for a screen that stands still, and his world never does.
set -eu
mkdir -p shots
app=net.yeoux.gratitudestreak
if [ "$1" = android ]; then
  adb() { timeout -k 5 90 "$ANDROID_HOME/platform-tools/adb" "$@"; }
  # Android counts in pixels, this script in points
  size=$(adb shell wm size | grep -oE '[0-9]+x[0-9]+' | tail -1)
  dense=$(adb shell wm density | grep -oE '[0-9]+' | tail -1)
  wide=$((${size%x*} * 160 / dense)) high=$((${size#*x} * 160 / dense)) foot=24
  adb install -r android/app/build/outputs/apk/release/app-release.apk
  begin() { adb shell am start -W -n $app/.MainActivity; }
  stop() { adb shell am force-stop $app; }
  # A note that the phone's own home screen is slow would catch the taps. It goes when the home screen starts over
  clear() { if adb shell dumpsys window | grep -q 'Application Not Responding: com.google'; then echo 'closed a note of the home screen'; adb shell am force-stop com.google.android.apps.nexuslauncher; sleep 3; fi; }
  tap() { clear; adb shell input tap $(($1 * dense / 160)) $(($2 * dense / 160)); }
  # Word by word: this slow machine drops the end of a whole sentence
  say() { for word in $1; do adb shell input text "$word"; sleep 2; adb shell input keyevent 62; sleep 1; done; }
  enter() { adb shell input keyevent 66; }
  look() { adb exec-out screencap -p > "shots/$1.png"; }
  alive() { adb shell pidof $app > /dev/null; }
  # The keyboard only comes up when every tap before landed where it should
  typing() { adb shell dumpsys input_method | grep -q "mInputShown=true" || { echo "no keyboard, so the taps went wrong"; exit 1; }; }
  trap 'adb logcat -d | grep -iE "capacitor|chromium|AndroidRuntime" | tail -300 > shots/log.txt || true' EXIT
else
  id=$(xcrun simctl list devices available | grep -E 'iPhone [0-9]+ \(' | tail -1 | grep -oE '[0-9A-F-]{36}')
  defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool false
  xcrun simctl boot "$id"
  xcrun simctl bootstatus "$id" -b | tail -1
  xcrun simctl install "$id" build/Build/Products/Release-iphonesimulator/App.app
  wide=402 high=874 foot=34
  begin() { xcrun simctl launch "$id" $app; }
  stop() { xcrun simctl terminate "$id" $app; }
  tap() { idb ui tap "$1" "$2" --udid "$id"; }
  say() { idb ui text "$1" --udid "$id"; }
  enter() { idb ui key 40 --udid "$id"; }
  look() { xcrun simctl io "$id" screenshot "shots/$1.png" > /dev/null 2>&1; }
  alive() { xcrun simctl spawn "$id" launchctl list | grep -q $app; }
  typing() { :; }
fi
# The simulator has no graphics card here, so some taps take minutes
step() { sleep "$2"; look "$1"; alive || { echo "the app is gone at $1"; exit 1; }; echo "$1"; }

begin; step 1-home 40
# Twice, because a slow machine can lose the first tap. The second one lands on his world, where it does nothing
tap 100 280; sleep 12; tap 100 280; step 2-feeling 12
# The first arrow only shows where he is, the next ones move
keys=$((high - foot - 33))
tap 51 $keys; sleep 3; tap 51 $keys; sleep 3; tap 51 $keys; step 3-picked 8
tap $((wide * 7 / 10)) $keys; step 4-climb 12
tap 120 $((high - foot - 22)); step 5-keyboard 8; typing
say "warm tea in the morning"; step 6-typed 6
enter; step 7-leapt 8
stop; sleep 2
begin; step 8-again 20
