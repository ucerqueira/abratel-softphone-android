# Build 70 — incluído (source) pelo abratel-emulador-69.sh: só define funções, chamadas nos pontos certos dos testes
# do 68 / 69 (usa as funções de lá: espera_log68, limpa_log68, portal68, toque68, sobe_painel68, conferencia68,
# disca68, puxa_wav69, estados69, foto, toca, textos_da_tela, reabre, no_app).
#
# REPROVA (FALHOU_70=1):
#  - gravação da conferência pelo botão Record: não começar, arquivo não achado, os três tons (400 / 700 / 1000 Hz, um
#    por ponta) não serem os mais fortes do arquivo ou faltarem no começo, a gravação quebrar com a espera ou quando
#    uma ponta sai;
#  - "Record all calls" ligado: a conferência não começar a ser gravada sozinha ou sair sem os dois tons;
#  - Discar: com um dígito não aparecer a sugestão do histórico, na lista um contato vir antes de uma linha do
#    histórico, ou o mesmo número aparecer duas vezes.
# O microfone do emulador é silêncio: a NOSSA voz na gravação não pode ser medida aqui.
: "${FALHOU_70:=0}"   # (este arquivo é incluído duas vezes: antes do teste do build 63 e no do 69)
limpa_log70() { adb logcat -d >> logcat-70.txt 2>/dev/null; adb logcat -c; }
espera_log70() {
  local i
  for i in $(seq 1 "$2"); do adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -q "$1" && return 0; sleep 1; done
  return 1
}
erro70() { echo "::error::build 70: $1"; FALHOU_70=1; }
REC_CONF70="625 894"   # Record na tela da conferência (painel aberto, 2ª fileira, 3ª coluna; medido na tela114 do 69)
valor70() { echo "$1" | tr ' ' '\n' | sed -n "s/^$2=//p" | head -1; }
conf_estados70() { adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "conference recording.*\|recording \[.*" | sed 's/^/   /' | tail -${1:-8}; }

