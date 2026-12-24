# Build 68 — incluído (source) pelo abratel-emulador.sh, depois dos testes dos builds anteriores, com o app aberto
# na conta fictícia. Usa as funções de lá: foto, textos_da_tela, toca, toca_id, campo, fecha_teclado,
# abre_menu_lateral, reabre, no_app. Sobe um servidor SIP + portal de mentira (.github/abratel-sip-fake.py) no runner:
# NADA aqui fala com o portal nem com o PABX de verdade.
#
# O que REPROVA o teste (FALHOU_68=1): a ativação com senha nova não registrar (item 1), duas contas para o mesmo
# ramal, a tela de espera não aparecer (item 2), o indicador de estado não mostrar o ramal conectado (item 9), o
# aviso "Enviando seu chamado" não aparecer ou o log ir sem ser pedido (item 7), a gravação automática nascer ligada
# (item 8), o botão Conferência não existir, não juntar ou não voltar à primeira chamada (item 6) e, com o SDK novo,
# o tom repassado na conferência sair em outra frequência (item 5). O resto são avisos.
echo "== build 68"
FALHOU_68=0
erro68() { echo "::error::build 68: $1"; FALHOU_68=1; }
SIP68=5070; HTTP68=8770
python3 .github/abratel-sip-fake.py $SIP68 $HTTP68 sip-teste-68.log 10.0.2.2 > sip-teste-68-saida.log 2>&1 &
FAKE68=$!
python3 -m http.server 8765 --bind 0.0.0.0 --directory "$RUNNER_TEMP/abratel-conta" >/dev/null 2>&1 &
SERV68=$!
sleep 2
portal68() { curl -s -m 15 "http://127.0.0.1:$HTTP68$1"; }
token68() { printf "$1%.0s" $(seq 1 64); }
limpa_log68() { adb logcat -d >> logcat-68.txt 2>/dev/null; adb logcat -c; }
espera_log68() {
  # $1 = expressão no logcat do app (tag AbratelSoftphone), $2 = segundos
  local i
  for i in $(seq 1 "$2"); do
    adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -q "$1" && return 0
    sleep 1
  done
  return 1
}
json68() {
  # $1 = caminho do portal de mentira, $2 = expressão python sobre "d"
  portal68 "$1" | python3 -c 'import json, sys
try:
    d = json.load(sys.stdin)
    print(eval(sys.argv[1]))
except Exception as e:
    print("")' "$2"
}
TAM=$(adb shell wm size | grep -o '[0-9]*x[0-9]*' | tail -1); LARG=${TAM%x*}; ALT=${TAM#*x}
echo "tela do emulador: ${LARG}x${ALT}"
sobe_painel68() { adb shell input swipe $(( LARG / 2 )) $(( ALT * 88 / 100 )) $(( LARG / 2 )) $(( ALT * 45 / 100 )) 300; sleep 2; }

# ---------------------------------------------------------------------------------------------------------
# Item 8: "Record all calls" desligado numa instalação nova (o app deste emulador nunca teve a opção tocada)
REC=$(python3 - <<'PY'
import glob, re
achou = ""
for f in sorted(glob.glob("tela48*-ui.xml")):
    for no in re.findall(r"<node [^>]*>", open(f, encoding="utf-8").read()):
        if 'auto_record_switch"' in no:
            m = re.search(r' checked="(\w+)"', no)
            achou = m.group(1) if m else ""
print(achou)
PY
)
REC_LOG=$(grep -h -o "auto record \[[a-z]*\]" logcat*.txt 2>/dev/null | sort -u | tr '\n' ' ')
adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "auto record \[[a-z]*\]" | sort -u | tr '\n' ' ' > rec68.txt
REC_LOG="$REC_LOG$(cat rec68.txt)"; rm -f rec68.txt
echo "GRAVAÇÃO AUTOMÁTICA (instalação nova): chave na tela de Configurações checked=[$REC], no log do app: [$REC_LOG]"
case "$REC_LOG" in *true*) erro68 "a gravação automática está LIGADA numa instalação nova (log do app)";; esac
if [ "$REC" = true ]; then erro68 "a chave Record all calls aparece LIGADA numa instalação nova"
elif [ "$REC" = false ]; then echo "GRAVAÇÃO AUTOMÁTICA 68: desligada por padrão (chave desmarcada na tela)"
else echo "::warning::a chave Record all calls não foi achada nas telas de Configurações (vale o log do app)"; fi
case "$REC_LOG" in *false*) echo "GRAVAÇÃO AUTOMÁTICA 68: desligada por padrão (log do app)";; *) [ "$REC" = false ] || erro68 "não deu para conferir a gravação automática";; esac

