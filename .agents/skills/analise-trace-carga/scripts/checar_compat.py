#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Pre-filtro de compatibilidade com o nivel de compat da PRODUCAO  (TEMPORARIO: remover quando a producao subir de nivel).

Criterio do time: nenhuma GMUD sobe com comando que nao funcione no nivel de compatibilidade da producao.
Contexto atual: STG e producao rodam SQL Server 2019 (motor 15). STG em compat 150; bancos principais da
producao (Cosmos_v14b, CosmosFL) em compat 100.

COMO LER: como o motor e o mesmo, a versao do motor nao e o problema; o que difere e o NIVEL DE COMPAT.
- Confirmado na documentacao: STRING_SPLIT e OPENJSON exigem compat >= 130.
- Provavel (relatos/fontes de terceiros): a linguagem do SQL Server 2012 (OFFSET/FETCH, TRY_CONVERT, DATEFROMPARTS,
  LAG/LEAD etc.) exige compat >= 110. A documentacao diz que sintaxe nova em geral nao e controlada pelo nivel,
  salvo excecoes; por isso estes achados sao 'provaveis' e devem ser CONFIRMADOS executando em compat 100.
- Recursos do SQL Server 2022 nao existem no motor 2019.
- AUSENCIA DE ACHADO NAO PROVA COMPATIBILIDADE. A confirmacao (opcional) e o desenvolvedor executar o comando num banco em
  compat 100 (opcional; o fluxo atual apenas SINALIZA ao desenvolvedor).

Uso:
  python checar_compat.py script_gmud.sql [outro.sql ...]
  python checar_compat.py --trace NOVO.xml                       # varre as queries do arquivo da procedure
  python checar_compat.py script.sql --motor-producao 2019 --compat-producao 100