# ------------------------------------------------------------------------------------------------------------
# Conferência com três pontas no ar (4910 = 400 Hz por Opus/PCMU assimétrico, 4005 = 700 Hz, 4006 = 1000 Hz):
# grava pelo botão, põe em espera e volta, o servidor desliga a 4006, para a gravação e mede o arquivo.
grava_conferencia70() {
  echo "== build 70: gravação da conferência pelo botão Record"
  limpa_log68
  local i GRAVOU="" T0 T1 CAMINHO AN
  for i in 1 2 3; do
    sobe_painel68
    [ "$i" = 1 ] && foto tela130-conferencia-antes-de-gravar.png
    toque68 $REC_CONF70
    if espera_log68 "conference recording \[true\] reason \[button\]" 5; then GRAVOU=sim; break; fi
  done
  if [ -z "$GRAVOU" ]; then
    conf_estados70; foto tela131-conferencia-sem-gravar.png
    erro70 "o botão Record da conferência não começou a gravação"
    return
  fi
  T0=$(date +%s)
  sleep 2
  foto tela131-conferencia-gravando.png
  textos_da_tela tela131-ui.xml >/dev/null 2>&1 || true
  grep -q 'content-desc="You are recording this call"' tela131-ui.xml 2>/dev/null && echo "GRAVAÇÃO DA CONFERÊNCIA 70: o indicador de gravação está na tela da conferência" || echo "::warning::não deu para ler o indicador de gravação na tela da conferência (ver tela131)"
  grep -o 'text="Stop recording"\|text="Record"' tela131-ui.xml 2>/dev/null | sort -u | tr '\n' ' '; echo
  sleep 8
  # espera e volta (a mistura continua: as outras pontas seguem na gravação)
  sobe_painel68; toque68 $PAUSA_NA_CONF69; sleep 3
  sobe_painel68; toque68 $PAUSA_NA_CONF69; sleep 5
  # uma ponta sai (a de 1000 Hz)
  echo "   o servidor desliga a ponta 4006: $(portal68 '/desligar?destino=4006')"
  sleep 9
  for i in 1 2 3; do
    sobe_painel68; toque68 $REC_CONF70
    espera_log68 "conference recording \[false\] reason \[button\]" 5 && break
  done
  T1=$(date +%s)
  sleep 2
  foto tela132-conferencia-gravacao-parada.png
  conf_estados70 8
  adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -q "conference recording \[false\] reason \[button\]" || erro70 "o botão Record não parou a gravação da conferência"
  CAMINHO=$(adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "conference recording \[true\] reason \[button\].*path \[[^]]*\]" | tail -1 | sed 's/.*path \[\(.*\)\]/\1/')
  echo "arquivo da conferência gravado pelo app: [$(basename "$CAMINHO" 2>/dev/null)]"
  if ! puxa_wav69 "$CAMINHO" gravacao70-conferencia.wav; then
    erro70 "a gravação da conferência não foi achada no aparelho"
    return
  fi
  AN=$(python3 .github/abratel-wav-tons.py gravacao70-conferencia.wav 400 700 1000)
  echo "GRAVAÇÃO DA CONFERÊNCIA 70: $AN  [mandado: 400, 700 e 1000 Hz; a de 1000 Hz sai ~9 s antes do fim; ~$(( T1 - T0 )) s entre ligar e parar]"
  local PICOS DUR; PICOS=$(valor70 "$AN" picos); DUR=$(valor70 "$AN" duracao); DUR=${DUR%.*}
  if [ "$PICOS" = "400,700,1000" ]; then
    echo "GRAVAÇÃO DA CONFERÊNCIA 70: os três tons mais fortes do arquivo são 400, 700 e 1000 Hz (as três pontas, na velocidade certa)"
  else
    erro70 "gravação da conferência: os tons mais fortes do arquivo são [$PICOS] (esperado 400,700,1000)"
  fi
  for f in 400 700 1000; do
    [ "$(valor70 "$AN" i$f)" -ge 80 ] 2>/dev/null || erro70 "gravação da conferência: o tom de $f Hz só aparece em $(valor70 "$AN" i$f)% dos primeiros 5 s"
  done
  for f in 400 700; do
    [ "$(valor70 "$AN" t$f)" -ge 80 ] 2>/dev/null || erro70 "gravação da conferência: o tom de $f Hz só aparece em $(valor70 "$AN" t$f)% do arquivo (espera / saída de uma ponta quebrou a gravação?)"
    [ "$(valor70 "$AN" f$f)" -ge 60 ] 2>/dev/null || erro70 "gravação da conferência: o tom de $f Hz some no fim ($(valor70 "$AN" f$f)% dos últimos 3 s), depois de uma ponta sair"
  done
  if [ "$(valor70 "$AN" f1000)" -le 20 ] 2>/dev/null; then
    echo "GRAVAÇÃO DA CONFERÊNCIA 70: depois que a ponta de 1000 Hz saiu, o tom dela some e os outros dois continuam"
  else
    echo "::warning::o tom de 1000 Hz ainda aparece em $(valor70 "$AN" f1000)% dos últimos 3 s (a ponta 4006 não saiu?)"
  fi
  if [ -n "$DUR" ] && [ "$DUR" -ge $(( (T1 - T0) * 6 / 10 )) ] && [ "$DUR" -le $(( (T1 - T0) * 14 / 10 + 4 )) ]; then
    echo "GRAVAÇÃO DA CONFERÊNCIA 70: duração do arquivo ${DUR} s para ~$(( T1 - T0 )) s gravando"
  else
    erro70 "gravação da conferência: arquivo com ${DUR:-?} s para ~$(( T1 - T0 )) s gravando"
  fi
}