# ---------------------------------------------------------------------------------------------------------
# Itens 1, 2 e 3: ativação pelo link do portal (de mentira) com uma senha ANTIGA do mesmo ramal guardada no app.
# 1º) planta a senha antiga, sem conta, do jeito que ficava nos aparelhos (credencial do usuário 928_app, realm
#     asterisk); vai pelo caminho antigo (o SDK busca o arquivo e reinicia o motor) e serve para medir esse caminho.
cat > "$RUNNER_TEMP/abratel-conta/senha-velha.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<config xmlns="http://www.linphone.org/xsds/lpconfig.xsd">
  <section name="auth_info_0">
    <entry name="username" overwrite="true">928_app</entry>
    <entry name="realm" overwrite="true">asterisk</entry>
    <entry name="domain" overwrite="true">10.0.2.2</entry>
    <entry name="passwd" overwrite="true">SenhaVelha68</entry>
  </section>
</config>
XML
limpa_log68
adb shell am start -W -a android.intent.action.VIEW -d "linphone-config:http://10.0.2.2:8765/senha-velha.xml" -p $PKG >/dev/null 2>&1 || true
sleep 1
foto tela89-espera-caminho-antigo.png
espera_log68 "provisioning state \[Successful\]" 45 || echo "::warning::a senha antiga não foi plantada (o cenário do item 1 fica sem a credencial antiga)"
sleep 8
echo "== tempos da ativação pelo caminho ANTIGO (SDK busca o arquivo e reinicia o motor), no emulador"
adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "activation +.*" | sed 's/^/   /'

# 2º) o portal gera a ativação com a senha NOVA (o servidor só aceita a nova). O link demora 5 s de propósito, para a
#     tela de espera ficar na foto.
TA=$(token68 a); TB=$(token68 b); TC=$(token68 c)
portal68 "/senha?v=SenhaNova68a" >/dev/null
portal68 "/token?t=$TA&senha=SenhaNova68a&atraso=5&nome=928" >/dev/null
limpa_log68
adb shell am start -W -a android.intent.action.VIEW -d "linphone-config:http://10.0.2.2:$HTTP68/app/sp/$TA" -p $PKG >/dev/null 2>&1 || true
sleep 2
foto tela90-ativando.png
echo "== tela de espera da ativação"
textos_da_tela tela90-ui.xml
if grep -q 'Setting up the extension' tela90-ui.xml 2>/dev/null; then echo "ATIVAÇÃO 68: tela de espera 'Setting up the extension…' na frente enquanto o ramal é configurado"
else erro68 "a tela de espera da ativação não apareceu"; fi
if espera_log68 "activation +[0-9]* ms registered" 45; then
  echo "ATIVAÇÃO 68: ramal registrado com a senha NOVA (havia uma senha antiga do mesmo usuário guardada)"
else
  erro68 "o ramal não registrou depois da ativação com a senha nova (senha antiga guardada no app)"
fi
echo "== tempos da ativação pelo caminho NOVO (o app busca o link e aplica sem reiniciar o motor), no emulador; o link demorou 5 s de propósito"
adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "activation .*" | sed 's/^/   /'
SUBST=$(adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "credentials replaced \[[0-9]*\]" | tail -1)
case "$SUBST" in
  *"[0]"*|"") echo "::warning::a senha antiga não estava no app na hora da ativação ($SUBST): o cenário do item 1 não foi reproduzido por inteiro";;
  *) echo "ATIVAÇÃO 68: a senha antiga guardada foi trocada pela da ativação ($SUBST)";;
