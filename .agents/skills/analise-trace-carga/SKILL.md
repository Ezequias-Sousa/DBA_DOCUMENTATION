---
name: analise-trace-carga
description: >-
  Use esta skill para analisar traces de teste de carga ou resultados do Extended Events (SQL Server, STG) para aprovar ou reprovar GMUDs. Avalia custo computacional, más práticas de SQL, tipos de parâmetros, conversões implícitas, ApplicationName genérico e compatibilidade com nível 100 (produção), além de propor reescritas e melhorias de índices.
---

# Análise de queries de teste em STG para aprovar ou reprovar GMUD (SQL Server)

## 1. Objetivo e foco

Decidir **aprovar ou reprovar** uma GMUD pelo que ela faz ao banco, olhando, nesta ordem de importância:

1. **Custo computacional** de cada query: CPU, leituras lógicas, duração e peso no total do teste.
2. **Más práticas de desenvolvimento** que degradam desempenho: tipos de parâmetro incorretos (`nvarchar`, `nvarchar(4000)`, `varchar(8000)`, `MAX`), **conversões implícitas**, filtros que impedem uso de índice, `LEFT JOIN` por hábito, view usada como tabela, `DISTINCT` para compensar join, entre outras (seção 5).
3. **Nome da aplicação** genérico (reprova).
4. **Sinalização de compatibilidade com a produção** (compat 100): lista para o desenvolvedor ler e agir (seção 5c).

Além de apontar, **o agente propõe melhorias** concretas para cada query ruim (seção 7). O contexto do teste (volume, ambiente) ajuda a dimensionar o impacto, mas **não decide sozinho** a aprovação.

## 2. Fluxo e Scripts da Skill

Os scripts desta skill estão em `./scripts/`:
- [analisar_trace.py](./scripts/analisar_trace.py)
- [checar_compat.py](./scripts/checar_compat.py)
- [praticas_sql.py](./scripts/praticas_sql.py)
- [usp_ResumoTraceCarga_v6.sql](./scripts/usp_ResumoTraceCarga_v6.sql)
- [xe_rapido.sql](./scripts/xe_rapido.sql)
- [xe_carga_teste.sql](./scripts/xe_carga_teste.sql)

1. O time executa o teste no STG. Registrar, se possível: número de requisições, duração, horário, build e o **`Application Name`** usado na connection string.
2. O DBA captura as queries, por um destes caminhos (podem ser usados juntos no mesmo teste):
   - **A) Extended Events rápido, sem procedure** (`scripts/xe_rapido.sql`, 4 passos): cria a sessão filtrando por máquina (aceita `%`) e/ou aplicação, e o Passo 3 devolve 4 consultas (queries mais caras com tipos de parâmetro, conversões implícitas, erros e texto completo das 5 mais caras). O resultado é colado ou enviado ao agente; seguir o caminho XE da seção 5d.
   - **B) Profiler gravando em tabela + procedure** (arquivo único JSON, itens 3 a 5 abaixo). Colunas da tabela: `TextData, CPU, Duration, Reads, Writes, StartTime, EventClass, ApplicationName, DatabaseName`.
   - **C) Extended Events completo** (`scripts/xe_carga_teste.sql`): carrega os `.xel` numa tabela com as colunas do Profiler para usar a procedure do caminho B (formato do texto do XE ainda em validação).
3. (Caminho B) Rodar a procedure logo após o teste (o histórico de CPU dura ~4 h e o plan cache é volátil). `@FiltroTexto` é um **trecho do texto das queries** (por exemplo o nome de uma tabela), não o nome da aplicação; deixe `NULL` se não houver um trecho confiável e use `@Banco`:
   ```sql
   EXEC dbo.usp_ResumoTraceCarga
        @Tabela       = 'dbo.<tabela_do_trace>',
        @FiltroTexto  = '<nome-da-aplicacao>',   -- opcional
        @Banco        = '<banco_de_contexto>',   -- opcional
        @RetornarJson = 1;
   ```
