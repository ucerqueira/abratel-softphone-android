#!/usr/bin/env python3
"""Servidor SIP + portal de mentira para o teste do emulador (.github/abratel-emulador.sh), build 68.
Adaptado do abratel-sip-fake.py do Windows (abratel-softphone-desktop). Nao e usado no produto.

Uso: abratel-sip-fake.py PORTA_SIP PORTA_HTTP ARQUIVO_DE_LOG [IP_NO_SDP]

SIP (UDP):
  REGISTER  autenticacao Digest MD5 de verdade (realm "asterisk"): 401 com desafio; 200 so quando a resposta confere
            com a senha ATUAL do usuario (GET /senha troca a senha, como o portal faz ao gerar outra ativacao); senao 403.
  INVITE    sem senha; o numero discado escolhe a resposta:
              4910  Opus + PCMU na resposta e o servidor MANDA PCMU (tom de 400 Hz): codec ASSIMETRICO, como o PABX
              4005  so PCMU (tom de 700 Hz): o audio que o app manda chega em PCMU e o tom e medido aqui
              4486  toca (180) e 3 s depois responde 486 Busy Here (nao atende)
              4480  toca 6 s e responde 480 (ninguem atendeu: tempo esgotado no PABX)
              4999  so toca, ate o app desistir (CANCEL -> 487)
              4006  so PCMU (tom de 1000 Hz): terceira ponta da conferencia
              outro so PCMU (tom de 400 Hz)
            re-INVITE (espera / volta / conferencia): 200 na hora, respeitando a direcao (sendonly -> recvonly).
  RTP       simetrico: responde para o endereco de onde o audio do app chega (o emulador fica atras de NAT).
            O PCMU recebido e decodificado e o tom e medido pelo periodo (GET /audio).

HTTP:
  GET  /token?t=<64 hex>&usuario=928_app&senha=...&atraso=<s>&nome=...   cria um link de ativacao de mentira
  GET  /app/sp/<64 hex>   XML de ativacao como o do portal (auth_info_0 com ha1 + proxy_0); 3 entregas, depois 410;
                           token desconhecido: 410
  GET  /senha?usuario=928_app&v=...   senha que o REGISTER passa a exigir
  GET  /desligar          o servidor desliga (BYE) as chamadas em curso (?destino=4006: so essa)
  GET  /audio             JSON por chamada: destino, modo, Hz do tom recebido (pelo periodo), pacotes
  GET  /estado            JSON: registros aceitos / recusados, chamadas, direcoes vistas nos re-INVITE
  POST /app/suporte?atraso=<s>   recebe o formulario de Suporte (nunca o portal de verdade) e lista os anexos
"""
import base64
import gzip
import hashlib
import http.server
import json
import math
import random
import re
import socket
import sys
import threading
import time
import urllib.parse

PORTA_SIP, PORTA_HTTP, ARQUIVO = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
IP_SDP = sys.argv[4] if len(sys.argv) > 4 else "10.0.2.2"
REALM = "asterisk"
NONCE = hashlib.md5(str(time.time()).encode()).hexdigest()
TRAVA = threading.Lock()

senhas = {}       # usuario -> senha exigida no REGISTER
tokens = {}       # token -> {usuario, senha, atraso, nome, entregas}
contadores = {"registro_ok": 0, "registro_recusado": 0, "suporte": 0}
ultimo_registro = {"usuario": "", "resultado": "", "quando": 0}
suportes = []
direcoes = []


def registra(linha):
    with TRAVA:
        with open(ARQUIVO, "a", encoding="utf-8") as f:
            f.write(time.strftime("%H:%M:%S ") + linha + "\n")


def md5(texto):
    return hashlib.md5(texto.encode()).hexdigest()


sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.bind(("0.0.0.0", PORTA_SIP))

# ---------------------------------------------------------------------------------------------------------- audio


def _ulaw(sample):
    BIAS, CLIP = 0x84, 32635
    sign = 0x80 if sample < 0 else 0
    sample = min(abs(sample), CLIP) + BIAS
    exp, mask = 7, 0x4000
    while exp > 0 and not (sample & mask):
        exp -= 1
        mask >>= 1
    mant = (sample >> (exp + 3)) & 0x0F
    return ~(sign | (exp << 4) | mant) & 0xFF


def _ulaw_lin(u):
    u = ~u & 0xFF
    t = (((u & 0x0F) << 3) + 0x84) << ((u & 0x70) >> 4)
    return (0x84 - t) if (u & 0x80) else (t - 0x84)


