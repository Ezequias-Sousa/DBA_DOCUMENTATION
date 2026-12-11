#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Analise de trace de teste de carga (SQL Server) a partir do arquivo gerado por
dbo.usp_ResumoTraceCarga @RetornarJson = 1  (celula XML salva como .xml/.json).

Uso:
  python analisar_trace.py NOVO.xml                  # analise de um trace
  python analisar_trace.py NOVO.xml BASE.xml         # comparativo (BASE = antes, NOVO = depois)
  python analisar_trace.py NOVO.xml BASE.xml --saida relatorio.md --top 5

Somente biblioteca padrao do Python 3.8+.
Os numeros sao deterministicos; a interpretacao e o parecer ficam com o analista.
"""
import argparse, json, re, statistics, sys
from datetime import datetime, timedelta

try:                                    # verificador de compatibilidade com a producao (TEMPORARIO)
    from checar_compat import varrer_texto, MOTORES
except ImportError:                     # arquivo checar_compat.py ausente: a secao e omitida
    varrer_texto = None
    MOTORES = {"2019": 150}

EXTRAS = ()
INFRA_PADROES = ("set context_info", "sp_reset_connection")

# Nomes de aplicacao considerados genericos (padroes de driver/vazio). Criterio do time:
# a aplicacao deve definir um Application Name proprio na connection string. Ajuste conforme o padrao da empresa
# ou use --genericos "padrao1,padrao2" para acrescentar padroes (substring, sem diferenciar maiusculas).
GENERICOS = (".net sqlclient", ".net core", "core microsoft", "framework microsoft", "sqlclient",
             "data provider", "jdbc", "odbc", "ole db", "oledb", "ado.net", "jtds", "dotnet")
INTERATIVOS = ("management studio", "azure data studio", "sqlcmd")


def nome_generico(nome, extras=()):
    n = (nome or "").strip().lower()
    return n in ("", "(vazio)") or any(p in n for p in GENERICOS + tuple(extras))


# ----------------------------------------------------------------- leitura ---
def carregar(caminho):
    bruto = open(caminho, "rb").read()
    texto = None
    for enc in ("utf-8-sig", "utf-16", "utf-16-le", "cp1252"):
        try:
            t = bruto.decode(enc)
        except Exception:
            continue
        if "{" in t:
            texto = t
            break
    if texto is None:
        sys.exit("Nao consegui decodificar o arquivo: " + caminho)
    m = re.search(r"<\?x\s(.*)\s?\?>", texto, flags=re.S)   # instrucao de processamento XML
    corpo = m.group(1) if m else texto
    d = json.loads(corpo)
    avisos = []
    c = d.get("controle", {})
    for chave in ("queries", "cpu", "conversoes", "aplicacoes", "bancos"):
        if chave in c and len(d.get(chave, [])) != c[chave]:
            avisos.append("ARQUIVO INCOMPLETO: '%s' tem %d linhas, esperado %d (controle)."
                          % (chave, len(d.get(chave, [])), c[chave]))
    return d, avisos


def normalizar(amostra):
    t = amostra or ""
    t = re.sub(r"\s+", " ", t).strip()
    t = re.sub(r"^(exec\s+)?sp_executesql\s+N'", "", t, flags=re.I)
    t = re.sub(r"^/\*.*?\*/\s*", "", t)           # comentario inicial (ex.: tags do Datadog)
    t = t.replace("''", "'").strip()
    return t


def eh_infra(texto):
    t = texto.lower()
    return any(p in t[:60] for p in INFRA_PADROES) or re.fullmatch(r"select 1\s*;?", t) is not None


# ----------------------------------------------------------------- agrupar ---
def agrupar(queries):
    """Une variantes da mesma query (ex.: com e sem comentario do Datadog)."""
    grupos = {}
    for q in queries:
        txt = normalizar(q["Amostra"])
        chave = txt[:800].lower()
        g = grupos.setdefault(chave, dict(texto=txt, exec=0, cpu_total=0, leit_total=0, esc_total=0,
                                          dur_acum=0.0, dur_max=0.0, cpu_max=0, flags=set(),
                                          params="", hashes=[], primeira=None, ultima=None))
        n = q["Execucoes"]
        g["exec"] += n
        g["cpu_total"] += q["CPU_Total_ms"]
        g["leit_total"] += q["Leituras_Total"]
        g["esc_total"] += q["Escritas_Total"]
        g["dur_acum"] += q["Dur_Media_ms"] * n
        g["dur_max"] = max(g["dur_max"], q["Dur_Max_ms"])
        g["cpu_max"] = max(g["cpu_max"], q["CPU_Max_ms"])
        for f, nome in (("Usa_VarcharMax", "MAX"), ("Usa_Nvarchar4000", "nvarchar(4000)"),
                        ("Usa_Varchar8000", "varchar(8000)"), ("Usa_Nvarchar", "nvarchar(qualquer)")):
            if q.get(f):
                g["flags"].add(nome)
        if not g["params"] and q.get("Parametros_Amostra"):
            g["params"] = q["Parametros_Amostra"]
        g["hashes"].append(q["QueryHash"][:8])
        g["primeira"] = min(filter(None, [g["primeira"], q["Primeira_Exec"]]))
        g["ultima"] = max(filter(None, [g["ultima"], q["Ultima_Exec"]]))
    out = []
    for g in grupos.values():
        n = max(g["exec"], 1)
        g["cpu_exec"] = g["cpu_total"] / n
        g["leit_exec"] = g["leit_total"] / n
        g["dur_media"] = g["dur_acum"] / n
        g["infra"] = eh_infra(g["texto"])
        g["diag"] = diagnosticar(g)
        out.append(g)
    return out


def diagnosticar(g):
    d = []
    if g["cpu_exec"] >= 5 and g["cpu_exec"] > 1.5 * g["dur_media"]:
        d.append("CPU > duracao: plano paralelo provavel")
    if g["dur_media"] >= 10 and g["dur_media"] > 20 * max(g["cpu_exec"], 0.5):
        d.append("duracao >> CPU: tempo em espera (lock, log, I/O ou parada)")
    if g["leit_exec"] >= 10000:
        d.append("leituras altas por execucao: suspeita de varredura")
    return d


# --------------------------------------------------------------- formatacao ---
def num(v, casas=1):
    if isinstance(v, float) and casas == 0:
        v = round(v)
    if isinstance(v, int) or casas == 0:
        return "{:,}".format(int(v)).replace(",", ".")
    return "{:,.{c}f}".format(v, c=casas).replace(",", "X").replace(".", ",").replace("X", ".")


def tabela(cab, linhas):
    s = "| " + " | ".join(cab) + " |\n|" + "|".join(["---"] * len(cab)) + "|\n"
    for l in linhas:
        s += "| " + " | ".join(str(c) for c in l) + " |\n"
    return s + "\n"


def curto(t, n=90):
    t = t.replace("|", "\\|")
    return (t[:n] + "...") if len(t) > n else t


def pf(v):
    """percentual com virgula decimal"""
    return ("%.1f%%" % v).replace(".", ",")


def pct(a, b):
    return "n/a" if not b else ("%+.1f%%" % ((a / b - 1) * 100)).replace(".", ",")


def segundos(ini, fim):
    from datetime import datetime
    f = lambda s: datetime.fromisoformat(s[:23])
    return (f(fim) - f(ini)).total_seconds()


# ---------------------------------------------------------------- secoes ---
# ----- Catalogo de mas praticas (deteccao por TEXTO; heuristica: pode haver falso positivo/negativo) -----------
# (id, nome, severidade, por que prejudica, como corrigir)
PRATICAS = {
 "catchall": ("Filtro opcional com OR no parametro (catch-all)", "alta",
    "um unico plano precisa servir para parametro nulo e preenchido; o otimizador tende a escolher varredura e o plano fica instavel (parameter sniffing)",
    "filtrar por igualdade e tratar o caso opcional fora do predicado: OPTION (RECOMPILE), dois comandos (IF @p IS NULL ... ELSE ...) ou SQL dinamico parametrizado; materializar o filtro principal antes (ex.: tabela temporaria com indice)"),
 "funcao_coluna": ("Funcao aplicada na coluna em WHERE/ON/HAVING (nao-SARGable)", "alta",
    "envolver a coluna em funcao (ISNULL, CAST, CONVERT, UPPER, LTRIM, DATEPART...) impede seek no indice e forca varredura",
    "aplicar a funcao no parametro/constante e nao na coluna; para datas use intervalo (col >= @ini AND col < @fim); para ISNULL use (col = @p OR (col IS NULL AND @p IS NULL)) ou coluna computada indexada"),
 "like_esq": ("LIKE com curinga a esquerda", "alta",
    "LIKE '%texto' nao permite seek no indice e le a tabela/indice inteiro",
    "evitar curinga a esquerda; usar prefixo (LIKE 'texto%'), indice de texto completo (full-text) ou coluna auxiliar de busca"),
 "udf_escalar": ("Funcao escalar de usuario na query", "alta",
    "execucao linha a linha, impede paralelismo e esconde o custo real do plano",
    "substituir por expressao inline, funcao com valor de tabela inline (iTVF) ou join/APPLY; no SQL Server 2019 avaliar o recurso de inlining de UDF escalar (depende do nivel de compat do banco)"),
 "cursor_while": ("Cursor ou laco WHILE", "alta",
    "processamento linha a linha em vez de operacao baseada em conjunto",
    "reescrever como operacao em conjunto (JOIN/UPDATE ... FROM/MERGE) sempre que possivel"),
 "count_distinct": ("COUNT(*) sobre subconsulta com DISTINCT", "alta",
    "materializa e ordena/agrupa o conjunto so para contar",
    "usar COUNT(DISTINCT chave) ou, melhor, EXISTS/semi-join para eliminar a duplicidade vinda do join, em vez de DISTINCT sobre o resultado inteiro"),
 "distinct_join": ("SELECT DISTINCT combinado com JOIN", "media",
    "DISTINCT costuma compensar duplicidade criada pelo join; custa ordenacao/hash sobre todas as colunas",
    "eliminar a duplicidade na origem: trocar o join por EXISTS, agregar por chave antes do join ou revisar a cardinalidade do relacionamento"),
 "left_join": ("LEFT JOIN em excesso", "media",
    "joins opcionais por habito escondem relacionamentos obrigatorios, multiplicam linhas, limitam a reordenacao de joins e levam a DISTINCT",
    "usar INNER JOIN quando o relacionamento e obrigatorio (FK NOT NULL); manter LEFT JOIN so quando ha linhas sem correspondencia e a coluna da tabela opcional e usada"),
 "view": ("View usada como tabela", "media",
    "a view pode expandir joins escondidos ou outras views, piorando estimativas e leituras; o custo real nao aparece no texto da query",
    "consultar as tabelas base necessarias ou criar view enxuta (ou indexada); conferir no plano quais tabelas a view realmente toca"),
 "select_star": ("SELECT *", "media",
    "le colunas desnecessarias, aumenta I/O e rede e impede indices de cobertura",
    "listar apenas as colunas necessarias"),
 "not_in": ("NOT IN com subconsulta", "media",
    "semantica problematica com NULL e plano menos eficiente",
    "usar NOT EXISTS"),
 "union": ("UNION sem ALL", "media",
    "UNION remove duplicidades (ordenacao/hash) mesmo quando nao ha duplicidade possivel",
    "usar UNION ALL quando as partes nao se sobrepoem"),
 "count_exists": ("COUNT(*) usado so para testar existencia", "media",
    "conta todas as linhas para responder sim/nao",
    "usar EXISTS"),
 "offset": ("Paginacao com OFFSET/FETCH", "info",
    "o custo cresce com a pagina solicitada (descarta as linhas anteriores)",
    "para paginas profundas considerar paginacao por chave (keyset) e evitar COUNT total a cada pagina"),
 "nolock": ("NOLOCK em varias tabelas", "info",
    "leitura suja: pode ler dados nao confirmados, duplicar ou omitir linhas; nao e um ganho de desempenho garantido",
    "avaliar READ_COMMITTED_SNAPSHOT no banco e remover os hints; decisao de arquitetura"),
 "recompile": ("OPTION (RECOMPILE)", "info",
    "compila a cada execucao (custo de CPU) e o plano nao fica em cache (nao aparece na deteccao por plan cache)",
    "aceitavel para consultas pouco frequentes com filtros opcionais; em alta frequencia, preferir plano estavel/ indice adequado"),
 "diferente": ("Predicado de desigualdade (<> 0 / <> '')", "info",
    "desigualdade tem baixa seletividade e nao usa seek de forma eficiente",
    "preferir predicado positivo (IN/=) ou coluna indexada com filtro (indice filtrado)"),
}
_FUNCS = r"(?:CAST|CONVERT|ISNULL|COALESCE|UPPER|LOWER|LTRIM|RTRIM|TRIM|YEAR|MONTH|DAY|DATEPART|DATEDIFF|DATEADD|SUBSTRING|LEFT|RIGHT|REPLACE|FORMAT|STR|ROUND|ABS)"
_NAO_COLUNA = {"NULL", "DISTINCT", "CASE", "SELECT", "GETDATE", "SYSDATETIME", "DAY", "MONTH", "YEAR", "N"}


def _clausula(texto, pos):
    ult = None
    for m in re.finditer(r"\b(SELECT|FROM|WHERE|ON|GROUP\s+BY|ORDER\s+BY|HAVING|JOIN|SET|VALUES)\b", texto[:pos], flags=re.I):
        ult = m.group(1).upper().split()[0]
    return ult


def detectar_praticas(texto, flags=()):
    """Devolve lista de (id, detalhe). Heuristica por texto."""
    t = re.sub(r"/\*.*?\*/", " ", texto, flags=re.S)
    r, I = [], re.I
    # catch-all
    if (re.search(r"\(\s*@\w+\s+IS\s+NULL\s+OR\s+[\w.\[\]]+\s*(?:=|<>|>=|<=|>|<)\s*@\w+\s*\)", t, I)
            or re.search(r"\(\s*[\w.\[\]]+\s*(?:=|>=|<=)\s*@\w+\s+OR\s+@\w+\s+IS\s+NULL\s*\)", t, I)
            or re.search(r"=\s*ISNULL\s*\(\s*@\w+\s*,\s*[\w.]+\s*\)", t, I)):
        r.append(("catchall", ""))
    # funcao na coluna em WHERE/ON/HAVING
    achados = set()
    for m in re.finditer(r"\b(" + _FUNCS + r")\s*\(\s*([A-Za-z_]\w*(?:\.[A-Za-z_]\w*)?)\s*[,)\sA]", t, I):
        col = m.group(2)
        if col.upper() in _NAO_COLUNA or col.startswith("@"):
            continue
        if _clausula(t, m.start()) in ("WHERE", "ON", "HAVING"):
            achados.add("%s(%s)" % (m.group(1).upper(), col))
    if achados:
        r.append(("funcao_coluna", ", ".join(sorted(achados))[:120]))
    if re.search(r"\bLIKE\s+N?'%", t, I) or re.search(r"\bLIKE\s+N?'%'\s*\+", t, I):
        r.append(("like_esq", ""))
    if re.search(r"\b(?:\w+\.)?(?:fn_|udf_|fnc_|ufn_)\w+\s*\(", t, I):
        r.append(("udf_escalar", ""))
    if re.search(r"\bCURSOR\b", t, I) or re.search(r"\bWHILE\b", t, I):
        r.append(("cursor_while", ""))
    if re.search(r"COUNT\s*\(\s*\*\s*\)\s+FROM\s*\(\s*SELECT\s+DISTINCT", t, I):
        r.append(("count_distinct", ""))
    n_join = len(re.findall(r"\bJOIN\b", t, I))
    n_left = len(re.findall(r"\bLEFT\s+(?:OUTER\s+)?JOIN\b", t, I))
    if re.search(r"\bSELECT\s+DISTINCT\b", t, I) and n_join >= 1 and not any(x[0] == "count_distinct" for x in r):
        r.append(("distinct_join", "%d join(s)" % n_join))
    if n_left >= 3 or (n_join >= 3 and n_left / float(n_join) >= 0.6):
        r.append(("left_join", "%d de %d joins sao LEFT" % (n_left, n_join)))
    views = sorted(set(re.findall(r"\b(?:FROM|JOIN)\s+((?:[\w\[\]]*\.)*vw_\w+)", t, I)))
    if views:
        r.append(("view", ", ".join(v.split(".")[-1] for v in views)[:100]))
    if re.search(r"\bSELECT\s+(?:TOP\s*\(?\d+\)?\s+)?(?:DISTINCT\s+)?\*", t, I) or re.search(r",\s*\w+\.\*", t, I):
        r.append(("select_star", ""))
    if re.search(r"\bNOT\s+IN\s*\(\s*SELECT\b", t, I):
        r.append(("not_in", ""))
    if re.search(r"\bUNION\b(?!\s+ALL\b)", t, I):
        r.append(("union", ""))
    if re.search(r"\(\s*SELECT\s+COUNT\s*\(\s*\*\s*\)[^)]*\)\s*(?:>\s*0|<>\s*0|=\s*0)", t, I):
        r.append(("count_exists", ""))
    if re.search(r"\bOFFSET\s+[@\w]+\s+ROWS?\b", t, I):
        r.append(("offset", ""))
    if len(re.findall(r"\bNOLOCK\b", t, I)) >= 3:
        r.append(("nolock", "%d tabelas" % len(re.findall(r"\bNOLOCK\b", t, I))))
    if re.search(r"\bOPTION\s*\([^)]*\bRECOMPILE\b", t, I):
        r.append(("recompile", ""))
    if re.search(r"<>\s*(?:0\b|N?'')", t):
        r.append(("diferente", ""))
    return r


def nivel_custo(g):
    """Classifica o custo por execucao (pontos de partida; calibre com a experiencia dos testes)."""
    gatilhos = []
    if g["cpu_exec"] >= 100: gatilhos.append(("alta", "CPU/exec %s ms" % num(g["cpu_exec"], 0)))
    elif g["cpu_exec"] >= 20: gatilhos.append(("media", "CPU/exec %s ms" % num(g["cpu_exec"], 0)))
    if g["leit_exec"] >= 10000: gatilhos.append(("alta", "leituras/exec %s" % num(g["leit_exec"], 0)))
    elif g["leit_exec"] >= 1000: gatilhos.append(("media", "leituras/exec %s" % num(g["leit_exec"], 0)))
    if g["dur_media"] >= 1000: gatilhos.append(("alta", "duracao media %s ms" % num(g["dur_media"], 0)))
    elif g["dur_media"] >= 200: gatilhos.append(("media", "duracao media %s ms" % num(g["dur_media"], 0)))
    nivel = "alta" if any(n == "alta" for n, _ in gatilhos) else ("media" if gatilhos else "baixa")
    return nivel, "; ".join(x for _, x in gatilhos) or "dentro dos limites"


def janela_ativa(grupos):
    """Janela em que as queries de NEGOCIO realmente executaram (1a a ultima execucao).
    Pode ser bem menor que a janela do trace (que comeca quando o Profiler/XE e ligado)."""
    neg = [g for g in grupos if not g["infra"] and g.get("primeira") and g.get("ultima")]
    if not neg:
        return None
    f = lambda x: datetime.fromisoformat(str(x)[:23])
    return min(f(g["primeira"]) for g in neg), max(f(g["ultima"]) for g in neg)


def secao_resumo(d, grupos):
    r = d["resumo"]
    dur = segundos(r["Inicio_Trace"], r["Fim_Trace"])
    total_exec = sum(g["exec"] for g in grupos)
    s = "## Resumo do trace\n\n"
    ja = janela_ativa(grupos)
    linhas = [
        ["Tabela", r["Tabela"]],
        ["Janela do trace", "%s a %s (%d min %d s)" % (r["Inicio_Trace"][:19], r["Fim_Trace"][:19], dur // 60, dur % 60)],
    ]
    if ja:
        at = (ja[1] - ja[0]).total_seconds()
        linhas.append(["Atividade das queries de negocio", "%s a %s (%d min %d s)" % (
            ja[0].strftime("%H:%M:%S"), ja[1].strftime("%H:%M:%S"), at // 60, at % 60)])
    linhas += [
        ["Eventos no trace / RPC+batch concluidos", "%s / %s" % (num(r["Eventos"], 0), num(total_exec, 0))],
        ["CPU total (ms)", num(r["CPU_Total_ms"], 0)],
        ["Leituras logicas totais", num(r["Leituras_Total"], 0)],
        ["Historico de CPU do servidor cobre o teste?", r["RingBuffer_Cobre_Trace"]],
    ]
    s += tabela(["Item", "Valor"], linhas)
    neg = [g for g in grupos if not g["infra"]]
    if neg:
        top = max(neg, key=lambda g: g["exec"])
        base_s = (ja[1] - ja[0]).total_seconds() if ja and (ja[1] - ja[0]).total_seconds() > 0 else dur
        s += ("**Contexto do teste:** a query de negocio mais executada rodou %s vezes em %s min de atividade (cerca de %s por minuto; "
              "a taxa usa a janela de atividade, nao a janela do trace). "
              % (num(top["exec"], 0), num(base_s / 60, 1), num(top["exec"] / (base_s / 60.0), 0)))
        s += ("O parecer se baseia no custo por execucao e nas praticas detectadas; para dimensionar a producao, "
              "multiplique o custo por requisicao pelo volume esperado.")
        s += "\n\n"
    return s


def tags_apm(d):
    """Servico informado nas tags de APM (ex.: Datadog) dentro do texto das queries. Informativo."""
    achados = set()
    for q in d.get("queries", []):
        for m in re.finditer(r"ddps='{1,2}([^',\s]+)", q.get("Amostra", "")):
            achados.add(m.group(1))
    if not achados:
        return ""
    return ("_Servico nas tags de APM dentro das queries (informativo; NAO substitui o ApplicationName): %s._\n\n"
            % ", ".join(sorted(achados)))


def secao_aplicacao(d, extras):
    s = "## Aplicacao (ApplicationName)\n\n"
    if "aplicacoes" not in d:
        return s + ("Arquivo gerado por versao anterior da procedure (sem verificacao de ApplicationName): "
                    "nao foi possivel avaliar o nome da aplicacao. Rode a v5.\n\n") + tags_apm(d)
    if d.get("aplicacoes_info"):
        s += "_%s_\n\n" % d["aplicacoes_info"]
    apps = sorted(d["aplicacoes"], key=lambda a: a["Eventos"], reverse=True)
    if not apps:
        return s + "Sem dados de aplicacao no trace.\n\n" + tags_apm(d)
    linhas, ruins = [], []
    for a in apps:
        gen = bool(a.get("Generico")) or nome_generico(a["Aplicacao"], extras)
        interativa = any(p in a["Aplicacao"].lower() for p in INTERATIVOS)
        if gen:
            ruins.append(a["Aplicacao"])
        linhas.append([curto(a["Aplicacao"], 60), num(a["Eventos"], 0), num(a["CPU_Total_ms"], 0),
                       num(a["Leituras_Total"], 0),
                       "GENERICO (reprova)" if gen else ("sessao interativa (ignorar)" if interativa else "ok")])
    s += tabela(["Aplicacao", "Eventos RPC+batch", "CPU total (ms)", "Leituras", "Situacao"], linhas)
    if ruins:
        s += ("**Nome de aplicacao generico ou ausente:** " + ", ".join("`%s`" % r for r in ruins) +
              ". Sem nome proprio nao e possivel atribuir carga, CPU e planos a uma aplicacao no trace, nas DMVs e no "
              "plan cache. Criterio do time: reprova ate a aplicacao definir `Application Name` na connection string.\n\n")
    return s + tags_apm(d)


# ----- TEMPORARIO: remover (ou rodar com --sem-compat) quando a producao subir de nivel --------------
def achados_compat(grupos, nivel_motor, compat_prod):
    res = []
    for g in grupos:
        if g["infra"]:
            continue
        for _, nome, motivo in varrer_texto(g["texto"], nivel_motor, compat_prod, linha_unica=True):
            res.append((g, nome, motivo))
    return res


def secao_compat(grupos, nivel_motor, compat_prod, motor_nome):
    s = "## Sinalizacao de compatibilidade com a producao (compat 100)\n\n"
    s += ("Producao: motor %s, compat %d. Os achados abaixo **sinalizam ao desenvolvedor** recursos que podem nao funcionar no "
          "compat da producao. Varredura por texto: ausencia de achado nao prova compatibilidade, e nao e necessario rebaixar o "
          "STG: o desenvolvedor le a lista e confirma/corrige.\n\n" % (motor_nome, compat_prod))
    ach = achados_compat(grupos, nivel_motor, compat_prod)
    if not ach:
        return s + ("Nenhum recurso incompativel encontrado nas queries do trace (varredura por texto, so os primeiros "
                    "4.000 caracteres de cada query). **Rode tambem `checar_compat.py` nos scripts da GMUD.**\n\n")
    s += tabela(["Query", "Exec.", "Recurso", "Motivo"],
                [[curto(g["texto"], 60), num(g["exec"], 0), nome, motivo] for g, nome, motivo in ach])
    s += ("**Achados: %d (sinalizados ao desenvolvedor).** Rode tambem `checar_compat.py` nos scripts da GMUD "
          "(o trace so mostra o que rodou no teste).\n\n" % len(ach))
    return s


# ----- TEMPORARIO: nivel de compat dos bancos no teste (remover quando a producao subir de nivel) -----
def secao_bancos(d):
    s = "## Nivel de compatibilidade dos bancos (informativo)\n\n"
    if "bancos" not in d:
        return s + ("Arquivo de versao anterior da procedure (sem o nivel de compat dos bancos): nao foi possivel confirmar "
                    "em que nivel o teste rodou.\n\n")
    if d.get("bancos_info"):
        s += "_%s_\n\n" % d["bancos_info"]
    bancos = sorted(d["bancos"], key=lambda b: b["Eventos"], reverse=True)
    if not bancos:
        return s + "Sem dados de banco no trace.\n\n"
    linhas, div = [], []
    for b in bancos:
        nivel = b.get("Compat_Level")
        situ = "nao encontrado" if nivel is None else ("difere da producao" if b.get("Divergente") else "igual a producao")
        if b.get("Divergente"):
            div.append(b["Banco"])
        linhas.append([b["Banco"], num(b["Eventos"], 0), "n/d" if nivel is None else nivel,
                       b.get("Compat_Producao", "n/d"), situ])
    s += tabela(["Banco", "Eventos RPC+batch", "Compat no momento da coleta", "Compat producao", "Situacao"], linhas)
    s += "Coletado em %s: o nivel reflete a coleta, nao o momento do trace.\n\n" % d.get("gerado_em", "n/d")[:19]
    if div:
        s += ("Nota: os custos foram medidos com o banco em compat %s (producao: %s). Em compat menor o otimizador usa o estimador "
              "de cardinalidade legado e os planos podem diferir; este relatorio nao exige repetir o teste em outro nivel.\n\n"
              % (", ".join(sorted(set(str(b.get("Compat_Level")) for b in bancos if b.get("Divergente")))), bancos[0].get("Compat_Producao", "100")))
    return s


def secao_melhorias(grupos, d, top):
    s = "## Queries candidatas a melhoria (custo + mas praticas)\n\n"
    tot_cpu = sum(g["cpu_total"] for g in grupos) or 1
    tot_leit = sum(g["leit_total"] for g in grupos) or 1
    cand = []
    for g in grupos:
        if g["infra"]:
            continue
        nivel, motivo = nivel_custo(g)
        pr = detectar_praticas(g["texto"], g["flags"])
        graves = [p for p in pr if PRATICAS[p[0]][1] == "alta"]
        if nivel in ("alta", "media") or graves or g["flags"]:
            cand.append((g, nivel, motivo, pr))
    ordem = {"alta": 0, "media": 1, "baixa": 2}
    cand.sort(key=lambda x: (ordem[x[1]], -x[0]["cpu_total"]))
    if not cand:
        return s + "Nenhuma query acima dos limites de custo e sem pratica grave detectada.\n\n"
    s += ("Limites de custo por execucao (ponto de partida): CPU >= 100 ms ou leituras >= 10.000 ou duracao media >= 1.000 ms = "
          "prioridade alta; CPU >= 20 ms ou leituras >= 1.000 ou duracao >= 200 ms = media. A deteccao de mas praticas e por texto "
          "(so os primeiros 4.000 caracteres de cada query): confirme no plano antes de afirmar.\n\n")
    for i, (g, nivel, motivo, pr) in enumerate(cand[:max(top, 8)], 1):
        s += "### %d. %s\n\n" % (i, curto(g["texto"], 110))
        s += ("- **Prioridade de custo: %s** (%s)\n" % (nivel.upper(), motivo))
        s += ("- Execucoes: %s | CPU/exec: %s ms | leituras/exec: %s | duracao media/max: %s / %s ms | %s da CPU e %s das leituras do trace\n"
              % (num(g["exec"], 0), num(g["cpu_exec"], 2), num(g["leit_exec"], 0), num(g["dur_media"], 1), num(g["dur_max"], 1),
                 pf(100.0 * g["cpu_total"] / tot_cpu), pf(100.0 * g["leit_total"] / tot_leit)))
        if g["params"]:
            s += "- Parametros (amostra): `%s`\n" % curto(g["params"], 160)
        if g["flags"]:
            s += ("- **Tipo de parametro: REPROVA (regra do time).** Sinalizado: %s. Parametro nvarchar (qualquer tamanho), "
                  "varchar(8000) e MAX nao sao aceitos; declare varchar(n) com o tamanho da coluna (evita conversao implicita).\n"
                  % ", ".join(sorted(g["flags"])))
        for pid, det in pr:
            nome, sev, porque, corrige = PRATICAS[pid]
            s += "- **%s** [%s]%s\n  - Por que: %s.\n  - Como corrigir: %s.\n" % (nome, sev, (" (" + det + ")") if det else "", porque, corrige)
        if g["diag"]:
            s += "- Diagnostico de custo: %s.\n" % "; ".join(g["diag"])
        s += "\n"
    s += ("_Para a proposta de reescrita sao necessarios o texto integral da query, o plano de execucao real e a definicao dos "
          "indices; sem eles a proposta e hipotese._\n\n")
    return s


def secao_queries(grupos, top):
    s = "## Queries (agrupadas por texto; variantes unidas)\n\n"
    tot_cpu = sum(g["cpu_total"] for g in grupos) or 1
    ordem = sorted(grupos, key=lambda g: g["cpu_total"], reverse=True)[:top]
    s += tabela(["Query", "Exec.", "CPU/exec (ms)", "% CPU", "Dur. media/max (ms)", "Leit./exec", "Diagnostico"],
                [[curto(g["texto"]), num(g["exec"], 0), num(g["cpu_exec"], 2),
                  pf(100 * g["cpu_total"] / tot_cpu),
                  "%s / %s" % (num(g["dur_media"], 1), num(g["dur_max"], 1)),
                  num(g["leit_exec"], 0), "; ".join(g["diag"]) or "-"] for g in ordem])
    mais_lentas = sorted([g for g in grupos if not g["infra"]], key=lambda g: g["dur_max"], reverse=True)[:3]
    s += "**Maior duracao maxima (negocio):** " + "; ".join(
        "%s (%s ms)" % (curto(g["texto"], 50), num(g["dur_max"], 1)) for g in mais_lentas) + "\n\n"
    return s


def secao_tipos(grupos):
    s = "## Tipos de parametros\n\n"
    marc = [g for g in grupos if g["flags"]]
    if not marc:
        s += "Nenhuma query com parametro `MAX`, `nvarchar` ou `varchar(8000)`.\n\n"
        return s
    s += tabela(["Query", "Exec.", "Tipos sinalizados", "Declaracao (amostra)"],
                [[curto(g["texto"], 70), num(g["exec"], 0), ", ".join(sorted(g["flags"])),
                  curto(g["params"], 140)] for g in marc])
    s += ("Regra do time: qualquer parametro nvarchar reprova (tambem varchar(8000) e MAX), mesmo sem impacto medido. "
          "Em WHERE/JOIN, o risco e conversao implicita da coluna (perda de seek).\n\n")
    return s


def secao_cpu(d, grupos=None):
    cpu = d.get("cpu", [])
    s = "## CPU do servidor (ring buffer, 1 amostra/min)\n\n"
    if not cpu:
        return s + "Sem amostras: o historico (~4 h) nao cobre o teste. Rode a procedure logo apos o teste.\n\n"
    ja = janela_ativa(grupos) if grupos else None

    def fase_de(c):
        if c["Fase"] != "Durante" or not ja:
            return c["Fase"]
        t = datetime.fromisoformat(c["Horario"][:23])          # a amostra cobre (t-60s, t]
        if t <= ja[0]:
            return "Durante (antes da atividade)"
        if t >= ja[1] + timedelta(seconds=60):
            return "Durante (apos a atividade)"
        return "Durante (atividade das queries)"

    ordem = ["Antes", "Durante (antes da atividade)", "Durante (atividade das queries)", "Durante (apos a atividade)", "Durante", "Depois"]
    grupos_cpu = {}
    for c in cpu:
        grupos_cpu.setdefault(fase_de(c), []).append(c)
    linhas = []
    for fase in ordem:
        reg = grupos_cpu.get(fase)
        if reg:
            v = [c["SQL_CPU"] for c in reg]; o = [c["Outros_Processos"] for c in reg]
            linhas.append([fase, len(v), pf(statistics.mean(v)), "%d-%d%%" % (min(v), max(v)), pf(statistics.mean(o))])
    s += tabela(["Fase", "Amostras", "SQL Server (media)", "Faixa", "Outros processos (media)"], linhas)
    nota = ""
    cole = d.get("resumo", {}).get("Coletado_Em")
    dep = [datetime.fromisoformat(c["Horario"][:23]) for c in cpu if c["Fase"] == "Depois"]
    if cole and dep:
        tc = datetime.fromisoformat(cole[:23])
        if tc > max(dep) + timedelta(minutes=2):
            nota = ("A coleta (procedure) rodou as %s, **fora** da janela 'Depois' (ate %s): variacoes de CPU nessa janela "
                    "NAO sao efeito da coleta. " % (tc.strftime("%H:%M"), max(dep).strftime("%H:%M")))
        else:
            nota = ("A coleta rodou as %s, dentro da janela 'Depois': picos ali podem ser a propria coleta (varredura do plan cache). "
                    % tc.strftime("%H:%M"))
    s += nota + "Compare apenas faixas de horario parecidas.\n\n"
    return s


def secao_conversoes(d):
    s = "## Conversoes implicitas no plano (plan cache)\n\n"
    s += "_%s_\n\n" % d.get("conversoes_info", "")
    conv = d.get("conversoes", [])
    if not conv:
        return s + ("Nenhum aviso `PlanAffectingConvert` nos planos analisados. Vazio nao prova ausencia: "
                    "planos podem ter saido do cache.\n\n")
    s += tabela(["Tipo", "Expressao", "Exec.*", "CPU medio (ms)", "Trecho da query"],
                [[c["Tipo_Problema"], curto(c["Expressao"], 80), num(c["Execucoes"], 0),
                  num(c["CPU_Medio_ms"], 2), curto(c["Trecho_Query"], 70)] for c in conv])
    s += "*Contadores acumulados desde a criacao do plano, nao so do teste.\n\n"
    return s


def analise(d, top, extras=(), compat=None):
    grupos = agrupar(d["queries"])
    s_compat = secao_compat(grupos, compat[0], compat[1], compat[2]) if compat and varrer_texto else ""
    return (secao_resumo(d, grupos) + secao_aplicacao(d, extras) + (secao_bancos(d) if compat else "") + s_compat + secao_queries(grupos, top) + secao_melhorias(grupos, d, top) + secao_tipos(grupos)
            + secao_cpu(d, grupos) + secao_conversoes(d)), grupos


# -------------------------------------------------------------- comparativo ---
def comparativo(db, gb, dn, gn, compat=None):
    rb, rn = db["resumo"], dn["resumo"]
    s = "## Comparativo antes x depois\n\n"
    s += tabela(["Metrica", "Base (antes)", "Novo (depois)", "Variacao"], [
        ["CPU total do trace (ms)", num(rb["CPU_Total_ms"], 0), num(rn["CPU_Total_ms"], 0), pct(rn["CPU_Total_ms"], rb["CPU_Total_ms"])],
        ["Leituras logicas totais", num(rb["Leituras_Total"], 0), num(rn["Leituras_Total"], 0), pct(rn["Leituras_Total"], rb["Leituras_Total"])],
        ["Eventos RPC+batch", num(sum(g["exec"] for g in gb), 0), num(sum(g["exec"] for g in gn), 0), pct(sum(g["exec"] for g in gn), sum(g["exec"] for g in gb))],
    ])
    # query dominante de cada trace (por CPU total), mesmo que tenha sido reescrita
    qb = max(gb, key=lambda g: g["cpu_total"]); qn = max(gn, key=lambda g: g["cpu_total"])
    tb = sum(g["cpu_total"] for g in gb) or 1; tn = sum(g["cpu_total"] for g in gn) or 1
    s += "**Query dominante por CPU (base x novo):**\n\n"
    s += tabela(["", "Query", "Exec.", "CPU/exec (ms)", "Leit./exec", "Dur. media/max (ms)", "% CPU do trace"], [
        ["Base", curto(qb["texto"], 60), num(qb["exec"], 0), num(qb["cpu_exec"], 2), num(qb["leit_exec"], 0),
         "%s / %s" % (num(qb["dur_media"], 1), num(qb["dur_max"], 1)), pf(100 * qb["cpu_total"] / tb)],
        ["Novo", curto(qn["texto"], 60), num(qn["exec"], 0), num(qn["cpu_exec"], 2), num(qn["leit_exec"], 0),
         "%s / %s" % (num(qn["dur_media"], 1), num(qn["dur_max"], 1)), pf(100 * qn["cpu_total"] / tn)],
    ])
    if qb["texto"][:800].lower() != qn["texto"][:800].lower():
        s += ("_A query dominante mudou de texto (provavel reescrita). Na comparacao acima, 'Base' e 'Novo' sao "
              "as maiores consumidoras de cada trace, nao necessariamente a mesma query._\n\n")
    # queries presentes nos dois (mesmo texto)
    mapa_b = {g["texto"][:800].lower(): g for g in gb}
    linhas, so_novo = [], []
    for g in gn:
        b = mapa_b.pop(g["texto"][:800].lower(), None)
        if b is None:
            so_novo.append(g); continue
        if g["infra"]:
            continue
        alertas = []
        if g["leit_exec"] >= 100 and g["leit_exec"] > 3 * max(b["leit_exec"], 1):
            alertas.append("leituras x%s" % num(g["leit_exec"] / max(b["leit_exec"], 1), 1))
        if g["cpu_exec"] >= 10 and g["cpu_exec"] > 2 * max(b["cpu_exec"], 0.5):
            alertas.append("CPU/exec x%s" % num(g["cpu_exec"] / max(b["cpu_exec"], 0.5), 1))
        if g["dur_max"] >= 50 and g["dur_max"] > 3 * max(b["dur_max"], 1):
            alertas.append("dur. max x%s" % num(g["dur_max"] / max(b["dur_max"], 1), 1))
        linhas.append([curto(g["texto"], 55),
                       "%s / %s" % (num(b["exec"], 0), num(g["exec"], 0)),
                       "%s -> %s" % (num(b["cpu_exec"], 2), num(g["cpu_exec"], 2)),
                       "%s -> %s" % (num(b["leit_exec"], 0), num(g["leit_exec"], 0)),
                       "%s -> %s" % (num(b["dur_media"], 1), num(g["dur_media"], 1)),
                       "%s -> %s" % (num(b["dur_max"], 1), num(g["dur_max"], 1)),
                       "; ".join(alertas) or "-"])
    s += "**Queries com o mesmo texto nos dois traces:**\n\n"
    s += tabela(["Query", "Exec. (base/novo)", "CPU/exec (ms)", "Leit./exec", "Dur. media (ms)", "Dur. max (ms)", "Alerta de piora"], linhas) if linhas else "Nenhuma.\n\n"
    so_base = list(mapa_b.values())
    if so_base or so_novo:
        s += "**Somente no BASE (removidas ou reescritas):** " + ("; ".join(curto(g["texto"], 50) for g in so_base if not g["infra"]) or "-") + "\n\n"
        s += "**Somente no NOVO (novas ou reescritas):** " + ("; ".join(curto(g["texto"], 50) for g in so_novo if not g["infra"]) or "-") + "\n\n"
    # flags
    def cont(gs, f): return sum(1 for g in gs if f in g["flags"])
    s += tabela(["Queries com parametro sinalizado", "Base", "Novo"],
                [[f, cont(gb, f), cont(gn, f)] for f in ("nvarchar(4000)", "varchar(8000)", "MAX", "nvarchar(qualquer)")])
    s += "Conversoes implicitas no plano: base %d, novo %d.\n\n" % (len(db.get("conversoes", [])), len(dn.get("conversoes", [])))
    if compat and varrer_texto:
        s += "**Achados de compatibilidade com producao (TEMPORARIO):** base %d, novo %d.\n\n" % (
            len(achados_compat(gb, compat[0], compat[1])), len(achados_compat(gn, compat[0], compat[1])))
    if compat:
        def niveis(d_):
            return ", ".join("%s=%s" % (b["Banco"], b.get("Compat_Level", "n/d")) for b in d_.get("bancos", [])) or "n/d"
        s += "**Compat dos bancos no teste (TEMPORARIO):** base: %s | novo: %s.\n\n" % (niveis(db), niveis(dn))
    # aplicacao
    def nomes(d_):
        return [a["Aplicacao"] for a in d_.get("aplicacoes", [])]
    def ruins(d_):
        return [a["Aplicacao"] for a in d_.get("aplicacoes", []) if a.get("Generico") or nome_generico(a["Aplicacao"], EXTRAS)]
    s += "**Aplicacao (ApplicationName):** base: %s | novo: %s. Nomes genericos: base %d, novo %d.\n\n" % (
        ", ".join(nomes(db)) or "n/d", ", ".join(nomes(dn)) or "n/d", len(ruins(db)), len(ruins(dn)))
    # CPU servidor
    def fase(d_, f):
        v = [c["SQL_CPU"] for c in d_.get("cpu", []) if c["Fase"] == f]
        return pf(statistics.mean(v)) if v else "sem dados"
    s += tabela(["CPU do SQL Server (media)", "Base", "Novo"], [[f, fase(db, f), fase(dn, f)] for f in ("Antes", "Durante", "Depois")])
    s += ("Cuidados: compare por EXECUCAO (as cargas podem diferir); confirme volume de dados parecido e faixa de horario "
          "parecida; dois pontos nao provam causalidade.\n\n")
    return s


# ------------------------------------------------------------------- main ---
def main():
    ap = argparse.ArgumentParser(description="Analise de trace de carga (SQL Server)")
    ap.add_argument("novo"); ap.add_argument("base", nargs="?")
    ap.add_argument("--top", type=int, default=5)
    ap.add_argument("--saida")
    ap.add_argument("--genericos", default="", help="padroes extras de nome generico, separados por virgula")
    ap.add_argument("--motor-producao", default="2019", choices=sorted(MOTORES), help="versao do MOTOR de producao (TEMPORARIO)")
    ap.add_argument("--compat-producao", type=int, default=100, help="nivel de compatibilidade da producao (TEMPORARIO)")
    ap.add_argument("--sem-compat", action="store_true", help="omite a checagem de compatibilidade com a producao")
    a = ap.parse_args()
    global EXTRAS
    compat = None if a.sem_compat else (MOTORES[a.motor_producao], a.compat_producao, a.motor_producao)
    EXTRAS = tuple(p.strip().lower() for p in a.genericos.split(",") if p.strip())

    dn, av = carregar(a.novo)
    out = "# Analise de trace: %s\n\n" % dn["resumo"]["Tabela"]
    for x in av: out += "> **%s**\n\n" % x
    corpo, gn = analise(dn, a.top, EXTRAS, compat)
    out += corpo
    if a.base:
        db, av2 = carregar(a.base)
        for x in av2: out += "> **BASE: %s**\n\n" % x
        _, gb = analise(db, a.top, EXTRAS, compat)
        out += comparativo(db, gb, dn, gn, compat)
    if a.saida:
        open(a.saida, "w", encoding="utf-8").write(out)
        print("Relatorio gravado em", a.saida)
    else:
        sys.stdout.write(out)


if __name__ == "__main__":
    main()