4. O resultado é **uma célula XML**: clicar nela, `File > Save As`, salvar como `.xml`. (Se vier cortada: SSMS > Tools > Options > Query Results > SQL Server > Results to Grid > XML data = Unlimited.)
5. Rodar o script (só biblioteca padrão do Python):
   ```
   python scripts/analisar_trace.py NOVO.xml                 # análise
   python scripts/analisar_trace.py NOVO.xml BASE.xml        # comparativo (BASE = antes)
   python scripts/analisar_trace.py NOVO.xml --genericos "padrao1,padrao2"   # padrões extras de nome genérico
   ```
6. Varrer os scripts da GMUD (seção 5c): `python scripts/checar_compat.py scripts_da_gmud/*.sql`. Para analisar o texto de queries avulsas (por exemplo a consulta 3d do XE): `python scripts/praticas_sql.py consulta1.sql consulta2.sql` (más práticas + sinalização de compat 100).
7. Interpretar (seção 5), propor melhorias (seção 7) e redigir o parecer (seções 6 e 8).

## 3. Como o agente deve se comportar

- **Os números vêm do script.** Não recalcular nem inventar métricas; citar os valores do relatório.
- Se o script avisar `ARQUIVO INCOMPLETO`, parar e pedir o arquivo de novo.
- **Comece pelo custo e pelas más práticas**, que decidem a aprovação. Só depois olhe o contexto do teste.
- **Para cada query de prioridade alta ou com prática grave, proponha a melhoria** (seção 7): diagnóstico, reescrita sugerida, índice sugerido e como validar.
- Separar **fato** (está no arquivo) de **hipótese** (precisa de plano, índice ou dados). Quando faltar o texto completo, o plano real, os índices ou os valores dos parâmetros, **dizer o que falta** e marcar a proposta como hipótese.
- **Rotule como hipótese tudo o que o trace não mostra**: biblioteca de acesso a dados (Dapper, ADO.NET, EF), existência de fila, índices, triggers, intenção do desenvolvedor. O trace só traz o SQL e os parâmetros declarados. **Os exemplos de código deste documento são ilustrativos e não são evidência sobre a aplicação**; ao sugerir código, ofereça as variantes plausíveis (Dapper e ADO.NET) e diga que a biblioteca real precisa ser confirmada no código.
- Nunca executar scripts de escrita no banco sem pedido explícito do DBA. As procedures só leem DMVs e a tabela de trace.
- O arquivo pode conter literais de queries sem parâmetro (CPF, e-mail etc.). Não copiar esses valores para relatórios nem enviar para fora da empresa sem revisão.

## 4. O que a procedure devolve (formato do arquivo)

JSON com as chaves `versao, gerado_em, tabela, resumo, queries, cpu, aplicacoes, bancos, conversoes` (mais `*_info` e `controle`).

- `controle`: contagem de linhas de cada parte; o script detecta arquivo cortado.
- `resumo`: eventos, janela do trace, `CPU_Total_ms`, `Leituras_Total`, `RingBuffer_Cobre_Trace`.
- `queries`: uma linha por query normalizada (texto da instrução sem os valores dos parâmetros): `Execucoes`, `CPU_Media_ms`, `CPU_Total_ms`, `Dur_Media_ms`, `Dur_Max_ms`, `Leituras_*`, `Escritas_Total`, flags de tipo (`Usa_VarcharMax`, `Usa_Nvarchar4000`, `Usa_Varchar8000`, `Usa_Nvarchar`), `Parametros_Amostra` (declaração de **uma** execução), `Primeira_Exec`, `Ultima_Exec`. O texto vem limitado a 4.000 caracteres (com XE, o texto vem completo).
- `cpu`: CPU do servidor por minuto (`Fase`: Antes, Durante, Depois).
- `aplicacoes`: valores distintos de `ApplicationName` com `Eventos`, `CPU_Total_ms`, `Leituras_Total` e o flag `Generico`.
- `bancos`: bancos do trace com `Compat_Level` (lido na coleta) e `Compat_Producao`. **Informativo.**
- `conversoes`: avisos `PlanAffectingConvert` do plan cache (tipo do problema e expressão `CONVERT_IMPLICIT(...)`).

## 5. Regras de interpretação

### 5a. Custo computacional (ponto de partida; o DBA calibra)

| Métrica por execução | Média | Alta |
|---|---|---|
| CPU | 20 ms ou mais | 100 ms ou mais |
| Leituras lógicas | 1.000 ou mais | 10.000 ou mais |
| Duração média | 200 ms ou mais | 1.000 ms ou mais |

