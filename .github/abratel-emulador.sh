#!/bin/bash
# Instala o APK de teste no emulador, abre e falha se o app cair.
PKG=br.com.abratel.softphone
# Foto da tela em PNG (vai no artefato "emulador"). Nunca reprova o teste: tenta o screencap direto
# (exec-out), depois o screencap em arquivo + pull e por fim o console do emulador; descarta arquivo que não seja PNG.
foto() {
  local destino="$1" tmp="$RUNNER_TEMP/abratel-foto"
  # Se nenhum jeito funcionou em duas fotos seguidas, não gasta mais tempo do teste tentando
  [ "${FOTO_FALHAS:-0}" -ge 2 ] && return 0
  rm -f "$destino"
  timeout 15 adb exec-out screencap -p > "$destino" 2>/dev/null || true
  if ! png_ok "$destino"; then
    rm -f "$destino"
    timeout 15 adb shell screencap -p /sdcard/t.png >/dev/null 2>&1 && timeout 15 adb pull /sdcard/t.png "$destino" >/dev/null 2>&1 || true
  fi
  if ! png_ok "$destino"; then
    rm -rf "$tmp"; mkdir -p "$tmp"
    timeout 15 adb emu screenrecord screenshot "$tmp" >/dev/null 2>&1 || true
    sleep 2
    local f; f=$(ls "$tmp"/*.png 2>/dev/null | head -1)
    rm -f "$destino"
    [ -n "$f" ] && cp "$f" "$destino"
  fi
  if png_ok "$destino"; then echo "foto: $destino"; FOTO_FALHAS=0; else rm -f "$destino"; FOTO_FALHAS=$(( ${FOTO_FALHAS:-0} + 1 )); echo "::warning::sem foto da tela ($destino)"; fi
  return 0
}
png_ok() {
  [ -s "$1" ] && [ "$(head -c 4 "$1" | od -An -tx1 | tr -d ' \n')" = "89504e47" ]
}
adb install -r abratel-softphone-teste-x86_64.apk || exit 1
adb logcat -c
adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1
sleep 30
foto tela1.png
# Concede as permissões e reabre para ver a tela de primeira execução (QR code) sem a tela de permissões
for p in RECORD_AUDIO CAMERA READ_CONTACTS POST_NOTIFICATIONS READ_PHONE_STATE READ_PHONE_NUMBERS BLUETOOTH_CONNECT; do
  adb shell pm grant $PKG android.permission.$p 2>/dev/null || true
done
adb shell appops set $PKG USE_FULL_SCREEN_INTENT allow 2>/dev/null || true
adb shell am force-stop $PKG
adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1
sleep 25
foto tela2-primeira-tela.png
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
  foto tela3-provisionado.png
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
  foto tela4-reaberto.png
  echo "== textos na tela depois de reabrir"
  textos_da_tela tela4-ui.xml
fi

# Sem link de provisionamento: conta fictícia (sem registro, servida pelo próprio runner) só para sair do
# assistente e ver a tela inicial do app (aba Discar), trocar de aba e digitar. Nada aqui reprova o teste,
# a não ser o app cair (verificado abaixo, no logcat completo).
toca() {
  # $1 = texto exato do elemento na tela
  adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 && adb pull /sdcard/ui.xml toque-ui.xml >/dev/null 2>&1 || return 1
  XY=$(python3 -c '
import re, sys
alvo = sys.argv[1]
for no in re.findall(r"<node [^>]*>", open("toque-ui.xml", encoding="utf-8").read()):
    t = re.search(r" text=\"([^\"]*)\"", no)
    b = re.search(r" bounds=\"\[(\d+),(\d+)\]\[(\d+),(\d+)\]\"", no)
    if t and b and t.group(1) == alvo:
        x1, y1, x2, y2 = map(int, b.groups())
        print((x1 + x2) // 2, (y1 + y2) // 2)
        break
' "$1")
  rm -f toque-ui.xml
  [ -n "$XY" ] || { echo "::warning::elemento [$1] não encontrado na tela"; return 1; }
  adb shell input tap $XY
  sleep 3
}
if [ -z "$PROV_URL" ]; then
  echo "== conta fictícia para ver a tela inicial (aba Discar)"
  adb logcat -d > logcat-antes-da-conta.txt
  mkdir -p "$RUNNER_TEMP/abratel-conta"
  cat > "$RUNNER_TEMP/abratel-conta/conta.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<config xmlns="http://www.linphone.org/xsds/lpconfig.xsd">
  <section name="proxy_0">
    <entry name="reg_proxy" overwrite="true">&lt;sip:teste.invalid;transport=udp&gt;</entry>
    <entry name="reg_identity" overwrite="true">"Teste" &lt;sip:1000@teste.invalid&gt;</entry>
    <entry name="reg_sendregister" overwrite="true">0</entry>
  </section>
  <section name="app">
    <entry name="keep_service_alive" overwrite="true">1</entry>
  </section>
</config>
XML
  python3 -m http.server 8765 --bind 0.0.0.0 --directory "$RUNNER_TEMP/abratel-conta" >/dev/null 2>&1 &
  SERVIDOR=$!
  sleep 2
  # Sem o pedido de dispensa da economia de bateria por cima da tela
  adb shell dumpsys deviceidle whitelist +$PKG >/dev/null 2>&1 || true
  adb shell am start -W -a android.intent.action.VIEW -d "linphone-config:http://10.0.2.2:8765/conta.xml" -p $PKG >/dev/null 2>&1 \
    || echo "::warning::am start retornou erro"
  for i in $(seq 1 20); do
    sleep 2
    adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -q "provisioning state" && break
  done
  adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "provisioning state \[[A-Za-z]*\]" | uniq -c
  kill $SERVIDOR 2>/dev/null || true
  sleep 3
  adb shell am force-stop $PKG
  adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  sleep 20
  foto tela5-inicial.png
  echo "== textos na tela inicial (abertura a frio)"
  textos_da_tela tela5-ui.xml
  if grep -q 'text="Dial"' tela5-ui.xml 2>/dev/null && grep -q 'text="#"' tela5-ui.xml 2>/dev/null; then
    echo "TELA INICIAL: aba Discar com o teclado"
    # Troca de aba e volta
    toca "History" && foto tela6-chamadas.png
    toca "Contacts" && foto tela7-contatos.png
    toca "Dial"
    # Digita no teclado da tela
    for d in 3 2 3 7 "*" "#" 0; do toca "$d" >/dev/null; done
    foto tela8-discar-digitado.png
    echo "== textos na aba Discar depois de digitar 3237*#0"
    textos_da_tela tela8-ui.xml
    # Tema escuro e aparelho deitado
    adb shell cmd uimode night yes >/dev/null 2>&1; sleep 6
    foto tela9-discar-escuro.png
    adb shell settings put system accelerometer_rotation 0
    adb shell settings put system user_rotation 1; sleep 6
    foto tela10-discar-deitado-escuro.png
    adb shell cmd uimode night no >/dev/null 2>&1; sleep 6
    foto tela11-discar-deitado.png
    toca "History" && foto tela12-chamadas-deitado.png
    toca "Dial"
    adb shell settings put system user_rotation 0; sleep 6
    # Sair e abrir de novo estando em outra aba: tem que abrir na aba Discar
    toca "Contacts"
    adb shell am force-stop $PKG
    adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
    sleep 15
    foto tela13-reaberto.png
    adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 && adb pull /sdcard/ui.xml tela13-ui.xml >/dev/null 2>&1 || true
    if grep -q 'text="#"' tela13-ui.xml 2>/dev/null; then
      echo "REABERTURA: abriu na aba Discar (estava em Contatos)"
    else
      echo "::warning::depois de reabrir o app não está na aba Discar"
    fi
  else
    echo "::warning::a tela inicial não mostrou a aba Discar (conta fictícia não aplicada?)"
  fi
fi

# Notificação do serviço que mantém o ramal registrado (keep-alive): arrasta para o lado e vê se ela volta.
# Só informa (nunca reprova o teste).
notif_keepalive() { adb shell dumpsys notification --noredact 2>/dev/null | grep -c "NotificationRecord.*pkg=$PKG .*id=5 tag=null"; }
echo "== notificação do keep-alive: antes = $(notif_keepalive)"
adb shell dumpsys notification --noredact 2>/dev/null | grep "NotificationRecord.*pkg=$PKG " | sed 's/: Notification(.*//' | head -5
if [ "$(notif_keepalive)" -ge 1 ]; then
  adb shell cmd statusbar expand-notifications; sleep 4
  foto tela15-notificacao.png
  adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 && adb pull /sdcard/ui.xml tela15-ui.xml >/dev/null 2>&1 || true
  XY=$(python3 -c '
import re, sys
for alvo in ("Ready to receive calls", "Ativo para receber chamadas", "Abratel Phone"):
    for no in re.findall(r"<node [^>]*>", open("tela15-ui.xml", encoding="utf-8").read()):
        t = re.search(r" text=\"([^\"]*)\"", no)
        b = re.search(r" bounds=\"\[(\d+),(\d+)\]\[(\d+),(\d+)\]\"", no)
        if t and b and t.group(1) == alvo:
            x1, y1, x2, y2 = map(int, b.groups())
            print(x1 + 10, (y1 + y2) // 2)
            sys.exit(0)
' 2>/dev/null)
  if [ -n "$XY" ]; then
    set -- $XY
    adb logcat -d > logcat-antes-do-arrasto.txt; adb logcat -c
    adb shell input swipe $1 $2 $(( $1 + 1200 )) $2 250; sleep 1
    SUMIU=$(notif_keepalive); VOLTOU=""
    echo "notificação do keep-alive: logo depois de arrastar = $SUMIU"
    foto tela16a-notificacao-arrastada.png
    # O Android pode segurar por alguns segundos a volta de uma notificação de serviço em primeiro plano
    for i in $(seq 1 20); do
      sleep 2
      if [ "$(notif_keepalive)" -ge 1 ]; then VOLTOU=$(( i * 2 )); break; fi
    done
    adb logcat -d | grep -i "NotificationHistory\|NotificationService" | sed 's/^/  /' | head -10
    if [ "$SUMIU" != 0 ]; then
      echo "::warning::o arrasto não dispensou a notificação do keep-alive (teste inconclusivo)"
    elif [ -n "$VOLTOU" ]; then
      echo "KEEP-ALIVE: a notificação foi arrastada e VOLTOU (em até ${VOLTOU} s)"
    else
      echo "::warning::a notificação do keep-alive foi arrastada e NÃO voltou em 40 s"
    fi
    sleep 2
    foto tela16-notificacao-depois-de-arrastar.png
  else
    echo "::warning::notificação do keep-alive não encontrada na cortina (teste do arrasto não feito)"
  fi
  adb shell cmd statusbar collapse; sleep 2
else
  echo "::warning::sem notificação do keep-alive (serviço não está rodando no emulador?)"
fi

# Ícone do app na gaveta de aplicativos do aparelho (só foto) e volta para o app
adb shell input keyevent KEYCODE_HOME; sleep 3
adb shell input swipe 160 520 160 120 300; sleep 4
foto tela14-icone-na-gaveta.png
adb shell input keyevent KEYCODE_HOME; sleep 2
adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 10

adb logcat -d > logcat-full.txt
limpa logcat*.txt tela*.xml
echo "== codecs de áudio que o SDK oferece (G.729 só existe no SDK compilado pela Abratel)"
grep -h -o "audio codecs enabled .*" logcat*.txt | sort | uniq -c | head -5 || true
grep -q -i "audio codecs enabled .*g729" logcat*.txt || echo "::warning::G.729 não apareceu na lista de codecs do SDK"
grep -n -A40 "FATAL EXCEPTION" logcat*.txt | head -150 || true
echo "== atividade no topo"
adb shell dumpsys activity activities | grep -E "ResumedActivity" | head -3
if grep -q "FATAL EXCEPTION" logcat*.txt; then echo "::error::o app caiu"; exit 1; fi
adb shell dumpsys activity activities | grep -E "ResumedActivity" | grep -q $PKG || { echo "::error::o app não está na tela"; exit 1; }
[ "$PROV_FALHOU" = 0 ] || exit 1
exit 0
