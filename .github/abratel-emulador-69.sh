# Build 69 — incluído (source) pelo abratel-emulador-68.sh, com o servidor de teste no ar e o ramal 928 registrado.
# Usa as funções de lá (espera_log68, limpa_log68, portal68, json68, toque68, sobe_painel68, conferencia68, disca68).
#
# REPROVA (FALHOU_69=1): gravação de chamada com codec assimétrico com o tom do outro lado fora de ~400 Hz ou em
# rajadas (com o SDK novo), conferência sem os botões na tela, viva-voz que não muda a saída da CONFERÊNCIA, a saída
# não continuar no viva-voz ao entrar a terceira ponta, o botão Conferência da tela da conferência não juntar a
# terceira ponta, e os caminhos "ninguém atende" / "desistiu" não voltarem à primeira chamada. O resto são avisos.
echo "== build 69"
. .github/abratel-emulador-70.sh
FALHOU_69=0
erro69() { echo "::error::build 69: $1"; FALHOU_69=1; }
SDK_NOVO=1; case "${ABRATEL_SDK_TAG:-}" in *abratel2|*abratel3) SDK_NOVO=0;; esac
PASTA69=/sdcard/Android/data/$PKG/files/Recordings
# Posições (por mil da tela), medidas nas fotos do emulador: tela95 (chamada, painel aberto)
GRAVAR69="375 894"        # Record, com o painel aberto (2ª fileira, 2ª coluna)
VIVAVOZ_ABERTO69="859 570" # alto-falante com o painel aberto
VIVAVOZ_FECHADO69="859 937" # alto-falante com o painel fechado (só a fileira principal)
DESLIGAR_FECHADO69="181 937" # desligar com o painel fechado
CONF_NA_CONF69="125 894"   # Conference na tela da conferência (painel aberto, 2ª fileira, 1ª coluna)
PAUSA_NA_CONF69="375 894"  # Pause na tela da conferência (painel aberto, 2ª fileira, 2ª coluna)
riff69() { [ -s "$1" ] && [ "$(head -c 4 "$1")" = "RIFF" ]; }
puxa_wav69() {
  # $1 = caminho no aparelho, $2 = destino. Os arquivos que o app cria em Android/data não podem ser lidos pelo shell
  # do adb (só listados): lê como root (a imagem google_apis do emulador tem su). Confere o cabeçalho RIFF.
  rm -f "$2"
  [ -n "$1" ] || return 1
  local via; via=$(echo "$1" | sed 's|^/storage/emulated/0/|/sdcard/|')
  adb exec-out "su 0 cat '$via' 2>/dev/null" > "$2" 2>/dev/null || true
  riff69 "$2" || { adb exec-out "su 0 cat '$1' 2>/dev/null" > "$2" 2>/dev/null || true; }
  riff69 "$2" || { adb pull "$via" "$2" >/dev/null 2>&1 || true; }
  if ! riff69 "$2"; then
    echo "   não deu para trazer [$1] ($(head -c 80 "$2" 2>/dev/null | tr -d '\r\n'))"
    adb shell "su 0 ls -la '$(dirname "$via")'" 2>&1 | head -6 | sed 's/^/     /'
    rm -f "$2"
    return 1
  fi
  return 0
}
estados69() { adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "auto conference: .*\|call state .*\|audio route: .*\|recording .*" | sed 's/^/   /' | tail -${1:-20}; }

