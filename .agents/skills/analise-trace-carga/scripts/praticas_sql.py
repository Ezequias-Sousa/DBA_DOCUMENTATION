#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Detecta mas praticas de desempenho (e sinaliza compat 100) no TEXTO de queries, sem precisar do arquivo da procedure.
Util para analisar o resultado do Extended Events (consulta 3d do xe_rapido.sql) ou qualquer query/script.

Uso:
  python praticas_sql.py consulta1.sql [consulta2.sql ...]     # cada arquivo = uma query/script
  type consulta.sql | python praticas_sql.py -                  # le da entrada padrao
  python praticas_sql.py consulta.sql --compat-producao 100 --motor-producao 2019

Saida: relatorio em Markdown com, para cada arquivo, as mas praticas encontradas (por que prejudica e como corrigir)
e a sinalizacao de recursos que podem nao funcionar no compat da producao. Deteccao por texto: confirme no plano.
Somente biblioteca padrao do Python 3.8+. Requer analisar_trace.py e checar_compat.py na mesma pasta.
"""
import argparse, sys

from analisar_trace import detectar_praticas, PRATICAS
from checar_compat import varrer_texto, MOTORES


def tirar_comentarios(t):
    """Remove comentarios (-- e /* */) preservando os literais de string."""
    out, i, n = [], 0, len(t)
    while i < n:
        c = t[i]
        if c == "'":
            j = i + 1
            while j < n:
                if t[j] == "'" and j + 1 < n and t[j + 1] == "'":
                    j += 2; continue
                if t[j] == "'":
                    break
                j += 1
            out.append(t[i:j + 1]); i = j + 1
        elif t.startswith("/*", i):
            j = t.find("*/", i + 2); i = n if j < 0 else j + 2; out.append(" ")
        elif t.startswith("--", i):
            j = t.find("\n", i); i = n if j < 0 else j
        else:
            out.append(c); i += 1
    return "".join(out)


def ler(caminho):
    if caminho == "-":
        return sys.stdin.read()
    bruto = open(caminho, "rb").read()
    for enc in ("utf-8-sig", "utf-16", "cp1252"):
        try:
            return bruto.decode(enc)
        except Exception:
            continue
    return bruto.decode("latin-1")


def main():
    ap = argparse.ArgumentParser(description="Mas praticas de desempenho no texto de queries")
    ap.add_argument("arquivos", nargs="+")
    ap.add_argument("--motor-producao", default="2019", choices=sorted(MOTORES))
    ap.add_argument("--compat-producao", type=int, default=100)
    a = ap.parse_args()
    motor, compat = MOTORES[a.motor_producao], a.compat_producao

    s = "# Mas praticas de desempenho (deteccao por texto)\n\n"
    s += "Deteccao por padroes de texto: pode haver falso positivo/negativo. Confirme no plano de execucao antes de afirmar.\n\n"
    total = 0
    for caminho in a.arquivos:
        texto = ler(caminho)
        limpo = tirar_comentarios(texto)
        pr = detectar_praticas(limpo)
        total += len(pr)
        s += "## %s\n\n" % ("(entrada padrao)" if caminho == "-" else caminho)
        if not pr:
            s += "Nenhuma pratica de risco detectada.\n\n"
        for pid, det in pr:
            nome, sev, porque, corrige = PRATICAS[pid]
            s += "- **%s** [%s]%s\n  - Por que: %s.\n  - Como corrigir: %s.\n" % (
                nome, sev, (" (" + det + ")") if det else "", porque, corrige)
        if pr:
            s += "\n"
        comp = varrer_texto(limpo, motor, compat)
        s += "**Compat %d (sinalizacao ao desenvolvedor):** " % compat
        s += ("nenhum recurso sinalizado.\n\n" if not comp else
              "\n" + "".join("- linha %d: %s: %s\n" % x for x in comp) + "\n")
    sys.stdout.write(s)


if __name__ == "__main__":
    main()
