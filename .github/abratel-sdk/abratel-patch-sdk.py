#!/usr/bin/env python3
"""Ajustes da Abratel no codigo do linphone-sdk (submodulo external/linphone-sdk), aplicados no CI antes do configure.

Cada ajuste e uma troca de texto exata (falha se o trecho original nao for encontrado uma unica vez), respeitando o
fim de linha do arquivo (o checkout no Windows pode vir com CRLF).

1) Conferencia local ("Juntar"): duas chamadas para o MESMO numero pelo mesmo PABX tem o mesmo endereco e o mesmo
   Contact do outro lado. O SDK achava que a segunda era o mesmo aparelho "reconectando" e DESLIGAVA a primeira
   (server-conference.cpp, "Terminating the latter") - e a conferencia caia inteira. Agora, quando a outra sessao e
   outra chamada viva deste app sendo juntada (nao alguem entrando de novo na conferencia), as duas ficam.
"""
import sys
from pathlib import Path

ROOT = Path(sys.argv[1] if len(sys.argv) > 1 else "external/linphone-sdk")

AJUSTES = [
    ("liblinphone/src/conference/server-conference.cpp",
     """				if (session == deviceSession) {
					lWarning() << "Try to add again a participant device with session " << session << " to " << *this;
					return false;
				}
				lInfo() << "Already found \"""",
     """				if (session == deviceSession) {
					lWarning() << "Try to add again a participant device with session " << session << " to " << *this;
					return false;
				}
			}
			// Abratel: when the calls of the user are merged here ("Juntar"), two different calls may have the same
			// remote address AND the same remote contact (two calls to the same number through the same PBX: the PBX
			// answers every call with the same Contact). That is not a device reconnecting: keep the other call and
			// give this one a device of its own (devices are matched by session afterwards).
			const auto otherState = deviceSession ? deviceSession->getState() : CallSession::State::Idle;
			const bool otherAlive = deviceSession && (otherState != CallSession::State::End) &&
			                        (otherState != CallSession::State::Released) &&
			                        (otherState != CallSession::State::Error);
			if (otherAlive && (callConfId.compare(confId) != 0) && getCore()->getCallBySession(deviceSession)) {
				lInfo() << "Abratel: " << *session << " has the same address and contact as " << *deviceSession
				        << ", which is another call being merged into " << *this << ": both are kept";
				participantDevice = nullptr;
			}
		}
		if (participantDevice) {
			auto deviceSession = participantDevice->getSession();
			if (deviceSession) {
				lInfo() << "Already found \""""),
]

erros = 0
for rel, antes, depois in AJUSTES:
    p = ROOT / rel
    raw = p.read_bytes().decode("utf-8")
    crlf = "\r\n" in raw
    texto = raw.replace("\r\n", "\n")
    if depois in texto:
        print("ja aplicado: %s" % rel)
        continue
    n = texto.count(antes)
    if n != 1:
        print("::error::ajuste do SDK: trecho encontrado %d vez(es) em %s" % (n, rel))
        erros += 1
        continue
    texto = texto.replace(antes, depois)
    if crlf:
        texto = texto.replace("\n", "\r\n")
    p.write_bytes(texto.encode("utf-8"))
    print("aplicado: %s (%s)" % (rel, "CRLF" if crlf else "LF"))
sys.exit(1 if erros else 0)
