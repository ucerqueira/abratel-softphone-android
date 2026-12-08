#!/bin/bash
# Instala o APK de teste no emulador, abre e falha se o app cair.
PKG=br.com.abratel.softphone
adb install -r abratel-softphone-teste-x86_64.apk || exit 1
adb logcat -c
adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1
sleep 30
adb shell screencap -p /sdcard/t1.png && adb pull /sdcard/t1.png tela1.png
# Concede as permissões e reabre para ver a tela de primeira execução (QR code) sem a tela de permissões
for p in RECORD_AUDIO CAMERA READ_CONTACTS POST_NOTIFICATIONS READ_PHONE_STATE READ_PHONE_NUMBERS BLUETOOTH_CONNECT; do
  adb shell pm grant $PKG android.permission.$p 2>/dev/null || true
done
adb shell appops set $PKG USE_FULL_SCREEN_INTENT allow 2>/dev/null || true
adb shell am force-stop $PKG
adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1
sleep 25
adb shell screencap -p /sdcard/t2.png && adb pull /sdcard/t2.png tela2.png
adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 && adb pull /sdcard/ui.xml tela2-ui.xml || true
adb logcat -d > logcat-full.txt
grep -n -A40 "FATAL EXCEPTION" logcat-full.txt | head -150 || true
echo "== atividade no topo"
adb shell dumpsys activity activities | grep -E "ResumedActivity" | head -3
if grep -q "FATAL EXCEPTION" logcat-full.txt; then echo "::error::o app caiu na abertura"; exit 1; fi
adb shell dumpsys activity activities | grep -E "ResumedActivity" | grep -q $PKG || { echo "::error::o app não está na tela"; exit 1; }
exit 0