# ------------------------------------------------------------------------------------------------------------
# "Record all calls" ligado (app já no 70, servidor de teste do trecho da atualização): chamada 4910, Conferência com a
# 4005 -> a conferência tem que começar a ser gravada sozinha, com os dois tons.
conf_auto70() {
  echo "== build 70: conferência com 'Record all calls' ligado"
  type conferencia68 >/dev/null 2>&1 || { echo "::warning::funções do teste da conferência indisponíveis: gravação automática da conferência não testada"; return; }
  no_app "MainActivity" || reabre
  toca "Dial" >/dev/null 2>&1 || true
  limpa_log68
  for d in 4 9 1 0; do toca "$d" >/dev/null; done
  if ! { toca "Starts a call" >/dev/null && espera_log68 "call state \[StreamsRunning\]" 25; }; then
    erro70 "gravação automática da conferência: a chamada 4910 não completou"; return
  fi
  sleep 5
  if ! conferencia68; then erro70 "gravação automática da conferência: o botão Conference não respondeu"; portal68 /desligar >/dev/null; sleep 4; return; fi
  disca68 4005
  if ! espera_log68 "auto conference: second party answered" 30; then
    estados69 12; erro70 "gravação automática da conferência: a segunda ponta não entrou"; portal68 /desligar >/dev/null; sleep 4; return
  fi
  if espera_log68 "conference recording \[true\] reason \[automatic\]" 12; then
    echo "GRAVAÇÃO AUTOMÁTICA 70: a conferência começou a ser gravada sozinha"
  else
    conf_estados70 10; erro70 "com 'Record all calls' ligado a conferência não começou a ser gravada"
    portal68 /desligar >/dev/null; sleep 4; return
  fi
  sleep 3
  foto tela135-conferencia-gravacao-automatica.png
  sleep 9
  conf_estados70 8
  local CAMINHO AN
  CAMINHO=$(adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "conference recording \[true\] reason \[automatic\].*path \[[^]]*\]" | tail -1 | sed 's/.*path \[\(.*\)\]/\1/')
  echo "chamadas desligadas pelo servidor: $(portal68 /desligar)"
  sleep 6
  adb shell input keyevent KEYCODE_WAKEUP; sleep 1
  echo "arquivos do dia na pasta de gravações:"; adb shell ls -la "$PASTA69" 2>/dev/null | tr -d '\r' | tail -6 | sed 's/^/   /'
  if puxa_wav69 "$CAMINHO" gravacao70-conferencia-automatica.wav; then
    AN=$(python3 .github/abratel-wav-tons.py gravacao70-conferencia-automatica.wav 400 700)
    echo "GRAVAÇÃO AUTOMÁTICA 70 (conferência): $AN  [mandado: 400 e 700 Hz]"
    # (a primeira chamada leva alguns segundos para voltar da espera e entrar na conferência: o tom dela, 400 Hz,
    #  começa depois do da segunda ponta; por isso vale o arquivo todo >= 60% e o fim >= 80%)
    if [ "$(valor70 "$AN" picos)" = "400,700" ] && [ "$(valor70 "$AN" t400)" -ge 60 ] && [ "$(valor70 "$AN" f400)" -ge 80 ] && [ "$(valor70 "$AN" t700)" -ge 80 ]; then
      echo "GRAVAÇÃO AUTOMÁTICA 70: a conferência ficou gravada com as duas pontas (400 e 700 Hz) na velocidade certa (400 Hz em $(valor70 "$AN" t400)% do arquivo: a primeira chamada entra alguns segundos depois, ao voltar da espera)"
    else
      erro70 "gravação automática da conferência: tons [$(valor70 "$AN" picos)], 400 Hz em $(valor70 "$AN" t400)%, 700 Hz em $(valor70 "$AN" t700)% do arquivo"
    fi
  else
    erro70 "a gravação automática da conferência não foi achada no aparelho"
  fi
  reabre
  if toca "Recordings"; then
    sleep 3
    foto tela136-gravacoes-com-conferencia.png
    textos_da_tela tela136-ui.xml | grep -i "conferenc" | head -3
    grep -q 'text="Conference"' tela136-ui.xml 2>/dev/null && echo "GRAVAÇÕES 70: a gravação da conferência aparece na aba Gravações como 'Conference'" || echo "::warning::não achei a linha 'Conference' na aba Gravações (ver tela136)"
    toca "Dial" >/dev/null 2>&1 || true
  fi
}

