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
for p in RECORD_AUDIO CAMERA READ_CONTACTS POST_NOTIFICATIONS READ_PHONE_STATE READ_PHONE_NUMBERS CALL_PHONE ANSWER_PHONE_CALLS BLUETOOTH_CONNECT; do
  adb shell pm grant $PKG android.permission.$p 2>/dev/null || true
done
adb shell appops set $PKG USE_FULL_SCREEN_INTENT allow 2>/dev/null || true
# Sem restrição de bateria desde já (com tudo concedido o diálogo de permissões obrigatórias não aparece)
adb shell dumpsys deviceidle whitelist +$PKG >/dev/null 2>&1 || true
adb shell am force-stop $PKG
adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1
sleep 25
foto tela2-primeira-tela.png
adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1; adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 && adb pull /sdcard/ui.xml tela2-ui.xml || true
# Nunca deixa o link de provisionamento (uso único) aparecer em log, logcat ou dump de tela
limpa() {
  if [ -n "$PROV_URL" ]; then
    TOKEN="${PROV_URL##*/}"
    sed -i -e "s|$PROV_URL|<prov_url>|g" -e "s|$TOKEN|<token>|g" "$@" 2>/dev/null || true
  fi
}
textos_da_tela() {
  # $1 = arquivo de destino do dump
  adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1; adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 && adb pull /sdcard/ui.xml "$1" >/dev/null 2>&1 || return 0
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
  adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1; adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 && adb pull /sdcard/ui.xml toque-ui.xml >/dev/null 2>&1 || return 1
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
  <section name="abratel">
    <entry name="suporte_chave" overwrite="true">0000000000000000000000000000000000000000000000000000000000000000</entry>
    <entry name="teste_reenviar_url" overwrite="true">http://10.0.2.2:8766/reenviar</entry>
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
    adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1; adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 && adb pull /sdcard/ui.xml tela13-ui.xml >/dev/null 2>&1 || true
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
    # ---------------------------------------------------------------------------------------------------------
    # Build 66: só contas da Abratel (sem "Adicionar conta manual"); as funções abaixo são usadas pelo resto do teste
    # Toca no elemento pelo id (sem o pacote). $2 (opcional) = texto de um elemento: escolhe o id na mesma altura dele
    toca_id() {
      adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1; adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 && adb pull /sdcard/ui.xml toque-ui.xml >/dev/null 2>&1 || return 1
      XY=$(python3 -c '
import re, sys
alvo = sys.argv[1]; perto = sys.argv[2] if len(sys.argv) > 2 else ""
nos = re.findall(r"<node [^>]*>", open("toque-ui.xml", encoding="utf-8").read())
def caixa(no):
    b = re.search(r" bounds=\"\[(\d+),(\d+)\]\[(\d+),(\d+)\]\"", no)
    return list(map(int, b.groups())) if b else None
y_perto = None
if perto:
    for no in nos:
        t = re.search(r" text=\"([^\"]*)\"", no)
        if t and t.group(1) == perto and caixa(no):
            c = caixa(no); y_perto = (c[1] + c[3]) // 2; break
    if y_perto is None: sys.exit(0)
achados = []
for no in nos:
    i = re.search(r" resource-id=\"[^\"]*:id/([^\"]*)\"", no)
    c = caixa(no)
    if i and c and i.group(1) == alvo and c[3] > c[1] and c[2] > c[0]:
        achados.append(((c[0] + c[2]) // 2, (c[1] + c[3]) // 2, (c[2] - c[0]) * (c[3] - c[1])))
if achados:
    # Mesmo id em mais de um elemento (ex.: drawer_menu é o botão e também a tela inteira): vale o menor
    achados.sort(key=lambda p: p[2])
    if y_perto is not None: achados.sort(key=lambda p: abs(p[1] - y_perto))
    print(achados[0][0], achados[0][1])
' "$@")
      rm -f toque-ui.xml
      [ -n "$XY" ] || { echo "::warning::elemento de id [$1] não encontrado na tela"; return 1; }
      adb shell input tap $XY
      sleep 3
    }
    fecha_teclado() {
      if adb shell dumpsys input_method 2>/dev/null | grep -q "mInputShown=true"; then adb shell input keyevent KEYCODE_BACK; sleep 2; fi
    }
    # Preenche um campo do formulário: rola a tela para cima até achar o campo, toca, digita e fecha o teclado
    campo() {
      local i
      for i in 1 2 3; do
        toca_id "$1" 2>/dev/null >/dev/null && break
        adb shell input swipe 160 420 160 250 300; sleep 2
        [ "$i" = 3 ] && { echo "::warning::campo [$1] não encontrado"; return 1; }
      done
      adb shell input text "$2"; sleep 1
      fecha_teclado
    }
    abre_menu_lateral() { toca_id drawer_menu; }
    no_app() { adb shell dumpsys activity activities | grep -E "ResumedActivity" | grep -q "$1"; }

    abre_menu_lateral && foto tela22-menu-lateral.png
    echo "== textos no menu lateral (só a conta da Abratel)"
    textos_da_tela tela22-ui.xml
    grep -q 'text="Add manual account"' tela22-ui.xml 2>/dev/null && echo "::warning::o menu lateral ainda oferece Add manual account" || echo "CONTAS: sem Add manual account (só a ativação da Abratel)"
    adb shell input keyevent KEYCODE_BACK; sleep 2

    # ---------------------------------------------------------------------------------------------------------
    # Build 63: busca de contatos no Discar (T9 e letras), menu lateral (Reconectar ramal, Suporte, Gravações),
    # formulário de suporte (NUNCA enviado: iria ao portal de produção), configurações de chamada, Histórico com
    # cores, menu dos Contatos (exportar/importar .vcf), aviso de contatos da empresa indisponíveis e o diálogo de
    # permissões obrigatórias. Só fotos e avisos; o que reprova é o app cair.
    echo "== build 63"
    reabre() { adb shell am force-stop $PKG; adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1; sleep 12; }
    reabre
    toca "Dial"
    for d in 2 6 2; do toca "$d" >/dev/null; done
    foto tela40-discar-t9.png
    echo "== Discar: 262 (T9 de Ana)"
    textos_da_tela tela40-ui.xml
    grep -q 'Ana Souza' tela40-ui.xml 2>/dev/null && echo "DISCAR: T9 262 encontrou Ana Souza" || echo "::warning::o T9 do Discar não encontrou Ana Souza"
    reabre
    toca "Dial"
    for d in 1 0 0 2; do toca "$d" >/dev/null; done
    foto tela41-discar-ramal.png
    textos_da_tela tela41-ui.xml >/dev/null
    grep -q 'Bruno Lima' tela41-ui.xml 2>/dev/null && echo "DISCAR: o ramal 1002 mostra o nome do contato" || echo "::warning::o Discar não mostrou o contato do ramal 1002"
    if toca "Type letters (search contacts)"; then
      # Sem tecla Voltar aqui: o teclado do sistema fica aberto nas fotos e volta ao numérico pelo próprio botão
      adb shell input text "diego"; sleep 3
      foto tela42-discar-letras.png
      textos_da_tela tela42-ui.xml >/dev/null
      grep -q 'Diego Alves' tela42-ui.xml 2>/dev/null && echo "DISCAR: letras (diego) encontraram Diego Alves" || echo "::warning::a busca por letras não encontrou Diego Alves"
      adb shell input text "zzz"; sleep 3
      foto tela43-discar-nenhum.png
      textos_da_tela tela43-ui.xml >/dev/null
      grep -q 'No contact found' tela43-ui.xml 2>/dev/null && echo "DISCAR: sem resultado mostra 'No contact found'" || echo "::warning::sem resultado o Discar não avisou"
      toca "Back to the keypad" || true
      no_app "MainActivity" && echo "DISCAR: voltou ao teclado numérico sem sair do app" || echo "::warning::o app saiu da tela no modo letras"
    fi
    # Mais duas chamadas (não completam) para o Histórico ter linhas alternadas
    for ramal in 1004 1005; do
      reabre
      toca "Dial"
      for d in $(echo $ramal | grep -o .); do toca "$d" >/dev/null; done
      if toca "Starts a call"; then
        sleep 12
        adb shell dumpsys activity activities | grep -E "ResumedActivity" | grep -q "CallActivity" && { adb shell input keyevent KEYCODE_ENDCALL; sleep 4; }
      fi
    done
    no_app "MainActivity" || reabre
    toca "History" && foto tela44-historico-cores.png
    textos_da_tela tela44-ui.xml >/dev/null
    # Build 70: sugestões do Discar (histórico primeiro, agenda depois, sem repetir número)
    . .github/abratel-emulador-70.sh
    sugestoes70_agenda
    toca "Dial"
    # Menu lateral: Reconectar ramal no alto, Gravações e Suporte (sem Ajuda)
    abre_menu_lateral && foto tela45-menu-lateral-63.png
    echo "== menu lateral (build 63)"
    textos_da_tela tela45-ui.xml
    grep -q 'text="Help"' tela45-ui.xml 2>/dev/null && echo "::warning::o menu lateral ainda tem Help"
    grep -q 'text="Reconnect extension"' tela45-ui.xml 2>/dev/null && grep -q 'text="Support"' tela45-ui.xml 2>/dev/null && grep -q 'text="About"' tela45-ui.xml 2>/dev/null \
      && echo "MENU: Reconnect extension, Support e About presentes" || echo "::warning::faltou item no menu lateral"
    if toca "Reconnect extension"; then
      sleep 1; foto tela46-reconectar.png
      textos_da_tela tela46-ui.xml >/dev/null
    fi
    sleep 4
    abre_menu_lateral
    if toca "Support"; then
      sleep 3; fecha_teclado
      foto tela47-suporte.png
      echo "== formulário de suporte (não é enviado)"
      textos_da_tela tela47-ui.xml
      adb shell input swipe 160 520 160 200 300; sleep 2
      foto tela47b-suporte-fim.png
      textos_da_tela tela47b-ui.xml >/dev/null
      grep -q 'Problema no aplicativo' tela47-ui.xml 2>/dev/null && echo "SUPORTE: formulário com o assunto preenchido" || echo "::warning::o formulário de suporte não apareceu como esperado"
      toca "Cancel" || adb shell input keyevent KEYCODE_BACK
      sleep 2
    fi
    # Configurações > Chamadas (gravação automática com a pasta, som das teclas, chamada em espera)
    abre_menu_lateral
    if toca "Settings"; then
      sleep 2
      foto tela48-configuracoes.png
      textos_da_tela tela48-ui.xml >/dev/null
      adb shell input swipe 160 520 160 150 300; sleep 2
      foto tela48b-configuracoes-chamadas.png
      echo "== configurações de chamada"
      textos_da_tela tela48b-ui.xml
      adb shell input swipe 160 520 160 150 300; sleep 2
      foto tela48c-configuracoes-chamadas-fim.png
      textos_da_tela tela48c-ui.xml >/dev/null
      grep -h -q 'Record all calls automatically' tela48*-ui.xml 2>/dev/null && echo "CONFIGURAÇÕES: Record all calls automatically" || echo "::warning::opção de gravação automática não encontrada"
      grep -h -q 'Key sound' tela48*-ui.xml 2>/dev/null && grep -h -q 'Accept call waiting' tela48*-ui.xml 2>/dev/null && echo "CONFIGURAÇÕES: Key sound e Accept call waiting" || echo "::warning::opções novas de chamada não encontradas"
      adb shell input keyevent KEYCODE_BACK; sleep 2
    fi
    # Contatos: menu (exportar / importar .vcf)
    no_app "MainActivity" || reabre
    toca "Contacts"
    if toca "More options"; then
      foto tela49-contatos-menu.png
      textos_da_tela tela49-ui.xml >/dev/null
      grep -q 'Export contacts (.vcf)' tela49-ui.xml 2>/dev/null && echo "CONTATOS: menu com Export / Import contacts (.vcf)" || echo "::warning::o menu dos Contatos não tem exportar/importar"
      adb shell input keyevent KEYCODE_BACK; sleep 2
    fi
    # Contatos da empresa: o servidor responde 404 (chave não aceita) -> aviso com o botão da nova ativação
    mv "$RUNNER_TEMP/abratel-conta/contatos-teste.json" "$RUNNER_TEMP/abratel-conta/contatos-teste.json.off"
    python3 -m http.server 8765 --bind 0.0.0.0 --directory "$RUNNER_TEMP/abratel-conta" >/dev/null 2>&1 &
    SERVIDOR404=$!
    sleep 2
    reabre
    toca "Contacts"; sleep 6
    foto tela50-contatos-empresa-404.png
    textos_da_tela tela50-ui.xml >/dev/null
    grep -q 'Company contacts unavailable' tela50-ui.xml 2>/dev/null && echo "CONTATOS DA EMPRESA: 404 (chave recusada) mostra o aviso com Generate new activation" || echo "::warning::o aviso de contatos da empresa não apareceu no 404"
    kill $SERVIDOR404 2>/dev/null || true
    toca "Dial"
    # Permissões obrigatórias: sem o microfone o diálogo aparece listando o que falta
    adb shell pm revoke $PKG android.permission.RECORD_AUDIO 2>/dev/null || true
    sleep 2
    reabre
    foto tela51-permissoes.png
    echo "== diálogo de permissões (sem microfone)"
    textos_da_tela tela51-ui.xml
    grep -q 'Permissions required' tela51-ui.xml 2>/dev/null && echo "PERMISSÕES: diálogo apareceu sem o microfone" || echo "::warning::o diálogo de permissões não apareceu"
    toca "Not now" || true
    adb shell pm grant $PKG android.permission.RECORD_AUDIO 2>/dev/null || true
    sleep 2
    reabre
    textos_da_tela tela52-ui.xml >/dev/null
    grep -q 'Permissions required' tela52-ui.xml 2>/dev/null && echo "::warning::o diálogo de permissões continuou com tudo concedido" || echo "PERMISSÕES: com tudo concedido o diálogo não aparece"

    # ---------------------------------------------------------------------------------------------------------
    # Build 64: gravações (WAV toca; arquivo inválido mostra erro em vez de 59:59), sem conversas, "Receber nova
    # configuração por e-mail" (portal de MENTIRA do runner: o de verdade manda e-mail de verdade) e o diálogo
    # "Set up the extension again" com os três botões tocados (o build 62 caía aqui num Xiaomi).
    echo "== build 64"
    cat > "$RUNNER_TEMP/reenviar-mock.py" <<'PY'
import http.server, json
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0); corpo = json.loads(self.rfile.read(n) or b"{}")
        ok = len(str(corpo.get("chave", ""))) == 64 and corpo.get("plataforma") == "android" and "email" not in corpo
        r = json.dumps({"ok": True, "email": "u***@empresa-teste.com.br"} if ok else {"ok": False, "erro": "pedido inesperado"}).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(r))); self.end_headers(); self.wfile.write(r)
        print("reenviar:", "ok" if ok else "pedido inesperado", sorted(corpo.keys()), flush=True)
    def log_message(self, *a): pass
http.server.HTTPServer(("0.0.0.0", 8766), H).serve_forever()
PY
    python3 "$RUNNER_TEMP/reenviar-mock.py" > reenviar-mock.log 2>&1 &
    MOCK=$!
    sleep 2
    # Gravações: uma WAV de 2 s (formato novo) e um .mkv inválido (como os do build 63, motor sem MKV)
    python3 - "$RUNNER_TEMP/rec.wav" <<'PY'
import math, struct, sys, wave
w = wave.open(sys.argv[1], "wb"); w.setnchannels(1); w.setsampwidth(2); w.setframerate(8000)
w.writeframes(b"".join(struct.pack("<h", int(8000 * math.sin(2 * math.pi * 440 * i / 8000))) for i in range(16000))); w.close()
PY
    head -c 4096 /dev/urandom > "$RUNNER_TEMP/rec.mkv"
    PASTA=/sdcard/Android/data/$PKG/files/Recordings
    adb shell mkdir -p $PASTA
    adb push "$RUNNER_TEMP/rec.wav" "$PASTA/call_recording_10332_on_$(( $(date +%s) * 1000 )).wav" >/dev/null 2>&1 || echo "::warning::não deu para pôr a gravação WAV de teste"
    adb push "$RUNNER_TEMP/rec.mkv" "$PASTA/call_recording_10331_on_$(( $(date +%s) * 1000 - 86400000 )).mkv" >/dev/null 2>&1 || echo "::warning::não deu para pôr a gravação MKV de teste"
    reabre
    if toca "Recordings"; then
      sleep 3
      foto tela53-gravacoes.png
      echo "== lista de gravações"
      textos_da_tela tela53-ui.xml
      grep -q '59:59' tela53-ui.xml 2>/dev/null && echo "::warning::gravação com duração 59:59 na lista"
      grep -q 'text="00:0[12]"' tela53-ui.xml 2>/dev/null && echo "GRAVAÇÕES: a WAV mostra a duração (2 s)" || echo "::warning::a gravação WAV não mostrou a duração"
      grep -q 'text="--:--"' tela53-ui.xml 2>/dev/null && echo "GRAVAÇÕES: o arquivo inválido mostra --:--" || echo "::warning::o arquivo inválido não mostrou --:--"
      if toca "10331"; then
        sleep 2
        foto tela54-gravacao-invalida.png
        textos_da_tela tela54-ui.xml >/dev/null
        grep -q 'cannot be played' tela54-ui.xml 2>/dev/null && echo "GRAVAÇÕES: arquivo inválido avisa que não pode ser reproduzido" || echo "::warning::o player não avisou do arquivo inválido"
      fi
      if toca "10332"; then
        sleep 1
        foto tela55-gravacao-wav.png
        textos_da_tela tela55-ui.xml >/dev/null
        grep -q 'cannot be played' tela55-ui.xml 2>/dev/null && echo "::warning::a WAV de teste não tocou" || echo "GRAVAÇÕES: a WAV abriu no player sem erro"
        sleep 3
      fi
      toca "Dial" || true
    fi
    # Sem conversas: nenhuma aba nem tela de mensagens
    reabre
    textos_da_tela tela56-ui.xml >/dev/null
    grep -q 'text="Conversations"\|text="Meetings"' tela56-ui.xml 2>/dev/null && echo "::warning::aba Conversations/Meetings na tela" || echo "CONVERSAS: nenhuma aba de conversas/reuniões"
    adb logcat -c
    adb shell am start -W -a android.intent.action.SEND -t text/plain --es android.intent.extra.TEXT teste -p $PKG >/dev/null 2>&1
    sleep 3
    adb shell dumpsys activity activities | grep -E "ResumedActivity" | head -1
    # Suporte: "Receive new setup by e-mail" (portal de mentira)
    abre_menu_lateral
    if toca "Support"; then
      sleep 2; fecha_teclado
      if toca "Receive new setup by e-mail"; then
        sleep 4
        foto tela57-suporte-reenviar.png
        textos_da_tela tela57-ui.xml >/dev/null
        grep -q 'u\*\*\*@empresa-teste.com.br' tela57-ui.xml 2>/dev/null && echo "REENVIAR: Suporte mostra o e-mail mascarado da resposta" || echo "::warning::o Suporte não mostrou a resposta do reenviar"
        toca "Close" || adb shell input keyevent KEYCODE_BACK
      fi
      toca "Cancel" || true
      sleep 2
    fi
    # Detalhes da conta da Abratel: Reconectar e Receber nova configuração
    abre_menu_lateral
    if toca_id menu "Teste"; then
      adb shell input swipe 160 520 160 120 300; sleep 3
      foto tela58-conta-opcoes.png
      textos_da_tela tela58-ui.xml >/dev/null
      grep -q 'Receive new setup by e-mail' tela58-ui.xml 2>/dev/null && grep -q 'Reconnect extension' tela58-ui.xml 2>/dev/null \
        && echo "CONTA: opções Reconnect extension e Receive new setup by e-mail" || echo "::warning::faltou opção nos detalhes da conta"
      adb shell input keyevent KEYCODE_BACK; sleep 2
    fi
    # ---------------------------------------------------------------------------------------------------------
    # Build 66 (em português): Sobre (só a parte da Abratel, "Abratel Phone 66"), aba Gravações com o player
    # (velocidades), validação do Suporte (NUNCA enviado: nome/e-mail inválidos de propósito) e renomear / excluir
    # (cancelado) a conta tocando nela no menu lateral. Só fotos e avisos; o que reprova é o app cair.
    echo "== build 66"
    if adb shell cmd locale set-app-locales $PKG --locales pt-BR >/dev/null 2>&1; then
      reabre
      abre_menu_lateral && foto tela70-menu-lateral-66.png
      echo "== menu lateral (build 66)"
      textos_da_tela tela70-ui.xml
      grep -q 'text="Sobre"' tela70-ui.xml 2>/dev/null && grep -q 'text="Suporte"' tela70-ui.xml 2>/dev/null \
        && echo "MENU 66: Sobre e Suporte presentes" || echo "::warning::faltou Sobre / Suporte no menu lateral"
      grep -q 'Adicionar conta manual' tela70-ui.xml 2>/dev/null && echo "::warning::o menu lateral ainda oferece Adicionar conta manual"
      if toca "Sobre"; then
        sleep 1
        foto tela71-sobre.png
        echo "== Sobre"
        textos_da_tela tela71-ui.xml
        VB=$(sed -n 's/^val abratelBuild = \([0-9]*\).*/\1/p' app/build.gradle.kts 2>/dev/null); VB=${VB:-67}
        if grep -q "text=\"Abratel Phone $VB\"" tela71-ui.xml 2>/dev/null; then echo "SOBRE: mostra Abratel Phone $VB"; else echo "::error::o Sobre não mostra Abratel Phone $VB"; SOBRE_FALHOU=1; fi
        if grep -q -i 'Baseado\|Linphone\|licen\|código-fonte\|codigo-fonte' tela71-ui.xml 2>/dev/null; then echo "::error::o Sobre fala de Linphone / licença / código-fonte"; SOBRE_FALHOU=1; else echo "SOBRE: sem Baseado no Linphone, licença ou código-fonte"; fi
        grep -q 'Compilado em ' tela71-ui.xml 2>/dev/null && grep -q 'text="commit ' tela71-ui.xml 2>/dev/null && echo "SOBRE: data do build e commit" || echo "::warning::o Sobre não mostra a data do build e o commit"
        toca "Fechar" || adb shell input keyevent KEYCODE_BACK
        sleep 2
      fi
      no_app "MainActivity" || reabre
      # Gravações: nomes novos (dd-mm-aaaa_HHhMM_destino.wav), duas no mesmo minuto para o mesmo número (contato da
      # empresa Ana Souza, ramal 1001), uma de 20 s para ver a velocidade 2,5x; as antigas continuam na lista
      python3 - "$RUNNER_TEMP/rec20.wav" <<'PY'
import math, struct, sys, wave
w = wave.open(sys.argv[1], "wb"); w.setnchannels(1); w.setsampwidth(2); w.setframerate(8000)
w.writeframes(b"".join(struct.pack("<h", int(6000 * math.sin(2 * math.pi * 330 * i / 8000))) for i in range(160000))); w.close()
PY
      adb push "$RUNNER_TEMP/rec20.wav" "$PASTA/21-12-2026_10h05_1001.wav" >/dev/null 2>&1 || echo "::warning::não deu para pôr a gravação de 20 s"
      adb push "$RUNNER_TEMP/rec.wav" "$PASTA/21-12-2026_10h04_1001.wav" >/dev/null 2>&1 || true
      adb push "$RUNNER_TEMP/rec.wav" "$PASTA/20-12-2026_18h40_32999990000.wav" >/dev/null 2>&1 || true
      reabre
      if toca "Gravações"; then
        sleep 3
        foto tela72-gravacoes-aba.png
        echo "== aba Gravações (build 66)"
        textos_da_tela tela72-ui.xml
        # (a lista de contatos da empresa já foi apagada pelo teste do 404: aqui aparece só o número)
        grep -q 'text="1001"\|Ana Souza · 1001' tela72-ui.xml 2>/dev/null && echo "GRAVAÇÕES 66: nome novo lido (destino 1001)" || echo "::warning::a gravação de nome novo não mostrou o destino"
        grep -q 'text="21/12/2026 10:05"' tela72-ui.xml 2>/dev/null && echo "GRAVAÇÕES 66: data e hora tiradas do nome do arquivo" || echo "::warning::a data/hora da gravação nova não apareceu"
        grep -q 'text="10332"' tela72-ui.xml 2>/dev/null && echo "GRAVAÇÕES 66: gravações antigas continuam na lista" || echo "::warning::as gravações antigas sumiram da lista"
        grep -q 'text="00:20"' tela72-ui.xml 2>/dev/null && echo "GRAVAÇÕES 66: duração 00:20" || echo "::warning::a gravação de 20 s não mostrou 00:20"
        if toca "Ana Souza · 1001" 2>/dev/null || toca "1001"; then
          sleep 1
          foto tela73-player-tocando.png
          textos_da_tela tela73-ui.xml >/dev/null
          grep -q 'content-desc="Pausar"' tela73-ui.xml 2>/dev/null && echo "GRAVAÇÕES 66: tocando (botão Pausar)" || echo "::warning::o player não começou a tocar"
          grep -q 'text="1,5x"' tela73-ui.xml 2>/dev/null && grep -q 'text="2,5x"' tela73-ui.xml 2>/dev/null && echo "GRAVAÇÕES 66: velocidades 1x / 1,5x / 2x / 2,5x" || echo "::warning::faltam as velocidades no player"
          toca "2,5x"
          sleep 3
          foto tela74-player-2-5x.png
          textos_da_tela tela74-ui.xml >/dev/null
          T=$(grep -o 'text="[0-9:]* / 00:20"' tela74-ui.xml 2>/dev/null | head -1)
          echo "GRAVAÇÕES 66: tempo depois de ~6 s (3 s em 1x + 3 s em 2,5x): $T"
          S=$(echo "$T" | sed -n 's/text="\([0-9]*\):\([0-9]*\) .*/\1 \2/p'); set -- $S
          if [ -n "$2" ] && [ $(( 10#$1 * 60 + 10#$2 )) -ge 8 ]; then echo "GRAVAÇÕES 66: a velocidade 2,5x adiantou o tempo"; else echo "::warning::a velocidade 2,5x não pareceu adiantar o tempo ($T)"; fi
          toca "Pausar" || true
          sleep 1
          foto tela75-player-pausado.png
        fi
        toca "Discar" || true
      else
        echo "::warning::aba Gravações não encontrada"
      fi
      # Suporte: nome e e-mail obrigatórios (o formulário NUNCA é enviado: o e-mail fica inválido)
      abre_menu_lateral
      if toca "Suporte"; then
        sleep 3; fecha_teclado
        campo abratel_support_message "Testeautomaticodoformulario"
        toca "Enviar" || true
        sleep 1; fecha_teclado
        foto tela76-suporte-validacao.png
        echo "== Suporte sem nome e e-mail"
        textos_da_tela tela76-ui.xml
        adb shell input swipe 160 430 160 250 300; sleep 1
        foto tela76b-suporte-validacao-email.png
        textos_da_tela tela76b-ui.xml >/dev/null
        grep -q -h 'Informe seu nome' tela76-ui.xml tela76b-ui.xml 2>/dev/null && grep -q -h 'Informe um e-mail válido' tela76-ui.xml tela76b-ui.xml 2>/dev/null \
          && echo "SUPORTE 66: sem nome e e-mail não envia (pede os dois)" || echo "::warning::o Suporte não pediu nome e e-mail"
        campo abratel_support_name "Fulano"
        campo abratel_support_email "fulano@invalido"
        toca "Enviar" || true
        sleep 1; fecha_teclado
        foto tela77-suporte-email-invalido.png
        textos_da_tela tela77-ui.xml >/dev/null
        grep -q 'Informe um e-mail válido' tela77-ui.xml 2>/dev/null && ! grep -q 'Informe seu nome' tela77-ui.xml 2>/dev/null \
          && echo "SUPORTE 66: e-mail inválido continua barrado" || echo "::warning::a validação do e-mail não se comportou como esperado"
        grep -q 'Chamado nº' tela77-ui.xml 2>/dev/null && echo "::error::o formulário de teste foi enviado"
        toca "Cancelar" || adb shell input keyevent KEYCODE_BACK
        sleep 2
      fi
      # Conta: tocar nela abre Nome da conta (renomear) e Excluir conta (com confirmação, cancelada aqui)
      no_app "MainActivity" || reabre
      abre_menu_lateral
      if toca "Teste"; then
        sleep 1
        foto tela78-conta-renomear.png
        echo "== diálogo da conta"
        textos_da_tela tela78-ui.xml
        if toca_id abratel_account_rename_input; then
          adb shell input keyevent KEYCODE_MOVE_END
          for i in 1 2 3 4 5 6 7 8; do adb shell input keyevent KEYCODE_DEL; done
          adb shell input text "Recepcao"; sleep 1
          fecha_teclado
          toca "Salvar" || true
          sleep 3
        fi
        # O menu lateral continua aberto atrás do diálogo
        textos_da_tela tela79-ui.xml >/dev/null
        grep -q 'text="Reconectar ramal"' tela79-ui.xml 2>/dev/null || abre_menu_lateral
        foto tela79-conta-renomeada.png
        textos_da_tela tela79-ui.xml >/dev/null
        grep -q 'text="Recepcao"' tela79-ui.xml 2>/dev/null && echo "CONTA 66: renomeada para Recepcao no menu lateral" || echo "::warning::a conta não aparece com o nome novo"
        if toca "Recepcao" && toca "Excluir conta"; then
          foto tela80-excluir-conta.png
          textos_da_tela tela80-ui.xml >/dev/null
          grep -q 'Excluir a conta' tela80-ui.xml 2>/dev/null && echo "CONTA 66: excluir pede confirmação" || echo "::warning::excluir a conta não pediu confirmação"
          toca "Cancelar" || adb shell input keyevent KEYCODE_BACK
          sleep 2
        fi
        no_app "MainActivity" || adb shell input keyevent KEYCODE_BACK
        abre_menu_lateral && { textos_da_tela tela81-ui.xml >/dev/null; grep -q 'text="Recepcao"' tela81-ui.xml 2>/dev/null && echo "CONTA 66: cancelar a exclusão mantém a conta" || echo "::warning::a conta sumiu depois de cancelar a exclusão"; }
        adb shell input keyevent KEYCODE_BACK; sleep 2
      fi
      adb shell cmd locale set-app-locales $PKG --locales en-US >/dev/null 2>&1
      sleep 2
      reabre
    fi
    # "Set up the extension again": a conta da Abratel passa a registrar num registrar de teste que recusa (o app
    # não tem a senha) -> o diálogo aparece; os três botões são tocados, o app não pode cair
    python3 .github/abratel-sip-teste.py 5063 1000 "SenhaQueOAppNaoTem63" sip-teste-recusa.log >/dev/null 2>&1 &
    SIP_RECUSA=$!
    cat > "$RUNNER_TEMP/abratel-conta/conta-recusa.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<config xmlns="http://www.linphone.org/xsds/lpconfig.xsd">
  <section name="proxy_0">
    <entry name="reg_proxy" overwrite="true">&lt;sip:10.0.2.2:5063;transport=udp&gt;</entry>
    <entry name="reg_sendregister" overwrite="true">1</entry>
  </section>
</config>
XML
    mv "$RUNNER_TEMP/abratel-conta/contatos-teste.json.off" "$RUNNER_TEMP/abratel-conta/contatos-teste.json" 2>/dev/null || true
    python3 -m http.server 8765 --bind 0.0.0.0 --directory "$RUNNER_TEMP/abratel-conta" >/dev/null 2>&1 &
    SERVIDOR=$!
    sleep 2
    adb shell am start -W -a android.intent.action.VIEW -d "linphone-config:http://10.0.2.2:8765/conta-recusa.xml" -p $PKG >/dev/null 2>&1 || true
    dialogo_recusa() {
      local i
      for i in $(seq 1 12); do
        sleep 3
        textos_da_tela "$1" >/dev/null
        grep -q 'Set up the extension again' "$1" 2>/dev/null && return 0
      done
      return 1
    }
    for botao in "Receive new setup by e-mail" "Generate new activation" "Open the portal"; do
      if dialogo_recusa tela59-ui.xml; then
        foto tela59-configure-de-novo.png
        echo "== diálogo Set up the extension again"; grep -o 'text="[^"]*"' tela59-ui.xml | sort -u | head -12
        toca "$botao" || echo "::warning::botão [$botao] não encontrado"
        sleep 5
        case "$botao" in
          "Receive new setup by e-mail")
            foto tela60-reenviar-resultado.png
            textos_da_tela tela60-ui.xml >/dev/null
            grep -q 'u\*\*\*@empresa-teste.com.br' tela60-ui.xml 2>/dev/null && echo "CONFIGURE DE NOVO: e-mail pedido, resposta mostrada" || echo "::warning::a resposta do reenviar não apareceu"
            toca "Close" || true ;;
          *)
            foto "tela61-depois-de-$(echo "$botao" | tr ' A-Z' '-a-z').png"
            echo "CONFIGURE DE NOVO: [$botao] tocado, na tela: $(adb shell dumpsys activity activities | grep -E 'ResumedActivity' | head -1 | grep -o '[a-z.]*/[A-Za-z.]*')" ;;
        esac
        reabre
      else
        echo "::warning::o diálogo Set up the extension again não apareceu (botão [$botao] não testado)"
        break
      fi
    done
    echo "== registrar que recusa (o que o app mandou)"; head -5 sip-teste-recusa.log 2>/dev/null
    echo "== portal de mentira (reenviar)"; cat reenviar-mock.log
    kill $SIP_RECUSA $MOCK $SERVIDOR 2>/dev/null || true; SERVIDOR=""
    reabre
    # Build 68: ativação com senha antiga guardada, tela de espera, indicador de estado, botão Conferência (e o tom
    # repassado na conferência), Suporte com log opcional, gravação automática desligada
    adb logcat -d > logcat-antes-do-68.txt
    . .github/abratel-emulador-68.sh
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
  adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1; adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 && adb pull /sdcard/ui.xml tela15-ui.xml >/dev/null 2>&1 || true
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

# ---------------------------------------------------------------------------------------------------------
# Build 69: atualização 68 -> 69 com "Record all calls" LIGADO pelo usuário no 68: o 69 não pode desligar de novo
# (o desligamento automático é uma vez só). E a mesma chamada gravada nos dois (codec assimétrico: o app manda Opus,
# o servidor de teste manda PCMU com um tom de 400 Hz): ANTES (68, SDK abratel3) x DEPOIS (este build).
# Usa o APK de teste do 68 (artefato do run do 68), se o workflow o trouxe. Servidor SIP + portal de mentira do runner.
APK68=apk68/abratel-softphone-teste-x86_64.apk
if [ -f "$APK68" ] && type toca_id >/dev/null 2>&1 && type puxa_wav69 >/dev/null 2>&1; then
  echo "== build 69: atualização 68 -> 69 (gravação automática escolhida pelo usuário) e gravação antes x depois"
  adb logcat -d > logcat-antes-da-atualizacao.txt; adb logcat -c
  python3 .github/abratel-sip-fake.py 5070 8770 sip-teste-69-atualizacao.log 10.0.2.2 > /dev/null 2>&1 &
  FAKE69=$!
  sleep 2
  TU=$(printf 'd%.0s' $(seq 1 64))
  curl -s -m 10 "http://127.0.0.1:8770/senha?v=SenhaAtualizacao69" >/dev/null
  curl -s -m 10 "http://127.0.0.1:8770/token?t=$TU&senha=SenhaAtualizacao69&nome=928" >/dev/null
  chamada_gravada69() {
    # $1 = arquivo de destino. Liga para 4910 com a gravação automática ligada, 14 s, o servidor desliga; traz o WAV
    adb logcat -d >> logcat-69-atualizacao.txt 2>/dev/null; adb logcat -c
    no_app "MainActivity" || reabre
    toca "Dial" >/dev/null 2>&1 || true
    for d in 4 9 1 0; do toca "$d" >/dev/null; done
    toca "Starts a call" >/dev/null || return 1
    local i ok=""
    for i in $(seq 1 25); do adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -q "call state \[StreamsRunning\]" && { ok=1; break; }; sleep 1; done
    [ -n "$ok" ] || return 1
    sleep 14
    curl -s -m 10 "http://127.0.0.1:8770/desligar" >/dev/null
    sleep 5
    adb shell input keyevent KEYCODE_WAKEUP; sleep 1
    local nome; nome=$(adb shell ls -t /sdcard/Android/data/$PKG/files/Recordings 2>/dev/null | tr -d '\r' | grep "_4910" | head -1)
    echo "   gravação mais nova no aparelho: [$nome]"
    [ -n "$nome" ] || return 1
    puxa_wav69 "/sdcard/Android/data/$PKG/files/Recordings/$nome" "$1"
  }
  adb uninstall $PKG >/dev/null 2>&1
  adb install "$APK68" >/dev/null 2>&1 || echo "::warning::o APK do 68 não instalou"
  for p in RECORD_AUDIO CAMERA READ_CONTACTS POST_NOTIFICATIONS READ_PHONE_STATE READ_PHONE_NUMBERS CALL_PHONE ANSWER_PHONE_CALLS BLUETOOTH_CONNECT; do
    adb shell pm grant $PKG android.permission.$p 2>/dev/null || true
  done
  adb shell appops set $PKG USE_FULL_SCREEN_INTENT allow 2>/dev/null || true
  adb shell dumpsys deviceidle whitelist +$PKG >/dev/null 2>&1 || true
  adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  sleep 20
  adb shell am start -W -a android.intent.action.VIEW -d "linphone-config:http://10.0.2.2:8770/app/sp/$TU" -p $PKG >/dev/null 2>&1 || true
  for i in $(seq 1 30); do sleep 2; adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -q "ms registered" && break; done
  adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "activation +.*" | tail -3 | sed 's/^/   /'
  sleep 4
  reabre
  V68=$(adb shell dumpsys package $PKG | grep -o "versionName=[0-9]*" | head -1)
  LIGOU=""
  if abre_menu_lateral && toca "Settings"; then
    sleep 2
    for i in 1 2 3; do
      adb shell input swipe 160 520 160 250 300; sleep 2
      if toca "Record all calls automatically" 2>/dev/null; then LIGOU=sim; break; fi
    done
    foto tela120-68-gravacao-ligada.png
    adb shell input keyevent KEYCODE_BACK; sleep 2
  fi
  adb logcat -c
  reabre
  R68=$(adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "auto record \[[a-z]*\]" | tail -1)
  echo "no 68 ($V68), depois de o usuário ligar a opção (tocou: ${LIGOU:-não}) e reabrir: $R68"
  AN68=""
  if chamada_gravada69 gravacao68-antes.wav; then
    AN68=$(python3 .github/abratel-wav-analisa.py gravacao68-antes.wav)
    echo "GRAVAÇÃO ANTES (build 68, SDK sdk-5.5.48-abratel3): $AN68  [mandado pelo outro lado: tom de 400 Hz contínuo]"
  else
    echo "::warning::não deu para gravar a chamada no 68 (sem o número 'antes')"
  fi
  adb logcat -d >> logcat-69-atualizacao.txt 2>/dev/null; adb logcat -c
  adb install -r abratel-softphone-teste-x86_64.apk >/dev/null 2>&1 || echo "::warning::o APK do 69 não instalou por cima do 68"
  adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  sleep 15
  V69=$(adb shell dumpsys package $PKG | grep -o "versionName=[0-9]*" | head -1)
  R69=$(adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "auto record \[[a-z]*\]" | tail -1)
  echo "depois de atualizar para o 69 ($V69): $R69"
  foto tela121-69-depois-de-atualizar.png
  case "$R68" in
    *true*)
      case "$R69" in
        *true*) echo "ATUALIZAÇÃO 69: a gravação automática ligada pelo usuário no 68 CONTINUOU ligada no 69 (não é desligada de novo)";;
        *) echo "::error::build 69: a atualização 68 -> 69 desligou a gravação automática que o usuário tinha ligado ($R69)"; FALHOU_69=1;;
      esac ;;
    *) echo "::warning::não deu para ligar a gravação automática no 68 pela tela (atualização 68 -> 69 não conferida)";;
  esac
  if chamada_gravada69 gravacao69-depois.wav; then
    AN69=$(python3 .github/abratel-wav-analisa.py gravacao69-depois.wav)
    echo "GRAVAÇÃO DEPOIS (build 69, SDK ${ABRATEL_SDK_TAG:-?}): $AN69"
    HZD=$(echo "$AN69" | sed -n 's/.* hz=\([0-9]*\).*/\1/p'); SOMD=$(echo "$AN69" | sed -n 's/.* som=\([0-9]*\).*/\1/p')
    # Registro do motor (SDK) desta chamada, para ver quando o gravador foi configurado (vai no artefato)
    adb exec-out "su 0 sh -c 'cat /data/data/$PKG/files/*.log 2>/dev/null | tail -c 6000000'" 2>/dev/null \
      | grep -a "Abratel:\|MSAudioMixer\|Too much data\|payload type\|Payload type\|configuring .*-->\|ecorder\|ecording\|audio_stream" | tail -400 > sdk-log-69-gravacao.txt 2>/dev/null || true
    echo "== motor: gravador da chamada ($(wc -l < sdk-log-69-gravacao.txt 2>/dev/null) linhas no artefato sdk-log-69-gravacao.txt)"
    grep -a "Abratel: call recorder\|Abratel: decoder replaced\|Too much data" sdk-log-69-gravacao.txt 2>/dev/null | tail -8 | cut -c1-220 | sed 's/^/   /'
    INI=$(python3 - gravacao69-depois.wav <<'PY'
import struct, sys, wave
w = wave.open(sys.argv[1]); r = w.getframerate(); d = w.readframes(w.getnframes()); a = struct.unpack("<%dh" % (len(d) // 2), d)
q = r // 10; ruim = 0
for i in range(0, len(a) - q, q):
    seg = a[i:i + q]
    ativos = sum(1 for k in range(0, q, r // 400) if max(abs(x) for x in seg[k:k + r // 400]) > 800)
    if ativos >= 38:
        break
    ruim += 1
print("%.1f" % (ruim / 10.0))
PY
)
    echo "GRAVAÇÃO 69 (gravação automática): trecho inicial sem som contínuo do outro lado: ${INI:-?} s"
    if [ -n "$HZD" ] && [ "$HZD" -ge 380 ] && [ "$HZD" -le 420 ] && [ "${SOMD:-0}" -ge 80 ]; then
      echo "GRAVAÇÃO 69 (gravação automática, depois da atualização): o outro lado gravado em ${HZD} Hz, som em ${SOMD}% do tempo"
    elif [ -n "$HZD" ] && [ "$HZD" -ge 380 ] && [ "$HZD" -le 420 ] && [ "${SOMD:-0}" -ge 55 ]; then
      echo "GRAVAÇÃO 69 (gravação automática): velocidade certa (${HZD} Hz), som em ${SOMD}% do tempo"
      echo "::warning::gravação automática: os primeiros ${INI:-?} s da chamada ficam com o outro lado picotado na gravação (depois disso, certo); com a gravação ligada à mão no meio da chamada não acontece. EM ABERTO."
    else
      case "${ABRATEL_SDK_TAG:-}" in
        *abratel2|*abratel3) echo "::warning::gravação com o SDK antigo neste build: ${HZD:-?} Hz, som em ${SOMD:-?}%";;
        *) echo "::error::build 69: gravação automática com codec assimétrico: ${HZD:-?} Hz (esperado ~400), som em ${SOMD:-?}% do tempo"; FALHOU_69=1;;
      esac
    fi
    echo "GRAVAÇÃO antes x depois:  68 -> [$AN68]   69 -> [$AN69]"
  else
    echo "::warning::não deu para gravar a chamada no 69 depois da atualização"
  fi
  # Build 70: com a gravação automática ligada, a conferência é gravada sozinha
  case "$R69" in
    *true*) conf_auto70 ;;
    *) echo "::warning::gravação automática não ficou ligada: gravação automática da conferência não testada" ;;
  esac
  grep -h "INVITE\|ATENDIDA\|RESUMO\|REGISTER de" sip-teste-69-atualizacao.log 2>/dev/null | tail -8
  kill $FAKE69 2>/dev/null || true
  reabre
else
  echo "::warning::APK de teste do 68 não disponível: atualização 68 -> 69 não testada"
fi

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
[ "${SENHA_NO_LOG:-0}" = 0 ] || exit 1
[ "${FALHOU_68:-0}" = 0 ] || exit 1
[ "${FALHOU_69:-0}" = 0 ] || exit 1
[ "${FALHOU_70:-0}" = 0 ] && echo "BUILD 70: todas as checagens obrigatórias passaram" || { echo "::error::build 70: houve checagem obrigatória reprovada"; exit 1; }
[ "${SOBRE_FALHOU:-0}" = 0 ] || exit 1
exit 0
