#!/usr/bin/env python3
"""Mede, numa gravacao WAV PCM de 16 bits, tons puros conhecidos (um por participante da conferencia de teste).
Para cada tom pedido: em que parte do tempo ele esta presente (janelas de 0,5 s, amplitude pelo algoritmo de Goertzel,
relativa a taxa do cabecalho, que e como qualquer player toca). Tambem procura, de 100 a 3900 Hz de 50 em 50 Hz, os
tons mais fortes do arquivo: se a gravacao estivesse acelerada (ou lenta), eles apareceriam em outra frequencia.
Uso: abratel-wav-tons.py ARQUIVO.wav 400 700 1000
Saida: uma linha "chave=valor ..." para o shell:
  taxa, canais, duracao (s), picos=f1,f2,f3 (os N tons mais fortes, N = quantos foram pedidos, em ordem crescente),
  t<f>=% das janelas com o tom no arquivo todo, i<f>=% nos primeiros 5 s, f<f>=% nos ultimos 3 s, a<f>=amplitude mediana
"""
import math
import struct
import sys
import wave


def goertzel(am, taxa, hz):
    n = len(am)
    if n == 0:
        return 0.0
    w = 2.0 * math.pi * hz / taxa
    c = 2.0 * math.cos(w)
    s1 = s2 = 0.0
    for x in am:
        s0 = x + c * s1 - s2
        s2, s1 = s1, s0
    pot = s1 * s1 + s2 * s2 - c * s1 * s2
    return 2.0 * math.sqrt(max(pot, 0.0)) / n


try:
    w = wave.open(sys.argv[1], "rb")
except Exception as e:
    print("erro=%s" % str(e).replace(" ", "_"))
    sys.exit(0)
tons = [int(x) for x in sys.argv[2:]]
taxa, canais, largura, n = w.getframerate(), w.getnchannels(), w.getsampwidth(), w.getnframes()
dados = w.readframes(n)
w.close()
if largura != 2 or n == 0 or taxa < 8000:
    print("taxa=%d canais=%d duracao=0 picos=" % (taxa, canais))
    sys.exit(0)
am = struct.unpack("<%dh" % (len(dados) // 2), dados)[::canais]
dur = len(am) / float(taxa)
jan = taxa // 2
janelas = [am[i:i + jan] for i in range(0, len(am) - jan + 1, jan)]
amp = dict((t, [goertzel(j, taxa, t) for j in janelas]) for t in tons)
ref = max([sorted(v)[len(v) // 2] for v in amp.values() if v] or [0.0])
lim = max(150.0, 0.15 * ref)


def pct(v):
    return int(round(100.0 * sum(1 for a in v if a >= lim) / len(v))) if v else 0


# tons mais fortes num trecho de 4 s do primeiro terco do arquivo (todas as pontas ainda na conferencia)
ini = min(len(am) // 6, max(0, len(am) - 4 * taxa))
trecho = am[ini:ini + 4 * taxa]
varre = [(goertzel(trecho, taxa, f), f) for f in range(100, min(3901, taxa // 2 - 50), 50)]
picos = []
for a, f in sorted(varre, reverse=True):
    if all(abs(f - p) > 75 for p in picos):
        picos.append(f)
    if len(picos) >= len(tons):
        break
saida = ["taxa=%d" % taxa, "canais=%d" % canais, "duracao=%.1f" % dur, "picos=%s" % ",".join(str(p) for p in sorted(picos))]
for t in tons:
    v = amp[t]
    saida.append("t%d=%d i%d=%d f%d=%d a%d=%d" % (t, pct(v), t, pct(v[:10]), t, pct(v[-6:]), t, int(sorted(v)[len(v) // 2]) if v else 0))
print(" ".join(saida))