- **Duração muito acima da CPU** (20 vezes ou mais, com duração a partir de 10 ms): a query espera (lock, log, I/O, rede ao devolver linhas ou parada do servidor). Se uma instrução trivial (`set context_info`) também tem picos, a causa é do servidor naquele instante.
- **CPU acima da duração**: plano paralelo. Em query de polling ou de API, suspeitar de varredura sem índice de apoio.
- **Leituras altas**: ~10.000 páginas ou mais por execução em query recorrente indica varredura (confirmar no plano). Sem os valores dos parâmetros (por exemplo o intervalo de datas) não dá para separar custo legítimo de falta de índice.
- **Peso no teste**: parcela da CPU e das leituras do trace; mais de 30% de uma query = dominante.
- **Janela de atividade:** a janela do trace começa quando o Profiler/XE é ligado, e a aplicação pode começar bem depois. Calcular **taxa (clientes ou chamadas por minuto)** e **CPU durante o teste** pela janela de atividade (primeira a última execução das queries de negócio), que o relatório mostra no resumo. Usar a janela do trace subestima a taxa e dilui a CPU.
- **Polling** (query em intervalo fixo): custa o mesmo com ou sem carga. Custo por dia = `execuções por minuto x 1.440 x custo por execução`.
- **Custo por requisição**: some o custo das queries que a mesma chamada dispara (ex.: COUNT + KPIs + lista) e extrapole linearmente para o volume esperado, deixando claro que é estimativa no volume de dados do STG.
- **CPU do servidor** (Antes, Durante, Depois): só indica aumento se o teste tiver volume suficiente; um teste pequeno não move a CPU da máquina. Comparar faixas de horário parecidas; picos em "Depois" podem ser a própria coleta.
- Unidades: `Duration` do Profiler em microssegundos e `CPU` em ms (granularidade de ~16 ms); em Extended Events os dois vêm em microssegundos (o script de carga já converte a CPU). Não tirar conclusão de CPU em queries de 0 a 16 ms.

### 5b. Más práticas que degradam desempenho

O script detecta por texto e lista, para cada query candidata, **por que prejudica** e **como corrigir**. Confirmar no plano antes de afirmar.

| Prática | Gravidade | Resumo do problema e da correção |
|---|---|---|
| Filtro opcional com `OR` no parâmetro, `(@p IS NULL OR col = @p)` | Alta | um plano para dois casos; varredura e sniffing. Filtrar por igualdade, `OPTION (RECOMPILE)`, dois comandos ou SQL dinâmico parametrizado; materializar o filtro principal antes |
| Função na coluna em `WHERE`/`ON` (`ISNULL`, `CAST`, `CONVERT`, `UPPER`, `LTRIM`, `DATEPART`...) | Alta | não-SARGable. Aplicar a função no parâmetro; datas por intervalo (`col >= @ini AND col < @fim`) |
| `LIKE '%texto'` | Alta | sem seek. Prefixo, full-text ou coluna auxiliar |
| Função escalar de usuário | Alta | linha a linha, sem paralelismo. Inline, iTVF ou join |
| Cursor ou `WHILE` | Alta | trocar por operação em conjunto |
| `COUNT(*) FROM (SELECT DISTINCT ...)` | Alta | `COUNT(DISTINCT chave)` ou `EXISTS`/semi-join |
| `SELECT DISTINCT` com join | Média | costuma compensar duplicidade do join; eliminar na origem |
| `LEFT JOIN` em excesso | Média | `INNER JOIN` quando o relacionamento é obrigatório (FK `NOT NULL`); `LEFT` só quando a coluna da tabela opcional é usada |
| View usada como tabela (`vw_...`) | Média | pode esconder joins e outras views; conferir no plano as tabelas tocadas; usar tabelas base ou view enxuta/indexada |
| `SELECT *` | Média | listar colunas |
| `NOT IN (subquery)` | Média | `NOT EXISTS` |
| `UNION` sem `ALL` | Média | `UNION ALL` quando não há sobreposição |
| `COUNT(*)` só para existência | Média | `EXISTS` |
| `OFFSET/FETCH` | Info | custo cresce com a página; keyset e evitar `COUNT` total a cada página |
| `NOLOCK` em várias tabelas | Info | leitura suja; avaliar `READ_COMMITTED_SNAPSHOT` (decisão de arquitetura) |
| `OPTION (RECOMPILE)` | Info | custo de compilação por execução e plano fora do cache |
| Predicado `<> 0` / `<> ''` | Info | baixa seletividade; predicado positivo ou índice filtrado |