ULAW_LIN = [_ulaw_lin(i) for i in range(256)]


def tom_hz_periodo(st):
    """Frequencia do tom pelo PERIODO (mediana do intervalo entre cruzamentos por zero) no ultimo segundo de PCMU
    recebido; 0 = silencio / sem audio. Nao se engana com audio acelerado em rajadas."""
    am = list(st.get("amostras") or [])
    if len(am) < 4000:
        return 0
    pico = max(abs(x) for x in am)
    if pico < 300:
        return 0
    lim = pico * 0.15
    ints, sinal, ultimo = [], 0, None
    for i, x in enumerate(am):
        novo = 1 if x > lim else (-1 if x < -lim else 0)
        if novo and novo != sinal:
            if sinal and ultimo is not None:
                ints.append(i - ultimo)
            sinal, ultimo = novo, i
    ints = [d for d in ints if d < 400]
    if len(ints) < 20:
        return 0
    ints.sort()
    med = ints[len(ints) // 2]
    return int(round(8000.0 / (2 * med))) if med > 0 else 0


MODOS = {"4910": ("opus+assim", 400), "4005": ("pcmu", 700), "4006": ("pcmu", 1000), "4486": ("ocupado", 0),
         "4480": ("naoatende", 0), "4999": ("tocando", 0)}
tocando = {}  # Call-ID -> (addr, lines) dos INVITE que so tocam (4999), para responder 487 ao CANCEL
PADRAO = ("pcmu", 400)
estado = {}     # porta RTP -> estado da chamada
chamadas = {}   # Call-ID -> porta RTP
RTP_SOCKS = {}
proxima_porta = [40000]


def rtp_listener(port, rtp):
    while True:
        try:
            data, origem = rtp.recvfrom(4096)
        except OSError:
            continue
        st = estado.get(port)
        if st is None or len(data) < 12 or (data[0] >> 6) != 2:
            continue
        st["origem"] = origem  # RTP simetrico
        pt = data[1] & 0x7F
        st["audio"][pt] = st["audio"].get(pt, 0) + 1
        if pt == 0:
            am = st.setdefault("amostras", [])
            am.extend(ULAW_LIN[b] for b in data[12:])
            if len(am) > 8000:
                del am[:len(am) - 8000]
            if st["audio"][0] % 250 == 0:
                registra("TOM recebido do app [%s destino=%s]: ~%s Hz pelo periodo (PCMU, ultimo segundo), pico %d" % (
                    st["modo"], st["destino"], tom_hz_periodo(st), max(abs(x) for x in am)))


def rtp_sender(port, st, hz):
    seq, ts, ssrc = random.randint(0, 65535), random.randint(0, 1 << 30), random.randint(1, 1 << 30)
    n = 0
    proximo = time.time()
    while estado.get(port) is st:
        dest = st.get("origem") or st.get("dest")
        sk = RTP_SOCKS.get(port)
        if dest and sk:
            carga = bytes(_ulaw(int(6000 * math.sin(2 * math.pi * hz * (n + i) / 8000))) for i in range(160))
            pkt = bytes([0x80, 0]) + seq.to_bytes(2, "big") + ts.to_bytes(4, "big") + ssrc.to_bytes(4, "big") + carga
            try:
                sk.sendto(pkt, dest)
            except OSError:
                pass
        n += 160
        seq = (seq + 1) & 0xFFFF
        ts = (ts + 160) & 0xFFFFFFFF
        proximo += 0.02
        time.sleep(max(0.0, proximo - time.time()))


def resumo(call_id):
    port = chamadas.pop(call_id, None)
    st = estado.get(port)
    if st is None or st["call_id"] != call_id:
        return
    audio = ", ".join("PT %d x %d" % (k, v) for k, v in sorted(st["audio"].items())) or "nenhum"
    registra("RESUMO [%s] destino=%s; audio recebido: %s; tom PCMU ~%d Hz pelo periodo" % (
        st["modo"], st["destino"], audio, tom_hz_periodo(st)))
    st["fim"] = True
    estado.pop(port, None)
    encerradas.append({"destino": st["destino"], "modo": st["modo"], "hzp": tom_hz_periodo(st), "pcmu": st["audio"].get(0, 0)})


encerradas = []


def desligar_todas(destino=None):
    """O servidor desliga (BYE) todas as chamadas em curso (ou so a do destino dado): o teste nao depende de tocar na
    tela da chamada."""
    n = 0
    for st in list(estado.values()):
        if destino and st["destino"] != destino:
            continue
        para = st["para"] if "tag=" in st["para"] else st["para"] + ";tag=abratelci"
        msg = "\r\n".join([
            "BYE %s SIP/2.0" % st["contato"],
            "Via: SIP/2.0/UDP %s:%d;branch=z9hG4bKbye%d;rport" % (IP_SDP, PORTA_SIP, random.randint(100000, 999999)),
            "Max-Forwards: 70",
            "From: %s" % para,
            "To: %s" % st["de"],
            "Call-ID: %s" % st["call_id"],
            "CSeq: 100 BYE",
            "Content-Length: 0",
        ]) + "\r\n\r\n"
        sock.sendto(msg.encode(), st["addr"])
        registra("BYE enviado pelo servidor para a chamada %s" % st["destino"])
        resumo(st["call_id"])
        n += 1
    return n

# ------------------------------------------------------------------------------------------------------------ SIP


def headers_of(text):
    head = text.split("\r\n\r\n", 1)[0].split("\r\n")
    return head[0], head[1:]


def header(lines, *names):
    for l in lines:
        if l.split(":", 1)[0].strip().lower() in names:
            return l.split(":", 1)[1].strip()
    return ""


def reply(addr, code, reason, lines, extra=None, body=""):
    out = ["SIP/2.0 %d %s" % (code, reason)]
    for line in lines:
        name = line.split(":", 1)[0].strip().lower()
        if name in ("via", "v", "from", "f", "call-id", "i", "cseq"):
            out.append(line)
        elif name in ("to", "t"):
            out.append(line if "tag=" in line else line + ";tag=abratelci")
    out.extend(extra or [])
    out.append("Content-Length: %d" % len(body.encode()))
    sock.sendto(("\r\n".join(out) + "\r\n\r\n" + body).encode(), addr)


def autenticado(lines, metodo):
    """(usuario, True/False) conforme a resposta Digest; (None, False) sem Authorization."""
    valor = header(lines, "authorization")
    if not valor:
        return None, False
    campos = dict((k.lower(), v.strip('"')) for k, v in re.findall(r'(\w+)=("[^"]*"|[^,\s]+)', valor))
    usuario = campos.get("username", "")
    senha = senhas.get(usuario)
    if senha is None or campos.get("nonce") != NONCE:
        return usuario, False
    ha1 = md5("%s:%s:%s" % (usuario, REALM, senha))
    ha2 = md5("%s:%s" % (metodo, campos.get("uri", "")))
    if campos.get("qop"):
        esperado = md5("%s:%s:%s:%s:%s:%s" % (ha1, NONCE, campos.get("nc", ""), campos.get("cnonce", ""), campos["qop"], ha2))
    else:
        esperado = md5("%s:%s:%s" % (ha1, NONCE, ha2))
    return usuario, campos.get("response") == esperado


def answer_invite(addr, lines, text, first):
    call_id = header(lines, "call-id", "i")
    oferta = {}
    direcao = "sendrecv"
    ip_app, porta_app = None, None
    for l in text.split("\r\n"):
        if l.startswith("a=rtpmap:"):
            n, nome = l[9:].split(" ", 1)
            oferta[int(n)] = nome.strip().lower()
        elif l.strip() in ("a=sendonly", "a=recvonly", "a=inactive", "a=sendrecv"):
            direcao = l.strip()[2:]
        elif l.startswith("c=IN IP4 "):
            ip_app = l[9:].strip()
        elif l.startswith("m=audio "):
            porta_app = int(l.split()[1])

    def pt_de(prefixo):
        for n, nome in oferta.items():
            if nome.startswith(prefixo):
                return n
        return None

    novo = call_id not in chamadas
    destino = first.split(" ")[1].split(":", 1)[1].split("@")[0]
    if novo:
        modo, hz = MODOS.get(destino, PADRAO)
        if modo == "ocupado":
            registra("INVITE para %s: toca e responde 486 em 3 s (nao atende)" % destino)
            time.sleep(3)
            reply(addr, 486, "Busy Here", lines)
            return
        if modo == "naoatende":
            registra("INVITE para %s: toca 6 s e responde 480 (ninguem atende)" % destino)
            time.sleep(6)
            reply(addr, 480, "Temporarily Unavailable", lines)
            return
        if modo == "tocando":
            registra("INVITE para %s: so toca (quem desiste e o app, com CANCEL)" % destino)
            tocando[call_id] = (addr, lines)
            return
        if modo == "opus+assim" and pt_de("opus/48000") is None:
            registra("A OFERTA NAO TEM OPUS: atendendo %s com PCMU" % destino)
            modo = "pcmu"
        with TRAVA:
            porta = proxima_porta[0]
            proxima_porta[0] += 2
        rtp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        rtp.bind(("0.0.0.0", porta))
        RTP_SOCKS[porta] = rtp
        threading.Thread(target=rtp_listener, args=(porta, rtp), daemon=True).start()
        chamadas[call_id] = porta
        m_ct = re.search(r"<([^>]+)>", header(lines, "contact", "m"))
        estado[porta] = {"call_id": call_id, "modo": modo, "destino": destino, "audio": {}, "hz": hz, "addr": addr,
                         "de": header(lines, "from", "f"), "para": header(lines, "to", "t"),
                         "contato": m_ct.group(1) if m_ct else "sip:%s:%d" % addr}
        registra("INVITE para %s: modo %s, RTP na porta %d, oferta: %s" % (
            destino, modo, porta, ", ".join("%d=%s" % kv for kv in sorted(oferta.items()))))
    porta = chamadas[call_id]
    st = estado.get(porta)
    if st is None:
        reply(addr, 481, "Call Does Not Exist", lines)
        return
    modo = st["modo"]
    if ip_app and porta_app:
        st["dest"] = (ip_app, porta_app)
    tev = pt_de("telephone-event/8000") or 101
    if modo == "opus+assim":
        cod = pt_de("opus/48000")
        linhas = ["a=rtpmap:%d opus/48000/2" % cod, "a=fmtp:%d useinbandfec=1" % cod, "a=rtpmap:0 PCMU/8000"]
        pts = "%d 0 %d" % (cod, tev)
    else:
        linhas = ["a=rtpmap:0 PCMU/8000"]
        pts = "0 %d" % tev
    resposta_dir = {"sendonly": "recvonly", "recvonly": "sendonly", "inactive": "inactive"}.get(direcao, "sendrecv")
    sdp = "\r\n".join(["v=0", "o=ci 1 %d IN IP4 %s" % (int(time.time()), IP_SDP), "s=-", "c=IN IP4 %s" % IP_SDP, "t=0 0",
                        "m=audio %d RTP/AVP %s" % (porta, pts)] + linhas +
                       ["a=rtpmap:%d telephone-event/8000" % tev, "a=%s" % resposta_dir]) + "\r\n"
    if novo:
        time.sleep(2.5)
        threading.Thread(target=rtp_sender, args=(porta, st, st["hz"]), daemon=True).start()
        registra("ATENDIDA a chamada para %s (%s)" % (destino, modo))
    else:
        foco = "isfocus" in header(lines, "contact", "m")
        direcoes.append({"destino": st["destino"], "direcao": direcao, "conferencia": foco})
        registra("re-INVITE da chamada para %s: direcao %s%s" % (st["destino"], direcao, " (Contact com isfocus: conferencia)" if foco else ""))
    reply(addr, 200, "OK", lines, ["Contact: <sip:%s:%d>" % (IP_SDP, PORTA_SIP), "Content-Type: application/sdp"], sdp)


def sip_loop():
    registra("servidor SIP de teste ouvindo em UDP %d (realm %s)" % (PORTA_SIP, REALM))
    while True:
        try:
            data, addr = sock.recvfrom(65535)
        except OSError:
            continue
        text = data.decode(errors="replace")
        if not text.strip() or text.startswith("SIP/2.0"):
            continue
        first, lines = headers_of(text)
        method = first.split(" ", 1)[0]
        if method == "ACK":
            continue
        if method == "REGISTER":
            contact = [l for l in lines if l.lower().startswith(("contact:", "m:"))]
            usuario, ok = autenticado(lines, "REGISTER")
            if usuario is None:
                registra("REGISTER sem credencial -> 401 (desafio)")
                reply(addr, 401, "Unauthorized", lines, ['WWW-Authenticate: Digest realm="%s", nonce="%s", algorithm=MD5' % (REALM, NONCE)])
            elif ok:
                contadores["registro_ok"] += 1
                ultimo_registro.update(usuario=usuario, resultado="ok", quando=time.time())
                registra("REGISTER de %s: a senha CONFERE com a atual -> 200 OK" % usuario)
                reply(addr, 200, "OK", lines, contact + ["Expires: 600"])
            else:
                contadores["registro_recusado"] += 1
                ultimo_registro.update(usuario=usuario, resultado="recusado", quando=time.time())
                registra("REGISTER de %s: a senha NAO confere com a atual -> 403" % usuario)
                reply(addr, 403, "Forbidden", lines)
        elif method == "INVITE":
            if header(lines, "call-id", "i") not in chamadas:
                reply(addr, 180, "Ringing", lines, ["Contact: <sip:%s:%d>" % (IP_SDP, PORTA_SIP)])
            threading.Thread(target=answer_invite, args=(addr, lines, text, first), daemon=True).start()
        else:
            reply(addr, 200, "OK", lines)
            if method == "CANCEL" and header(lines, "call-id", "i") in tocando:
                a2, l2 = tocando.pop(header(lines, "call-id", "i"))
                reply(a2, 487, "Request Terminated", l2)
                registra("CANCEL recebido: o app desistiu da chamada que so tocava -> 487")
            if method in ("BYE", "CANCEL"):
                registra("%s recebido" % method)
                resumo(header(lines, "call-id", "i"))


# ----------------------------------------------------------------------------------------------------------- HTTP

XML = """<?xml version="1.0" encoding="UTF-8"?>
<config xmlns="http://www.linphone.org/xsds/lpconfig.xsd" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:schemaLocation="http://www.linphone.org/xsds/lpconfig.xsd lpconfig.xsd">
  <section name="sip">
    <entry name="default_proxy" overwrite="true">0</entry>
    <entry name="use_info" overwrite="true">0</entry>
    <entry name="use_rfc2833" overwrite="true">1</entry>
  </section>
  <section name="auth_info_0" overwrite="true">
    <entry name="username" overwrite="true">@USER@</entry>
    <entry name="userid" overwrite="true">@USER@</entry>
    <entry name="ha1" overwrite="true">@HA1@</entry>
    <entry name="realm" overwrite="true">@REALM@</entry>
    <entry name="domain" overwrite="true">@IP@</entry>
    <entry name="algorithm" overwrite="true">MD5</entry>
  </section>
  <section name="proxy_0" overwrite="true">
    <entry name="reg_proxy" overwrite="true">&lt;sip:@IP@:@PORTA@;transport=udp&gt;</entry>
    <entry name="reg_route" overwrite="true">&lt;sip:@IP@:@PORTA@;transport=udp&gt;</entry>
    <entry name="reg_identity" overwrite="true">"@NOME@" &lt;sip:@USER@@@IP@&gt;</entry>
    <entry name="realm" overwrite="true">@REALM@</entry>
    <entry name="reg_expires" overwrite="true">600</entry>
    <entry name="reg_sendregister" overwrite="true">1</entry>
    <entry name="publish" overwrite="true">0</entry>
    <entry name="dial_escape_plus" overwrite="true">0</entry>
    <entry name="push_notification_allowed" overwrite="true">0</entry>
    <entry name="remote_push_notification_allowed" overwrite="true">0</entry>
  </section>
  <section name="abratel" overwrite="true">
    <entry name="suporte_chave" overwrite="true">1111111111111111111111111111111111111111111111111111111111111111</entry>
    <entry name="teste_suporte_url" overwrite="true">http://@IP@:@HTTP@/app/suporte?atraso=6</entry>
  </section>
</config>
"""


class Portal(http.server.BaseHTTPRequestHandler):
    def _fim(self, code, body, tipo="application/json"):
        if not isinstance(body, bytes):
            body = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", tipo)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        q = dict((k, v[0]) for k, v in urllib.parse.parse_qs(u.query).items())
        if u.path == "/token":
            tokens[q["t"]] = {"usuario": q.get("usuario", "928_app"), "senha": q["senha"], "atraso": float(q.get("atraso", "0")),
                              "nome": q.get("nome", "928"), "entregas": 0}
            return self._fim(200, "ok", "text/plain")
        if u.path == "/senha":
            senhas[q.get("usuario", "928_app")] = q["v"]
            registra("SENHA do usuario %s trocada no servidor (o REGISTER passa a exigir a nova)" % q.get("usuario", "928_app"))
            return self._fim(200, "ok", "text/plain")
        if u.path == "/desligar":
            return self._fim(200, str(desligar_todas(q.get("destino"))), "text/plain")
        if u.path == "/audio":
            vivas = [{"destino": st["destino"], "modo": st["modo"], "hzp": tom_hz_periodo(st), "pcmu": st["audio"].get(0, 0),
                      "pacotes": sum(st["audio"].values())} for st in list(estado.values())]
            return self._fim(200, json.dumps({"vivas": vivas, "encerradas": encerradas}))
        if u.path == "/estado":
            return self._fim(200, json.dumps({"contadores": contadores, "ultimo_registro": ultimo_registro, "direcoes": direcoes,
                                              "suportes": suportes, "tokens": dict((t[:6], v["entregas"]) for t, v in tokens.items())}))
        m = re.match(r"^/app/sp/([0-9a-f]{64})$", u.path)
        if m:
            t = tokens.get(m.group(1))
            ua = self.headers.get("User-Agent")
            if t is None or t["entregas"] >= 3:
                registra("ATIVACAO GET /app/sp/%s... -> 410 (link desconhecido ou ja entregue 3 vezes) UA=%s" % (m.group(1)[:6], ua))
                return self._fim(410, "link vencido ou inválido — gere um novo QR code no portal", "text/plain; charset=utf-8")
            t["entregas"] += 1
            if t["atraso"]:
                time.sleep(t["atraso"])
            xml = (XML.replace("@USER@", t["usuario"]).replace("@HA1@", md5("%s:%s:%s" % (t["usuario"], REALM, t["senha"])))
                   .replace("@REALM@", REALM).replace("@IP@", IP_SDP).replace("@PORTA@", str(PORTA_SIP))
                   .replace("@HTTP@", str(PORTA_HTTP)).replace("@NOME@", t["nome"]))
            registra("ATIVACAO GET /app/sp/%s... -> 200 (entrega %d, usuario %s, slot pedido: %s) UA=%s" % (
                m.group(1)[:6], t["entregas"], t["usuario"], q.get("slot", "nenhum"), ua))
            return self._fim(200, xml, "application/xml; charset=utf-8")
        return self._fim(404, "nada aqui", "text/plain")

    def do_POST(self):
        u = urllib.parse.urlparse(self.path)
        q = dict((k, v[0]) for k, v in urllib.parse.parse_qs(u.query).items())
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n)
        if not u.path.startswith("/app/suporte"):
            return self._fim(404, "nada aqui", "text/plain")
        chegou = time.time()
        try:
            d = json.loads(raw.decode("utf-8"))
            anexos = []
            for a in d.get("anexos") or []:
                dado = base64.b64decode(a.get("conteudo") or "")
                item = {"nome": a.get("nome"), "bytes": len(dado)}
                if str(a.get("nome", "")).endswith(".gz"):
                    try:
                        texto = gzip.decompress(dado)
                        item["descompactado"] = len(texto)
                        item["comeca_em_linha"] = texto[:6] == b"===== "
                    except Exception as e:
                        item["erro"] = str(e)
                else:
                    item["tem_senha"] = b"ha1=" in dado and b"ha1=***" not in dado
                anexos.append(item)
            contadores["suporte"] += 1
            suportes.append({"corpo_bytes": n, "enviarConfig": d.get("enviarConfig"), "anexos": anexos,
                             "versao": (d.get("info") or {}).get("versao"), "mensagem": d.get("mensagem")})
            registra("SUPORTE recebido (%d bytes): versao=%s enviarConfig=%s anexos=%s" % (
                n, (d.get("info") or {}).get("versao"), d.get("enviarConfig"), json.dumps(anexos)))
        except Exception as e:
            registra("SUPORTE: corpo invalido: %s" % e)
            return self._fim(400, json.dumps({"ok": False, "erro": "corpo invalido"}))
        atraso = float(q.get("atraso", "0"))
        if atraso:
            time.sleep(max(0.0, atraso - (time.time() - chegou)))
        return self._fim(201, json.dumps({"ok": True, "numero": "CI-%d" % (6800 + contadores["suporte"])}))

    def log_message(self, *args):
        pass


class Servidor(http.server.ThreadingHTTPServer):
    daemon_threads = True


threading.Thread(target=sip_loop, daemon=True).start()
registra("portal de teste ouvindo em HTTP %d" % PORTA_HTTP)
Servidor(("0.0.0.0", PORTA_HTTP), Portal).serve_forever()