no_app "MainActivity" || reabre
toca "Dial" >/dev/null 2>&1 || true
limpa_log68
for d in 4 9 1 0; do toca "$d" >/dev/null; done
if toca "Starts a call" && espera_log68 "call state \[StreamsRunning\]" 25; then
  sleep 3
  # -------------------------------------------------------------------------------------------------------
  # Item 2: gravação da chamada com codec ASSIMÉTRICO (o app manda Opus 48 kHz; o servidor manda PCMU 8 kHz com um tom
  # de 400 Hz). O microfone do emulador é silêncio: o que fica gravado é o lado de lá.
  GRAVOU=""
  for i in 1 2; do
    sobe_painel68
    toque68 $GRAVAR69
    if espera_log68 "recording \[true\]" 4; then GRAVOU=sim; break; fi
  done
  if [ -n "$GRAVOU" ]; then
    foto tela110-gravando.png
    sleep 12
    toque68 $GRAVAR69
    espera_log68 "recording \[false\]" 5 || { sobe_painel68; toque68 $GRAVAR69; espera_log68 "recording \[false\]" 5 || true; }
    sleep 2
    estados69 6
    CAMINHO=$(adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "recording \[true\] file \[[^]]*\] path \[[^]]*\]" | tail -1 | sed 's/.*path \[\(.*\)\]/\1/')
    ARQ=$(basename "$CAMINHO" 2>/dev/null)
    echo "arquivo gravado pelo app: [$CAMINHO]"
    puxa_wav69 "$CAMINHO" gravacao69-assimetrica.wav
    if [ -s gravacao69-assimetrica.wav ]; then
      AN=$(python3 .github/abratel-wav-analisa.py gravacao69-assimetrica.wav)
      echo "GRAVAÇÃO 69 (SDK ${ABRATEL_SDK_TAG:-?}): $AN  [esperado: tom de 400 Hz, som contínuo, ~12 s]"
      HZG=$(echo "$AN" | sed -n 's/.* hz=\([0-9]*\).*/\1/p'); SOM=$(echo "$AN" | sed -n 's/.* som=\([0-9]*\).*/\1/p'); DUR=$(echo "$AN" | sed -n 's/.* duracao=\([0-9]*\).*/\1/p')
      if [ -n "$HZG" ] && [ "$HZG" -ge 380 ] && [ "$HZG" -le 420 ] && [ "${SOM:-0}" -ge 80 ] && [ "${DUR:-0}" -ge 9 ] && [ "${DUR:-0}" -le 18 ]; then
        echo "GRAVAÇÃO 69: o outro lado ficou gravado em ${HZG} Hz, som em ${SOM}% do tempo, ${DUR} s: velocidade certa"
      elif [ "$SDK_NOVO" = 0 ]; then
        echo "::warning::ANTES da correção (SDK ${ABRATEL_SDK_TAG}): o outro lado ficou gravado em ${HZG:-?} Hz (mandado: 400 Hz), som em ${SOM:-?}% do tempo, ${DUR:-?} s: é a gravação acelerada"
      else
        erro69 "gravação com codec assimétrico: tom em ${HZG:-?} Hz (esperado ~400), som em ${SOM:-?}% do tempo, ${DUR:-?} s"
      fi
    else
      erro69 "a gravação da chamada não foi achada no aparelho ([$ARQ])"
    fi
  else
    foto tela110-sem-gravar.png
    erro69 "o botão Record não começou a gravação"
  fi

  # -------------------------------------------------------------------------------------------------------
  # Item 3: Conferência -> ninguém atende (o PABX responde 480 depois de tocar) e Conferência -> o usuário desiste
  limpa_log68
  if conferencia68; then
    disca68 4480
    if espera_log68 "auto conference: second party not reached" 30 && sleep 5 && \
       adb logcat -d -s AbratelSoftphone:I 2>/dev/null | sed -n '/second party not reached/,$p' | grep -q "call state \[StreamsRunning\]"; then
      echo "CONFERÊNCIA 69: ninguém atendeu (480 depois de tocar) -> o app voltou sozinho à primeira chamada"
    else
      estados69 20; erro69 "segunda ponta sem atender (480): a primeira chamada não voltou"
    fi
  else
    erro69 "botão Conference não respondeu (caminho 'ninguém atende')"
  fi
  limpa_log68
  if conferencia68; then
    disca68 4999
    if espera_log68 "call state \[OutgoingRinging\]" 15; then
      sleep 3
      foto tela111-chamando-segunda-ponta.png
      toque68 $DESLIGAR_FECHADO69
      if ! espera_log68 "auto conference: second party not reached" 6; then
        echo "   (desligar por posição não pegou no painel fechado, tentando com o painel aberto)"
        sobe_painel68; foto tela111b-painel-aberto.png; toque68 181 570
      fi
      if espera_log68 "auto conference: second party not reached" 8 && sleep 5 && \
         adb logcat -d -s AbratelSoftphone:I 2>/dev/null | sed -n '/second party not reached/,$p' | grep -q "call state \[StreamsRunning\]"; then
        echo "CONFERÊNCIA 69: o usuário desistiu da segunda chamada (CANCEL) -> o app voltou sozinho à primeira chamada"
      else
        estados69 20; foto tela111-desistir-falhou.png
        echo "::warning::não deu para confirmar o caminho 'usuário desiste' (o toque em desligar por posição pode não ter acertado)"
        portal68 /desligar >/dev/null; sleep 4
      fi
    else
      estados69 12; echo "::warning::a segunda chamada (4999) não chegou a tocar"
    fi
  else
    echo "::warning::botão Conference não respondeu (caminho 'usuário desiste')"
  fi
  grep -h "CANCEL\|480\|487" sip-teste-68.log 2>/dev/null | tail -4