# ------------------------------------------------------------------------------------------------------------
# Discar: sugestões do histórico primeiro, contatos depois, sem repetir número. Com o servidor de teste no ar.
sugestoes70() {
  echo "== build 70: sugestões do Discar (histórico primeiro, contatos depois)"
  local i
  no_app "MainActivity" || reabre
  # uma chamada ao ramal 1001 (contato "Ana Souza" da lista da empresa de teste, se o app a tiver) para o histórico
  toca "Dial" >/dev/null 2>&1 || true
  limpa_log68
  for d in 1 0 0 1; do toca "$d" >/dev/null; done
  if toca "Starts a call" >/dev/null && espera_log68 "call state \[StreamsRunning\]" 20; then sleep 3; fi
  portal68 /desligar >/dev/null; sleep 5
  adb shell input keyevent KEYCODE_WAKEUP; sleep 1
  reabre
  toca "Dial" >/dev/null 2>&1 || true
  sleep 3
  adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "dialer history: .*" | tail -1 | sed 's/^/   /'
  # a) um dígito: só o histórico responde (a agenda só é procurada a partir do segundo dígito)
  limpa_log68
  toca "4" >/dev/null
  sleep 2
  foto tela140-discar-sugestao-historico.png
  textos_da_tela tela140-ui.xml >/dev/null
  grep -o 'content-desc="From the call history: [^"]*"\|content-desc="Contact: [^"]*"' tela140-ui.xml 2>/dev/null | head -3 | sed 's/^/   /'
  adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "dialer suggestions: .*" | tail -3 | sed 's/^/   /'
  if grep -q 'content-desc="From the call history: 4' tela140-ui.xml 2>/dev/null; then
    echo "SUGESTÕES 70: com um dígito (4) a sugestão já vem do histórico de chamadas"
  else
    erro70 "Discar: com um dígito não apareceu a sugestão do histórico"
  fi

}

# ------------------------------------------------------------------------------------------------------------
# Discar com histórico E agenda (chamado no teste do build 63: conta fictícia, contatos da empresa de teste Ana 1001,
# Bruno 1002, Financeiro 1004, Recepção 1005, Diego 1006 e chamadas feitas para 1001, 1004 e 1005).
sugestoes70_agenda() {
  echo "== build 70: sugestões do Discar com histórico e agenda (sem repetir número)"
  local i
  # b) "10": histórico (1001...) primeiro, contatos da empresa (1001 Ana, 1002...) depois, sem repetir o 1001
  reabre
  toca "Dial" >/dev/null 2>&1 || true
  sleep 2
  limpa_log70
  toca "1" >/dev/null; toca "0" >/dev/null
  espera_log70 "dialer suggestions: stage \[contacts\]" 8 || true
  sleep 1
  foto tela141-discar-sugestoes.png
  textos_da_tela tela141-ui.xml >/dev/null
  adb logcat -d -v time -s AbratelSoftphone:I 2>/dev/null | grep "dialer suggestions: " | sed 's/^[0-9-]* //; s/ I\/AbratelSoftphone([ 0-9]*)//' | tail -4 | sed 's/^/   /'
  local ETAPAS; ETAPAS=$(adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "dialer suggestions: stage \[[a-z]*\]" | tail -2 | tr '\n' ' ')
  case "$ETAPAS" in
    *"stage [history]"*"stage [contacts]"*) echo "SUGESTÕES 70: a resposta do histórico saiu antes da resposta da agenda";;
    *) erro70 "Discar: a etapa do histórico não veio antes da etapa dos contatos ($ETAPAS)";;
  esac
  grep -o 'content-desc="From the call history: [^"]*"\|content-desc="Contact: [^"]*"' tela141-ui.xml 2>/dev/null | head -2 | sed 's/^/   /'
  grep -q 'content-desc="From the call history: ' tela141-ui.xml 2>/dev/null || erro70 "Discar: a primeira sugestão para '10' não é do histórico"
  # a lista completa (toque na sugestão)
  if toca_id abratel_dialer_match >/dev/null 2>&1; then
    sleep 2
    foto tela142-discar-lista-sugestoes.png
    textos_da_tela tela142-ui.xml >/dev/null
    python3 - tela142-ui.xml <<'PY' > sugestoes70.txt