esac
echo "registros no servidor de teste: aceitos=$(json68 /estado 'd["contadores"]["registro_ok"]') recusados=$(json68 /estado 'd["contadores"]["registro_recusado"]') (recusado = o app respondeu com a senha antiga)"
[ "$(json68 /estado 'd["contadores"]["registro_recusado"]')" = 0 ] || erro68 "o app respondeu ao servidor com a senha antiga"
sleep 4
foto tela91-discar-estado-conectado.png
echo "== aba Discar depois da ativação (indicador de estado no lugar do avatar)"
textos_da_tela tela91-ui.xml
grep -o 'content-desc="Extension [^"]*"' tela91-ui.xml 2>/dev/null | head -3
if grep -q 'content-desc="Extension 928: Connected' tela91-ui.xml 2>/dev/null && grep -q 'text="928"' tela91-ui.xml 2>/dev/null; then
  echo "ESTADO 68: o alto da tela mostra o ramal 928 por extenso e o estado Conectado"
else
  erro68 "o indicador de estado não mostra 'Extension 928: Connected' com o ramal por extenso"
fi

# 3º) a conta JÁ existe e o portal troca a senha de novo (outra ativação do mesmo ramal): continua UMA conta e registra
portal68 "/senha?v=SenhaNova68b" >/dev/null
portal68 "/token?t=$TB&senha=SenhaNova68b&nome=928" >/dev/null
limpa_log68
adb shell am start -W -a android.intent.action.VIEW -d "linphone-config:http://10.0.2.2:$HTTP68/app/sp/$TB" -p $PKG >/dev/null 2>&1 || true
if espera_log68 "activation +[0-9]* ms registered" 45; then
  echo "ATIVAÇÃO 68: mesma conta ativada de novo com OUTRA senha -> registrou"
else
  erro68 "ativar de novo o mesmo ramal com outra senha não registrou"
fi
adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "activation .*" | sed 's/^/   /'
if adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -q "activation account \[updated\] accounts \[[0-9]*\] same identity \[1\]"; then
  echo "ATIVAÇÃO 68: a conta foi atualizada no lugar (uma só conta para o ramal)"
else
  erro68 "a segunda ativação não atualizou a conta existente (conta duplicada?)"
fi
[ "$(json68 /estado 'd["contadores"]["registro_recusado"]')" = 0 ] || erro68 "o app respondeu ao servidor com uma senha antiga na segunda ativação"
sleep 3

# 4º) link já usado / desconhecido (410): mensagem própria, a conta continua
limpa_log68
adb shell am start -W -a android.intent.action.VIEW -d "linphone-config:http://10.0.2.2:$HTTP68/app/sp/$TC" -p $PKG >/dev/null 2>&1 || true
sleep 2
foto tela92-link-usado.png
textos_da_tela tela92-ui.xml >/dev/null
grep -q 'already been used' tela92-ui.xml 2>/dev/null && echo "ATIVAÇÃO 68: link usado/vencido (410) mostra a mensagem própria" || echo "::warning::a mensagem do link já usado não foi vista na tela"
adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "activation .*" | sed 's/^/   /'
sleep 5

# ---------------------------------------------------------------------------------------------------------
# Item 9: tocar no indicador diz o motivo e dá acesso às contas
no_app "MainActivity" || reabre
toca "Dial" >/dev/null 2>&1 || true
if toca_id abratel_status; then
  foto tela93-estado-toque.png
  echo "== toque no indicador de estado"
  textos_da_tela tela93-ui.xml
  grep -q 'Connected: ready' tela93-ui.xml 2>/dev/null && grep -q 'text="Accounts"\|text="ACCOUNTS"' tela93-ui.xml 2>/dev/null \
    && echo "ESTADO 68: o toque mostra o motivo em uma frase e o botão das contas" || echo "::warning::o diálogo do indicador de estado não veio como esperado"
  toca "Close" || toca "CLOSE" || adb shell input keyevent KEYCODE_BACK
  sleep 1
