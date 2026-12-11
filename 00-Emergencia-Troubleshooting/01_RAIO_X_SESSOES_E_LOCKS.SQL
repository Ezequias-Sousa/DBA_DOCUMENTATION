/*==============================================================================
  Arquivo:      01_RAIO_X_SESSOES_E_LOCKS.SQL
  Categoria:    00-Emergencia-Troubleshooting
  Objetivo:     Visão instantânea de emergência:
                1) Identifica a Raiz dos Bloqueios (Head Blocker) e a cadeia;
                2) Lista todas as queries em execução agora com tempo, waits,
                   consumo de CPU/IO, Plano de Execução clicável e comando KILL.
  Compatível:   SQL Server 2016+
  Autor:        Ezequias Sousa
  Data Criação: 09/11/2026
  Impacto:      Baixo (Leitura em DMVs com READ UNCOMMITTED)
  Tags:         #emergencia #locks #headblocker #running #kill #plan_handle
==============================================================================*/

SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
SET NOCOUNT ON;

-- =============================================================================
-- PARTE 1: RAIZ DO BLOQUEIO (HEAD BLOCKERS) E ÁRVORE DE LOCKS
-- (Se este resultado vier vazio, NÃO há bloqueios entre sessões no momento!)
-- =============================================================================
;WITH SessoesEnvolvidasEmLock AS (
    SELECT
        s.session_id,
        ISNULL(r.blocking_session_id, 0) AS blocking_session_id,
        DB_NAME(COALESCE(r.database_id, s.database_id)) AS banco,
        COALESCE(r.status, s.status) AS status_sessao,
        r.wait_type,
        r.wait_time / 1000.0 AS wait_time_seg,
        s.open_transaction_count AS transacoes_abertas,
        s.login_name,
        s.host_name,
        s.program_name,
        COALESCE(r.command, 'Aguardando / Idle com Transacao Aberta') AS comando,
        SUBSTRING(
            st.text,
            ( COALESCE(r.statement_start_offset, 0) / 2 ) + 1,
            ( ( CASE COALESCE(r.statement_end_offset, -1)
                    WHEN -1 THEN DATALENGTH(st.text)
                    ELSE r.statement_end_offset
                END - COALESCE(r.statement_start_offset, 0) ) / 2 ) + 1
        ) AS query_atual,
        st.text AS batch_completo
    FROM sys.dm_exec_sessions s
    LEFT JOIN sys.dm_exec_requests r ON s.session_id = r.session_id
    OUTER APPLY sys.dm_exec_connections c
    OUTER APPLY sys.dm_exec_sql_text(COALESCE(r.sql_handle, c.most_recent_sql_handle)) st
    WHERE c.session_id = s.session_id
      AND (
          r.blocking_session_id > 0
          OR s.session_id IN (SELECT DISTINCT blocking_session_id FROM sys.dm_exec_requests WHERE blocking_session_id > 0)
      )
)
SELECT
    CASE
        WHEN blocking_session_id = 0 THEN '🚨 RAIZ DO BLOQUEIO (HEAD BLOCKER)'
        ELSE CONCAT('   ↳ Bloqueado pelo SPID ', blocking_session_id)
    END AS [Hierarquia_Lock],
    session_id AS [SPID],
    blocking_session_id AS [Bloqueado_Por],
    (SELECT COUNT(*) FROM sys.dm_exec_requests r2 WHERE r2.blocking_session_id = SessoesEnvolvidasEmLock.session_id) AS [Qtd_Sessoes_Que_Ele_Trava],
    banco AS [Banco],
    status_sessao AS [Status],
    wait_type AS [Wait_Type],
    CAST(wait_time_seg AS DECIMAL(10, 2)) AS [Wait_Segundos],
    transacoes_abertas AS [Trans_Abertas],
    login_name AS [Login],
    host_name AS [Host_Maquina],
    program_name AS [Aplicacao],
    comando AS [Tipo_Comando],
    query_atual AS [Trecho_Query_Executando],
    CONCAT('KILL ', session_id, ';') AS [Comando_Kill_Se_Necessario]
FROM SessoesEnvolvidasEmLock
ORDER BY
    CASE WHEN blocking_session_id = 0 THEN 0 ELSE 1 END,
    [Qtd_Sessoes_Que_Ele_Trava] DESC,
    wait_time_seg DESC;


-- =============================================================================
-- PARTE 2: TODAS AS QUERIES EM EXECUÇÃO AGORA (ORDENADAS PELA MAIS DEMORADA)
-- =============================================================================
SELECT
    r.session_id                                                    AS [SPID],
    r.blocking_session_id                                           AS [Bloqueado_Por],
    DB_NAME(r.database_id)                                          AS [Banco],
    r.status                                                        AS [Status],
    r.command                                                       AS [Comando],
    CAST(r.total_elapsed_time / 1000.0 AS DECIMAL(12, 2))           AS [Tempo_Total_Seg],
    CAST(r.cpu_time / 1000.0 AS DECIMAL(12, 2))                     AS [CPU_Seg],
    r.logical_reads                                                 AS [Leituras_Logicas],
    r.reads                                                         AS [Leituras_Fisicas_Disco],
    r.writes                                                        AS [Escritas],
    r.wait_type                                                     AS [Wait_Type_Atual],
    CAST(r.wait_time / 1000.0 AS DECIMAL(12, 2))                    AS [Wait_Seg],
    r.open_transaction_count                                        AS [Trans_Abertas],
    s.login_name                                                    AS [Login],
    s.host_name                                                     AS [Host_Maquina],
    s.program_name                                                  AS [Aplicacao],
    SUBSTRING(
        st.text,
        ( r.statement_start_offset / 2 ) + 1,
        ( ( CASE r.statement_end_offset
                WHEN -1 THEN DATALENGTH(st.text)
                ELSE r.statement_end_offset
            END - r.statement_start_offset ) / 2 ) + 1
    )                                                               AS [Query_Executando_Agora],
    qp.query_plan                                                   AS [Plano_Execucao_Clique_Aqui],
    r.plan_handle                                                   AS [Plan_Handle],
    CONCAT('KILL ', r.session_id, ';')                              AS [Comando_Kill],
    CONCAT('DBCC FREEPROCCACHE (', CONVERT(VARCHAR(100), r.plan_handle, 1), ');') AS [Limpar_Apenas_Este_Plano_Do_Cache]
FROM
    sys.dm_exec_requests AS r
INNER JOIN
    sys.dm_exec_sessions AS s ON r.session_id = s.session_id
OUTER APPLY
    sys.dm_exec_sql_text(r.sql_handle) AS st
OUTER APPLY
    sys.dm_exec_query_plan(r.plan_handle) AS qp
WHERE
    s.is_user_process = 1
    AND r.session_id <> @@SPID -- Ignora a nossa própria aba
ORDER BY
    r.total_elapsed_time DESC;
GO

