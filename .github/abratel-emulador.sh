#!/bin/bash
# Instala o APK de teste no emulador, abre e falha se o app cair.
PKG=br.com.abratel.softphone
adb install -r abratel-softphone-teste-x86_64.apk || exit 1
adb logcat -c
adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1
sleep 30
adb exec-out screencap -p > tela1.png
adb logcat -d > logcat-full.txt
grep -n -A40 "FATAL EXCEPTION" logcat-full.txt | head -150 || true
echo "== atividade no topo"
adb shell dumpsys activity activities | grep -E "ResumedActivity" | head -3
if grep -q "FATAL EXCEPTION" logcat-full.txt; then echo "::error::o app caiu na abertura"; exit 1; fi
adb shell dumpsys activity activities | grep -E "ResumedActivity" | grep -q $PKG || { echo "::error::o app não está na tela"; exit 1; }
exit 0
