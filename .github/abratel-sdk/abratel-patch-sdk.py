#!/usr/bin/env python3
"""Ajustes da Abratel no codigo do linphone-sdk (submodulo external/linphone-sdk), aplicados no CI antes do configure.
(Android: o mesmo arquivo do Windows, .github/abratel-patch-sdk.py do abratel-softphone-desktop @ 769c3264.)

Cada ajuste e uma troca de texto exata (falha se o trecho original nao for encontrado uma unica vez), respeitando o
fim de linha do arquivo (o checkout no Windows pode vir com CRLF).

1) Conferencia local ("Juntar"): duas chamadas para o MESMO numero pelo mesmo PABX tem o mesmo endereco e o mesmo
   Contact do outro lado. O SDK achava que a segunda era o mesmo aparelho "reconectando" e DESLIGAVA a primeira
   (server-conference.cpp, "Terminating the latter") - e a conferencia caia inteira. Agora, quando a outra sessao e
   outra chamada viva deste app sendo juntada (nao alguem entrando de novo na conferencia), as duas ficam.

2) (68) Voz "de helio" / acelerada na conferencia local. O PABX (Asterisk) aceita varios codecs na resposta e manda o
   audio no codec da outra ponta (G.711 ou G.729, 8 kHz) mesmo quando o app transmite em Opus (16 / 48 kHz): codec
   ASSIMETRICO. Numa chamada sozinha o mediastreamer2 troca o decodificador "on the fly" e acerta o resampler da
   placa de som. Na conferencia, a entrada de cada chamada no misturador tem um resampler proprio, configurado com a
   taxa do CODIFICADOR (audioconference.c, cut_audio_stream_graph: MS_FILTER_GET_SAMPLE_RATE no encoder) e nunca
   mais ajustado: o audio de 8 kHz que chegava era lido como 16 / 48 kHz -> voz fina e acelerada, ininteligivel.
   a) audioconference.c: a taxa de ENTRADA da chamada no misturador passa a ser a do decodificador em uso;
   b) audiostream.c: quando o decodificador e trocado com a chamada ja na conferencia, o resampler de entrada da
      conferencia e reconfigurado com a taxa do decodificador novo; e, quando o decodificador nao informa a taxa
      (G.729), vale a do tipo de carga recebido, tambem para o resampler da placa de som (chamada sozinha).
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
    # 2a) campo novo: taxa de entrada (do decodificador) da chamada no misturador
    # (Android/Linux: strcasecmp vem de <strings.h>)
    ("mediastreamer2/src/voip/audioconference.c",
     """#include "mediastreamer2/msvolume.h"
#include "private.h"
""",
     """#include "mediastreamer2/msvolume.h"
