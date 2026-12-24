#!/usr/bin/env python3
"""Analisa uma gravacao de chamada (WAV PCM) do teste do emulador: taxa do cabecalho, canais, duracao, quanto do tempo
tem som e a frequencia do tom gravado (pelo periodo entre cruzamentos por zero, relativo a taxa do cabecalho, que e
como qualquer player toca). Saida: uma linha "chave=valor ..." para o shell.
Uso: abratel-wav-analisa.py ARQUIVO.wav
"""
import struct
import sys
import wave

try:
    w = wave.open(sys.argv[1], "rb")
except Exception as e:
    print("erro=%s" % str(e).replace(" ", "_"))
    sys.exit(0)
taxa, canais, largura, n = w.getframerate(), w.getnchannels(), w.getsampwidth(), w.getnframes()
dados = w.readframes(n)
w.close()
if largura != 2 or n == 0:
    print("taxa=%d canais=%d bits=%d amostras=%d duracao=0 som=0 hz=0" % (taxa, canais, largura * 8, n))
    sys.exit(0)
am = struct.unpack("<%dh" % (len(dados) // 2), dados)[::canais]  # primeiro canal
pico = max(abs(x) for x in am) or 1
lim = max(200, pico * 0.15)
quadro = max(1, taxa // 400)  # 2,5 ms: som em rajadas (audio acelerado com buracos) nao conta como som continuo
ativos = 0
total = 0
for i in range(0, len(am) - quadro + 1, quadro):
    total += 1
    if max(abs(x) for x in am[i:i + quadro]) >= lim:
        ativos += 1
ints = []
sinal, ultimo = 0, None
for j, x in enumerate(am):
    novo = 1 if x > lim else (-1 if x < -lim else 0)
    if novo and novo != sinal:
        if sinal and ultimo is not None and j - ultimo < taxa // 100:  # (pausas nao sao meio periodo)
            ints.append(j - ultimo)
        sinal, ultimo = novo, j
ints.sort()
med = ints[len(ints) // 2] if len(ints) >= 20 else 0
hz = int(round(taxa / (2.0 * med))) if med else 0
print("taxa=%d canais=%d bits=%d amostras=%d duracao=%.1f som=%d hz=%d pico=%d" % (
    taxa, canais, largura * 8, len(am), len(am) / float(taxa), int(round(100.0 * ativos / max(1, total))), hz, pico))
