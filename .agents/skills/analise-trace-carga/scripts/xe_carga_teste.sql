/* ============================================================================
   Extended Events (XE) para teste de carga  -  substitui o SQL Server Profiler
   ----------------------------------------------------------------------------
   Rode os BLOCOS UM DE CADA VEZ, na ordem (selecione o bloco e execute com F5).
   Requisitos: SQL Server 2016 ou superior.
   Permissoes: ALTER ANY EVENT SESSION (criar/iniciar/parar) e VIEW SERVER STATE (ler).
   A pasta dos arquivos .xel fica NO SERVIDOR do SQL Server (nao na sua maquina) e a
   conta de servico do SQL Server precisa de permissao de escrita nela.
   Nao testado em SQL Server pelo autor: valide primeiro num teste curto.

   O que a sessao captura (somente o que casar com os FILTROS informados: aplicacao, maquina e/ou banco):
     rpc_completed, sql_batch_completed   -> custo de cada execucao (equivale ao trace)
     plan_affecting_convert               -> conversoes implicitas que afetam o plano, AO VIVO
     error_reported (severidade >= 11)    -> erros durante o teste
   Diferencas para o Profiler:
     - cpu_time e duration vem em MICROSSEGUNDOS; o BLOCO 5 converte a CPU para ms e grava
       as colunas com os mesmos nomes do Profiler, para a procedure usp_ResumoTraceCarga
       funcionar sem mudanca.
     - o timestamp do XE e UTC; o BLOCO 5 converte para o horario local do servidor.
   ============================================================================ */


/* ---------------------------------------------------------------------------
   BLOCO 0 (opcional): DESCOBRIR o Application Name e o hostname
   Rode enquanto a aplicacao esta em uso. Util quando o desenvolvedor nao sabe o Application Name.
   Se o nome aparecer generico (ex.: '.Net SqlClient Data Provider'), isso ja e um achado do criterio de nome de aplicacao.
   --------------------------------------------------------------------------- */
SELECT s.host_name, s.program_name AS application_name, s.login_name,
       DB_NAME(s.database_id) AS banco, COUNT(*) AS sessoes
FROM sys.dm_exec_sessions AS s
WHERE s.is_user_process = 1
  AND s.host_name LIKE N'%MAQUINA%'                 -- ajuste (aceita %)
GROUP BY s.host_name, s.program_name, s.login_name, DB_NAME(s.database_id)
ORDER BY sessoes DESC;
GO


/* ---------------------------------------------------------------------------
   BLOCO 1: CRIAR a sessao (ainda nao captura nada)

   FILTROS (informe pelo menos um; os informados se combinam com AND):
     @Apps   = Application Name           ex.: N'CentralPedidos.Deposito.Api'   ou  N'CentralPedidos%'
     @Hosts  = hostname da maquina cliente ex.: N'%MAQUINA%'                      ou  N'%MAQ01%,%MAQ02%'
     @Bancos = banco de contexto           ex.: N'Cosmos_v14b'
   Cada filtro aceita curingas do LIKE (% e _) e VARIOS valores separados por virgula (um OU entre eles).
   A comparacao nao diferencia maiusculas de minusculas. Observacao: '_' e curinga de 1 caractere;
   a virgula e o separador, entao nao pode fazer parte do padrao.
   --------------------------------------------------------------------------- */
DECLARE @Sessao NVARCHAR(100)  = N'xe_carga_teste';
DECLARE @Pasta  NVARCHAR(260)  = N'D:\XE\';          -- pasta que JA EXISTE no servidor, terminando com \
DECLARE @Apps   NVARCHAR(1000) = NULL;               -- ex.: N'CentralPedidos.Deposito.Api'
DECLARE @Hosts  NVARCHAR(1000) = N'%MAQUINA%';       -- ex.: N'%MAQ01%,%MAQ02%'
DECLARE @Bancos NVARCHAR(1000) = NULL;               -- ex.: N'Cosmos_v14b'

-- 1) separa cada lista (por virgula) em padroes individuais
DECLARE @f TABLE (campo VARCHAR(30), padrao NVARCHAR(200));
DECLARE @entradas TABLE (campo VARCHAR(30), lista NVARCHAR(1000));
INSERT @entradas VALUES ('client_app_name', @Apps), ('client_hostname', @Hosts), ('database_name', @Bancos);

DECLARE @campo VARCHAR(30), @lista NVARCHAR(1000), @i INT;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR
    SELECT campo, lista FROM @entradas WHERE NULLIF(LTRIM(RTRIM(lista)), N'') IS NOT NULL;
OPEN c;
FETCH NEXT FROM c INTO @campo, @lista;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @lista = @lista + N',';
    WHILE LEN(@lista) > 0
    BEGIN
        SET @i = CHARINDEX(N',', @lista);
        INSERT @f VALUES (@campo, LTRIM(RTRIM(LEFT(@lista, @i - 1))));
        SET @lista = SUBSTRING(@lista, @i + 1, 1000);
    END;
    FETCH NEXT FROM c INTO @campo, @lista;