#include "private.h"
#ifndef _WIN32
#include <strings.h> /* Abratel: strcasecmp */
#endif
"""),
    ("mediastreamer2/src/voip/audioconference.c",
     """	int pin;
	int samplerate;
	MSConferenceMode conf_mode;
	bool_t muted, is_remote;
};""",
     """	int pin;
	int samplerate;
	int in_samplerate; /* Abratel: rate of what the stream RECEIVES (its decoder); 0 = same as samplerate */
	MSConferenceMode conf_mode;
	bool_t muted, is_remote;
};"""),
    ("mediastreamer2/src/voip/audioconference.c",
     """	if (is_remote) {
		ep->mixer_in.filter = ep->in_cut_point_prev.filter;
		ep->mixer_in.pin = ep->in_cut_point_prev.pin;""",
     """	/* Abratel: the audio that enters the mixer comes from the DECODER, which may not be the codec being sent (the
	 * PBX may send G.711 / G.729 at 8 kHz while it receives Opus): its rate is the input rate, not the encoder's. */
	ep->in_samplerate = 0;
	if (is_remote && ep->conf_mode == MSConferenceModeMixer && st->ms.decoder) {
		int dec_rate = 0;
		if (ms_filter_has_method(st->ms.decoder, MS_FILTER_GET_SAMPLE_RATE) &&
		    ms_filter_call_method(st->ms.decoder, MS_FILTER_GET_SAMPLE_RATE, &dec_rate) == 0 && dec_rate > 0) {
			ep->in_samplerate = dec_rate;
		} else {
			RtpSession *abr_s = st->ms.sessions.rtp_session;
			PayloadType *abr_send =
			    abr_s ? rtp_profile_get_payload(rtp_session_get_profile(abr_s), rtp_session_get_send_payload_type(abr_s))
			          : NULL;
			if (st->ms.current_pt && abr_send && st->ms.current_pt != abr_send &&
			    strcasecmp(st->ms.current_pt->mime_type, abr_send->mime_type) != 0) {
				ep->in_samplerate = st->ms.current_pt->clock_rate;
			}
		}
		ms_message("Abratel: conference endpoint of stream %p: input (decoder) rate %i Hz, output (encoder) rate %i Hz",
		           st, ep->in_samplerate > 0 ? ep->in_samplerate : ep->samplerate, ep->samplerate);
	}

	if (is_remote) {
		ep->mixer_in.filter = ep->in_cut_point_prev.filter;
		ep->mixer_in.pin = ep->in_cut_point_prev.pin;"""),
    ("mediastreamer2/src/voip/audioconference.c",
     """	if (ep->samplerate != -1) {
		out_rate = in_rate = ep->samplerate;
	} else in_rate = out_rate = conf->params.samplerate;
""",
     """	if (ep->samplerate != -1) {
		out_rate = in_rate = ep->samplerate;
	} else in_rate = out_rate = conf->params.samplerate;
	if (ep->in_samplerate > 0) in_rate = ep->in_samplerate; /* Abratel: see cut_audio_stream_graph() */
"""),
    # 2b) decodificador trocado durante a chamada
    ("mediastreamer2/src/voip/audiostream.c",
     """			ms_filter_link(stream->ms.rtprecv, 0, stream->ms.decoder, 0);
			ms_filter_link(stream->ms.decoder, 0, nextFilter, 0);
			ms_filter_preprocess(stream->ms.decoder, stream->ms.sessions.ticker);
			stream->ms.current_pt = pt;
			return;""",
     """			ms_filter_link(stream->ms.rtprecv, 0, stream->ms.decoder, 0);
			ms_filter_link(stream->ms.decoder, 0, nextFilter, 0);
			{
				/* Abratel: the real rate of what is now decoded (the PBX may send G.711 / G.729 at 8 kHz while it
				 * receives Opus). A decoder that does not tell its rate (G.729) has the rate of the payload type.
				 * The first resampler after the decoder gets it as its input rate: the one of the sound card when
				 * the decoder could not tell (call alone), or the one of the local conference (call merged). */
				int abr_rate = 0;
				bool_t abr_known = ms_filter_has_method(stream->ms.decoder, MS_FILTER_GET_SAMPLE_RATE) &&
				                   ms_filter_call_method(stream->ms.decoder, MS_FILTER_GET_SAMPLE_RATE, &abr_rate) == 0 &&
				                   abr_rate > 0;
				MSFilter *abr_f = nextFilter;
				int abr_hops = 0;
				if (!abr_known) abr_rate = pt->clock_rate;
				while (abr_rate > 0 && abr_f && abr_hops++ < 16) {
					if (ms_filter_get_id(abr_f) == MS_RESAMPLE_ID) {
						if (abr_f != stream->write_resampler || !abr_known) {
							ms_filter_call_method(abr_f, MS_FILTER_SET_SAMPLE_RATE, &abr_rate);
							ms_message("Abratel: decoder replaced by %s: %s resampler now reads %i Hz", pt->mime_type,
							           abr_f == stream->write_resampler ? "sound card" : "conference input", abr_rate);
						}
						break;
					}
					abr_f = (abr_f->desc->noutputs > 0 && abr_f->outputs && abr_f->outputs[0])
					            ? abr_f->outputs[0]->next.filter
					            : NULL;
				}
			}
			ms_filter_preprocess(stream->ms.decoder, stream->ms.sessions.ticker);
			stream->ms.current_pt = pt;
			return;"""),
]

# ABRATEL_SDK_PULAR=2 (so para medir no CI o "antes" do ajuste 2): aplica so o ajuste 1
import os
PULAR_2 = os.environ.get("ABRATEL_SDK_PULAR", "") == "2"
erros = 0
for rel, antes, depois in AJUSTES:
    if PULAR_2 and rel.startswith("mediastreamer2/"):
        print("PULADO (ABRATEL_SDK_PULAR=2): %s" % rel)
        continue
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
