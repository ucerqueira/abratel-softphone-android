#!/usr/bin/env python3
"""Registrar SIP de mentira para o teste no emulador (.github/abratel-emulador.sh): UDP, autenticação Digest MD5.
Só responde REGISTER (401 com desafio; 200 quando a resposta bate com a senha do teste) e OPTIONS (200); o resto 404.
Não é servidor de verdade: não completa chamada. Uso: abratel-sip-teste.py PORTA USUARIO SENHA ARQUIVO_DE_LOG
"""
import hashlib
import re
import socket
import sys
import time

porta, usuario, senha, arquivo = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
REALM = "teste-abratel"
NONCE = hashlib.md5(str(time.time()).encode()).hexdigest()


def md5(texto):
    return hashlib.md5(texto.encode()).hexdigest()


def registra(linha):
    with open(arquivo, "a", encoding="utf-8") as f:
        f.write(time.strftime("%H:%M:%S ") + linha + "\n")


def cabecalhos(texto, nome):
    return re.findall(r"(?im)^%s[ \t]*:[ \t]*(.*?)\r?$" % nome, texto)


def resposta(pedido, codigo, motivo, extras=()):
    linhas = ["SIP/2.0 %d %s" % (codigo, motivo)]
    for nome in ("Via", "From", "To", "Call-ID", "CSeq"):
        for valor in cabecalhos(pedido, nome):
            if nome == "To" and "tag=" not in valor:
                valor += ";tag=abratelteste"
            linhas.append("%s: %s" % (nome, valor))
    linhas.extend(extras)
    linhas.append("Content-Length: 0")
    return ("\r\n".join(linhas) + "\r\n\r\n").encode()


def autenticado(pedido, metodo):
    for valor in cabecalhos(pedido, "Authorization"):
        campos = dict((k.lower(), v.strip('"')) for k, v in re.findall(r'(\w+)=("[^"]*"|[^,\s]+)', valor))
        if campos.get("username") != usuario or campos.get("nonce") != NONCE:
            continue
        ha1 = md5("%s:%s:%s" % (usuario, REALM, senha))
        ha2 = md5("%s:%s" % (metodo, campos.get("uri", "")))
        if campos.get("qop"):
            esperado = md5("%s:%s:%s:%s:%s:%s" % (ha1, NONCE, campos.get("nc", ""), campos.get("cnonce", ""), campos["qop"], ha2))
        else:
            esperado = md5("%s:%s:%s" % (ha1, NONCE, ha2))
        return campos.get("response") == esperado
    return False


s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("0.0.0.0", porta))
registra("registrar de teste ouvindo em UDP %d (usuario %s)" % (porta, usuario))
while True:
    dados, origem = s.recvfrom(65535)
    pedido = dados.decode("utf-8", "replace")
    if len(pedido.strip()) == 0 or pedido.startswith("SIP/2.0"):
        continue
    metodo = pedido.split(" ", 1)[0]
    de = (cabecalhos(pedido, "From") or [""])[0]
    de = re.sub(r";tag=.*", "", de)
    if metodo == "REGISTER":
        contato = (cabecalhos(pedido, "Contact") or [""])[0]
        expira = (cabecalhos(pedido, "Expires") or ["3600"])[0]
        m = re.search(r"expires=(\d+)", contato)
        if m:
            expira = m.group(1)
        tem_push = "pn-prid" in pedido or "pn-provider" in pedido or "pn-tok" in pedido or "app-id" in pedido
        if not cabecalhos(pedido, "Authorization"):
            registra("REGISTER de %s sem credencial -> 401 (desafio)" % de)
            s.sendto(resposta(pedido, 401, "Unauthorized", ['WWW-Authenticate: Digest realm="%s", nonce="%s", algorithm=MD5' % (REALM, NONCE)]), origem)
        elif autenticado(pedido, "REGISTER"):
            registra("REGISTER de %s senha confere -> 200 OK (expires %s, parametros de push no Contact: %s)" % (de, expira, "SIM" if tem_push else "nao"))
            s.sendto(resposta(pedido, 200, "OK", ["Contact: %s" % contato, "Expires: %s" % expira]), origem)
        else:
            registra("REGISTER de %s senha NAO confere -> 403" % de)
            s.sendto(resposta(pedido, 403, "Forbidden"), origem)
    elif metodo == "OPTIONS":
        s.sendto(resposta(pedido, 200, "OK"), origem)
    elif metodo == "ACK":
        pass
    else:
        registra("%s de %s -> 404" % (metodo, de))
        s.sendto(resposta(pedido, 404, "Not Found"), origem)
