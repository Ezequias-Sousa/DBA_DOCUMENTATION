/*==============================================================================
  Arquivo:      02_TEMPESTADE_CONEXOES_APLICACAO.SQL
  Categoria:    00-Emergencia-Troubleshooting
  Objetivo:     Diagnosticar quando uma aplicação abre dezenas/centenas de
                conexões simultâneas (ex: 64 SPIDs disputando recurso entre si)
                ou quando o total de conexões do banco sobe drasticamente.
  Compatível:   SQL Server 2016+
  Autor:        Ezequias Sousa
  Data Criação: 09/11/2026
  Impacto:      Baixo (Leitura em DMVs com READ UNCOMMITTED)
  Tags:         #emergencia #conexoes #spid #contention #aplicacao #pool
==============================================================================*/

SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
SET NOCOUNT ON;

-- =============================================================================
-- VISÃO 1: RANKING DE CONEXÕES POR APLICAÇÃO / HOST / LOGIN / BANCO
-- (Mostra quem está abrindo conexões em excesso e quantas estão ativas vs paradas)
-- =============================================================================
SELECT
    DB_NAME(s.database_id)                                              AS [Banco],
    ISNULL(NULLIF(s.program_name, ''), '(Sem Nome de App)')             AS [Aplicacao],
    ISNULL(s.host_name, '(Sem Host)')                                   AS [Host_Servidor_App],
    s.login_name                                                        AS [Login],
    COUNT(*)                                                            AS [Total_Conexoes_SPIDs],
    SUM(CASE WHEN s.status IN ('running', 'runnable', 'suspended') THEN 1 ELSE 0 END) AS [Disputando_Recurso_Ativas],
    SUM(CASE WHEN s.status = 'sleeping' THEN 1 ELSE 0 END)              AS [Paradas_Sleeping_No_Pool],
    SUM(CASE WHEN s.open_transaction_count > 0 THEN 1 ELSE 0 END)       AS [Com_Transacao_Aberta],
    SUM(CASE WHEN s.status = 'sleeping' AND s.open_transaction_count > 0 THEN 1 ELSE 0 END) AS [PERIGO_Sleeping_Com_Transacao],
    MIN(s.login_time)                                                   AS [Conexao_Mais_Antiga],
    MAX(s.login_time)                                                   AS [Conexao_Mais_Recente]
FROM
    sys.dm_exec_sessions AS s
WHERE
    s.is_user_process = 1
GROUP BY
    DB_NAME(s.database_id),
    s.program_name,
    s.host_name,
    s.login_name
ORDER BY
    [Disputando_Recurso_Ativas] DESC,
    [Total_Conexoes_SPIDs] DESC;


-- =============================================================================
-- VISÃO 2: QUERIES QUE ESTÃO ENCAVALANDO (EX: 64 SPIDs RODANDO A MESMA QUERY!)
-- (Agrupa as sessões ativas pela query para você ver qual comando está duplicado)
-- =============================================================================
SELECT
    COUNT(r.session_id)                                                 AS [Qtd_SPIDs_Simultaneos],
    DB_NAME(r.database_id)                                              AS [Banco],
    s.program_name                                                      AS [Aplicacao],
    s.login_name                                                        AS [Login],
    SUM(CASE WHEN r.blocking_session_id > 0 THEN 1 ELSE 0 END)          AS [Qtd_Em_Lock],
    MAX(r.wait_type)                                                    AS [Wait_Type_Predominante],
    CAST(MAX(r.total_elapsed_time) / 1000.0 AS DECIMAL(12, 2))          AS [Maior_Tempo_Seg],
    CAST(AVG(r.total_elapsed_time) / 1000.0 AS DECIMAL(12, 2))          AS [Tempo_Medio_Seg],
    SUM(r.logical_reads)                                                AS [Soma_Leituras_Logicas],
    MIN(st.text)                                                        AS [Texto_Da_Query_Concorrente],
    r.query_hash                                                        AS [Query_Hash],
    MAX(r.plan_handle)                                                  AS [Plan_Handle_Exemplo]
FROM
    sys.dm_exec_requests AS r
INNER JOIN
    sys.dm_exec_sessions AS s ON r.session_id = s.session_id
OUTER APPLY
    sys.dm_exec_sql_text(r.sql_handle) AS st
WHERE
    s.is_user_process = 1
    AND r.session_id <> @@SPID
GROUP BY
    DB_NAME(r.database_id),
    s.program_name,
    s.login_name,
    r.query_hash
HAVING
    COUNT(r.session_id) > 1 -- Mostra queries que têm 2 ou mais SPIDs rodando ao mesmo tempo
ORDER BY
    [Qtd_SPIDs_Simultaneos] DESC,
    [Maior_Tempo_Seg] DESC;


-- =============================================================================
-- VISÃO 3: GERADOR DE KILL EM LOTE (CASO PRECISE DERRUBAR CONEXÕES DE UMA APP)
-- (Apenas GERA o texto do comando KILL na grid; não executa sozinho!)
-- =============================================================================
DECLARE @FiltroLogin       SYSNAME       = NULL; -- Ex: 'usr_app_vendas'
DECLARE @FiltroHost        NVARCHAR(128) = NULL; -- Ex: 'SRV-APP-01'
DECLARE @FiltroProgramName NVARCHAR(128) = NULL; -- Ex: '.Net SqlClient Data Provider'

SELECT
    s.session_id,
    DB_NAME(s.database_id) AS [Banco],
    s.login_name,
    s.host_name,
    s.program_name,
    s.status,
    s.open_transaction_count,
    CONCAT('KILL ', s.session_id, '; -- ', s.login_name, ' | ', s.host_name, ' | ', s.status) AS [Script_Kill_Para_Copiar]
FROM
    sys.dm_exec_sessions AS s
WHERE
    s.is_user_process = 1
    AND s.session_id <> @@SPID
    AND (@FiltroLogin       IS NULL OR s.login_name   = @FiltroLogin)
    AND (@FiltroHost        IS NULL OR s.host_name    = @FiltroHost)
    AND (@FiltroProgramName IS NULL OR s.program_name LIKE '%' + @FiltroProgramName + '%')
ORDER BY
    s.status ASC,
    s.login_time ASC;
GO

