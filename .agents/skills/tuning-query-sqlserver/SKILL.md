---
name: tuning-query-sqlserver
description: >-
  Use esta skill quando o usuário pedir análise de performance, tuning ou reescrita
  de queries avulsas no SQL Server, análise de planos de execução (.sqlplan),
  comparativo de SET STATISTICS TIME/IO ou diagnóstico de waits do DPA
  (CPU, PAGEIOLATCH_SH, ASYNC_NETWORK_IO, HADR_SYNC_COMMIT, locks/blocking).
  Não usar para parecer de GMUD com trace completo de teste de carga em STG
  (para isso usar analise-trace-carga).
---

# Tuning e Análise de Queries — SQL Server (Produção 7x24)

## 1. Contexto do Ambiente (Premissas Obrigatórias)

- **Motor:** SQL Server 2019 operando em **Compatibility Level 100** (Legacy Cardinality Estimator — CE 70).
- **Operação:** **7x24** com tabelas transacionais muito grandes e altamente concorridas (ex.: `Cosmos_v14b`, Always On AG síncrono).
- **Regra padrão de `WITH (NOLOCK)`:** Em consultas de leitura (`SELECT`), **caso não tenha `WITH (NOLOCK)`, sempre adicionar `WITH (NOLOCK)` nas tabelas do `FROM` e `JOIN` na correção** para evitar shared locks (`S`) e risco de blocking na operação 7x24 (sinalizando apenas se houver contexto transacional crítico onde leitura suja não seja aceitável).
- **Regra de ouro de índices:** **Criar índice é SEMPRE o último recurso.** Priorizar nesta ordem:
  1. Reescrita da query (SARGability, `WITH (NOLOCK)`, remoção de CLR/`FORMAT`, redução de payload/linhas, ajuste de joins/hints seguros);
  2. Aproveitamento de índices já existentes (sempre checar com `sp_helpindex` antes de cogitar índice novo);
  3. Desacoplamento / arquitetura (réplica de leitura, exportação agendada, filtro de negócio);
  4. **Somente em último caso:** criação de índice (avaliando impacto em escrita, tamanho da tabela e janela 7x24 / `ONLINE = ON`).

## 2. Compatibilidade com Nível 100 (O que sempre validar)

Antes de sugerir qualquer reescrita, garantir compatibilidade com **compat 100** (ou sinalizar explicitamente se o recurso exigir compat maior):
- Evitar sugerir recursos incompatíveis com compat 100 sem aviso (ex.: `STRING_SPLIT`, `OPENJSON`, `TRIM()` com argumentos, etc.).
- Atenção ao **Legacy CE (CE 70)**: estimativas conservadoras em múltiplos predicados, `OR`, variáveis locais e `Nested Loops` indevidos quando há `ORDER BY`.
- Preferir `CONVERT(VARCHAR(10), col, 103)` no lugar de `FORMAT()` (que além de exigir CLR lento, retorna `NVARCHAR(4000)`).

## 3. Fluxo de Análise (Passo a Passo)