else
  erro68 "indicador de estado (abratel_status) não encontrado na tela Discar"
fi
abre_menu_lateral && { foto tela94-menu-contas-estado.png; textos_da_tela tela94-ui.xml >/dev/null; adb shell input keyevent KEYCODE_BACK; sleep 2; }

# ---------------------------------------------------------------------------------------------------------
# Itens 5 e 6: botão Conferência. Chamada 1 = 4910 (codec ASSIMÉTRICO: o app manda Opus e o servidor manda PCMU com um
# tom de 400 Hz). Conferência -> 4486 (ocupado: tem que VOLTAR sozinho à chamada 1). Conferência -> 4005 (só PCMU):
# quando atende, junta sozinho; o servidor mede o tom que o app repassa da chamada 1 para a 4005 (tem que ser 400 Hz;
# com o defeito do SDK chegava muito mais agudo).
# A tela da chamada em curso não dá "dump" (o uiautomator nunca a vê parada): nela os toques são por posição, medidos
# na foto do emulador (tela95), e o que prova cada passo é o log do app e o do servidor de teste.
toque68() { adb shell input tap $(( LARG * $1 / 1000 )) $(( ALT * $2 / 1000 )); sleep 2; }
CONF68="625 894"      # botão Conference com o painel aberto
conferencia68() {
  # abre o painel, toca em Conference e confere no log que o botão armou a conferência
  local i
  for i in 1 2 3; do
    fecha_teclado
    sobe_painel68
    toque68 $CONF68
    espera_log68 "auto conference: armed" 4 && return 0
  done
  return 1
}
disca68() {
  # digita na tela "Nova chamada" da chamada em curso e liga
  foto "tela96-conferencia-discar-$1-antes.png"
  if toca_id search_bar >/dev/null 2>&1; then echo "   (tela de discar: dump ok)"; else echo "   (tela de discar: sem dump, toque por posição)"; toque68 500 190; fi
  adb shell input text "$1"; sleep 2
  foto "tela96-conferencia-discar-$1.png"
  textos_da_tela "tela96-$1-ui.xml" | head -12
  if ! toca "Starts a call" >/dev/null 2>&1; then
    fecha_teclado
    toca_id show_numpad >/dev/null 2>&1 || toca "Show numpad" >/dev/null 2>&1 || true
    sleep 1
    foto "tela96-conferencia-discar-$1-teclado.png"
    toca "Starts a call" >/dev/null 2>&1 || { adb shell input keyevent KEYCODE_ENTER; sleep 1; toca "$1" >/dev/null 2>&1 || true; }
  fi
}
no_app "MainActivity" || reabre
toca "Dial" >/dev/null 2>&1 || true
limpa_log68
for d in 4 9 1 0; do toca "$d" >/dev/null; done
if toca "Starts a call" && espera_log68 "call state \[StreamsRunning\]" 25; then
  sleep 2
  sobe_painel68
  foto tela95-chamada-botoes.png
  # a) segunda ponta ocupada -> volta sozinho à primeira
  if conferencia68; then
    echo "CONFERÊNCIA 68: botão Conference na tela da chamada (tocado; o app armou a conferência)"
    disca68 4486
    if espera_log68 "auto conference: dialing the second party" 12 && espera_log68 "auto conference: second party not reached" 25; then
      sleep 6
      adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "auto conference: .*\|call state .*" | sed 's/^/   /' | tail -25
      if adb logcat -d -s AbratelSoftphone:I 2>/dev/null | sed -n '/second party not reached/,$p' | grep -q "call state \[StreamsRunning\]"; then
        echo "CONFERÊNCIA 68: a segunda ponta não atendeu (486) e o app VOLTOU sozinho à primeira chamada (em curso de novo)"
      else
        erro68 "depois da segunda ponta ocupada a primeira chamada não voltou a ficar em curso"
      fi
    else
      adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "auto conference: .*\|call state .*" | sed 's/^/   /' | tail -25
      erro68 "o botão Conferência não discou para a segunda ponta / não tratou a ponta ocupada"
    fi
    foto tela97-voltou-a-primeira.png
    # b) segunda ponta atende -> junta sozinho
    limpa_log68
    if conferencia68; then
      disca68 4005
      if ! espera_log68 "auto conference: dialing the second party" 8; then
        # (o toque por posição às vezes não manda o número: a tela de discar fecha e sobra o teclado do sistema)
        echo "   (o número não chegou a ser enviado: tentando de novo)"
        fecha_teclado; sleep 2; limpa_log68
        conferencia68 && disca68 4005
      fi
      if espera_log68 "auto conference: second party answered" 30; then
        echo "CONFERÊNCIA 68: a segunda ponta atendeu e as chamadas foram juntadas sozinhas"
        sleep 12
        foto tela98-conferencia.png
        adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "auto conference: .*\|call state .*" | sed 's/^/   /' | tail -20
        echo "== áudio no servidor de teste (tom recebido do app, por chamada)"; portal68 /audio; echo
        HZ=$(json68 /audio '[c["hzp"] for c in d["vivas"] if c["destino"] == "4005"][0]')
        PCM=$(json68 /audio '[c["pcmu"] for c in d["vivas"] if c["destino"] == "4005"][0]')
        echo "TOM repassado pela conferência à chamada 4005: ${HZ:-?} Hz (a chamada 4910 manda 400 Hz em PCMU e recebe Opus); pacotes PCMU recebidos: ${PCM:-?}; SDK: ${ABRATEL_SDK_TAG:-?}"
        if [ -z "$HZ" ] || [ "$HZ" = 0 ]; then
          echo "::warning::o servidor não mediu tom na chamada 4005 (sem áudio no emulador?): a correção da voz acelerada não pôde ser medida"
        elif [ "$HZ" -ge 380 ] && [ "$HZ" -le 420 ]; then
          echo "CONFERÊNCIA 68: tom repassado em ~400 Hz (${HZ} Hz): sem voz acelerada com codec assimétrico"
        elif [ "${ABRATEL_SDK_TAG:-}" = "sdk-5.5.48-abratel2" ]; then
          echo "::warning::tom repassado em ${HZ} Hz com o SDK ANTIGO (abratel2): é o defeito da voz acelerada, medido antes da correção"
        else
          erro68 "tom repassado pela conferência em ${HZ} Hz (esperado ~400 Hz): voz acelerada"
        fi
      else
        adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "auto conference: .*\|call state .*" | sed 's/^/   /' | tail -25
        foto tela98-conferencia-falhou.png
        erro68 "a segunda ponta não foi chamada / as chamadas não foram juntadas"
      fi
    else
      foto tela98-sem-botao.png
      erro68 "na volta à primeira chamada o botão Conference não respondeu"
    fi
  else
    erro68 "botão Conference não respondeu na tela da chamada (o app não armou a conferência)"
  fi
