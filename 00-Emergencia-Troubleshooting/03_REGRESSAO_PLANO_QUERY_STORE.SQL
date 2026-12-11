/*==============================================================================
  Arquivo:      03_REGRESSAO_PLANO_QUERY_STORE.SQL
  Categoria:    00-Emergencia-Troubleshooting
  Objetivo:     Encontrar rapidamente no Query Store (QS) uma query da aplicação
                que perdeu o plano de execução (Plan Regression), comparar a
                performance de cada plano (plan_id) e já gerar o comando pronto
                para FORÇAR O PLANO BOM (sp_query_store_force_plan).
  Compatível:   SQL Server 2016+ (Com Query Store habilitado no banco)
  Autor:        Ezequias Sousa
  Data Criação: 09/11/2026
  Impacto:      Baixo (Consulta visões internas do Query Store)
  Tags:         #emergencia #querystore #planregression #forceplan #performance
==============================================================================*/

SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
SET NOCOUNT ON;

USE [XXXX]; -- Altere para o banco onde a query roda!
GO

-- =============================================================================
-- PARÂMETROS DE BUSCA RÁPIDA (Preencha se já souber um trecho da query ou ID)
-- =============================================================================
DECLARE @DiasHistorico   INT            = 7;    -- Olhar os últimos X dias no Query Store
DECLARE @TrechoDaQuery   NVARCHAR(200)  = NULL; -- Ex: 'SELECT * FROM Pedidos WHERE' (NULL = busca todas que mudaram de plano)
DECLARE @QueryId         BIGINT         = NULL; -- Se já souber o query_id, informe aqui (ex: 1542)


-- =============================================================================
-- CONSULTA: COMPARA OS PLANOS DE EXECUÇÃO E GERA O COMANDO DE FORCE PLAN
-- =============================================================================
;WITH QueriesComMultiplosPlanos AS (
    SELECT
        p.query_id,
        COUNT(DISTINCT p.plan_id) AS qtd_planos_distintos
    FROM
        sys.query_store_plan AS p
    INNER JOIN
        sys.query_store_runtime_stats AS rs ON p.plan_id = rs.plan_id
    INNER JOIN
        sys.query_store_runtime_stats_interval AS rsi ON rs.runtime_stats_interval_id = rsi.runtime_stats_interval_id
    WHERE
        rsi.start_time >= DATEADD(DAY, -@DiasHistorico, GETUTCDATE())
    GROUP BY
        p.query_id
    HAVING
        COUNT(DISTINCT p.query_id) >= 1
)
SELECT TOP (100)
    q.query_id                                                          AS [Query_ID],
    p.plan_id                                                           AS [Plan_ID],
    mp.qtd_planos_distintos                                             AS [Qtd_Planos_Da_Query],
    ISNULL(OBJECT_NAME(q.object_id), 'Ad-Hoc / Query da Aplicacao')     AS [Procedure_Ou_Objeto],
    CASE
        WHEN p.is_forced_plan = 1 THEN ' PLANO FORCADO ATUALMENTE'
        ELSE 'Normal'
    END                                                                 AS [Status_Force_Plan],
    SUM(rs.count_executions)                                            AS [Total_Execucoes],

    -- Tempos em Milissegundos (no Query Store o duration fica em microssegundos, por isso / 1000.0)
    CAST(AVG(rs.avg_duration) / 1000.0 AS DECIMAL(18, 2))               AS [Media_Duracao_ms],
    CAST(MIN(rs.min_duration) / 1000.0 AS DECIMAL(18, 2))               AS [Min_Duracao_ms],
    CAST(MAX(rs.max_duration) / 1000.0 AS DECIMAL(18, 2))               AS [Max_Duracao_ms],
    CAST(AVG(rs.avg_cpu_time) / 1000.0 AS DECIMAL(18, 2))               AS [Media_CPU_ms],
    CAST(AVG(rs.avg_logical_io_reads) AS DECIMAL(18, 0))                AS [Media_Leituras_Logicas],

    DATEADD(HOUR, DATEDIFF(HOUR, GETUTCDATE(), GETDATE()), MIN(rsi.start_time)) AS [Primeira_Exec_No_Periodo],
    DATEADD(HOUR, DATEDIFF(HOUR, GETUTCDATE(), GETDATE()), MAX(rsi.end_time))   AS [Ultima_Exec_No_Periodo],

    qt.query_sql_text                                                   AS [Texto_Da_Query],
    TRY_CAST(p.query_plan AS XML)                                       AS [Plano_XML_Clique_Para_Abrir],

    -- Comandos prontos para copiar e executar em caso de regressão de plano!
    CONCAT(
        'EXEC sys.sp_query_store_force_plan @query_id = ', q.query_id,
        ', @plan_id = ', p.plan_id, ';'
    )                                                                   AS [Comando_FORCAR_Este_Plano],
    CONCAT(
        'EXEC sys.sp_query_store_unforce_plan @query_id = ', q.query_id,
        ', @plan_id = ', p.plan_id, ';'
    )                                                                   AS [Comando_DESFORCAR_Plano]
FROM
    sys.query_store_query AS q
INNER JOIN
    sys.query_store_query_text AS qt ON q.query_text_id = qt.query_text_id
INNER JOIN
    sys.query_store_plan AS p ON q.query_id = p.query_id
INNER JOIN
    sys.query_store_runtime_stats AS rs ON p.plan_id = rs.plan_id
INNER JOIN
    sys.query_store_runtime_stats_interval AS rsi ON rs.runtime_stats_interval_id = rsi.runtime_stats_interval_id
INNER JOIN
    QueriesComMultiplosPlanos AS mp ON q.query_id = mp.query_id
WHERE
    rsi.start_time >= DATEADD(DAY, -@DiasHistorico, GETUTCDATE())
    AND (
        -- Se você não filtrou por texto nem por ID, traz apenas queries que tiveram MAIS DE 1 PLANO (potencial regressão)
        (@TrechoDaQuery IS NULL AND @QueryId IS NULL AND mp.qtd_planos_distintos > 1)
        OR (@TrechoDaQuery IS NOT NULL AND qt.query_sql_text LIKE '%' + @TrechoDaQuery + '%')
        OR (@QueryId IS NOT NULL AND q.query_id = @QueryId)
    )
GROUP BY
    q.query_id,
    p.plan_id,
    mp.qtd_planos_distintos,
    q.object_id,
    p.is_forced_plan,
    qt.query_sql_text,
    p.query_plan
ORDER BY
    q.query_id DESC,
    [Media_Duracao_ms] ASC; -- O plano mais rápido de cada Query_ID aparece no topo!
GO