**Tipos de parâmetro e conversões implícitas (critério do time):**
- **Regra do time: qualquer parâmetro `nvarchar` (de qualquer tamanho) reprova**, assim como `varchar(8000)` e `MAX`, mesmo sem impacto medido hoje. O parâmetro deve ser `varchar(n)` com o tamanho da coluna (nvarchar contra coluna `varchar`, como em um CNPJ, é o caso clássico de conversão implícita). A consulta de tipos das colunas serve para definir o `Length` correto; se aparecer uma coluna realmente `nvarchar`, a decisão de manter é do DBA (trocar para `varchar` pode perder caracteres), mas a regra de reprovação continua.
- **Exemplos de correção (ilustrativos; confirmar a biblioteca no código):** Dapper, `DbString` com `IsAnsi = true` e `Length`; ADO.NET, `SqlDbType.VarChar` com tamanho; EF, `HasColumnType("varchar(n)")` ou `IsUnicode(false)`. Datas devem ir como `date`/`datetime2`, nunca como texto.
- O risco real é a **conversão implícita da coluna** quando o parâmetro está em `WHERE` ou `JOIN`: perde o seek e pode gerar custo absurdo. Em `SET`, `VALUES` ou lista do `SELECT` a conversão é no valor e não afeta índice. Listar, por query, onde o parâmetro é usado.
- `decimal(p,s)` sem precisão fixa: o driver infere pelo valor e a mesma query aparece com declarações diferentes, o que pode fragmentar o plan cache.
- O grid de conversões é a fonte para `Seek Plan` (perdeu o seek) ou `Cardinality Estimate`. Vazio **não prova ausência**: planos podem ter saído do cache, e queries com `OPTION (RECOMPILE)` nunca ficam no plan cache. Com "0 planos candidatos" a conversão fica **não avaliada**; o evento `plan_affecting_convert` do Extended Events cobre esse caso (dispara em cada compilação).
- Para dar a proposta de correção, **consultar o tipo real das colunas** (por exemplo `INFORMATION_SCHEMA.COLUMNS`).

**Identificação da aplicação (critério do time):**
- **Nome genérico reprova.** Exemplos: `.Net SqlClient Data Provider`, `Core Microsoft SqlClient Data Provider`, `Framework Microsoft SqlClient Data Provider`, nomes de driver JDBC/ODBC/OLE DB, e `ApplicationName` vazio.
- Correção: ADO.NET `Application Name=<Nome>` na connection string; JDBC `applicationName=<Nome>`; ODBC `APP=<Nome>`.
- Se o arquivo não trouxer essa informação, dizer "não avaliado". As tags de APM (`ddps`, `dddbs`) não substituem o `ApplicationName`. Sessões de `Microsoft SQL Server Management Studio` são do DBA: ignorar.

### 5c. Sinalização de compatibilidade com a produção (TEMPORÁRIO)

<!-- TEMPORARIO-INICIO: remover esta subseção (e o checar_compat.py) quando a produção subir de nível de compatibilidade -->
**Contexto (atualizar quando mudar):** STG e produção rodam SQL Server 2019. STG em compat **150**; bancos principais da produção (`Cosmos_v14b`, `CosmosFL`) em compat **100**. **Não rebaixar o STG:** a verificação é só **sinalizar no relatório** os comandos que podem não funcionar no compat 100, para o desenvolvedor ler e agir.

