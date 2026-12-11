​/* ============================================================================
   Extended Events (XE) para teste de carga  -  substitui o SQL Server Profiler
   ----------------------------------------------------------------------------
   Rode os BLOCOS UM DE CADA VEZ, na ordem (selecione o bloco e execute com F5).
   Nome da sessao: o padrao e xe_carga_teste. Se quiser outro nome (por exemplo, testes de duas aplicacoes ao mesmo
   tempo), troque a linha DECLARE @Sessao em TODOS os blocos que a tem (1, 2, 3, 4 e 5): o nome tem que ser o mesmo.
   Requisitos: SQL Server 2016 ou superior.
   Permissoes: ALTER ANY EVENT SESSION (criar/iniciar/parar) e VIEW SERVER STATE (ler).
   A pasta dos arquivos .xel fica NO SERVIDOR do SQL Server (nao na sua maquina) e a
   conta de servico do SQL Server precisa de permissao de escrita nela.
   Status: os blocos 1 a 6 (versao de 23/11/2026) rodaram no STG. A mudanca posterior (StartTime = INICIO da execucao e
   BLOCO 5 que carrega e analisa numa so execucao) e os eventos de LOCK (@Locks) ainda nao foram executados: valide numa captura curta.
   O Profiler nao e necessario: o XE guarda a query inteira (testado: 10.885 caracteres) e traz os mesmos totais.

   O que a sessao captura (somente o que casar com os FILTROS informados: aplicacao, maquina e/ou banco):
     rpc_completed, sql_batch_completed   -> custo de cada execucao (equivale ao trace)
     plan_affecting_convert               -> conversoes implicitas que afetam o plano, AO VIVO
     error_reported (severidade >= 11)    -> erros durante o teste
     wait_completed (>= 100 ms)           -> esperas longas (opcional, @Esperas): ajuda a explicar paradas, inclusive LCK_M_*
     blocked_process_report               -> QUEM bloqueia QUEM (opcional, @Locks): exige o limiar do BLOCO 0b
     xml_deadlock_report                  -> grafo de cada deadlock (opcional, @Locks)
     lock_escalation                      -> escalonamento de lock de linha/pagina para tabela (opcional, @Locks)
   Os dois primeiros eventos de lock nao tem filtro por aplicacao (nascem no sistema): a procedure so mostra os
   bloqueios em que um dos lados e uma aplicacao do teste. Valores de parametros sao removidos do texto e dos grafos.
   A conversao implicita traz tambem o TEXTO da query (action sql_text), entao se sabe QUAL query gerou a conversao,
   inclusive queries com OPTION (RECOMPILE), que o plan cache nao enxerga.
   Diferencas para o Profiler:
     - cpu_time e duration vem em MICROSSEGUNDOS; o BLOCO 5 converte a CPU para ms e grava
       as colunas com os mesmos nomes do Profiler, para a procedure usp_ResumoTraceCarga
       funcionar sem mudanca.
     - o timestamp do XE e UTC e e o do FIM do evento; o BLOCO 5 converte para o horario local do servidor e
       subtrai a duracao, para gravar em StartTime o INICIO da execucao (como o Profiler).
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
   BLOCO 0b (opcional): LIMIAR do relatorio de processo bloqueado (para o evento blocked_process_report)
   Sem o limiar, esse evento NAO dispara (as esperas LCK_M_* e os demais eventos funcionam). Configuracao do SERVIDOR
   (dinamica, sem restart), vale ate ser revertida. No STG, 3 a 5 segundos costumam servir; o BLOCO 6 tem a reversao.
   --------------------------------------------------------------------------- */
SELECT name, value, value_in_use FROM sys.configurations WHERE name = N'blocked process threshold (s)';
-- Para habilitar (descomente e execute):
-- EXEC sp_configure 'show advanced options', 1;  RECONFIGURE;
-- EXEC sp_configure 'blocked process threshold (s)', 5;  RECONFIGURE;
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
DECLARE @Pasta  NVARCHAR(260)  = N'W:\XE\';          -- pasta que JA EXISTE no servidor, terminando com \
DECLARE @Apps   NVARCHAR(1000) = NULL;               -- <<< EDITE (ex.: N'CentralPedidos.Deposito.Api')
DECLARE @Hosts  NVARCHAR(1000) = NULL;               -- <<< EDITE (ex.: N'%MAQ01%,%MAQ02%')
DECLARE @Bancos NVARCHAR(1000) = NULL;               -- <<< EDITE (ex.: N'Cosmos_v14b'). Informe ao menos UM dos tres filtros
DECLARE @Esperas BIT           = 1;                  -- 1 = registra tambem esperas >= 100 ms; 0 = nao
DECLARE @Locks   BIT           = 1;                  -- 1 = registra tambem bloqueio, deadlock e escalonamento de lock; 0 = nao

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

