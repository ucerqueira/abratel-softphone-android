#!/bin/bash
# Abre o AAR, lista as .so por ABI com tamanho e prova a presença do G.729.
set -eu
OUT="${1:?}"; NM="${NDK_BIN:+$NDK_BIN/}llvm-nm"; command -v "$NM" >/dev/null || NM=nm
AAR=$(ls "$OUT"/linphone-sdk-android-release.aar 2>/dev/null || ls "$OUT"/*.aar | head -1)
R="$OUT/report-${CONFIG:-sdk}.txt"; T=$(mktemp -d); unzip -q "$AAR" -d "$T"
{
  echo "config: ${CONFIG:-?}"
  echo "sdk version: $(cat "$OUT/linphonesdkversion.txt" 2>/dev/null)  (git describe: $(cat "$OUT/gitdescribe.txt" 2>/dev/null))"
  echo "aar: $(basename "$AAR") $(stat -c %s "$AAR") bytes"
  echo "classes.jar: $(stat -c %s "$T/classes.jar") bytes"
  for d in "$T"/jni/*/; do
    abi=$(basename "$d"); echo; echo "== jni/$abi =="
    printf '%12s %12s  %s\n' "bytes" "gzip-9" "lib"
    tot=0; totz=0
    for f in "$d"*.so; do
      s=$(stat -c %s "$f"); z=$(gzip -9 -c "$f" | wc -c); tot=$((tot+s)); totz=$((totz+z))
      printf '%12d %12d  %s\n' "$s" "$z" "$(basename "$f")"
    done
    printf '%12d %12d  TOTAL %s\n' "$tot" "$totz" "$abi"
  done
  echo; echo "== assets (arquivos / bytes) =="; { find "$T/assets" -type f 2>/dev/null || true; } | wc -l; { du -sb "$T/assets" 2>/dev/null || true; } | cut -f1
  echo; echo "== G.729 =="
} | tee "$R"
ok=0
for f in "$T"/jni/*/*.so; do
  n=$("$NM" -D --defined-only "$f" 2>/dev/null | grep -ci 'bcg729' || true)
  s=$(strings -a "$f" | grep -c -E 'MSBCG729(Enc|Dec)|bcg729' || true)
  if [ "$n" -gt 0 ] || [ "$s" -gt 0 ]; then
    echo "$(basename "$(dirname "$f")")/$(basename "$f"): símbolos dinâmicos bcg729=$n, strings G729/bcg729=$s" | tee -a "$R"
    { "$NM" -D --defined-only "$f" 2>/dev/null | grep -i 'bcg729' | head -8 | sed 's/^/    /' || true; } | tee -a "$R"
    { strings -a "$f" | grep -E 'MSBCG729(Enc|Dec)|bcg729' | sort -u | head -8 | sed 's/^/    str: /' || true; } | tee -a "$R"
    ok=1
  fi
done
{
  echo; echo "== outros codecs / recursos (strings em libmediastreamer2/liblinphone) =="
  for f in "$T"/jni/*/libmediastreamer2.so "$T"/jni/*/liblinphone.so; do
    [ -f "$f" ] || continue
    for k in MSOpusEnc MSUlawEnc MSAlawEnc MSBCG729Enc MSSpeexEnc MSGsmEnc MSBV16Enc MSG722Enc MSVp8Enc MSAV1 MSQRCodeReader MSMKVRecorder bzrtp lime_ xercesc sqlite3_open ldap_; do
      c=$(strings -a "$f" | grep -c "$k" || true); printf '  %-22s %-18s %s\n' "$(basename "$f")" "$k" "$c"
    done
  done
} | tee -a "$R"
# Ajuste 2 da Abratel (conferência: entrada segue a taxa do decodificador) tem que estar em TODAS as ABIs
{ echo; echo "== ajuste da conferência (taxa do decodificador) =="; } | tee -a "$R"
conf=1
for f in "$T"/jni/*/libmediastreamer2.so; do
  a=$(strings -a "$f" | grep -c "Abratel: conference endpoint of stream" || true)
  b=$(strings -a "$f" | grep -c "Abratel: decoder replaced by" || true)
  echo "$(basename "$(dirname "$f")")/libmediastreamer2.so: conference endpoint=$a, decoder replaced=$b" | tee -a "$R"
  c=$(strings -a "$f" | grep -c "Abratel: call recorder reads the received audio" || true)
  echo "$(basename "$(dirname "$f")")/libmediastreamer2.so: call recorder resampler=$c" | tee -a "$R"
  [ "$a" -gt 0 ] && [ "$b" -gt 0 ] && [ "$c" -gt 0 ] || conf=0
done
rm -rf "$T"
if [ "$conf" != 1 ]; then echo "::error::ajustes da Abratel (conferência / gravador: taxa do decodificador) NAO encontrados no libmediastreamer2.so"; exit 1; fi
if [ "$ok" != 1 ]; then echo "::error::G.729 (bcg729) NAO encontrado nas bibliotecas do AAR"; exit 1; fi
echo "G.729 presente: OK" | tee -a "$R"
