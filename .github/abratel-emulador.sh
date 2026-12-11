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
  # $1 = texto exato do elemento na tela (sem nenhum com esse texto, vale a descrição do elemento: botões só com ícone)
  adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 && adb pull /sdcard/ui.xml toque-ui.xml >/dev/null 2>&1 || return 1
  XY=$(python3 -c '
import re, sys
alvo = sys.argv[1]
nos = re.findall(r"<node [^>]*>", open("toque-ui.xml", encoding="utf-8").read())
for atributo in ("text", "content-desc"):
    for no in nos:
        t = re.search(" " + atributo + r"=\"([^\"]*)\"", no)
        b = re.search(r" bounds=\"\[(\d+),(\d+)\]\[(\d+),(\d+)\]\"", no)
        if t and b and t.group(1) == alvo:
            x1, y1, x2, y2 = map(int, b.groups())
            print((x1 + x2) // 2, (y1 + y2) // 2)
            sys.exit(0)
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
  <section name="ui">
    <entry name="abratel_contacts_url" overwrite="true">http://10.0.2.2:8765/contatos-teste.json</entry>
  </section>
</config>
XML
  # Contatos da empresa: lista de mentira servida pelo próprio runner (nunca o portal de produção, nenhuma chave
  # de verdade). O ramal 1000 é o do próprio aparelho de teste: não pode aparecer na lista.
  cat > "$RUNNER_TEMP/abratel-conta/contatos-teste.json" <<'JSON'
{"versao":1,"empresa":"Empresa Teste","contatos":[
{"nome":"Teste (este aparelho)","ramal":"1000","telefone":"","whatsapp":"","email":""},
{"nome":"Ana Souza","ramal":"1001","telefone":"","whatsapp":"","email":""},
{"nome":"Bruno Lima","ramal":"1002","telefone":"","whatsapp":"","email":""},
{"nome":"Carla Dias","ramal":"1003","telefone":"","whatsapp":"","email":""},
{"nome":"Financeiro","ramal":"1004","telefone":"","whatsapp":"","email":""},
{"nome":"Recepção","ramal":"1005","telefone":"","whatsapp":"","email":""}]}
JSON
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
  # O servidor continua de pé: o app busca os contatos da empresa nele a cada abertura (é desligado mais abaixo)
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
    echo "== contatos da empresa (lista de mentira do runner) na aba Contatos"
    textos_da_tela tela7-ui.xml
    if grep -q 'text="Ana Souza"' tela7-ui.xml 2>/dev/null && grep -q 'text="Extension 1001 · Empresa Teste"' tela7-ui.xml 2>/dev/null; then
      echo "CONTATOS DA EMPRESA: aparecem na aba Contatos, marcados com o ramal e a empresa"
    else
      echo "::warning::os contatos da empresa não apareceram na aba Contatos"
    fi
    grep -q 'este aparelho' tela7-ui.xml 2>/dev/null && echo "::warning::o ramal do próprio aparelho (1000) apareceu na lista de contatos"
    # Abre um contato da empresa: não pode ter lápis de editar nem as ações Editar / Apagar
    if toca "Ana Souza"; then
      foto tela17-contato-da-empresa.png
      echo "== textos na tela do contato da empresa"
      textos_da_tela tela17-ui.xml
      grep -q 'text="Edit"\|text="Delete"\|content-desc="Edit contact"' tela17-ui.xml 2>/dev/null && echo "::warning::o contato da empresa mostra Editar / Apagar"
      adb shell input swipe 160 520 160 180 300; sleep 3
      foto tela17b-contato-da-empresa-acoes.png
      textos_da_tela tela17b-ui.xml >/dev/null
      grep -q 'text="Edit"\|text="Delete"' tela17b-ui.xml 2>/dev/null && echo "::warning::o contato da empresa mostra Editar / Apagar"
      adb shell input keyevent KEYCODE_BACK; sleep 3
    fi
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
    # Contatos da empresa, atualização: a lista do servidor mudou (saiu a Carla, entrou o Diego, o Bruno mudou de
    # nome); o app busca de novo ao abrir
    cat > "$RUNNER_TEMP/abratel-conta/contatos-teste.json" <<'JSON'
{"versao":2,"empresa":"Empresa Teste","contatos":[
{"nome":"Teste (este aparelho)","ramal":"1000","telefone":"","whatsapp":"","email":""},
{"nome":"Ana Souza","ramal":"1001","telefone":"","whatsapp":"","email":""},
{"nome":"Bruno Lima Vendas","ramal":"1002","telefone":"","whatsapp":"","email":""},
{"nome":"Financeiro","ramal":"1004","telefone":"","whatsapp":"","email":""},
{"nome":"Recepção","ramal":"1005","telefone":"","whatsapp":"","email":""},
{"nome":"Diego Alves","ramal":"1006","telefone":"","whatsapp":"","email":""}]}
JSON
    adb shell am force-stop $PKG
    adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
    sleep 15
    toca "Contacts" && foto tela18-contatos-atualizados.png
    textos_da_tela tela18-ui.xml >/dev/null
    if grep -q 'text="Diego Alves"' tela18-ui.xml 2>/dev/null && grep -q 'text="Bruno Lima Vendas"' tela18-ui.xml 2>/dev/null && ! grep -q 'text="Carla Dias"' tela18-ui.xml 2>/dev/null; then
      echo "CONTATOS DA EMPRESA: lista atualizada (ramal novo entrou, removido saiu, nome trocado)"
    else
      echo "::warning::a lista de contatos da empresa não acompanhou a mudança do servidor"
    fi
    # Servidor fora do ar: a última lista boa continua (guardada no aparelho)
    kill $SERVIDOR 2>/dev/null || true; SERVIDOR=""
    adb shell am force-stop $PKG
    adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
    sleep 15
    toca "Contacts" && foto tela19-contatos-sem-servidor.png
    textos_da_tela tela19-ui.xml >/dev/null
    if grep -q 'text="Diego Alves"' tela19-ui.xml 2>/dev/null; then
      echo "CONTATOS DA EMPRESA: sem servidor, a última lista continua na tela"
    else
      echo "::warning::sem servidor a lista de contatos da empresa sumiu"
    fi
    # Nome do contato na chamada e no Histórico: liga para o ramal 1001 (a chamada não completa, a conta é fictícia)
    toca "Dial"
    for d in 1 0 0 1; do toca "$d" >/dev/null; done
    if toca "Starts a call"; then
      sleep 2
      foto tela20-chamando-contato-da-empresa.png
      echo "== textos na tela da chamada para o ramal 1001"
      textos_da_tela tela20-ui.xml
      sleep 15
      adb shell dumpsys activity activities | grep -E "ResumedActivity" | grep -q "CallActivity" && { adb shell input keyevent KEYCODE_ENDCALL; sleep 4; }
      toca "History" && foto tela21-historico-com-nome.png
      echo "== textos no Histórico depois da chamada para o ramal 1001"
      textos_da_tela tela21-ui.xml
      if grep -q 'text="Ana Souza"' tela21-ui.xml 2>/dev/null; then
        echo "CONTATOS DA EMPRESA: o Histórico mostra o nome do contato (Ana Souza) no lugar do ramal 1001"
      else
        echo "::warning::o Histórico não mostrou o nome do contato da empresa"
      fi
      toca "Dial"
    fi
    echo "== contatos da empresa no log do app"
    adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "company contacts.*" | tail -8
  else
    echo "::warning::a tela inicial não mostrou a aba Discar (conta fictícia não aplicada?)"
  fi
  [ -n "$SERVIDOR" ] && kill $SERVIDOR 2>/dev/null || true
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