import re, sys
nos = re.findall(r"<node [^>]*>", open(sys.argv[1], encoding="utf-8").read())
itens = []
for no in nos:
    m = re.search(r' content-desc="(From the call history|Contact): ([^"]*)"', no)
    if m and 'resource-id="org.linphone:id/abratel_dialer_match"' not in no and "abratel_dialer_match" not in no:
        itens.append(("H" if m.group(1).startswith("From") else "C", m.group(2)))
if not itens:  # sem descrição nas linhas: usa os textos do menu
    for no in nos:
        m = re.search(r' text="([^"]+)"', no)
        if m and "android:id/title" in no:
            itens.append(("?", m.group(1)))
nums = [re.sub(r"\D", "", i[1].split("·")[-1]) for i in itens]
ordem = "".join(i[0] for i in itens)
print("itens=%d ordem=%s repetidos=%d contatos=%d historico=%d com_nome=%d" % (
    len(itens), ordem or "-", len(nums) - len(set(nums)), ordem.count("C"), ordem.count("H"),
    sum(1 for i in itens if i[0] == "H" and "·" in i[1])))
for i in itens:
    print("   %s %s" % i)
PY
    cat sugestoes70.txt
    local L; L=$(head -1 sugestoes70.txt)
    local ORDEM REP NC NH; ORDEM=$(valor70 "$L" ordem); REP=$(valor70 "$L" repetidos); NC=$(valor70 "$L" contatos); NH=$(valor70 "$L" historico)
    if [ "${NH:-0}" -ge 1 ]; then
      case "$ORDEM" in
        *CH*) erro70 "Discar: na lista um contato veio antes de uma linha do histórico ($ORDEM)";;
        *) echo "SUGESTÕES 70: na lista, as $NH linha(s) do histórico vêm antes do(s) $NC contato(s)";;
      esac
      [ "${REP:-1}" = 0 ] && echo "SUGESTÕES 70: nenhum número repetido na lista" || erro70 "Discar: número repetido na lista de sugestões ($REP)"
      [ "${NC:-0}" -ge 1 ] || erro70 "Discar: a lista não trouxe os contatos da agenda para '10' (só o histórico)"
      [ "$(valor70 "$L" com_nome)" -ge 1 ] 2>/dev/null && echo "SUGESTÕES 70: a linha do histórico mostra o nome do contato da agenda" || erro70 "Discar: a linha do histórico não mostra o nome do contato da agenda"
      local TIRADOS; TIRADOS=$(adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "duplicates removed \[[0-9]*\]" | tail -1 | grep -o "[0-9]*")
      [ "${TIRADOS:-0}" -ge 1 ] && echo "SUGESTÕES 70: $TIRADOS contato(s) que já estavam no histórico não foram repetidos" || erro70 "Discar: nenhum contato repetido foi tirado (esperado: os ramais do histórico que também estão na agenda)"
    else
      erro70 "Discar: a lista de sugestões não pôde ser lida ou não tem linha do histórico ($L)"
    fi
    # tocar numa sugestão põe o número no campo, como antes
    if toca "$(sed -n 2p sugestoes70.txt | sed 's/^   [HC?] //')" >/dev/null 2>&1; then
      sleep 1
      textos_da_tela tela143-ui.xml >/dev/null
      grep -o 'resource-id="[^"]*dialed_number"[^>]*' tela143-ui.xml 2>/dev/null | grep -o ' text="[^"]*"' | head -1 | sed 's/^/   campo depois do toque:/'
    else
      adb shell input keyevent KEYCODE_BACK; sleep 1
    fi
  else
    erro70 "Discar: a linha de sugestões não está na tela para '10'"
  fi
  # c) tema escuro
  reabre
  adb shell cmd uimode night yes >/dev/null 2>&1; sleep 4
  no_app "MainActivity" || reabre
  toca "Dial" >/dev/null 2>&1 || true
  toca "1" >/dev/null; toca "0" >/dev/null; sleep 3
  foto tela144-discar-sugestoes-escuro.png
  if toca_id abratel_dialer_match >/dev/null 2>&1; then sleep 2; foto tela145-discar-lista-sugestoes-escuro.png; adb shell input keyevent KEYCODE_BACK; sleep 1; fi
  adb shell cmd uimode night no >/dev/null 2>&1; sleep 4
  reabre
}
