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
# Nunca deixa o link de provisionamento (uso único) aparecer em log, logcat ou dump de tela
limpa() {
  if [ -n "$PROV_URL" ]; then
    TOKEN="${PROV_URL##*/}"
    sed -i -e "s|$PROV_URL|<prov_url>|g" -e "s|$TOKEN|<token>|g" "$@" 2>/dev/null || true
  fi
}
textos_da_tela() {
  # $1 = arquivo de destino do dump
  adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 && adb pull /sdcard/ui.xml "$1" >/dev/null 2>&1 || return 0
  limpa "$1"
  grep -o 'text="[^"]\+"' "$1" | sed 's/^text=//' | sort -u | head -60
}

PROV_FALHOU=0
if [ -n "$PROV_URL" ]; then
  echo "== provisionamento pelo link (linphone-config:)"
  set +x
  adb logcat -c
  adb shell am start -W -a android.intent.action.VIEW -d "linphone-config:$PROV_URL" -p $PKG >/dev/null 2>&1 \
    || echo "::warning::am start retornou erro"
  REG=""
  for i in $(seq 1 45); do
    sleep 2
    adb logcat -d -s AbratelSoftphone:I > logcat-abratel.txt 2>/dev/null
    if grep -q "registration state \[Ok\]" logcat-abratel.txt; then REG=ok; break; fi
  done
  echo "== estados (provisionamento e registro)"
  grep -o "provisioning state \[[A-Za-z]*\]\|registration state \[[A-Za-z]*\]" logcat-abratel.txt | uniq -c
  adb shell screencap -p /sdcard/t3.png && adb pull /sdcard/t3.png tela3-provisionado.png >/dev/null
  echo "== textos na tela depois do provisionamento"
  textos_da_tela tela3-ui.xml
  if [ "$REG" = ok ]; then
    echo "REGISTRO: OK (conta registrada)"
  else
    echo "::error::a conta não chegou ao estado de registro Ok em 90 s"
    PROV_FALHOU=1
  fi
  # Reabre: o link de uso único não pode ser buscado de novo e a conta tem que continuar lá
  adb logcat -d > logcat-provisionamento.txt
  adb logcat -c
  adb shell am force-stop $PKG
  adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  REG2=""
  for i in $(seq 1 20); do
    sleep 2
    adb logcat -d -s AbratelSoftphone:I > logcat-abratel2.txt 2>/dev/null
    if grep -q "registration state \[Ok\]" logcat-abratel2.txt; then REG2=ok; break; fi
  done
  echo "== segunda abertura (sem novo provisionamento)"
  grep -o "provisioning state \[[A-Za-z]*\]\|registration state \[[A-Za-z]*\]" logcat-abratel2.txt | uniq -c
  if grep -q "provisioning state" logcat-abratel2.txt; then
    echo "::error::o app tentou buscar o link de provisionamento de novo na segunda abertura"
    PROV_FALHOU=1
  fi
  if [ "$PROV_FALHOU" = 0 ] && [ "$REG2" != ok ]; then
    echo "::error::a conta não registrou de novo depois de reabrir o app"
    PROV_FALHOU=1
  fi
  adb shell screencap -p /sdcard/t4.png && adb pull /sdcard/t4.png tela4-reaberto.png >/dev/null
  echo "== textos na tela depois de reabrir"
  textos_da_tela tela4-ui.xml
fi

adb logcat -d > logcat-full.txt
limpa logcat*.txt tela*.xml
grep -n -A40 "FATAL EXCEPTION" logcat*.txt | head -150 || true
echo "== atividade no topo"
adb shell dumpsys activity activities | grep -E "ResumedActivity" | head -3
if grep -q "FATAL EXCEPTION" logcat*.txt; then echo "::error::o app caiu"; exit 1; fi
adb shell dumpsys activity activities | grep -E "ResumedActivity" | grep -q $PKG || { echo "::error::o app não está na tela"; exit 1; }
[ "$PROV_FALHOU" = 0 ] || exit 1
exit 0