-- 4) pre-checagem: a pasta precisa existir NO SERVIDOR (erro mais comum: pasta inexistente ou sem permissao)
DECLARE @pf TABLE (existe INT, eh_pasta INT, pai_existe INT);
DECLARE @pastaOk BIT = 1;
BEGIN TRY
    INSERT @pf EXEC master.sys.xp_fileexist @Pasta;
    IF NOT EXISTS (SELECT 1 FROM @pf WHERE eh_pasta = 1) SET @pastaOk = 0;
END TRY
BEGIN CATCH
    PRINT N'Nao foi possivel verificar a pasta automaticamente; confirme que ela existe NO SERVIDOR e que a conta de servico do SQL Server escreve nela.';
END CATCH;
IF @pastaOk = 0
BEGIN
    RAISERROR('A pasta %s nao existe NO SERVIDOR do SQL Server. Crie a pasta (e permita escrita a conta de servico do SQL Server) e rode de novo.', 16, 1, @Pasta);
    RETURN;
END;

-- (EXEC nao aceita chamada de funcao dentro dos parenteses: o comando e montado antes, na variavel)
DECLARE @drop NVARCHAR(400) = N'DROP EVENT SESSION ' + QUOTENAME(@Sessao) + N' ON SERVER;';
IF EXISTS (SELECT 1 FROM sys.server_event_sessions WHERE name = @Sessao)
    EXEC (@drop);

DECLARE @acoes NVARCHAR(600) =
    N'ACTION ([sqlserver].[client_app_name], [sqlserver].[client_hostname], [sqlserver].[database_name], '
  + N'[sqlserver].[username], [sqlserver].[session_id], [sqlserver].[query_hash], [sqlserver].[query_plan_hash])';

-- na conversao implicita pedimos tambem o texto da query (sql_text): mostra QUAL query gerou a conversao
DECLARE @acoesConv NVARCHAR(700) =
    N'ACTION ([sqlserver].[client_app_name], [sqlserver].[client_hostname], [sqlserver].[database_name], '
  + N'[sqlserver].[username], [sqlserver].[session_id], [sqlserver].[sql_text])';