- `python scripts/checar_compat.py` varre os scripts da GMUD (ignora comentários e strings) e, com `--trace NOVO.xml`, as queries do teste. O `analisar_trace.py` inclui a mesma sinalização.
- Classificação dos achados: **documentação** (`STRING_SPLIT` e `OPENJSON` exigem compat 130 ou mais), **provável** (linguagem do SQL Server 2012: `OFFSET ... FETCH`, `TRY_CONVERT`, `DATEFROMPARTS`, `LAG`/`LEAD`...; relatos de terceiros, o desenvolvedor confirma) e **indisponível no motor** (recursos de 2022).
- Não há evidência de dependência de nível para recursos mais novos (`TRIM`, `STRING_AGG`, `CONCAT_WS`, `DROP ... IF EXISTS`, `CREATE OR ALTER`): não são sinalizados.
- **Ausência de achado não prova compatibilidade.** A varredura é por padrão de texto; o trace só mostra o que rodou no teste, então **varrer também os scripts e o código da GMUD**.
- Os custos do relatório foram medidos em compat 150 (estimador de cardinalidade novo); em compat 100 os planos podem diferir. É uma nota informativa, não exige repetir o teste.
<!-- TEMPORARIO-FIM -->

### 5d. Analisando a saída do Extended Events rápido (sem procedure)

- **3a, queries mais caras** (agrupadas pelo **texto da instrução**, sem os valores dos parâmetros; o `query_hash` dos eventos RPC vem vazio e não é usado): `Execucoes`, `CPU_Total_ms`/`CPU_Medio_ms`, `Duracao_Media_ms`/`Duracao_Max_ms`, `Leituras_Medias`, `Parametros_Declarados`, `Aplicacao`, `Exemplo_da_Query` (300 caracteres). Os valores já vêm em ms; no XE a CPU tem resolução real (sem os 16 ms do Profiler). Aplicar os limites da seção 5a.
- **Tipos de parâmetro (5b):** ler `Parametros_Declarados` e sinalizar `nvarchar(...)`, `varchar(8000)`, `MAX` e `decimal(p,s)` de precisão variável. Se vier `NULL`, a chamada pode ser um batch sem parâmetros ou o texto do XE pode não seguir o formato esperado: pedir o texto.
- **3b, conversões implícitas:** tipo (`Seek Plan` ou `Cardinality Estimate`) e a expressão `CONVERT_IMPLICIT(...)`. O evento dispara a cada compilação de plano, então não pega planos que já estavam em cache. Vazio = nenhuma capturada.
- **3c, erros:** encaminhar ao time de desenvolvimento.
- **3d, texto completo das 5 mais caras (sem valores dos parâmetros):** salvar cada texto num arquivo `.sql` e rodar `python scripts/praticas_sql.py` para listar más práticas; é a base das propostas de melhoria (seção 7).
- **O que o XE rápido não traz:** CPU do servidor, compat dos bancos, nome da aplicação por evento e o relatório automático. Se precisar, usar a procedure (caminho B ou C).
- **Teste capturado por Profiler e XE ao mesmo tempo:** usar o XE para o texto completo e as conversões, e o arquivo da procedure para CPU do servidor, aplicação e compat; conferir que as queries principais e as contagens batem entre os dois.

## 6. Critérios do parecer (pontos de partida; o DBA calibra)

- **Reprovar:**
  - qualquer parâmetro `nvarchar` (regra do time), `varchar(8000)`, `MAX` ou data enviada como texto, ou conversão implícita confirmada;
  - aplicação com nome genérico ou ausente;
  - query de custo **alto** sem justificativa e sem plano de correção, principalmente quando dominante ou frequente;
  - má prática **grave** (tabela da seção 5b) em query relevante, por exemplo filtro `OR` com parâmetro nulo, função na coluna em tabela grande, `COUNT` sobre `DISTINCT`.
- **Aprovar com condições:** sem impeditivo, mas com correções acordadas (prática de gravidade média, índice sugerido) e prazo, ou achados da seção 5c a confirmar pelo desenvolvedor.
- **Aprovar:** custo baixo, sem prática grave, sem parâmetro `nvarchar` e nome de aplicação próprio.
- O parecer é **um só** (reprovar, aprovar com condições ou aprovar); não escrever dois vereditos no mesmo título.
- O volume do teste serve para **dimensionar** (custo por requisição, estimativa por dia). Se o teste for muito pequeno para opinar sobre concorrência, dizer isso como limite, sem trocar o parecer de custo e práticas.

## 7. Como propor melhorias (obrigatório para query ruim)

Para cada query de prioridade alta ou com prática grave, entregar:

1. **Evidência**: métricas (CPU, leituras, duração por execução e % do teste) e o trecho da query que causa o problema.
2. **Causa provável**, citando a prática da seção 5b.
3. **Proposta de reescrita**: o SQL reescrito, completo e legível, mantendo o resultado equivalente. Dizer o que mudou e por quê.
4. **Índice sugerido** (quando fizer sentido): colunas-chave e `INCLUDE`, com o predicado que ele atende. Marcar como **hipótese** até ver o plano, os índices existentes e a cardinalidade, e lembrar o custo em escrita e espaço.
5. **Ganho esperado**: qualitativo ou estimado (por exemplo, eliminar varredura de X), nunca prometer número sem plano.
6. **Riscos e ressalvas**: mudança de semântica (por exemplo `LEFT` para `INNER`, `UNION` para `UNION ALL`, `NOLOCK`), impacto em outros consumidores, necessidade de teste de regressão funcional.
7. **Como validar**: comparar `SET STATISTICS IO, TIME ON` e o plano real antes e depois, com os mesmos parâmetros e cache comparável; rodar de novo o teste e comparar por execução.

Quando o texto estiver truncado (4.000 caracteres), pedir o texto integral, o plano real (`.sqlplan`), os valores dos parâmetros e as definições de índices; sem eles, a proposta é hipótese.

## 8. Modelo de relatório

1. **Resumo e parecer** (uma linha de conclusão + parecer).
2. **Escopo**: aplicação e `ApplicationName`, janela, banco, dados do teste quando houver.
3. **Custo por query** (tabela: execuções, CPU/exec, leituras/exec, duração média/máx., % do teste) e custo por requisição.
4. **Más práticas e conversões implícitas** (por query: prática, por quê, como corrigir; parâmetros e onde são usados).
5. **Propostas de melhoria** (seção 7) para cada query ruim.
6. **CPU do servidor** (Antes, Durante, Depois), como apoio.
7. **Sinalização de compatibilidade com a produção** (temporário), para o desenvolvedor.
8. **Falhas funcionais e pontos secundários** (inserts em tabelas de erro, queries de custo médio).
9. **Comparativo antes x depois** (quando houver), por execução, com alertas de piora.
10. **Condições para aprovação** e **próximos passos**.

Linguagem objetiva e sem superlativos. Incluir um quadro curto de **fatos** (medidos no arquivo), **inferências** (deduzidas, com a base) e **hipóteses** (precisam de plano, índice ou código). Um único parecer.

## 9. Armadilhas conhecidas

- A detecção de más práticas é por texto: pode ter falso positivo e negativo. Confirmar no plano.
- `Parametros_Amostra` mostra uma declaração por query, não todas.
- O texto da query no arquivo está em linha única e limitado a 4.000 caracteres; um `--` não termina no fim da linha (o script já trata isso).
- `Duracao_Min` do resumo usa `DATEDIFF(MINUTE)` e arredonda para cima; para duração real use `Inicio_Trace` e `Fim_Trace`.
- O resumo conta todos os eventos do trace; as queries cobrem só RPC e batch concluídos.
- A taxa de carga é `requisições ÷ duração da atividade`, não execuções ÷ janela do trace (a janela inclui intervalos sem atividade).
- Antes de atribuir uma subida de CPU à coleta, compare o horário da coleta (`Coletado_Em`) com a janela da amostra; o relatório avisa quando a coleta caiu fora dela.
- O compat lido pela procedure é o do momento da coleta.
- Variantes da mesma query (com e sem comentário de APM) têm hashes diferentes; o script as une.
- Query alterada gera novo `QueryHash`: o comparativo casa por texto e, para query reescrita, compara a **dominante** de cada trace.

## 10. Caso de referência (para calibrar)

Um SELECT de polling respondia por 99,6% da CPU do trace: ~668 ms de CPU e ~14.800 leituras por execução, plano paralelo e filtro `(@p IS NULL OR coluna = @p)` (prática grave: filtro opcional com `OR`). Correção aplicada: filtro por igualdade materializado numa tabela temporária com índice, sem o `OR`. Resultado por execução: 668 ms para 3,2 ms de CPU e 14.813 para 283 leituras. Cinco queries usavam `nvarchar(4000)`; foram dimensionadas como `varchar(n)`.