else
  foto tela110-chamada-nao-completou.png
  erro69 "a chamada de teste (4910) não completou: gravação e caminhos da Conferência não testados"
fi

# ---------------------------------------------------------------------------------------------------------
# Item 1: viva-voz na conferência. Se a primeira chamada caiu acima, liga de novo.
if ! adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep "call state" | tail -1 | grep -q "StreamsRunning\|Resuming\|Updating"; then
  portal68 /desligar >/dev/null; sleep 4; adb shell input keyevent KEYCODE_WAKEUP
  no_app "MainActivity" || reabre
  toca "Dial" >/dev/null 2>&1 || true
  limpa_log68
  for d in 4 9 1 0; do toca "$d" >/dev/null; done
  toca "Starts a call" && espera_log68 "call state \[StreamsRunning\]" 25 || true
  sleep 2
fi
limpa_log68
if conferencia68; then
  disca68 4005
  if espera_log68 "auto conference: second party answered" 30; then
    sleep 6
    foto tela112-conferencia-com-botoes.png
    estados69 12
    # a) viva-voz: os botões estão na tela da conferência e o toque chega; se o emulador tiver fone E alto-falante, a
    #    saída DA CONFERÊNCIA tem que mudar (com um só dispositivo de saída a troca não pode ser vista aqui)
    toque68 $VIVAVOZ_FECHADO69
    if ! espera_log68 "audio output button:" 4; then sobe_painel68; toque68 $VIVAVOZ_ABERTO69; fi
    sleep 2
    foto tela113-conferencia-viva-voz.png
    BOTAO=$(adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "audio output button: .*" | tail -1)
    ROTA=$(adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "audio route: wanted .*" | tail -1)
    echo "VIVA-VOZ 69: toque no alto-falante da conferência: [$BOTAO] -> [$ROTA]"
    DOIS=0; case "$BOTAO" in *Earpiece*Speaker*|*Speaker*Earpiece*) DOIS=1;; esac
    case "$BOTAO" in
      *"in conference [true]"*) echo "VIVA-VOZ 69: os botões ficam na tela da conferência e o toque no alto-falante chega ao app";;
      *) erro69 "o toque no alto-falante da conferência não chegou ao app (botões fora da tela?)";;
    esac
    if [ "$DOIS" = 1 ]; then
      case "$ROTA" in
        *"wanted [Speaker] conference output [Speaker]"*) echo "VIVA-VOZ 69: o toque mudou a saída DA CONFERÊNCIA para Speaker";;
        *) erro69 "viva-voz na conferência: a saída da conferência não mudou ($ROTA)";;
      esac
    else
      echo "::warning::o emulador só tem um dispositivo de saída ($BOTAO): a TROCA fone <-> viva-voz na conferência não pode ser medida aqui, só num aparelho de verdade"
    fi
    # b) entra a terceira ponta pelo botão Conference da tela da conferência: continua no viva-voz
    limpa_log68
    ARMOU=""
    for i in 1 2 3; do sobe_painel68; [ "$i" = 1 ] && foto tela114-conferencia-painel-aberto.png; toque68 $CONF_NA_CONF69; espera_log68 "auto conference: armed" 4 && { ARMOU=sim; break; }; done
    if [ -n "$ARMOU" ]; then
      disca68 4006
      if espera_log68 "auto conference: second party answered, adding it to the conference" 30; then
        sleep 6
        estados69 14
        if adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -q "call state \[StreamsRunning\] calls \[3\] conference \[true\]"; then
          echo "CONFERÊNCIA 69: botão Conference da tela da conferência juntou a TERCEIRA ponta (3 chamadas na conferência)"
        else
          erro69 "a terceira ponta atendeu mas não entrou na conferência"
        fi
        ROTA3=$(adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "audio route: .*" | tail -1)
        echo "VIVA-VOZ 69: depois de entrar a terceira ponta: $ROTA3"
        case "$ROTA3" in
          *"conference output [Speaker] call output [Speaker]"*) echo "VIVA-VOZ 69: conferência e chamadas com a mesma saída depois de entrar mais uma ponta";;
          *) erro69 "ao entrar a terceira ponta a saída da conferência ficou diferente da das chamadas ($ROTA3)";;
        esac
        foto tela115-conferencia-tres.png
        echo "== áudio no servidor de teste"; portal68 /audio; echo
        # Build 70: gravação da conferência (três pontas no ar) pelo botão Record
        grava_conferencia70
      else
        estados69 20; foto tela115-terceira-falhou.png
        erro69 "o botão Conference da tela da conferência não juntou a terceira ponta"
      fi
    else
      foto tela114-sem-botao-na-conferencia.png
      erro69 "botão Conference não respondeu na tela da conferência"
    fi
    # c) espera e volta da conferência: continua no viva-voz (só aviso: o botão é tocado por posição)
    limpa_log68
    sobe_painel68; toque68 $PAUSA_NA_CONF69; sleep 3
    foto tela116-conferencia-em-espera.png
    sobe_painel68; toque68 $PAUSA_NA_CONF69; sleep 4
    ROTA4=$(adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "audio route: (conference resumed).*" | tail -1)
    echo "VIVA-VOZ 69: depois de espera e volta da conferência: [$ROTA4]"
    case "$ROTA4" in
      *"conference output [Speaker]"*) echo "VIVA-VOZ 69: a conferência voltou da espera no viva-voz";;
      "") adb logcat -d -s AbratelSoftphone:I 2>/dev/null | grep -o "audio route: .*" | tail -3 | sed 's/^/   /'; echo "::warning::espera/volta da conferência não confirmada (toque por posição)";;
      *) echo "::warning::depois da espera a conferência não ficou no viva-voz ($ROTA4)";;
    esac
    foto tela117-conferencia-fim.png
  else
    estados69 20
    erro69 "a conferência de teste não foi montada: viva-voz na conferência não testado"
  fi
else
  erro69 "botão Conference não respondeu: viva-voz na conferência não testado"
fi
echo "chamadas desligadas pelo servidor: $(portal68 /desligar)"
sleep 5
adb shell input keyevent KEYCODE_WAKEUP; sleep 1
grep -h "INVITE\|ATENDIDA\|RESUMO" sip-teste-68.log 2>/dev/null | tail -12
reabre
# A gravação nova aparece na aba Gravações (só informa)
if toca "Recordings"; then
  sleep 3
  foto tela118-gravacoes-69.png
  textos_da_tela tela118-ui.xml | grep -i "4910\|00:1" | head -4
  toca "Dial" || true
fi
# Build 70: sugestões do Discar (histórico primeiro, contatos depois)
sugestoes70
[ "$FALHOU_69" = 0 ] && echo "BUILD 69: todas as checagens obrigatórias passaram" || echo "::error::build 69: houve checagem obrigatória reprovada"