DECLARE @base NVARCHAR(MAX) = N'
CREATE EVENT SESSION ' + QUOTENAME(@Sessao) + N' ON SERVER
ADD EVENT sqlserver.rpc_completed          (' + @acoes + N' WHERE (' + @filtro + N')),
ADD EVENT sqlserver.sql_batch_completed    (' + @acoes + N' WHERE (' + @filtro + N')),
ADD EVENT sqlserver.plan_affecting_convert (' + @acoesConv + N' WHERE (' + @filtro + N')),
ADD EVENT sqlserver.error_reported         (' + @acoes + N' WHERE ([severity]>=(11) AND ' + @filtro + N'))';
DECLARE @evEsperas NVARCHAR(MAX) = N',
ADD EVENT sqlos.wait_completed             (' + @acoes + N' WHERE ([duration]>=(100) AND ' + @filtro + N'))';
DECLARE @alvo NVARCHAR(MAX) = N'
ADD TARGET package0.event_file (SET filename = N''' + @Pasta + @Sessao + N'.xel'', max_file_size = (256), max_rollover_files = (20))
WITH (MAX_MEMORY = 8192 KB, EVENT_RETENTION_MODE = ALLOW_SINGLE_EVENT_LOSS,
      MAX_DISPATCH_LATENCY = 5 SECONDS, STARTUP_STATE = OFF);';

DECLARE @evLocks NVARCHAR(MAX) = N',
ADD EVENT sqlserver.blocked_process_report,
ADD EVENT sqlserver.xml_deadlock_report,
ADD EVENT sqlserver.lock_escalation        (' + @acoes + N' WHERE (' + @filtro + N'))';

-- eventos opcionais (esperas e locks): se o servidor recusar algum, cria a sessao so com o essencial
DECLARE @extras NVARCHAR(MAX) = CASE WHEN @Esperas = 1 THEN @evEsperas ELSE N'' END + CASE WHEN @Locks = 1 THEN @evLocks ELSE N'' END;
DECLARE @comExtras BIT = CASE WHEN LEN(@extras) > 0 THEN 1 ELSE 0 END;
IF @comExtras = 1
BEGIN
    BEGIN TRY
        EXEC (@base + @extras + @alvo);
    END TRY
    BEGIN CATCH
        PRINT N'Os eventos opcionais (esperas e/ou locks) nao puderam ser criados: ' + ERROR_MESSAGE() + N' Criando a sessao so com o essencial.';
        IF EXISTS (SELECT 1 FROM sys.server_event_sessions WHERE name = @Sessao)
            EXEC (@drop);
        SET @comExtras = 0;
    END CATCH;
END;
IF @comExtras = 0
    EXEC (@base + @alvo);

-- mostra o filtro aplicado e confere que a sessao existe (running = 0 ainda)
SELECT @filtro AS filtro_aplicado, @Esperas AS esperas_pedidas, @Locks AS locks_pedidos, @comExtras AS extras_capturados,
       (SELECT CAST(value_in_use AS INT) FROM sys.configurations WHERE name = N'blocked process threshold (s)') AS limiar_bloqueio_s;
SELECT s.name, s.startup_state, r.create_time AS iniciada_em
FROM sys.server_event_sessions AS s
LEFT JOIN sys.dm_xe_sessions   AS r ON r.name = s.name
WHERE s.name = @Sessao;
GO


/* ---------------------------------------------------------------------------
   BLOCO 2: INICIAR a captura  (faca ANTES de o time disparar o teste)
   --------------------------------------------------------------------------- */
DECLARE @Sessao NVARCHAR(100) = N'xe_carga_teste';     -- o MESMO nome do BLOCO 1
DECLARE @cmd NVARCHAR(400) = N'ALTER EVENT SESSION ' + QUOTENAME(@Sessao) + N' ON SERVER STATE = START;';
IF NOT EXISTS (SELECT 1 FROM sys.server_event_sessions WHERE name = @Sessao)
BEGIN
    SELECT s.name AS sessoes_xe_carga_existentes FROM sys.server_event_sessions AS s WHERE s.name LIKE N'xe_carga_%';
    RAISERROR('A sessao %s nao existe. Confira o nome (a lista acima mostra as sessoes xe_carga_* que existem) e se o BLOCO 1 rodou sem erro.', 16, 1, @Sessao);
    RETURN;
END;
BEGIN TRY
    EXEC (@cmd);
    PRINT N'Captura iniciada. O time pode disparar o teste.';
END TRY
BEGIN CATCH
    DECLARE @m NVARCHAR(2000) = ERROR_MESSAGE();
    RAISERROR(N'Nao foi possivel iniciar a sessao: %s  Confira se a pasta existe no servidor e se a conta de servico do SQL Server pode escrever nela.', 16, 1, @m);
END CATCH;
GO

/* OPCIONAL (somente STG, com cuidado): o evento plan_affecting_convert so dispara quando um plano e
   COMPILADO. Para capturar tambem as queries que ja estavam em cache, limpe o cache de planos do banco
   (rode com o banco da aplicacao selecionado). Queries com OPTION (RECOMPILE) disparam sempre.
USE [Cosmos_v14b];
ALTER DATABASE SCOPED CONFIGURATION CLEAR PROCEDURE_CACHE;
*/

/* >>> AGORA o time executa o teste de carga <<< */


/* ---------------------------------------------------------------------------
   BLOCO 3: ACOMPANHAR (opcional) - confirma que a sessao esta rodando e qual e o arquivo
   --------------------------------------------------------------------------- */
DECLARE @Sessao NVARCHAR(100) = N'xe_carga_teste';     -- o MESMO nome do BLOCO 1
SELECT s.name, s.create_time, t.target_name,
       CAST(t.target_data AS XML).value('(EventFileTarget/File/@name)[1]', 'nvarchar(400)') AS arquivo
FROM sys.dm_xe_sessions AS s
JOIN sys.dm_xe_session_targets AS t ON t.event_session_address = s.address
WHERE s.name = @Sessao;
GO


/* ---------------------------------------------------------------------------
   BLOCO 4: PARAR a captura (grava o que estiver pendente)
   --------------------------------------------------------------------------- */
DECLARE @Sessao NVARCHAR(100) = N'xe_carga_teste';     -- o MESMO nome do BLOCO 1
DECLARE @cmd NVARCHAR(400) = N'ALTER EVENT SESSION ' + QUOTENAME(@Sessao) + N' ON SERVER STATE = STOP;';
IF NOT EXISTS (SELECT 1 FROM sys.server_event_sessions WHERE name = @Sessao)
BEGIN
    SELECT s.name AS sessoes_xe_carga_existentes FROM sys.server_event_sessions AS s WHERE s.name LIKE N'xe_carga_%';
    RAISERROR('A sessao %s nao existe. Confira o nome (a lista acima mostra as sessoes xe_carga_* que existem) e se o BLOCO 1 rodou sem erro.', 16, 1, @Sessao);
    RETURN;
END;
EXEC (@cmd);
PRINT N'Captura parada. Aguarde alguns segundos e rode o BLOCO 5.';
GO


/* ---------------------------------------------------------------------------
   BLOCO 5: CARREGAR os arquivos .xel numa tabela (colunas do Profiler) e ANALISAR com a procedure (v8)
   Pare a captura ANTES (BLOCO 4). A tabela recebe um nome novo a cada execucao (sessao + data + hora), entao nao
   precisa trocar nada para repetir. O ultimo resultado e UMA celula XML com o JSON: clique, File > Save As e
   entregue o arquivo. A procedure avisa se a tabela ainda estiver recebendo eventos.
   --------------------------------------------------------------------------- */
DECLARE @Sessao       NVARCHAR(100) = N'xe_carga_teste';        -- o MESMO nome do BLOCO 1
DECLARE @Pasta        NVARCHAR(260) = N'W:\XE\';                -- a mesma pasta do BLOCO 1
DECLARE @BancoAnalise SYSNAME       = NULL;                     -- <<< EDITE (ex.: N'Cosmos_v14b'): banco das queries; NULL = nao filtra
DECLARE @TabelaManual NVARCHAR(200) = NULL;                     -- opcional: nome fixo para a tabela (nao pode existir)
DECLARE @AppEsperada   NVARCHAR(256) = NULL;                     -- opcional: ApplicationName do teste (ex.: N'painelvendas-prevenda-service-read-api'); avisa se a tabela nao tiver eventos dele

-- nome da tabela a partir da sessao: troca qualquer caractere que nao seja letra, numero ou _ por _ (ex.: hifen do nome da API)
DECLARE @nomeTab NVARCHAR(100) = UPPER(REPLACE(@Sessao, N'xe_carga_', N''));
WHILE PATINDEX(N'%[^A-Za-z0-9_]%' COLLATE Latin1_General_BIN, @nomeTab) > 0
    SET @nomeTab = STUFF(@nomeTab, PATINDEX(N'%[^A-Za-z0-9_]%' COLLATE Latin1_General_BIN, @nomeTab), 1, N'_');
DECLARE @Tabela NVARCHAR(200) = ISNULL(@TabelaManual,
        N'dbo.ZXE_' + @nomeTab + N'_' + CONVERT(CHAR(8), GETDATE(), 112)
        + N'_' + REPLACE(CONVERT(CHAR(5), GETDATE(), 108), N':', N''));
IF PATINDEX(N'%[^A-Za-z0-9_.]%' COLLATE Latin1_General_BIN, @Tabela) > 0
BEGIN
    RAISERROR('O nome da tabela (%s) tem caracteres invalidos: use so letras, numeros e _ (ajuste @TabelaManual).', 16, 1, @Tabela);
    RETURN;
END;
DECLARE @arq NVARCHAR(400) = @Pasta + @Sessao + N'*.xel';
DECLARE @dif INT = DATEDIFF(MINUTE, GETUTCDATE(), GETDATE());        -- UTC -> horario local do servidor

-- 1) valida a ORIGEM antes de criar qualquer coisa (assim uma pasta errada nao deixa tabela orfa)
DECLARE @erroLeitura NVARCHAR(2000) = NULL, @temEventos BIT = 0;
BEGIN TRY
    IF EXISTS (SELECT 1 FROM sys.fn_xe_file_target_read_file(@arq, NULL, NULL, NULL)) SET @temEventos = 1;
END TRY
BEGIN CATCH
    SET @erroLeitura = LEFT(ERROR_MESSAGE(), 1000);
END CATCH;
IF @erroLeitura IS NOT NULL
BEGIN
    RAISERROR(N'Nao foi possivel ler os arquivos %s: %s  Confira a pasta (@Pasta), o nome da sessao (@Sessao) e se a captura foi parada (BLOCO 4). Nenhuma tabela foi criada.', 16, 1, @arq, @erroLeitura);
    RETURN;
END;
IF @temEventos = 0
BEGIN
    RAISERROR(N'Os arquivos %s nao tem eventos. Confira se a sessao capturou (filtros do BLOCO 1) e se o teste rodou com a captura iniciada. Nenhuma tabela foi criada.', 16, 1, @arq);
    RETURN;
END;

-- 2) tabela de destino: se ja existir VAZIA e com as colunas deste carregamento (resto de uma execucao que falhou),
--    apaga e recria; se tiver dados ou nao for deste script, nao mexe e avisa
IF OBJECT_ID(@Tabela, N'U') IS NOT NULL
BEGIN
    DECLARE @n BIGINT, @cnt NVARCHAR(400) = N'SELECT @n = COUNT_BIG(*) FROM ' + @Tabela + N';';
    EXEC sp_executesql @cnt, N'@n BIGINT OUTPUT', @n OUTPUT;
    IF @n = 0 AND COL_LENGTH(@Tabela, N'Evento') IS NOT NULL AND COL_LENGTH(@Tabela, N'WaitMs') IS NOT NULL
    BEGIN
        DECLARE @dropVazia NVARCHAR(400) = N'DROP TABLE ' + @Tabela + N';';
        EXEC (@dropVazia);
        PRINT N'A tabela ' + @Tabela + N' existia vazia (resto de uma execucao anterior) e foi recriada.';
    END
    ELSE
    BEGIN
        RAISERROR(N'A tabela %s ja existe e tem dados (ou nao foi criada por este script). Use outro nome em @TabelaManual ou apague a tabela.', 16, 1, @Tabela);
        RETURN;
    END;
END;

DECLARE @sql NVARCHAR(MAX) = N'
;WITH ev AS (
    SELECT CAST(event_data AS XML) AS x
    FROM sys.fn_xe_file_target_read_file(@arq, NULL, NULL, NULL)
), p AS (
    SELECT x, Evento = x.value(''(event/@name)[1]'', ''varchar(60)'') FROM ev
)
SELECT
    EventClass      = CAST(CASE Evento WHEN ''rpc_completed'' THEN 10 WHEN ''sql_batch_completed'' THEN 12 ELSE 0 END AS INT),
    Evento,
    -- o timestamp do XE e o do FIM do evento; subtrai a duracao para obter o INICIO (como o Profiler grava em StartTime)
    -- (cada coluna so le o XML dos eventos em que ela existe: a carga fica bem mais rapida)
    StartTime       = DATEADD(MILLISECOND,
                              -CAST(ISNULL(CASE WHEN Evento IN (''rpc_completed'', ''sql_batch_completed'') THEN x.value(''(event/data[@name="duration"]/value)[1]'', ''bigint'') / 1000
                                                WHEN Evento = ''wait_completed'' THEN x.value(''(event/data[@name="duration"]/value)[1]'', ''bigint'') END, 0) AS INT),
                              DATEADD(MINUTE, @dif, x.value(''(event/@timestamp)[1]'', ''datetime2(3)''))),
    ApplicationName = x.value(''(event/action[@name="client_app_name"]/value)[1]'', ''nvarchar(256)''),
    DatabaseName    = COALESCE(x.value(''(event/action[@name="database_name"]/value)[1]'', ''nvarchar(256)''),
                               CASE WHEN Evento = ''blocked_process_report'' THEN x.value(''(event/data[@name="database_name"]/value)[1]'', ''nvarchar(256)'') END),
    HostName        = x.value(''(event/action[@name="client_hostname"]/value)[1]'', ''nvarchar(256)''),
    LoginName       = x.value(''(event/action[@name="username"]/value)[1]'', ''nvarchar(256)''),
    SPID            = x.value(''(event/action[@name="session_id"]/value)[1]'', ''int''),
    -- CPU e Duration so para rpc/batch (nos eventos de espera, duration vem em ms e iria misturar as unidades)
    CPU             = CASE WHEN Evento IN (''rpc_completed'', ''sql_batch_completed'') THEN CAST(x.value(''(event/data[@name="cpu_time"]/value)[1]'', ''bigint'') / 1000 AS INT) END,                         -- ms
    Duration        = CASE WHEN Evento IN (''rpc_completed'', ''sql_batch_completed'') THEN x.value(''(event/data[@name="duration"]/value)[1]'', ''bigint'') END,                    -- microssegundos
    Reads           = CASE WHEN Evento IN (''rpc_completed'', ''sql_batch_completed'') THEN x.value(''(event/data[@name="logical_reads"]/value)[1]'', ''bigint'') END,
    Writes          = CASE WHEN Evento IN (''rpc_completed'', ''sql_batch_completed'') THEN x.value(''(event/data[@name="writes"]/value)[1]'', ''bigint'') END,
    RowCounts       = CASE WHEN Evento IN (''rpc_completed'', ''sql_batch_completed'') THEN x.value(''(event/data[@name="row_count"]/value)[1]'', ''bigint'') END,
    QueryHash       = CASE WHEN Evento IN (''rpc_completed'', ''sql_batch_completed'') THEN x.value(''(event/action[@name="query_hash"]/value)[1]'', ''decimal(20,0)'') END,                          -- pode vir vazio nos eventos RPC (a procedure nao usa esta coluna)
    ConvertIssue    = CASE WHEN Evento = ''plan_affecting_convert'' THEN x.value(''(event/data[@name="convert_issue"]/text)[1]'', ''varchar(60)'') END,
    Expressao       = CASE WHEN Evento = ''plan_affecting_convert'' THEN x.value(''(event/data[@name="expression"]/value)[1]'', ''nvarchar(1000)'') END,
    Erro            = CASE WHEN Evento = ''error_reported'' THEN x.value(''(event/data[@name="message"]/value)[1]'', ''nvarchar(2000)'') END,
    WaitType        = CASE WHEN Evento = ''wait_completed'' THEN x.value(''(event/data[@name="wait_type"]/text)[1]'', ''varchar(60)'') END,
    WaitMs          = CASE WHEN Evento = ''wait_completed'' THEN x.value(''(event/data[@name="duration"]/value)[1]'', ''bigint'') END,                         -- milissegundos
    -- bloqueio (blocked_process_report), escalonamento (lock_escalation) e deadlock (xml_deadlock_report)
    BloqueioEsperaMs    = CASE WHEN Evento = ''blocked_process_report'' THEN x.value(''(event/data[@name="duration"]/value)[1]'', ''bigint'') / 1000 END,
    BloqueioRecurso     = CASE WHEN Evento = ''blocked_process_report'' THEN x.value(''(event/data[@name="blocked_process"]/value/blocked-process-report/blocked-process/process/@waitresource)[1]'', ''nvarchar(400)'') END,
    BloqueadoSpid       = CASE WHEN Evento = ''blocked_process_report'' THEN x.value(''(event/data[@name="blocked_process"]/value/blocked-process-report/blocked-process/process/@spid)[1]'', ''int'') END,
    BloqueadoApp        = CASE WHEN Evento = ''blocked_process_report'' THEN x.value(''(event/data[@name="blocked_process"]/value/blocked-process-report/blocked-process/process/@clientapp)[1]'', ''nvarchar(256)'') END,
    BloqueadoHost       = CASE WHEN Evento = ''blocked_process_report'' THEN x.value(''(event/data[@name="blocked_process"]/value/blocked-process-report/blocked-process/process/@hostname)[1]'', ''nvarchar(256)'') END,
    BloqueadoIsolation  = CASE WHEN Evento = ''blocked_process_report'' THEN x.value(''(event/data[@name="blocked_process"]/value/blocked-process-report/blocked-process/process/@isolationlevel)[1]'', ''nvarchar(60)'') END,
    BloqueadoTexto      = CASE WHEN Evento = ''blocked_process_report'' THEN x.value(''(event/data[@name="blocked_process"]/value/blocked-process-report/blocked-process/process/inputbuf)[1]'', ''nvarchar(max)'') END,
    BloqueadorSpid      = CASE WHEN Evento = ''blocked_process_report'' THEN x.value(''(event/data[@name="blocked_process"]/value/blocked-process-report/blocking-process/process/@spid)[1]'', ''int'') END,
    BloqueadorStatus    = CASE WHEN Evento = ''blocked_process_report'' THEN x.value(''(event/data[@name="blocked_process"]/value/blocked-process-report/blocking-process/process/@status)[1]'', ''nvarchar(40)'') END,
    BloqueadorApp       = CASE WHEN Evento = ''blocked_process_report'' THEN x.value(''(event/data[@name="blocked_process"]/value/blocked-process-report/blocking-process/process/@clientapp)[1]'', ''nvarchar(256)'') END,
    BloqueadorHost      = CASE WHEN Evento = ''blocked_process_report'' THEN x.value(''(event/data[@name="blocked_process"]/value/blocked-process-report/blocking-process/process/@hostname)[1]'', ''nvarchar(256)'') END,
    BloqueadorTrancount = CASE WHEN Evento = ''blocked_process_report'' THEN x.value(''(event/data[@name="blocked_process"]/value/blocked-process-report/blocking-process/process/@trancount)[1]'', ''int'') END,
    BloqueadorTexto     = CASE WHEN Evento = ''blocked_process_report'' THEN x.value(''(event/data[@name="blocked_process"]/value/blocked-process-report/blocking-process/process/inputbuf)[1]'', ''nvarchar(max)'') END,
    ObjetoId            = CASE WHEN Evento IN (''blocked_process_report'', ''lock_escalation'') THEN x.value(''(event/data[@name="object_id"]/value)[1]'', ''int'') END,
    IndiceId            = CASE WHEN Evento IN (''blocked_process_report'', ''lock_escalation'') THEN x.value(''(event/data[@name="index_id"]/value)[1]'', ''int'') END,
    LockModo            = CASE WHEN Evento = ''blocked_process_report'' THEN x.value(''(event/data[@name="lock_mode"]/text)[1]'', ''varchar(40)'') WHEN Evento = ''lock_escalation'' THEN x.value(''(event/data[@name="mode"]/text)[1]'', ''varchar(40)'') END,
    EscCausa            = CASE WHEN Evento = ''lock_escalation'' THEN x.value(''(event/data[@name="escalation_cause"]/text)[1]'', ''varchar(40)'') END,
    DeadlockXml         = CASE WHEN Evento = ''xml_deadlock_report'' THEN x.query(''(event/data[@name="xml_report"]/value/deadlock)[1]'') END,
    TextData        = CASE WHEN Evento IN (''rpc_completed'', ''sql_batch_completed'') THEN COALESCE(x.value(''(event/data[@name="statement"]/value)[1]'', ''nvarchar(max)''), x.value(''(event/data[@name="batch_text"]/value)[1]'', ''nvarchar(max)'')) WHEN Evento = ''plan_affecting_convert'' THEN x.value(''(event/action[@name="sql_text"]/value)[1]'', ''nvarchar(max)'') END
INTO ' + @Tabela + N'
FROM p;';
BEGIN TRY
    EXEC sp_executesql @sql, N'@arq NVARCHAR(400), @dif INT', @arq = @arq, @dif = @dif;
END TRY
BEGIN CATCH
    DECLARE @msgCarga NVARCHAR(2000) = LEFT(ERROR_MESSAGE(), 1000);
    IF OBJECT_ID(@Tabela, N'U') IS NOT NULL            -- neste ponto a tabela so pode ter sido criada por esta execucao
    BEGIN
        DECLARE @dropFalha NVARCHAR(400) = N'DROP TABLE ' + @Tabela + N';';
        EXEC (@dropFalha);
    END;
    RAISERROR(N'Falha ao carregar %s: %s  A tabela parcial foi removida.', 16, 1, @Tabela, @msgCarga);
    RETURN;
END CATCH;

-- remove os valores de parametros dos textos de bloqueio e o inputbuf dos grafos de deadlock (dado pessoal nao sai da tabela de bloqueios)
DECLARE @limpa NVARCHAR(MAX) = N'UPDATE ' + @Tabela + N'
   SET BloqueadoTexto  = LEFT(CASE WHEN CHARINDEX(N'''''',N''''@'', BloqueadoTexto)  > 0 THEN LEFT(BloqueadoTexto,  CHARINDEX(N'''''',N''''@'', BloqueadoTexto))  ELSE BloqueadoTexto  END, 1500),
       BloqueadorTexto = LEFT(CASE WHEN CHARINDEX(N'''''',N''''@'', BloqueadorTexto) > 0 THEN LEFT(BloqueadorTexto, CHARINDEX(N'''''',N''''@'', BloqueadorTexto)) ELSE BloqueadorTexto END, 1500)
 WHERE Evento = ''blocked_process_report'';
UPDATE ' + @Tabela + N' SET DeadlockXml.modify(''delete //inputbuf'') WHERE DeadlockXml IS NOT NULL;';
EXEC (@limpa);

-- conferencia rapida
SELECT @Tabela AS tabela_carregada;
DECLARE @chk NVARCHAR(MAX) = N'SELECT Evento, COUNT(*) AS Eventos, MIN(StartTime) AS Inicio, MAX(StartTime) AS Fim FROM ' + @Tabela + N' GROUP BY Evento;';
EXEC (@chk);

-- aplicacoes capturadas: confira se e a aplicacao do teste (se nao for, o filtro do BLOCO 1 esta errado)
DECLARE @sqlApps NVARCHAR(MAX) = N'SELECT ISNULL(ApplicationName, N''(vazio)'') AS aplicacao, DatabaseName AS banco, COUNT(*) AS eventos FROM ' + @Tabela
    + N' WHERE Evento IN (''rpc_completed'', ''sql_batch_completed'') GROUP BY ApplicationName, DatabaseName ORDER BY 3 DESC;';
EXEC (@sqlApps);
IF @AppEsperada IS NOT NULL
BEGIN
    DECLARE @qtdApp INT, @sqlQtd NVARCHAR(MAX) = N'SELECT @n = COUNT(*) FROM ' + @Tabela + N' WHERE ApplicationName = @a;';
    EXEC sp_executesql @sqlQtd, N'@n INT OUTPUT, @a NVARCHAR(256)', @n = @qtdApp OUTPUT, @a = @AppEsperada;
    IF @qtdApp = 0
        RAISERROR('ATENCAO: a tabela nao tem eventos da aplicacao %s. Veja as aplicacoes capturadas acima e ajuste @Apps/@Hosts/@Bancos no BLOCO 1 antes de repetir o teste.', 10, 1, @AppEsperada) WITH NOWAIT;
END;

-- analise (a ultima celula e o arquivo a ser salvo). @TextoMax = 16000: queries longas saem inteiras no arquivo
EXEC dbo.usp_ResumoTraceCarga @Tabela = @Tabela, @Banco = @BancoAnalise, @TextoMax = 16000, @RetornarJson = 1;
GO


/* ---------------------------------------------------------------------------
   Reanalisar sem recarregar (opcional): informe o nome da tabela que o BLOCO 5 mostrou em tabela_carregada
   --------------------------------------------------------------------------- */
-- EXEC dbo.usp_ResumoTraceCarga @Tabela = 'dbo.ZXE_<...>', @Banco = N'<banco>', @TextoMax = 16000, @RetornarJson = 1;
-- (sem @RetornarJson: devolve os resultsets em grade; @FiltroTexto limita o grid de conversoes do plan cache)


/* ---------------------------------------------------------------------------
   BLOCO 6: LIMPEZA (quando terminar de usar)
   --------------------------------------------------------------------------- */
-- DROP EVENT SESSION [xe_carga_teste] ON SERVER;      -- (troque pelo nome que voce usou)
-- DROP TABLE dbo.ZXE_<...>;                           -- (a tabela carregada, se nao precisar mais)
-- depois apague manualmente os arquivos .xel da pasta