else
  foto tela95-chamada-nao-completou.png
  erro68 "a chamada de teste (4910) não completou no emulador: botão Conferência e áudio da conferência não testados"
fi
# Quem desliga é o servidor (BYE): a tecla ENDCALL do Android apaga a tela quando a chamada não é do sistema
echo "chamadas desligadas pelo servidor: $(portal68 /desligar)"
sleep 5
adb shell input keyevent KEYCODE_WAKEUP; sleep 1
foto tela98b-depois-de-desligar.png
echo "== servidor de teste: chamadas"
grep -h "INVITE\|ATENDIDA\|re-INVITE\|RESUMO\|TOM" sip-teste-68.log 2>/dev/null | tail -30
reabre

# ---------------------------------------------------------------------------------------------------------
# Item 7: Suporte (portal de MENTIRA do runner, que demora 6 s para responder): aviso no meio da tela, botão Enviar
# desligado, log opcional e desmarcado; marcado, vai só o final do log.
suporte68() {
  # $1 = "com" para marcar o envio do log
  abre_menu_lateral
  toca "Support" || return 1
  sleep 3; fecha_teclado
  campo abratel_support_message "Teste68doSuporteAutomatico$1" || return 1
  if [ "$1" = sem ]; then
    # (na segunda vez o nome e o e-mail já vêm preenchidos: o app lembra)
    campo abratel_support_name "Fulano" >/dev/null 2>&1 || true
    campo abratel_support_email "fulano@exemplo.com.br" >/dev/null 2>&1 || true
  fi
  adb shell input swipe $(( LARG / 2 )) $(( ALT * 60 / 100 )) $(( LARG / 2 )) $(( ALT * 25 / 100 )) 300; sleep 2
  textos_da_tela "tela99-$1-ui.xml" >/dev/null
  MARCADO=$(python3 -c '
import re, sys
for no in re.findall(r"<node [^>]*>", open(sys.argv[1], encoding="utf-8").read()):
    if "abratel_support_send_log\"" in no:
        print(re.search(r" checked=\"(\w+)\"", no).group(1))
' "tela99-$1-ui.xml" 2>/dev/null)
  if [ "$1" = com ]; then toca "Also send the log" || return 1; fi
  foto "tela99-suporte-log-$1.png"
  toca "Send" || toca "SEND" || return 1
  sleep 2
  foto "tela100-suporte-enviando-$1.png"
  textos_da_tela "tela100-$1-ui.xml" >/dev/null
  sleep 9
  foto "tela101-suporte-enviado-$1.png"
  textos_da_tela "tela101-$1-ui.xml" >/dev/null
  toca "Close" || toca "CLOSE" || adb shell input keyevent KEYCODE_BACK
  sleep 2
  return 0
}
no_app "MainActivity" || reabre
if suporte68 sem; then
  echo "SUPORTE 68: caixa do log ao abrir: checked=[$MARCADO]"
  [ "$MARCADO" = false ] && echo "SUPORTE 68: 'Also send the log' vem DESMARCADO" || erro68 "a caixa 'Also send the log' não veio desmarcada (checked=[$MARCADO])"
  # (a tela com o indicador girando não dá "dump": vale o registro do app, e a foto tela100 mostra o aviso)
  AVISO=$(adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "support sending notice .*" | head -1)
  echo "SUPORTE 68: durante o envio: $AVISO"
  case "$AVISO" in
    *"[shown] send enabled [false] form visible [false]"*) echo "SUPORTE 68: aviso 'Sending your ticket…' no lugar do formulário e botão Send desligado enquanto envia";;
    *) erro68 "o aviso 'Sending your ticket…' não apareceu durante o envio ou o botão Send continuou ligado";;
  esac
  grep -q 'CI-68' tela101-sem-ui.xml 2>/dev/null && echo "SUPORTE 68: número do chamado mostrado ($(grep -o 'CI-68[0-9]*' tela101-sem-ui.xml | head -1))" || echo "::warning::o número do chamado não apareceu na tela"
  N=$(json68 /estado 'len(d["suportes"])'); NOMES=$(json68 /estado '",".join(a["nome"] for a in d["suportes"][-1]["anexos"])')
  echo "SUPORTE 68: chamados recebidos pelo portal de mentira: $N; anexos do último: [$NOMES]"
  [ "$N" = 1 ] || erro68 "o portal de mentira recebeu $N chamados (esperado 1: sem chamado duplicado)"
  case "$NOMES" in *log*) erro68 "o log foi enviado sem a caixa marcada";; *linphonerc*) echo "SUPORTE 68: sem a caixa marcada o log NÃO foi lido nem enviado (só as configurações sem senha)";; *) echo "::warning::anexos inesperados: [$NOMES]";; esac
  [ "$(json68 /estado 'any(a.get("tem_senha") for a in d["suportes"][-1]["anexos"])')" = False ] || erro68 "as configurações enviadas levam senha"
