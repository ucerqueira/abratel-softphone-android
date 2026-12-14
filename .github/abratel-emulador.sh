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
    # ---------------------------------------------------------------------------------------------------------
    # Contas manuais (build 62): conta SIP digitada à mão no menu lateral, registrada num registrar de mentira
    # do próprio runner (UDP, Digest; .github/abratel-sip-teste.py), junto com a conta "da Abratel" (a fictícia
    # do link). Só informa (avisos), não reprova o teste; o que reprova é o app cair ou a senha aparecer no log.
    echo "== contas manuais"
    SIP_SENHA="SenhaTeste62xyz"
    rm -f sip-teste.log
    python3 .github/abratel-sip-teste.py 5062 2000 "$SIP_SENHA" sip-teste.log >/dev/null 2>&1 &
    SIP_SERVIDOR=$!
    # Os contatos da empresa voltam a ter servidor (têm que continuar valendo só para a conta da Abratel)
    python3 -m http.server 8765 --bind 0.0.0.0 --directory "$RUNNER_TEMP/abratel-conta" >/dev/null 2>&1 &
    SERVIDOR=$!
    sleep 2
    # Toca no elemento pelo id (sem o pacote). $2 (opcional) = texto de um elemento: escolhe o id na mesma altura dele
    toca_id() {
      adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 && adb pull /sdcard/ui.xml toque-ui.xml >/dev/null 2>&1 || return 1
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
    if toca "Add manual account"; then
      sleep 3
      fecha_teclado
      foto tela23-conta-manual-formulario.png
      echo "== textos no formulário da conta manual"
      textos_da_tela tela23-ui.xml
      campo username 2000
      campo password "$SIP_SENHA"
      campo domain "10.0.2.2:5062"
      campo display_name "Manual"
      foto tela24-conta-manual-preenchida.png
      textos_da_tela tela24-ui.xml >/dev/null
      grep -q "$SIP_SENHA" tela24-ui.xml 2>/dev/null && echo "::warning::a senha aparece em claro na tela do formulário"
      adb shell input swipe 160 500 160 150 300; sleep 2
      foto tela24b-conta-manual-preenchida-fim.png
      for i in 1 2 3; do
        toca_id login >/dev/null 2>&1 && break
        adb shell input swipe 160 500 160 250 300; sleep 2
      done
      MANUAL_OK=""
      for i in $(seq 1 20); do
        sleep 2
        if grep -q "200 OK" sip-teste.log 2>/dev/null && no_app "MainActivity"; then MANUAL_OK=sim; break; fi
      done
      echo "== registrar de teste (o que o app mandou)"
      cat sip-teste.log 2>/dev/null | head -20
      foto tela25-depois-de-adicionar.png
      if [ "$MANUAL_OK" = sim ]; then
        echo "CONTA MANUAL: adicionada pelo formulário e REGISTRADA no registrar de teste (senha conferida por Digest)"
      else
        echo "::warning::a conta manual não registrou no registrar de teste (ou o formulário não fechou)"
        textos_da_tela tela25-ui.xml
        no_app "MainActivity" || { adb shell input keyevent KEYCODE_BACK; sleep 3; }
      fi
      grep -q "parametros de push no Contact: SIM" sip-teste.log 2>/dev/null && echo "::warning::a conta manual mandou parâmetros de push no REGISTER"
      grep -q "parametros de push no Contact: nao" sip-teste.log 2>/dev/null && echo "CONTA MANUAL: REGISTER sem parâmetros de push (SIP puro)"

      # Lista de contas: as duas; a da Abratel sem nenhum detalhe, a manual com usuário@servidor
      abre_menu_lateral && foto tela26-menu-duas-contas.png
      echo "== textos no menu lateral com as duas contas"
      textos_da_tela tela26-ui.xml
      grep -q 'text="Teste"' tela26-ui.xml 2>/dev/null && grep -q 'text="Manual"' tela26-ui.xml 2>/dev/null \
        && echo "CONTAS: as duas aparecem no menu lateral" || echo "::warning::o menu lateral não mostra as duas contas"
      grep -q 'teste\.invalid' tela26-ui.xml 2>/dev/null && echo "::warning::o servidor da conta da Abratel aparece no menu lateral"
      grep -q 'text="2000@10.0.2.2"' tela26-ui.xml 2>/dev/null || echo "::warning::a conta manual não mostra usuário@servidor no menu lateral"
      # Troca rápida: tocar na conta manual faz dela a conta das chamadas (o menu fecha sozinho)
      toca "Manual"; sleep 2
      abre_menu_lateral && foto tela27-conta-manual-padrao.png
      textos_da_tela tela27-ui.xml >/dev/null
      echo "contas marcadas como selecionadas (padrão) no menu: $(grep -o '<node [^>]*resource-id="[^"]*:id/background"[^>]*>' tela27-ui.xml 2>/dev/null | grep -c 'selected="true"')"
      # Detalhes da conta manual: endereço inteiro, configurações da conta (servidor, transporte, senha) e Sair
      if toca_id menu "Manual"; then
        foto tela28-conta-manual-detalhes.png
        echo "== textos nos detalhes da conta manual"
        textos_da_tela tela28-ui.xml
        grep -q 'sip:2000@10.0.2.2' tela28-ui.xml 2>/dev/null && echo "CONTA MANUAL: os detalhes mostram o endereço inteiro (sip:2000@10.0.2.2)" || echo "::warning::os detalhes da conta manual não mostram o endereço inteiro"
        adb shell input swipe 160 520 160 120 300; sleep 3
        foto tela28b-conta-manual-acoes.png
        textos_da_tela tela28b-ui.xml >/dev/null
        if toca "Account settings"; then
          foto tela29-conta-manual-configuracoes.png
          echo "== textos nas configurações da conta manual"
          textos_da_tela tela29-ui.xml
          adb shell input swipe 160 520 160 120 300; sleep 3
          foto tela29b-conta-manual-configuracoes-fim.png
          textos_da_tela tela29b-ui.xml >/dev/null
          # Configurações avançadas abertas: servidor (registrar), proxy de saída, trocar a senha...
          if toca "Advanced settings"; then
            adb shell input swipe 160 520 160 200 300; sleep 3
            foto tela29c-conta-manual-avancadas.png
            textos_da_tela tela29c-ui.xml
            adb shell input swipe 160 520 160 120 300; sleep 3
            foto tela29d-conta-manual-avancadas-fim.png
            textos_da_tela tela29d-ui.xml >/dev/null
          fi
          adb shell input keyevent KEYCODE_BACK; sleep 3
        else
          echo "::warning::a conta manual não oferece Configurações da conta"
        fi
        adb shell input keyevent KEYCODE_BACK; sleep 3
      fi
      # Detalhes da conta da Abratel: como sempre, sem servidor, sem usuário técnico, sem configurações
      abre_menu_lateral
      if toca_id menu "Teste"; then
        foto tela30-conta-abratel-sem-detalhes.png
        echo "== textos nos detalhes da conta da Abratel"
        textos_da_tela tela30-ui.xml
        adb shell input swipe 160 520 160 120 300; sleep 3
        foto tela30b-conta-abratel-acoes.png
        textos_da_tela tela30b-ui.xml >/dev/null
        if grep -q 'teste\.invalid\|text="Account settings"\|sip:1000' tela30-ui.xml tela30b-ui.xml 2>/dev/null; then
          echo "::warning::a conta da Abratel mostra servidor, endereço inteiro ou Configurações da conta"
        else
          echo "CONTA DA ABRATEL: detalhes continuam escondidos (sem servidor, sem endereço inteiro, sem Configurações da conta)"
        fi
        adb shell input keyevent KEYCODE_BACK; sleep 3
      fi
      # Contatos da empresa com a conta manual como padrão: continuam lá, com o servidor da conta da Abratel
      no_app "MainActivity" || { adb shell input keyevent KEYCODE_BACK; sleep 3; }
      adb shell am force-stop $PKG
      adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
      sleep 15
      toca "Contacts" && foto tela31-contatos-com-conta-manual.png
      textos_da_tela tela31-ui.xml >/dev/null
      if grep -q 'text="Diego Alves"' tela31-ui.xml 2>/dev/null && grep -q 'Empresa Teste' tela31-ui.xml 2>/dev/null; then
        echo "CONTATOS DA EMPRESA: continuam na aba Contatos com a conta manual como padrão"
      else
        echo "::warning::os contatos da empresa sumiram com a conta manual como padrão"
      fi
      toca "Dial"
      # Volta a conta da Abratel para padrão
      abre_menu_lateral && toca "Teste"; sleep 2
      abre_menu_lateral && foto tela32-conta-abratel-padrao-de-novo.png
      adb shell input keyevent KEYCODE_BACK; sleep 2
      # Em português (idioma do app só neste trecho): menu lateral e formulário
      if adb shell cmd locale set-app-locales $PKG --locales pt-BR >/dev/null 2>&1; then
        sleep 2
        adb shell am force-stop $PKG
        adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
        sleep 15
        abre_menu_lateral && foto tela33-menu-lateral-pt.png
        echo "== textos no menu lateral em português"
        textos_da_tela tela33-ui.xml
        if toca_id abratel_add_manual_account; then
          sleep 2; fecha_teclado
          foto tela34-conta-manual-formulario-pt.png
          echo "== textos no formulário em português"
          textos_da_tela tela34-ui.xml
          no_app "AssistantActivity" && { adb shell input keyevent KEYCODE_BACK; sleep 3; }
        fi
        adb shell cmd locale set-app-locales $PKG --locales en-US >/dev/null 2>&1
        sleep 2
        adb shell am force-stop $PKG
        adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
        sleep 15
      fi
      # Remover a conta manual (Sair, com confirmação): sobra só a da Abratel
      abre_menu_lateral
      if toca_id menu "Manual"; then
        adb shell input swipe 160 520 160 120 300; sleep 3
        if toca_id action_delete; then
          foto tela35-remover-conta-manual.png
          textos_da_tela tela35-ui.xml >/dev/null
          toca_id confirm; sleep 4
          no_app "MainActivity" || { adb shell input keyevent KEYCODE_BACK; sleep 3; }
          abre_menu_lateral && foto tela36-menu-depois-de-remover.png
          textos_da_tela tela36-ui.xml >/dev/null
          if grep -q 'text="Teste"' tela36-ui.xml 2>/dev/null && ! grep -q 'text="Manual"' tela36-ui.xml 2>/dev/null; then
            echo "CONTA MANUAL: removida pelo usuário, a conta da Abratel continua"
          else
            echo "::warning::a remoção da conta manual não deu o resultado esperado"
          fi
          adb shell input keyevent KEYCODE_BACK; sleep 2
        fi
      fi
    else
      echo "::warning::o menu lateral não tem o botão Add manual account"
    fi
    kill $SIP_SERVIDOR 2>/dev/null || true
    kill $SERVIDOR 2>/dev/null || true; SERVIDOR=""
    no_app "MainActivity" || { adb shell am force-stop $PKG; adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1; sleep 12; }
    # A senha da conta manual não pode aparecer em nenhum log do aparelho
    adb logcat -d > logcat-contas-manuais.txt
    if grep -q "$SIP_SENHA" logcat-contas-manuais.txt; then echo "::error::a senha da conta manual apareceu no logcat"; SENHA_NO_LOG=1; else echo "CONTA MANUAL: a senha não aparece no logcat"; fi
    echo "== contatos da empresa no log do app"
    adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "company contacts.*" | tail -8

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
    toca "Dial"
    # Menu lateral: Reconectar ramal no alto, Gravações e Suporte (sem Ajuda)
    abre_menu_lateral && foto tela45-menu-lateral-63.png
    echo "== menu lateral (build 63)"
    textos_da_tela tela45-ui.xml
    grep -q 'text="Help"' tela45-ui.xml 2>/dev/null && echo "::warning::o menu lateral ainda tem Help"
    grep -q 'text="Reconnect extension"' tela45-ui.xml 2>/dev/null && grep -q 'text="Support"' tela45-ui.xml 2>/dev/null && grep -q 'text="Recordings"' tela45-ui.xml 2>/dev/null \
      && echo "MENU: Reconnect extension, Recordings e Support presentes" || echo "::warning::faltou item no menu lateral"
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
    grep -q 'Company contacts list' tela50-ui.xml 2>/dev/null && echo "CONTATOS DA EMPRESA: 404 mostra o aviso com Generate new activation" || echo "::warning::o aviso de contatos da empresa não apareceu no 404"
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
    abre_menu_lateral
    if toca "Recordings"; then
      sleep 3
      foto tela53-gravacoes.png
      echo "== lista de gravações"
      textos_da_tela tela53-ui.xml
      grep -q '59:59' tela53-ui.xml 2>/dev/null && echo "::warning::gravação com duração 59:59 na lista"
      grep -q 'text="00:02"' tela53-ui.xml 2>/dev/null && echo "GRAVAÇÕES: a WAV mostra 00:02" || echo "::warning::a gravação WAV não mostrou 00:02"
      grep -q 'text="--:--"' tela53-ui.xml 2>/dev/null && echo "GRAVAÇÕES: o arquivo inválido mostra --:--" || echo "::warning::o arquivo inválido não mostrou --:--"
      if toca "10331"; then
        sleep 2
        toca_id play_pause_audio_playback; sleep 1
        foto tela54-gravacao-invalida.png
        textos_da_tela tela54-ui.xml >/dev/null
        grep -q 'cannot be played' tela54-ui.xml 2>/dev/null && echo "GRAVAÇÕES: arquivo inválido avisa que não pode ser reproduzido" || echo "::warning::o player não avisou do arquivo inválido"
        adb shell input keyevent KEYCODE_BACK; sleep 2
      fi
      if toca "10332"; then
        sleep 2
        toca_id play_pause_audio_playback; sleep 1
        foto tela55-gravacao-wav.png
        textos_da_tela tela55-ui.xml >/dev/null
        grep -q 'cannot be played' tela55-ui.xml 2>/dev/null && echo "::warning::a WAV de teste não tocou" || echo "GRAVAÇÕES: a WAV abriu no player sem erro"
        sleep 3
        adb shell input keyevent KEYCODE_BACK; sleep 2
      fi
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
      adb shell input swipe 160 520 160 150 300; sleep 2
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
[ "${SENHA_NO_LOG:-0}" = 0 ] || exit 1
exit 0