### Passo 1 — Diagnóstico rápido por Wait (DPA) + Plano (`.sqlplan`)
- Se o usuário anexar `.sqlplan`, ler o XML e citar números reais: `StatementSubTreeCost`, `StatementEstRows`, `AvgRowSize`, `SerialDesiredMemory`, operadores dominantes (`Scan`, `Sort`, `Key Lookup`, `Nested Loops`, `Compute Scalar`) e `<Warnings>` (`CONVERT_IMPLICIT`, `Spill`).
- Cruzar o plano com o wait principal informado pelo DPA:
  - **`PAGEIOLATCH_SH`:** focar em Scans de tabelas grandes, predicados não-SARGable (`YEAR()`, `MONTH()`, `CONVERT()` na coluna, `LIKE '%x'`, `CONVERT_IMPLICIT` em `WHERE`/`JOIN`), `Key Lookup` excessivo e leitura de histórico frio.
  - **`CPU`:** focar em `FORMAT()` (CLR), funções escalares (UDF), `Sort` pesado, `Nested Loops` com centenas de milhares de seeks em tabela pequena (avaliar `OPTION (HASH JOIN)`), `CONVERT_IMPLICIT` e `DISTINCT` desnecessário.
  - **`ASYNC_NETWORK_IO`:** identificar cliente lento (ex.: Excel/Power BI consumindo centenas de milhares de linhas), reduzir largura das colunas (`NVARCHAR(4000)` → `VARCHAR(10)`/`DATE`), questionar filtros de negócio (ex.: zerados/inativos) e sugerir desacoplamento (CSV agendado / réplica de leitura).
  - **`LCK_M_*` / Concorrência:** garantir `WITH (NOLOCK)` nas tabelas de leitura (especialmente quando combinadas com `ASYNC_NETWORK_IO`).
  - **`HADR_SYNC_COMMIT`:** checar se há fila real no secundário (`sys.dm_hadr_database_replica_states`) ou rajada de commits individuais em loop (RBAR).

### Passo 2 — Proposta de Reescrita Segura
- Sempre entregar a query reescrita **mantendo exatamente o mesmo retorno** (mesmas colunas, nomes e formatos esperados pela aplicação ou Excel), para não quebrar consumidores.
- **Sempre incluir `WITH (NOLOCK)`** nas tabelas do `FROM`/`JOIN` quando a query original de leitura não tiver.
- Quando usar hint de join, preferir **`OPTION (HASH JOIN)`** no final em vez de `INNER HASH JOIN` local (evita forçar ordem de join e evita warning de join order, permitindo ao otimizador colocar a menor tabela no Build).
- Sempre qualificar schema (`dbo.`).
- Separar claramente: **o que muda na query agora (zero risco)** vs. **melhorias opcionais que dependem de regra de negócio ou índice**.

### Passo 3 — Validação Real (Não confiar só em `Ctrl + L`)
- Quando o usuário for testar no SSMS, fornecer o bloco pronto comparando **Original × Otimizada** com:
  - `SET STATISTICS TIME, IO ON;`
  - `PRINT` separando claramente cada execução;
  - Lembrete de marcar no SSMS: **Query → Query Options → Results → Grid → `Discard results after execution`** quando a query retornar muitas linhas (evita travar o SSMS e mede o banco limpo).
- Ao receber o retorno da aba **Messages**, montar tabela comparativa direta com os ganhos reais em **CPU time**, **Elapsed time**, **Logical reads por tabela**, **Spill (`Worktable`/`Workfile`)** e **Warnings**.

### Passo 4 — Evidência / Relatório HTML (quando solicitado)
- Se o usuário pedir um relatório ou comparativo HTML estilo Pull Request (Antes × Depois):
  - Usar as cores e a logo oficial da empresa extraídas de `templete.html` na raiz do workspace (`#0000c1`, `#e31837`, barra bicolor, tabelas com cabeçalho azul `#0000c1`, parecer verde).
  - **Logo base64:** sempre extrair e injetar a tag `<img src="data:image/png;base64,..." alt="Pague Menos">` diretamente de `templete.html` via script/PowerShell (nunca transcrever o base64 manualmente, para evitar corrupção da imagem).
  - Colocar no cabeçalho: `DBA Responsável: Ezequias Sousa`.
  - Incluir: KPIs reais, diff lado a lado (alterações em verde, incluindo `WITH (NOLOCK)` quando adicionado) com botão de copiar query otimizada, tabela de métricas reais (`STATISTICS TIME, IO`) e tabela de contextualização das melhorias.

## 4. Regras de Comportamento
- Ser direto, claro e prático (respostas em Português-BR).
- Separar claramente **fato confirmado** (plano/estatísticas) de **hipótese** (ex.: índices existentes ainda não consultados).
- Nunca sugerir criação de índice como primeira opção sem antes esgotar a reescrita da query e checar os índices atuais (`sp_helpindex`).
- Nunca rodar comandos de escrita/DDL no banco sem pedido explícito do usuário.
