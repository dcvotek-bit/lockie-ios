set -x; mkdir -p o; exec > >(tee o/ci.txt) 2>&1
S=$ANDROID_HOME; export PATH=$PATH:$S/emulator:$S/platform-tools:$(ls -d $S/cmdline-tools/*/bin | tail -1)
sudo chmod 666 /dev/kvm; ls -l /dev/kvm
curl -sLo bt.jar https://github.com/google/bundletool/releases/download/1.17.2/bundletool-all-1.17.2.jar &
yes | sdkmanager "emulator" "platform-tools" "system-images;android-34;google_apis;x86_64" >/dev/null
echo no | avdmanager create avd -n t -k "system-images;android-34;google_apis;x86_64" -d pixel_6 --force
wait %1
keytool -genkeypair -keystore d.jks -alias d -storepass android -keypass android -keyalg RSA -dname CN=d -validity 100 2>/dev/null
java -jar bt.jar build-apks --bundle=a.aab --output=a.apks --mode=universal --ks=d.jks --ks-key-alias=d --ks-pass=pass:android --key-pass=pass:android
unzip -oq a.apks universal.apk
emulator -avd t -no-window -no-audio -no-boot-anim -no-snapshot -gpu swiftshader_indirect -memory 4096 -cores 4 >emu.txt 2>&1 &
adb wait-for-device; for i in $(seq 90); do [ "$(adb shell getprop sys.boot_completed | tr -d '\r')" = 1 ] && break; sleep 2; done
adb shell getprop ro.product.cpu.abilist; adb shell wm size
adb install -r -g universal.apk; adb shell dumpsys package com.lockie.oyun | grep -E "versionCode|versionName"
adb logcat -c; adb logcat -G 8M
adb shell monkey -p com.lockie.oyun -c android.intent.category.LAUNCHER 1
sh(){ adb exec-out screencap -p > o/$1.png; }
for t in 05 10 20 35 60 90; do while [ $SECONDS -lt $((${B:=$SECONDS}+10#$t)) ]; do sleep 1; done; sh a$t; done
adb shell pidof com.lockie.oyun
adb shell am force-stop com.lockie.oyun; sleep 2; adb shell monkey -p com.lockie.oyun -c android.intent.category.LAUNCHER 1; sleep 40; sh ikinci
adb shell pidof com.lockie.oyun
adb logcat -d > tam.txt; grep -E "Unity|AndroidRuntime|DEBUG|lockie|zorbiq" tam.txt | head -c 900000 > o/unity.txt
tail -c 200000 tam.txt > o/tam_son.txt; tail -20 emu.txt
