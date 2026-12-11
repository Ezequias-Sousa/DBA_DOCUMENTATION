/* ============================================================================
   EXTENDED EVENTS RAPIDO  -  captura as queries de um teste e mostra o resultado
   4 passos. Rode UM PASSO DE CADA VEZ (selecione o passo inteiro e aperte F5).

   Antes de comecar:
     - A pasta dos arquivos fica NO SERVIDOR do SQL Server (nao na sua maquina), precisa JA EXISTIR
       e a conta de servico do SQL Server precisa poder escrever nela.
     - Permissoes: ALTER ANY EVENT SESSION e VIEW SERVER STATE.
     - Nao testado em SQL Server pelo autor: faca primeiro uma captura curta (2 minutos).
   ============================================================================ */


/* ===== PASSO 1: CRIAR E INICIAR a captura (faca antes de o teste comecar) ===== */
DECLARE @Pasta   NVARCHAR(260) = N'D:\XE\';        -- <<< EDITE: pasta que existe no servidor, terminando com \
DECLARE @Maquina NVARCHAR(128) = N'%MAQUINA%';     -- <<< EDITE: nome da maquina que executa o teste (aceita %), ou NULL
DECLARE @App     NVARCHAR(128) = NULL;             -- <<< EDITE (opcional): Application Name (aceita %), ou NULL

-- monta o filtro (pelo menos um dos dois deve ser informado)
DECLARE @filtro NVARCHAR(1000) = N'';
IF @Maquina IS NOT NULL
    SET @filtro = N'[sqlserver].[like_i_sql_unicode_string]([sqlserver].[client_hostname],N'''
                + REPLACE(@Maquina, N'''', N'''''') + N''')';
IF @App IS NOT NULL
    SET @filtro += CASE WHEN @filtro = N'' THEN N'' ELSE N' AND ' END
                + N'[sqlserver].[like_i_sql_unicode_string]([sqlserver].[client_app_name],N'''
                + REPLACE(@App, N'''', N'''''') + N''')';
IF @filtro = N''
BEGIN
    RAISERROR('Informe @Maquina ou @App.', 16, 1);
    RETURN;
END;
IF REPLACE(REPLACE(ISNULL(@Maquina, N'x'), N'%', N''), N'_', N'') = N''
   OR REPLACE(REPLACE(ISNULL(@App, N'x'), N'%', N''), N'_', N'') = N''
BEGIN
    RAISERROR('Filtro so com curingas capturaria tudo: refine.', 16, 1);
    RETURN;
END;

-- recria a sessao do zero
IF EXISTS (SELECT 1 FROM sys.server_event_sessions WHERE name = N'xe_rapido')
    DROP EVENT SESSION [xe_rapido] ON SERVER;

DECLARE @acoes NVARCHAR(400) =
    N'ACTION ([sqlserver].[client_app_name], [sqlserver].[client_hostname], [sqlserver].[database_name], [sqlserver].[query_hash])';