else
  erro68 "não deu para preencher e enviar o formulário de Suporte (portal de mentira)"
fi
no_app "MainActivity" || reabre
if suporte68 com; then
  echo "SUPORTE 68 (com log): $(json68 /estado 'd["suportes"][-1]["anexos"]')"
  TAM_LOG=$(json68 /estado '[a.get("descompactado", -1) for a in d["suportes"][-1]["anexos"] if a["nome"] == "log.gz"][0]')
  LINHA=$(json68 /estado '[a.get("comeca_em_linha") for a in d["suportes"][-1]["anexos"] if a["nome"] == "log.gz"][0]')
  if [ -n "$TAM_LOG" ] && [ "$TAM_LOG" -gt 0 ] && [ "$TAM_LOG" -le 330000 ]; then
    echo "SUPORTE 68: com a caixa marcada vai só o final do log ($TAM_LOG bytes descompactado, limite ~300 KB; começa em início de arquivo/linha: $LINHA)"
  else
    echo "::warning::o log pedido não chegou como esperado (tamanho [$TAM_LOG])"
  fi
else
  echo "::warning::o segundo envio do Suporte (com o log) não foi feito"
fi
echo "== servidor de teste: suporte"; grep -h "SUPORTE" sip-teste-68.log 2>/dev/null | tail -4