END;
CLOSE c;
DEALLOCATE c;
DELETE FROM @f WHERE padrao = N'';

-- 2) protecoes: exige filtro e recusa padrao so com curingas (capturaria o servidor inteiro)
IF NOT EXISTS (SELECT 1 FROM @f)
BEGIN
    RAISERROR('Informe ao menos um filtro: @Apps, @Hosts ou @Bancos.', 16, 1);
    RETURN;
END;
IF EXISTS (SELECT 1 FROM @f WHERE REPLACE(REPLACE(padrao, N'%', N''), N'_', N'') = N'')
BEGIN
    RAISERROR('Filtro apenas com curingas capturaria tudo: refine o padrao.', 16, 1);
    RETURN;
END;

-- 3) monta o predicado:  (campo LIKE p1 OR campo LIKE p2) AND (outro campo ...)
DECLARE @filtro NVARCHAR(MAX) =
    STUFF((SELECT N' AND ' + g.grupo
           FROM (SELECT f.campo,
                        grupo = N'(' + STUFF((SELECT N' OR [sqlserver].[like_i_sql_unicode_string]([sqlserver].[' + x.campo
                                                     + N'],N''' + REPLACE(x.padrao, N'''', N'''''') + N''')'
                                              FROM @f AS x WHERE x.campo = f.campo
                                              FOR XML PATH(N''), TYPE).value('.', 'nvarchar(max)'), 1, 4, N'') + N')'
                 FROM @f AS f GROUP BY f.campo) AS g
           FOR XML PATH(N''), TYPE).value('.', 'nvarchar(max)'), 1, 5, N'');

IF EXISTS (SELECT 1 FROM sys.server_event_sessions WHERE name = @Sessao)
    EXEC (N'DROP EVENT SESSION ' + QUOTENAME(@Sessao) + N' ON SERVER;');

DECLARE @acoes NVARCHAR(600) =
    N'ACTION ([sqlserver].[client_app_name], [sqlserver].[client_hostname], [sqlserver].[database_name], '
  + N'[sqlserver].[username], [sqlserver].[session_id], [sqlserver].[query_hash], [sqlserver].[query_plan_hash])';