DECLARE @sql NVARCHAR(MAX) = N'
CREATE EVENT SESSION [xe_rapido] ON SERVER
ADD EVENT sqlserver.rpc_completed          (' + @acoes + N' WHERE (' + @filtro + N')),
ADD EVENT sqlserver.sql_batch_completed    (' + @acoes + N' WHERE (' + @filtro + N')),
ADD EVENT sqlserver.plan_affecting_convert (' + @acoes + N' WHERE (' + @filtro + N')),
ADD EVENT sqlserver.error_reported         (' + @acoes + N' WHERE ([severity]>=(11) AND ' + @filtro + N'))
ADD TARGET package0.event_file (SET filename = N''' + @Pasta + N'xe_rapido.xel'', max_file_size = (200), max_rollover_files = (5))
WITH (MAX_MEMORY = 8192 KB, EVENT_RETENTION_MODE = ALLOW_SINGLE_EVENT_LOSS, MAX_DISPATCH_LATENCY = 5 SECONDS, STARTUP_STATE = OFF);';
EXEC (@sql);

ALTER EVENT SESSION [xe_rapido] ON SERVER STATE = START;

-- confirma: deve aparecer 1 linha (a sessao esta rodando)
SELECT name AS sessao_rodando, create_time AS iniciada_em FROM sys.dm_xe_sessions WHERE name = N'xe_rapido';
GO

/* >>> AGORA execute o teste <<< */


/* ===== PASSO 2: PARAR a captura (quando o teste terminar) ===== */
ALTER EVENT SESSION [xe_rapido] ON SERVER STATE = STOP;
GO


/* ===== PASSO 3: VER O RESULTADO (4 consultas, rode as quatro juntas) ===== */
DECLARE @Pasta NVARCHAR(260) = N'D:\XE\';          -- <<< a mesma pasta do passo 1

-- permite rodar o passo 3 mais de uma vez na mesma janela do SSMS
IF OBJECT_ID(N'tempdb..#ev') IS NOT NULL DROP TABLE #ev;

SELECT
    Evento      = x.value('(event/@name)[1]', 'varchar(60)'),
    Aplicacao   = x.value('(event/action[@name="client_app_name"]/value)[1]', 'nvarchar(256)'),
    Maquina     = x.value('(event/action[@name="client_hostname"]/value)[1]', 'nvarchar(256)'),
    Banco       = x.value('(event/action[@name="database_name"]/value)[1]', 'nvarchar(256)'),
    CPU_us      = x.value('(event/data[@name="cpu_time"]/value)[1]', 'bigint'),
    Duracao_us  = x.value('(event/data[@name="duration"]/value)[1]', 'bigint'),
    Leituras    = x.value('(event/data[@name="logical_reads"]/value)[1]', 'bigint'),
    QueryHash   = x.value('(event/action[@name="query_hash"]/value)[1]', 'decimal(20,0)'),   -- pode vir vazio nos eventos RPC: nao usado para agrupar
    Convert_    = x.value('(event/data[@name="convert_issue"]/text)[1]', 'varchar(60)'),
    Expressao   = x.value('(event/data[@name="expression"]/value)[1]', 'nvarchar(1000)'),
    Erro        = x.value('(event/data[@name="message"]/value)[1]', 'nvarchar(2000)'),
    Texto       = COALESCE(x.value('(event/data[@name="statement"]/value)[1]', 'nvarchar(max)'),
                           x.value('(event/data[@name="batch_text"]/value)[1]', 'nvarchar(max)'))
INTO #ev
FROM (SELECT CAST(event_data AS XML) AS x
      FROM sys.fn_xe_file_target_read_file(@Pasta + N'xe_rapido*.xel', NULL, NULL, NULL)) AS e;

-- 3a) QUERIES MAIS CARAS (agrupadas pelo texto da instrucao, sem os valores dos parametros)
SELECT TOP (30)
    Execucoes             = COUNT(*),
    CPU_Total_ms          = SUM(e.CPU_us) / 1000,
    CPU_Medio_ms          = AVG(e.CPU_us * 1.0) / 1000,
    Duracao_Media_ms      = AVG(e.Duracao_us * 1.0) / 1000,
    Duracao_Max_ms        = MAX(e.Duracao_us) / 1000.0,
    Leituras_Medias       = AVG(e.Leituras * 1.0),
    Parametros_Declarados = MIN(p.decl),
    Aplicacao             = MIN(e.Aplicacao),
    Exemplo_da_Query      = MIN(LEFT(p.stmt, 300))
FROM #ev AS e
CROSS APPLY (SELECT i = CHARINDEX(N''',N''@', e.Texto)) AS a
CROSS APPLY (SELECT stmt = CASE WHEN a.i > 0 THEN LEFT(e.Texto, a.i) ELSE LEFT(e.Texto, 4000) END,
                    decl = CASE WHEN a.i > 0
                                THEN SUBSTRING(e.Texto, a.i + 4,
                                               ISNULL(NULLIF(CHARINDEX(N''',@', e.Texto, a.i + 4), 0) - (a.i + 4), 2000))
                           END) AS p
WHERE e.Evento IN ('rpc_completed', 'sql_batch_completed')
GROUP BY HASHBYTES('SHA2_256', LEFT(p.stmt, 4000))
ORDER BY SUM(e.CPU_us) DESC;

-- 3b) CONVERSOES IMPLICITAS que afetam o plano (vazio = nenhuma capturada)
SELECT Convert_ AS tipo_do_problema, Expressao, COUNT(*) AS ocorrencias
FROM #ev
WHERE Evento = 'plan_affecting_convert'
GROUP BY Convert_, Expressao
ORDER BY ocorrencias DESC;

-- 3c) ERROS durante o teste (vazio = nenhum)
SELECT Erro, COUNT(*) AS ocorrencias
FROM #ev
WHERE Evento = 'error_reported'
GROUP BY Erro
ORDER BY ocorrencias DESC;

-- 3d) TEXTO COMPLETO das 5 queries mais caras, SEM os valores dos parametros (para pedir proposta de melhoria).
--     Atencao: chamadas sem parametro (batch) podem trazer valores literais no texto: revise antes de enviar.
SELECT TOP (5)
    CPU_Total_ms   = SUM(e.CPU_us) / 1000,
    Execucoes      = COUNT(*),
    Texto_Completo = MIN(p.stmt)
FROM #ev AS e
CROSS APPLY (SELECT i = CHARINDEX(N''',N''@', e.Texto)) AS a
CROSS APPLY (SELECT stmt = CASE WHEN a.i > 0 THEN LEFT(e.Texto, a.i) ELSE LEFT(e.Texto, 4000) END) AS p
WHERE e.Evento IN ('rpc_completed', 'sql_batch_completed')
  AND e.Texto NOT LIKE N'%set context_info%'          -- ignora chamadas de infraestrutura (APM e pool de conexoes)
  AND e.Texto NOT LIKE N'%sp_reset_connection%'
GROUP BY HASHBYTES('SHA2_256', LEFT(p.stmt, 4000))
ORDER BY SUM(e.CPU_us) DESC;
GO


/* ===== PASSO 4: LIMPAR (quando nao precisar mais) ===== */
DROP EVENT SESSION [xe_rapido] ON SERVER;
-- depois apague manualmente os arquivos xe_rapido*.xel da pasta
GO