Saida: relatorio em Markdown; codigo de saida 1 se houver achados (util em esteira/CI).
"""
import argparse, re, sys

# nivel do motor (equivalente ao compat padrao da versao)
MOTORES = {"2008": 100, "2008r2": 100, "2012": 110, "2014": 120, "2016": 130, "2017": 140,
           "2019": 150, "2022": 160, "2025": 170}
NOME_VERSAO = {100: "SQL Server 2008 R2", 110: "SQL Server 2012", 120: "SQL Server 2014", 130: "SQL Server 2016",
               140: "SQL Server 2017", 150: "SQL Server 2019", 160: "SQL Server 2022", 170: "SQL Server 2025"}

# (nome, regex, nivel do motor que introduziu, nivel de compat minimo exigido ou None, confianca da dependencia)
F = re.IGNORECASE
RECURSOS = [
    # ---- SQL Server 2012 (110)
    ("OFFSET ... ROWS (paginacao)", r"\bOFFSET\s+[\w@\(\)\+\-\*/ ]+?\s+ROWS?\b", 110, 110, 'prov'),
    ("IIF()", r"\bIIF\s*\(", 110, 110, 'prov'), ("CHOOSE()", r"\bCHOOSE\s*\(", 110, 110, 'prov'),
    ("CONCAT()", r"\bCONCAT\s*\(", 110, 110, 'prov'), ("FORMAT()", r"\bFORMAT\s*\(", 110, 110, 'prov'),
    ("TRY_CONVERT()", r"\bTRY_CONVERT\s*\(", 110, 110, 'prov'), ("TRY_CAST()", r"\bTRY_CAST\s*\(", 110, 110, 'prov'),
    ("TRY_PARSE() / PARSE()", r"\b(?:TRY_)?PARSE\s*\(", 110, 110, 'prov'), ("EOMONTH()", r"\bEOMONTH\s*\(", 110, 110, 'prov'),
    ("DATEFROMPARTS() e similares", r"\b(?:DATE|DATETIME|DATETIME2|SMALLDATETIME|TIME|DATETIMEOFFSET)FROMPARTS\s*\(", 110, 110, 'prov'),
    ("THROW", r"\bTHROW\b", 110, 110, 'prov'),
    ("SEQUENCE / NEXT VALUE FOR", r"\bNEXT\s+VALUE\s+FOR\b|\bCREATE\s+SEQUENCE\b", 110, 110, 'prov'),
    ("LAG/LEAD/FIRST_VALUE/LAST_VALUE", r"\b(?:LAG|LEAD|FIRST_VALUE|LAST_VALUE)\s*\(", 110, 110, 'prov'),
    ("PERCENTILE_CONT/DISC, CUME_DIST, PERCENT_RANK", r"\b(?:PERCENTILE_CONT|PERCENTILE_DISC|CUME_DIST|PERCENT_RANK)\s*\(", 110, 110, 'prov'),
    ("WITH RESULT SETS", r"\bWITH\s+RESULT\s+SETS\b", 110, 110, 'prov'),
    ("Janela com ROWS/RANGE (frame)", r"\b(?:ROWS|RANGE)\s+(?:BETWEEN|UNBOUNDED|CURRENT\s+ROW)\b", 110, 110, 'prov'),
    ("HASHBYTES SHA2_256/SHA2_512", r"\bSHA2_(?:256|512)\b", 110, 110, 'prov'),
    ("COLUMNSTORE", r"\bCOLUMNSTORE\b", 110, 110, 'prov'),
    # ---- SQL Server 2014 (120)
    ("In-Memory OLTP / DURABILITY", r"\bMEMORY_OPTIMIZED\s*=|\bDELAYED_DURABILITY\b", 120, None, None),
    # ---- SQL Server 2016 (130)
    ("STRING_SPLIT()", r"\bSTRING_SPLIT\s*\(", 130, 130, 'doc'), ("OPENJSON()", r"\bOPENJSON\s*\(", 130, 130, 'doc'),
    ("STRING_ESCAPE()", r"\bSTRING_ESCAPE\s*\(", 130, None, None),
    ("Funcoes JSON (JSON_VALUE/JSON_QUERY/JSON_MODIFY/ISJSON)", r"\b(?:JSON_VALUE|JSON_QUERY|JSON_MODIFY|ISJSON)\s*\(", 130, None, None),
    ("FOR JSON", r"\bFOR\s+JSON\b", 130, None, None),
    ("DROP ... IF EXISTS", r"\bDROP\s+\w+\s+IF\s+EXISTS\b", 130, None, None),
    ("DATEDIFF_BIG()", r"\bDATEDIFF_BIG\s*\(", 130, None, None), ("AT TIME ZONE", r"\bAT\s+TIME\s+ZONE\b", 130, None, None),
    ("COMPRESS()/DECOMPRESS()", r"\b(?:COMPRESS|DECOMPRESS)\s*\(", 130, None, None),
    ("SESSION_CONTEXT()", r"\bSESSION_CONTEXT\s*\(", 130, None, None),
    ("Tabelas temporais (SYSTEM_TIME)", r"\bFOR\s+SYSTEM_TIME\b|\bSYSTEM_VERSIONING\b", 130, None, None),
    ("CREATE OR ALTER", r"\bCREATE\s+OR\s+ALTER\b", 130, None, None),
    ("OPTION (USE HINT ...)", r"\bUSE\s+HINT\s*\(", 130, None, None),
    # ---- SQL Server 2017 (140)
    ("TRIM()", r"\bTRIM\s*\(", 140, None, None), ("STRING_AGG()", r"\bSTRING_AGG\s*\(", 140, None, None),
    ("CONCAT_WS()", r"\bCONCAT_WS\s*\(", 140, None, None), ("TRANSLATE()", r"\bTRANSLATE\s*\(", 140, None, None),
    # ---- SQL Server 2019 (150)
    ("APPROX_COUNT_DISTINCT()", r"\bAPPROX_COUNT_DISTINCT\s*\(", 150, None, None),
    # ---- SQL Server 2022 (160)
    ("GREATEST()/LEAST()", r"\b(?:GREATEST|LEAST)\s*\(", 160, None, None),
    ("DATETRUNC()/DATE_BUCKET()/GENERATE_SERIES()", r"\b(?:DATETRUNC|DATE_BUCKET|GENERATE_SERIES)\s*\(", 160, None, None),
    ("IS [NOT] DISTINCT FROM", r"\bIS\s+(?:NOT\s+)?DISTINCT\s+FROM\b", 160, None, None),
]
RECURSOS_RE = [(n, re.compile(p, F), motor, compat, conf) for n, p, motor, compat, conf in RECURSOS]


def limpar_sql(t, comentarios_linha=True):
    """Troca comentarios e literais de string por espacos (preserva quebras de linha e posicoes).
    comentarios_linha=False: nao trata '--' como comentario (texto do trace vem em linha unica: o '--' engoliria o resto)."""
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
            out.append("".join(ch if ch == "\n" else " " for ch in t[i:j + 1])); i = j + 1
        elif t.startswith("/*", i):
            j = t.find("*/", i + 2); j = n if j < 0 else j + 2
            out.append("".join(ch if ch == "\n" else " " for ch in t[i:j])); i = j
        elif comentarios_linha and t.startswith("--", i):
            j = t.find("\n", i); j = n if j < 0 else j
            out.append(" " * (j - i)); i = j
        else:
            out.append(c); i += 1
    return "".join(out)


def varrer_texto(texto, nivel_motor=150, compat_prod=100, linha_unica=False):
    """Devolve lista de achados: (linha, recurso, motivo)."""
    limpo = limpar_sql(texto, comentarios_linha=not linha_unica)
    achados, vistos = [], set()
    for nome, rx, motor_min, compat_min, conf in RECURSOS_RE:
        for m in rx.finditer(limpo):
            linha = limpo.count("\n", 0, m.start()) + 1
            if motor_min > nivel_motor:
                motivo = "indisponivel no motor de producao (introduzido no %s)" % NOME_VERSAO.get(motor_min, str(motor_min))
            elif compat_min and compat_min > compat_prod:
                if conf == "doc":
                    motivo = "exige compat >= %d (documentacao); producao = %d" % (compat_min, compat_prod)
                else:
                    motivo = ("PROVAVEL: exige compat >= %d (fontes de terceiros; confirmar executando em compat %d)"
                              % (compat_min, compat_prod))
            else:
                continue
            if (nome, linha) not in vistos:
                vistos.add((nome, linha)); achados.append((linha, nome, motivo))
    return sorted(achados)


def ler_texto(caminho):
    bruto = open(caminho, "rb").read()
    for enc in ("utf-8-sig", "utf-16", "cp1252"):
        try:
            return bruto.decode(enc)
        except Exception:
            continue
    return bruto.decode("latin-1")


def main():
    ap = argparse.ArgumentParser(description="Checagem de compatibilidade com a producao (TEMPORARIO)")
    ap.add_argument("arquivos", nargs="*", help="scripts .sql da GMUD")
    ap.add_argument("--trace", help="arquivo gerado pela procedure (.xml/.json): varre as queries")
    ap.add_argument("--motor-producao", default="2019", choices=sorted(MOTORES), help="versao do MOTOR de producao")
    ap.add_argument("--compat-producao", type=int, default=100, help="nivel de compatibilidade em producao")
    a = ap.parse_args()
    motor, compat = MOTORES[a.motor_producao], a.compat_producao

    s = "# Checagem de compatibilidade com producao (TEMPORARIO)\n\n"
    s += "Producao: motor %s, compat %d. Pre-filtro por padroes de texto (falso positivo/negativo possivel). Ausencia de achado NAO prova compatibilidade: confirme executando em compat %d.\n\n" % (a.motor_producao, compat, compat)
    total = 0
    for caminho in a.arquivos:
        ach = varrer_texto(ler_texto(caminho), motor, compat)
        total += len(ach)
        s += "## %s\n\n" % caminho
        s += ("Nenhum achado.\n\n" if not ach else
              "| Linha | Recurso | Motivo |\n|---|---|---|\n" + "".join("| %d | %s | %s |\n" % x for x in ach) + "\n")
    if a.trace:
        from analisar_trace import carregar, agrupar
        d, _ = carregar(a.trace)
        s += "## Queries de %s\n\n" % a.trace
        linhas = []
        for g in agrupar(d["queries"]):
            for _, nome, motivo in varrer_texto(g["texto"], motor, compat, linha_unica=True):
                linhas.append("| %s | %s | %s |\n" % (g["texto"][:70].replace("|", "/") + "...", nome, motivo))
        total += len(linhas)
        s += ("Nenhum achado nas queries do trace.\n\n" if not linhas else
              "| Query | Recurso | Motivo |\n|---|---|---|\n" + "".join(linhas) + "\n")
        s += "_Limite: o arquivo traz so os primeiros 4.000 caracteres de cada query._\n\n"
    if not a.arquivos and not a.trace:
        ap.error("informe arquivos .sql e/ou --trace")
    s += "**Resultado: %s**\n" % ("%d achado(s): GMUD nao deve subir ate corrigir." % total if total else "sem achados.")
    sys.stdout.write(s)
    sys.exit(1 if total else 0)


if __name__ == "__main__":
    main()