# ---------------------------------------------------------------------------------------------------------
# Build 69 (gravação com codec assimétrico, viva-voz na conferência, terceira ponta, não atende / desiste)
. .github/abratel-emulador-69.sh

# ---------------------------------------------------------------------------------------------------------
# Item 9 (outros estados; só avisos): senha recusada (vermelho) e sem internet (vermelho)
no_app "MainActivity" || reabre
portal68 "/senha?v=SenhaQueOAppNaoTem68" >/dev/null
limpa_log68
abre_menu_lateral && toca "Reconnect extension"
espera_log68 "account status \[3\]" 30 || true
sleep 3
foto tela102-senha-recusada-dialogo.png
textos_da_tela tela102-ui.xml >/dev/null
adb shell input keyevent KEYCODE_BACK; sleep 2
no_app "MainActivity" || reabre
foto tela103-estado-senha-recusada.png
textos_da_tela tela103-ui.xml >/dev/null
grep -o 'content-desc="Extension [^"]*"' tela103-ui.xml 2>/dev/null | head -2
grep -q 'content-desc="Extension 928: Password refused' tela103-ui.xml 2>/dev/null && echo "ESTADO 68: senha recusada pelo servidor -> indicador vermelho 'Password refused — set up the extension again'" || echo "::warning::o indicador não mostrou a senha recusada"
adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "account status .*" | uniq | tail -6 | sed 's/^/   /'
adb shell svc wifi disable >/dev/null 2>&1; adb shell svc data disable >/dev/null 2>&1
sleep 10
foto tela104-estado-sem-internet.png
textos_da_tela tela104-ui.xml >/dev/null
grep -o 'content-desc="Extension [^"]*"' tela104-ui.xml 2>/dev/null | head -2
grep -q 'content-desc="Extension 928: No internet' tela104-ui.xml 2>/dev/null && echo "ESTADO 68: sem rede -> indicador vermelho 'No internet'" || echo "::warning::o indicador não mostrou 'No internet' com a rede desligada"
adb shell svc wifi enable >/dev/null 2>&1; adb shell svc data enable >/dev/null 2>&1
sleep 12

echo "== servidor de teste (registro)"; grep -h "REGISTER\|SENHA\|ATIVACAO" sip-teste-68.log 2>/dev/null | tail -25
kill $FAKE68 $SERV68 2>/dev/null || true
reabre
[ "$FALHOU_68" = 0 ] && echo "BUILD 68: todas as checagens obrigatórias passaram" || echo "::error::build 68: houve checagem obrigatória reprovada"