DECLARE @sql NVARCHAR(MAX) = N'
CREATE EVENT SESSION ' + QUOTENAME(@Sessao) + N' ON SERVER
ADD EVENT sqlserver.rpc_completed          (' + @acoes + N' WHERE (' + @filtro + N')),
ADD EVENT sqlserver.sql_batch_completed    (' + @acoes + N' WHERE (' + @filtro + N')),
ADD EVENT sqlserver.plan_affecting_convert (' + @acoes + N' WHERE (' + @filtro + N')),
ADD EVENT sqlserver.error_reported         (' + @acoes + N' WHERE ([severity]>=(11) AND ' + @filtro + N'))
ADD TARGET package0.event_file (SET filename = N''' + @Pasta + @Sessao + N'.xel'', max_file_size = (200), max_rollover_files = (5))
WITH (MAX_MEMORY = 8192 KB, EVENT_RETENTION_MODE = ALLOW_SINGLE_EVENT_LOSS,
      MAX_DISPATCH_LATENCY = 5 SECONDS, STARTUP_STATE = OFF);';
EXEC (@sql);

-- mostra o filtro aplicado e confere que a sessao existe (running = 0 ainda)
SELECT @filtro AS filtro_aplicado;
SELECT s.name, s.startup_state, r.create_time AS iniciada_em
FROM sys.server_event_sessions AS s
LEFT JOIN sys.dm_xe_sessions   AS r ON r.name = s.name
WHERE s.name = @Sessao;
GO


/* ---------------------------------------------------------------------------
   BLOCO 2: INICIAR a captura  (faca ANTES de o time disparar o teste)
   --------------------------------------------------------------------------- */
ALTER EVENT SESSION [xe_carga_teste] ON SERVER STATE = START;
GO

/* OPCIONAL (somente STG, com cuidado): o evento plan_affecting_convert so dispara quando um plano e
   COMPILADO. Para capturar tambem as queries que ja estavam em cache, limpe o cache de planos do banco
   (rode com o banco da aplicacao selecionado). Queries com OPTION (RECOMPILE) disparam sempre.
USE [Cosmos_v14b];
ALTER DATABASE SCOPED CONFIGURATION CLEAR PROCEDURE_CACHE;
*/

/* >>> AGORA o time executa o teste de carga <<< */


/* ---------------------------------------------------------------------------
   BLOCO 3: ACOMPANHAR (opcional) - quantos eventos ja foram capturados
   --------------------------------------------------------------------------- */
SELECT s.name, s.create_time, t.target_name,
       CAST(t.target_data AS XML).value('(EventFileTarget/File/@name)[1]', 'nvarchar(400)') AS arquivo
FROM sys.dm_xe_sessions AS s
JOIN sys.dm_xe_session_targets AS t ON t.event_session_address = s.address
WHERE s.name = N'xe_carga_teste';
GO


/* ---------------------------------------------------------------------------
   BLOCO 4: PARAR a captura (grava o que estiver pendente)
   --------------------------------------------------------------------------- */
ALTER EVENT SESSION [xe_carga_teste] ON SERVER STATE = STOP;
GO


/* ---------------------------------------------------------------------------
   BLOCO 5: CARREGAR os arquivos .xel numa tabela com as colunas do Profiler
   Depois, analise com:  EXEC dbo.usp_ResumoTraceCarga @Tabela = 'dbo.ZXE_...', @RetornarJson = 1;
   --------------------------------------------------------------------------- */
DECLARE @Sessao NVARCHAR(100) = N'xe_carga_teste';
DECLARE @Pasta  NVARCHAR(260) = N'D:\XE\';                          -- a mesma pasta do BLOCO 1
DECLARE @Tabela NVARCHAR(200) = N'dbo.ZXE_CENTRALPEDIDOS_19112026'; -- NOVA tabela (nao pode existir)

DECLARE @arq NVARCHAR(400) = @Pasta + @Sessao + N'*.xel';
DECLARE @dif INT = DATEDIFF(MINUTE, GETUTCDATE(), GETDATE());        -- UTC -> horario local do servidor

DECLARE @sql NVARCHAR(MAX) = N'
;WITH ev AS (
    SELECT CAST(event_data AS XML) AS x
    FROM sys.fn_xe_file_target_read_file(@arq, NULL, NULL, NULL)
)
SELECT
    EventClass      = CAST(CASE x.value(''(event/@name)[1]'', ''varchar(60)'')
                               WHEN ''rpc_completed''       THEN 10
                               WHEN ''sql_batch_completed'' THEN 12
                               ELSE 0 END AS INT),
    Evento          = x.value(''(event/@name)[1]'', ''varchar(60)''),
    StartTime       = DATEADD(MINUTE, @dif, x.value(''(event/@timestamp)[1]'', ''datetime2(3)'')),
    ApplicationName = x.value(''(event/action[@name="client_app_name"]/value)[1]'', ''nvarchar(256)''),
    DatabaseName    = x.value(''(event/action[@name="database_name"]/value)[1]'',   ''nvarchar(256)''),
    HostName        = x.value(''(event/action[@name="client_hostname"]/value)[1]'',  ''nvarchar(256)''),
    LoginName       = x.value(''(event/action[@name="username"]/value)[1]'',         ''nvarchar(256)''),
    SPID            = x.value(''(event/action[@name="session_id"]/value)[1]'',       ''int''),
    CPU             = CAST(x.value(''(event/data[@name="cpu_time"]/value)[1]'', ''bigint'') / 1000 AS INT),  -- ms
    Duration        = x.value(''(event/data[@name="duration"]/value)[1]'',      ''bigint''),                 -- microssegundos
    Reads           = x.value(''(event/data[@name="logical_reads"]/value)[1]'', ''bigint''),
    Writes          = x.value(''(event/data[@name="writes"]/value)[1]'',        ''bigint''),
    RowCounts       = x.value(''(event/data[@name="row_count"]/value)[1]'',     ''bigint''),
    QueryHash       = x.value(''(event/action[@name="query_hash"]/value)[1]'',  ''decimal(20,0)''),   -- pode vir vazio nos eventos RPC (a procedure nao usa esta coluna)
    ConvertIssue    = x.value(''(event/data[@name="convert_issue"]/text)[1]'',  ''varchar(60)''),
    Expressao       = x.value(''(event/data[@name="expression"]/value)[1]'',    ''nvarchar(1000)''),
    Erro            = x.value(''(event/data[@name="message"]/value)[1]'',       ''nvarchar(2000)''),
    TextData        = COALESCE(x.value(''(event/data[@name="statement"]/value)[1]'',  ''nvarchar(max)''),
                               x.value(''(event/data[@name="batch_text"]/value)[1]'', ''nvarchar(max)''))
INTO ' + @Tabela + N'
FROM ev;';
EXEC sp_executesql @sql, N'@arq NVARCHAR(400), @dif INT', @arq = @arq, @dif = @dif;

-- conferencia rapida
DECLARE @chk NVARCHAR(MAX) = N'SELECT Evento, COUNT(*) AS Eventos, MIN(StartTime) AS Inicio, MAX(StartTime) AS Fim FROM ' + @Tabela + N' GROUP BY Evento;';
EXEC (@chk);
GO


/* ---------------------------------------------------------------------------
   BLOCO 6: conversoes implicitas capturadas ao vivo (da tabela criada no BLOCO 5)
   --------------------------------------------------------------------------- */
-- SELECT ConvertIssue, Expressao, COUNT(*) AS Ocorrencias
-- FROM dbo.ZXE_CENTRALPEDIDOS_19112026
-- WHERE Evento = 'plan_affecting_convert'
-- GROUP BY ConvertIssue, Expressao ORDER BY Ocorrencias DESC;


/* ---------------------------------------------------------------------------
   BLOCO 7: LIMPEZA (quando terminar de usar)
   --------------------------------------------------------------------------- */
-- DROP EVENT SESSION [xe_carga_teste] ON SERVER;
-- depois apague manualmente os arquivos .xel da pasta
