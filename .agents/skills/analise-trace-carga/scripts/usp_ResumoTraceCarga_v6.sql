/* ============================================================================
   Analise de trace de carga - v6
   Conteudo (rode o arquivo inteiro, na ordem):
     1) dbo.usp_ConversoesImplicitas  -> le o plan cache e lista conversoes
        implicitas que AFETAM O PLANO (aviso PlanAffectingConvert).
     2) dbo.usp_ResumoTraceCarga      -> procedure principal (le a tabela do trace)
        e, no final, chama a anterior.
   Dois modos de saida da principal:
     @RetornarJson = 0 (padrao): 4 resultsets
          1 = resumo do trace | 2 = queries agregadas | 3 = CPU do servidor
          4 = conversoes implicitas no plano
          5 = aplicacoes (ApplicationName) do trace, com flag de nome generico
          6 = bancos do trace e nivel de compatibilidade (informativo)
     @RetornarJson = 1: UMA celula (XML) contendo um JSON com tudo, para salvar
          em um unico arquivo. Como salvar: clique na celula (abre aba XML) e
          use File > Save As. Se a celula vier cortada, em SSMS: Tools > Options >
          Query Results > SQL Server > Results to Grid > XML data = Unlimited.
   Mudancas da v6: resultset 6 / chave JSON 'bancos' com o compatibility_level de cada banco do trace,
     comparado com @CompatProducao (padrao 100). INFORMATIVO: o nivel e lido no momento da coleta e nao e
     necessario rebaixar o STG.
   Mudancas da v5: verificacao do ApplicationName (criterio do time: a aplicacao NAO pode usar
     nome generico, como '.Net SqlClient Data Provider' ou 'Core Microsoft SqlClient Data Provider').
     Novo resultset 5 / chave JSON 'aplicacoes'. Padroes de nome generico: bloco UPDATE #apps abaixo.
   Mudancas da v4: parametro @RetornarJson (principal e usp_ConversoesImplicitas).
   Requisitos: VIEW SERVER STATE. Rode LOGO APOS O TESTE (ring buffer e plan
   cache sao volateis). Nao testado em SQL Server pelo autor: valide primeiro
   numa janela de teste.
   O arquivo pode conter literais de queries nao parametrizadas: revise antes de enviar.
   ============================================================================ */


/* ---------------------------------------------------------------------------
   1) dbo.usp_ConversoesImplicitas
   Observacoes:
   - Os contadores (execucoes, CPU, leituras) vem de sys.dm_exec_query_stats e
     sao ACUMULADOS desde que o plano entrou no cache (veja Plano_Criado_Em),
     nao apenas do periodo do teste.
   - @Inicio/@Fim: so entram planos executados na janela. NULL = sem filtro de data.
   - @FiltroTexto: trecho do texto da query (ex.: 'api-estoque-endereco').
   - @Banco: banco de contexto do plano (ex.: 'Cosmos_v14b').
   - Sem nenhum filtro, a procedure varre o cache inteiro (pesado).
   --------------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.usp_ConversoesImplicitas
    @Inicio      DATETIME      = NULL,
    @Fim         DATETIME      = NULL,
    @FiltroTexto NVARCHAR(200) = NULL,
    @Banco       SYSNAME       = NULL,
    @Top         INT           = 50,
    @MaxPlanos   INT           = 300,    -- limite de planos lidos (maiores por CPU)
    @RetornarJson BIT          = 0,      -- 1 = nao devolve grid; preenche @Json/@Info/@Qtd
    @Json        NVARCHAR(MAX) = NULL OUTPUT,
    @Info        NVARCHAR(500) = NULL OUTPUT,
    @Qtd         INT           = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @dbid INT = CASE WHEN @Banco IS NULL THEN NULL ELSE DB_ID(@Banco) END;
    IF @Banco IS NOT NULL AND @dbid IS NULL
    BEGIN
        RAISERROR('Banco nao encontrado: %s', 16, 1, @Banco);
        RETURN;
    END;

    ------------------------------------------------------------------
    -- Etapa 1: candidatos no plan cache (somente metadados, sem XML)
    ------------------------------------------------------------------
    CREATE TABLE #qs (
        sql_handle  VARBINARY(64),
        plan_handle VARBINARY(64),
        stmt_ini    INT,
        stmt_fim    INT,
        query_hash  BINARY(8),
        execucoes   BIGINT,
        cpu_us      BIGINT,
        dur_us      BIGINT,
        leituras    BIGINT,
        criado_em   DATETIME,
        ultima_exec DATETIME);

    INSERT #qs (sql_handle, plan_handle, stmt_ini, stmt_fim, query_hash,
                execucoes, cpu_us, dur_us, leituras, criado_em, ultima_exec)
    SELECT qs.sql_handle, qs.plan_handle,
           qs.statement_start_offset, qs.statement_end_offset, qs.query_hash,
           qs.execution_count, qs.total_worker_time, qs.total_elapsed_time, qs.total_logical_reads,
           qs.creation_time, qs.last_execution_time
    FROM sys.dm_exec_query_stats AS qs
    CROSS APPLY sys.dm_exec_sql_text(qs.sql_handle) AS st
    WHERE (@Inicio IS NULL OR qs.last_execution_time >= @Inicio)
      AND (@Fim    IS NULL OR qs.creation_time       <= @Fim)
      AND (@FiltroTexto IS NULL OR st.[text] LIKE N'%' + @FiltroTexto + N'%')
      AND st.[text] NOT LIKE N'%usp_ConversoesImplicitas%'
      AND st.[text] NOT LIKE N'%usp_ResumoTraceCarga%';

    -- filtro por banco de contexto do plano (atributo 'dbid')
    IF @dbid IS NOT NULL
    BEGIN
        DELETE q
        FROM #qs AS q
        OUTER APPLY (SELECT TOP (1) CONVERT(INT, pa.[value]) AS dbid
                     FROM sys.dm_exec_plan_attributes(q.plan_handle) AS pa
                     WHERE pa.attribute = N'dbid') AS d
        WHERE ISNULL(d.dbid, -1) <> @dbid;
    END;

    -- mantem apenas os @MaxPlanos de maior CPU
    ;WITH r AS (SELECT ROW_NUMBER() OVER (ORDER BY cpu_us DESC) AS rn FROM #qs)
    DELETE FROM r WHERE rn > @MaxPlanos;

    DECLARE @candidatos INT = (SELECT COUNT(*) FROM #qs);

    ------------------------------------------------------------------
    -- Etapa 2: plano de cada statement; so guarda os que tem PlanAffectingConvert
    ------------------------------------------------------------------
    SELECT q.*,
           Stmt  = LEFT(SUBSTRING(st.[text], (q.stmt_ini / 2) + 1,
                        ((CASE WHEN q.stmt_fim = -1 THEN DATALENGTH(st.[text]) ELSE q.stmt_fim END
                          - q.stmt_ini) / 2) + 1), 4000),
           Plano = TRY_CONVERT(XML, tp.query_plan)
    INTO #pl
    FROM #qs AS q
    CROSS APPLY sys.dm_exec_sql_text(q.sql_handle) AS st
    CROSS APPLY sys.dm_exec_text_query_plan(q.plan_handle, q.stmt_ini, q.stmt_fim) AS tp
    WHERE tp.query_plan LIKE N'%PlanAffectingConvert%';

    DECLARE @comAviso INT = (SELECT COUNT(*) FROM #pl);

    ------------------------------------------------------------------
    -- Etapa 3: extrai cada aviso (tipo do problema + expressao)
    ------------------------------------------------------------------
    ;WITH XMLNAMESPACES (DEFAULT N'http://schemas.microsoft.com/sqlserver/2004/07/showplan')
    SELECT
        Tipo_Problema   = w.n.value('@ConvertIssue', 'NVARCHAR(60)'),
        Expressao       = LEFT(w.n.value('@Expression', 'NVARCHAR(MAX)'), 1000),
        Execucoes       = p.execucoes,
        CPU_Total_ms    = p.cpu_us / 1000,
        CPU_Medio_ms    = CAST(p.cpu_us / 1000.0 / NULLIF(p.execucoes, 0) AS DECIMAL(18,2)),
        Dur_Media_ms    = CAST(p.dur_us / 1000.0 / NULLIF(p.execucoes, 0) AS DECIMAL(18,2)),
        Leituras_Medias = p.leituras / NULLIF(p.execucoes, 0),
        Plano_Criado_Em = p.criado_em,
        Ultima_Exec     = p.ultima_exec,
        Query_Hash      = CONVERT(VARCHAR(18), p.query_hash, 1),
        Trecho_Query    = LEFT(REPLACE(REPLACE(REPLACE(
                              CASE WHEN LTRIM(p.Stmt) LIKE N'/*%' AND CHARINDEX(N'*/', p.Stmt) > 0
                                   THEN LTRIM(SUBSTRING(p.Stmt, CHARINDEX(N'*/', p.Stmt) + 2, 4000))
                                   ELSE p.Stmt END,
                              CHAR(13), N' '), CHAR(10), N' '), CHAR(9), N' '), 500)
    INTO #res
    FROM #pl AS p
    CROSS APPLY p.Plano.nodes('//Warnings/PlanAffectingConvert') AS w(n);

    ------------------------------------------------------------------
    -- Saida
    ------------------------------------------------------------------
    SET @Info = CONCAT(N'Planos candidatos: ', @candidatos, N'; com aviso de conversao: ', @comAviso);

    IF @RetornarJson = 1
    BEGIN
        SET @Qtd  = (SELECT CASE WHEN COUNT(*) > @Top THEN @Top ELSE COUNT(*) END FROM #res);
        SET @Json = ISNULL((SELECT TOP (@Top) *
                            FROM #res
                            ORDER BY CASE WHEN Tipo_Problema LIKE N'Seek%' THEN 0 ELSE 1 END, CPU_Total_ms DESC
                            FOR JSON PATH, INCLUDE_NULL_VALUES), N'[]');
        RETURN;
    END;

    IF NOT EXISTS (SELECT 1 FROM #res)
        SELECT Mensagem = CONCAT(N'Nenhuma conversao implicita com impacto no plano encontrada. Planos candidatos: ',
                                 @candidatos, N'; com aviso de conversao: ', @comAviso,
                                 N'. Se o teste foi ha varias horas, os planos podem ter saido do cache.');
    ELSE
        SELECT TOP (@Top) *
        FROM #res
        ORDER BY CASE WHEN Tipo_Problema LIKE N'Seek%' THEN 0 ELSE 1 END,   -- Seek Plan primeiro
                 CPU_Total_ms DESC;
END
GO


/* ---------------------------------------------------------------------------
   2) dbo.usp_ResumoTraceCarga  (v3)
   --------------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.usp_ResumoTraceCarga
    @Tabela            SYSNAME,            -- ex.: 'dbo.Trace_GMUD_1234'
    @Top               INT           = 50, -- quantas queries por ranking
    @MargemMin         INT           = 15, -- minutos de CPU antes/depois do trace
    @IncluirConversoes BIT           = 1,  -- 1 = chama usp_ConversoesImplicitas (resultset 4)
    @FiltroTexto       NVARCHAR(200) = NULL, -- ex.: 'api-estoque-endereco' (filtra planos pelo texto)
    @Banco             SYSNAME       = NULL, -- ex.: 'Cosmos_v14b' (filtra planos pelo banco de contexto)
    @RetornarJson      BIT           = 0,  -- 1 = devolve UMA celula (XML) com um JSON de tudo
    @CompatProducao    INT           = 100 -- informativo: compat level dos bancos em producao
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @id INT = OBJECT_ID(@Tabela, N'U');
    IF @id IS NULL
    BEGIN
        RAISERROR('Tabela nao encontrada: %s', 16, 1, @Tabela);
        RETURN;
    END;

    DECLARE @obj NVARCHAR(600) =
        QUOTENAME(OBJECT_SCHEMA_NAME(@id)) + N'.' + QUOTENAME(OBJECT_NAME(@id));

    ------------------------------------------------------------------
    -- 1) Resumo geral do trace (todos os eventos)
    ------------------------------------------------------------------
    DECLARE @ini DATETIME, @fim DATETIME, @eventos BIGINT, @sql NVARCHAR(MAX);

    SET @sql = N'SELECT @ini = MIN(StartTime), @fim = MAX(StartTime), @eventos = COUNT_BIG(*) FROM ' + @obj + N';';
    EXEC sp_executesql @sql,
         N'@ini DATETIME OUTPUT, @fim DATETIME OUTPUT, @eventos BIGINT OUTPUT',
         @ini OUTPUT, @fim OUTPUT, @eventos OUTPUT;

    ------------------------------------------------------------------
    -- 2) Eventos de interesse (RPC:Completed = 10, SQL:BatchCompleted = 12)
    ------------------------------------------------------------------
    CREATE TABLE #base (
        CPU INT NULL, Duration BIGINT NULL, Reads BIGINT NULL, Writes BIGINT NULL,
        StartTime DATETIME NULL, TextData NVARCHAR(MAX) NULL);

    SET @sql = N'INSERT #base (CPU, Duration, Reads, Writes, StartTime, TextData)
                 SELECT CPU, Duration, Reads, Writes, StartTime, CAST(TextData AS NVARCHAR(MAX))
                 FROM ' + @obj + N'
                 WHERE TextData IS NOT NULL AND EventClass IN (10, 12);';
    EXEC sp_executesql @sql;

    ------------------------------------------------------------------
    -- 3) CPU do servidor (ring buffer, ~1 registro/minuto, ~4h de historico)
    ------------------------------------------------------------------
    DECLARE @ts_now BIGINT = (SELECT ms_ticks FROM sys.dm_os_sys_info);

    SELECT DATEADD(ms, -1 * (@ts_now - x.[timestamp]), GETDATE()) AS Horario,
           x.SQL_CPU,
           x.SystemIdle,
           100 - x.SystemIdle - x.SQL_CPU AS Outros_Processos
    INTO #cpu
    FROM (
        SELECT [timestamp],
               rec.value('(./Record/SchedulerMonitorEvent/SystemHealth/ProcessUtilization)[1]', 'int') AS SQL_CPU,
               rec.value('(./Record/SchedulerMonitorEvent/SystemHealth/SystemIdle)[1]', 'int')         AS SystemIdle
        FROM (SELECT [timestamp], CONVERT(xml, record) AS rec
              FROM sys.dm_os_ring_buffers
              WHERE ring_buffer_type = N'RING_BUFFER_SCHEDULER_MONITOR'
                AND record LIKE N'%<SystemHealth>%') AS r
    ) AS x;

    ------------------------------------------------------------------
    -- 3b) Aplicacoes do trace (ApplicationName) e deteccao de nome generico
    --     Criterio do time: a aplicacao nao pode usar nome generico do driver.
    ------------------------------------------------------------------
    DECLARE @temApp BIT = CASE WHEN COL_LENGTH(@obj, N'ApplicationName') IS NOT NULL THEN 1 ELSE 0 END;

    CREATE TABLE #apps_raw (Aplicacao NVARCHAR(256) NULL, Eventos BIGINT, CPU_Total_ms BIGINT, Leituras_Total BIGINT);

    IF @temApp = 1
    BEGIN
        SET @sql = N'INSERT #apps_raw (Aplicacao, Eventos, CPU_Total_ms, Leituras_Total)
                     SELECT CAST(ApplicationName AS NVARCHAR(256)), COUNT_BIG(*),
                            SUM(CAST(CPU AS BIGINT)), SUM(CAST(Reads AS BIGINT))
                     FROM ' + @obj + N'
                     WHERE EventClass IN (10, 12)
                     GROUP BY CAST(ApplicationName AS NVARCHAR(256));';
        EXEC sp_executesql @sql;
    END;

    SELECT Aplicacao      = ISNULL(NULLIF(LTRIM(RTRIM(Aplicacao)), N''), N'(vazio)'),
           Eventos        = SUM(Eventos),
           CPU_Total_ms   = SUM(CPU_Total_ms),
           Leituras_Total = SUM(Leituras_Total),
           Generico       = CAST(0 AS BIT)
    INTO #apps
    FROM #apps_raw
    GROUP BY ISNULL(NULLIF(LTRIM(RTRIM(Aplicacao)), N''), N'(vazio)');

    -- padroes de nome generico (ajuste a lista conforme o padrao da empresa)
    UPDATE #apps
    SET Generico = 1
    WHERE Aplicacao = N'(vazio)'
       OR LOWER(Aplicacao) LIKE N'%.net sqlclient%'
       OR LOWER(Aplicacao) LIKE N'%.net core%'
       OR LOWER(Aplicacao) LIKE N'%core microsoft%'
       OR LOWER(Aplicacao) LIKE N'%framework microsoft%'
       OR LOWER(Aplicacao) LIKE N'%sqlclient%'
       OR LOWER(Aplicacao) LIKE N'%data provider%'
       OR LOWER(Aplicacao) LIKE N'%jdbc%'
       OR LOWER(Aplicacao) LIKE N'%odbc%'
       OR LOWER(Aplicacao) LIKE N'%ole db%'
       OR LOWER(Aplicacao) LIKE N'%oledb%'
       OR LOWER(Aplicacao) LIKE N'%ado.net%'
       OR LOWER(Aplicacao) LIKE N'%jtds%'
       OR LOWER(Aplicacao) LIKE N'%dotnet%';

    ------------------------------------------------------------------
    -- 3c) Bancos do trace e nivel de compatibilidade (informativo)
    --     O nivel e lido agora (momento da coleta), nao no momento do trace. Informativo.
    ------------------------------------------------------------------
    DECLARE @temDb BIT = CASE WHEN COL_LENGTH(@obj, N'DatabaseName') IS NOT NULL THEN 1 ELSE 0 END;

    CREATE TABLE #bancos_raw (Banco NVARCHAR(256) NULL, Eventos BIGINT);

    IF @temDb = 1
    BEGIN
        SET @sql = N'INSERT #bancos_raw (Banco, Eventos)
                     SELECT CAST(DatabaseName AS NVARCHAR(256)), COUNT_BIG(*)
                     FROM ' + @obj + N'
                     WHERE EventClass IN (10, 12)
                     GROUP BY CAST(DatabaseName AS NVARCHAR(256));';
        EXEC sp_executesql @sql;
    END;

    SELECT Banco           = ISNULL(NULLIF(LTRIM(RTRIM(b.Banco)), N''), N'(vazio)'),
           Eventos         = SUM(b.Eventos),
           Compat_Level    = MAX(d.compatibility_level),
           Compat_Producao = @CompatProducao,
           Divergente      = CAST(CASE WHEN MAX(d.compatibility_level) IS NULL THEN NULL
                                       WHEN MAX(d.compatibility_level) <> @CompatProducao THEN 1
                                       ELSE 0 END AS BIT)
    INTO #bancos
    FROM #bancos_raw AS b
    LEFT JOIN sys.databases AS d
           ON d.name COLLATE DATABASE_DEFAULT = LTRIM(RTRIM(b.Banco)) COLLATE DATABASE_DEFAULT
    GROUP BY ISNULL(NULLIF(LTRIM(RTRIM(b.Banco)), N''), N'(vazio)');

    ------------------------------------------------------------------
    -- RESULTSET 1: resumo do trace
    ------------------------------------------------------------------
    SELECT @Tabela                                   AS Tabela,
           @eventos                                  AS Eventos,
           @ini                                      AS Inicio_Trace,
           @fim                                      AS Fim_Trace,
           DATEDIFF(MINUTE, @ini, @fim)              AS Duracao_Min,
           (SELECT SUM(CAST(CPU AS BIGINT)) FROM #base)   AS CPU_Total_ms,
           (SELECT SUM(Reads) FROM #base)            AS Leituras_Total,
           GETDATE()                                 AS Coletado_Em,
           (SELECT MIN(Horario) FROM #cpu)           AS RingBuffer_Mais_Antigo,
           CASE WHEN (SELECT MIN(Horario) FROM #cpu) <= DATEADD(MINUTE, -@MargemMin, @ini)
                THEN 'SIM' ELSE 'NAO - historico de CPU nao cobre o inicio do teste' END AS RingBuffer_Cobre_Trace
    INTO #r_resumo;

    ------------------------------------------------------------------
    -- RESULTSET 2: queries normalizadas e agregadas
    ------------------------------------------------------------------
    ;WITH parse AS (
        SELECT b.*,
               PosSql   = CHARINDEX('sp_executesql', b.TextData),
               PosParam = CHARINDEX(N''',N''@', b.TextData)      -- posicao de  ',N'@
        FROM #base b
    ),
    norm AS (
        SELECT CPU, Duration, Reads, Writes, StartTime,
               Stmt = CASE
                        WHEN PosSql > 0 AND PosParam > PosSql
                             THEN SUBSTRING(TextData, PosSql, PosParam - PosSql)
                        WHEN PosSql = 0 AND TextData LIKE 'exec %'
                             THEN LEFT(TextData, CHARINDEX(' ', TextData + ' ', 6) - 1)
                        ELSE LEFT(TextData, 4000)
                      END,
               -- ParamDecl = somente a declaracao (de '@' ate antes de  ',@valor ), sem os valores
               ParamDecl = CASE WHEN PosParam > 0
                                THEN SUBSTRING(TextData, PosParam + 4,
                                               CASE WHEN CHARINDEX(N''',@', TextData, PosParam + 4) > 0
                                                    THEN CHARINDEX(N''',@', TextData, PosParam + 4) - (PosParam + 4)
                                                    ELSE 2000 END)
                                ELSE N'' END
        FROM parse
    ),
    hashed AS (
        SELECT *, QueryHash = HASHBYTES('SHA2_256', LEFT(Stmt, 4000)) FROM norm
    ),
    agg AS (
        SELECT
            QueryHash          = CONVERT(VARCHAR(64), QueryHash, 2),
            Amostra            = REPLACE(REPLACE(MIN(LEFT(Stmt, 4000)), CHAR(13), ' '), CHAR(10), ' '),
            Execucoes          = COUNT_BIG(*),
            CPU_Media_ms       = AVG(CPU * 1.0),
            CPU_Total_ms       = SUM(CAST(CPU AS BIGINT)),
            CPU_Max_ms         = MAX(CPU),
            Dur_Media_ms       = AVG(Duration / 1000.0),
            Dur_Max_ms         = MAX(Duration / 1000.0),
            Leituras_Media     = AVG(Reads * 1.0),
            Leituras_Total     = SUM(Reads),
            Leituras_Max       = MAX(Reads),
            Escritas_Total     = SUM(Writes),
            -- flags: 1 se QUALQUER execucao da query declarou o tipo
            Usa_VarcharMax     = MAX(CASE WHEN LOWER(ParamDecl) LIKE N'%varchar(max)%'   THEN 1 ELSE 0 END),  -- varchar(max) e nvarchar(max)
            Usa_Nvarchar4000   = MAX(CASE WHEN LOWER(ParamDecl) LIKE N'%nvarchar(4000)%' THEN 1 ELSE 0 END),
            Usa_Varchar8000    = MAX(CASE WHEN LOWER(ParamDecl) LIKE N'%varchar(8000)%'  THEN 1 ELSE 0 END),
            Usa_Nvarchar       = MAX(CASE WHEN LOWER(ParamDecl) LIKE N'%nvarchar(%'      THEN 1 ELSE 0 END),  -- NOVO: qualquer nvarchar (inclui 4000 e max)
            Parametros_Amostra = MIN(LEFT(ParamDecl, 600)),   -- apenas UMA execucao como amostra
            Primeira_Exec      = MIN(StartTime),
            Ultima_Exec        = MAX(StartTime)
        FROM hashed
        GROUP BY QueryHash
    )
    SELECT x.*
    INTO #r_queries
    FROM (
        SELECT a.*,
               PctCPUTrace = 100.0 * CPU_Total_ms / NULLIF(SUM(CPU_Total_ms) OVER (), 0),
               RkCPU   = ROW_NUMBER() OVER (ORDER BY CPU_Total_ms DESC),
               RkDur   = ROW_NUMBER() OVER (ORDER BY Dur_Max_ms DESC),
               RkReads = ROW_NUMBER() OVER (ORDER BY Leituras_Total DESC),
               RkExec  = ROW_NUMBER() OVER (ORDER BY Execucoes DESC)
        FROM agg a
    ) x
    WHERE RkCPU <= @Top OR RkDur <= @Top OR RkReads <= @Top OR RkExec <= @Top
          OR Usa_VarcharMax = 1 OR Usa_Nvarchar4000 = 1 OR Usa_Varchar8000 = 1 OR Usa_Nvarchar = 1;

    ------------------------------------------------------------------
    -- CPU do servidor antes / durante / depois do teste
    ------------------------------------------------------------------
    SELECT Horario,
           Fase = CASE WHEN Horario < @ini THEN 'Antes'
                       WHEN Horario > @fim THEN 'Depois'
                       ELSE 'Durante' END,
           SQL_CPU, Outros_Processos, SystemIdle
    INTO #r_cpu
    FROM #cpu
    WHERE Horario BETWEEN DATEADD(MINUTE, -@MargemMin, @ini) AND DATEADD(MINUTE, @MargemMin, @fim);

    ------------------------------------------------------------------
    -- SAIDA 1: resultsets (padrao)
    ------------------------------------------------------------------
    IF @RetornarJson = 0
    BEGIN
        SELECT * FROM #r_resumo;                                   -- RESULTSET 1
        SELECT * FROM #r_queries ORDER BY CPU_Total_ms DESC;       -- RESULTSET 2
        SELECT * FROM #r_cpu ORDER BY Horario;                     -- RESULTSET 3

        IF @IncluirConversoes = 1                                  -- RESULTSET 4
            EXEC dbo.usp_ConversoesImplicitas
                 @Inicio      = @ini,
                 @Fim         = @fim,
                 @FiltroTexto = @FiltroTexto,
                 @Banco       = @Banco,
                 @Top         = @Top;

        IF @temApp = 1                                             -- RESULTSET 5
            SELECT Aplicacao, Eventos, CPU_Total_ms, Leituras_Total, Generico
            FROM #apps ORDER BY Eventos DESC;
        ELSE
            SELECT Mensagem = N'Coluna ApplicationName ausente na tabela do trace: nao foi possivel verificar o nome da aplicacao.';

        IF @temDb = 1                                              -- RESULTSET 6 (informativo)
            SELECT Banco, Eventos, Compat_Level, Compat_Producao, Divergente
            FROM #bancos ORDER BY Eventos DESC;
        ELSE
            SELECT Mensagem = N'Coluna DatabaseName ausente na tabela do trace: nao foi possivel verificar o nivel de compatibilidade.';
        RETURN;
    END;

    ------------------------------------------------------------------
    -- SAIDA 2: UMA celula (XML) com um JSON de tudo
    ------------------------------------------------------------------
    DECLARE @jsonConv NVARCHAR(MAX) = N'[]',
            @infoConv NVARCHAR(500) = N'nao executado (@IncluirConversoes = 0)',
            @qtdConv  INT           = 0;

    IF @IncluirConversoes = 1
        EXEC dbo.usp_ConversoesImplicitas
             @Inicio       = @ini,
             @Fim          = @fim,
             @FiltroTexto  = @FiltroTexto,
             @Banco        = @Banco,
             @Top          = @Top,
             @RetornarJson = 1,
             @Json         = @jsonConv OUTPUT,
             @Info         = @infoConv OUTPUT,
             @Qtd          = @qtdConv  OUTPUT;

    DECLARE @json NVARCHAR(MAX) =
    (
        SELECT
            N'v6'                                  AS versao,
            CONVERT(VARCHAR(23), GETDATE(), 121)   AS gerado_em,
            @Tabela                                AS tabela,
            JSON_QUERY((SELECT * FROM #r_resumo
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES))              AS resumo,
            JSON_QUERY(ISNULL((SELECT * FROM #r_queries ORDER BY CPU_Total_ms DESC
                               FOR JSON PATH, INCLUDE_NULL_VALUES), N'[]'))                      AS queries,
            JSON_QUERY(ISNULL((SELECT * FROM #r_cpu ORDER BY Horario
                               FOR JSON PATH, INCLUDE_NULL_VALUES), N'[]'))                      AS cpu,
            JSON_QUERY(ISNULL((SELECT * FROM #apps ORDER BY Eventos DESC
                               FOR JSON PATH, INCLUDE_NULL_VALUES), N'[]'))                      AS aplicacoes,
            CASE WHEN @temApp = 1 THEN N'' ELSE N'coluna ApplicationName ausente na tabela do trace' END AS aplicacoes_info,
            JSON_QUERY(ISNULL((SELECT * FROM #bancos ORDER BY Eventos DESC
                               FOR JSON PATH, INCLUDE_NULL_VALUES), N'[]'))                      AS bancos,
            CASE WHEN @temDb = 1 THEN N'' ELSE N'coluna DatabaseName ausente na tabela do trace' END AS bancos_info,
            JSON_QUERY(ISNULL(@jsonConv, N'[]'))   AS conversoes,
            @infoConv                              AS conversoes_info,
            JSON_QUERY((SELECT (SELECT COUNT(*) FROM #r_queries) AS queries,
                               (SELECT COUNT(*) FROM #r_cpu)     AS cpu,
                               (SELECT COUNT(*) FROM #apps)      AS aplicacoes,
                               (SELECT COUNT(*) FROM #bancos)    AS bancos,
                               ISNULL(@qtdConv, 0)               AS conversoes
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER))                                   AS controle
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );

    -- '?>' encerraria a instrucao de processamento XML; troca por seguranca
    SET @json = REPLACE(@json, N'?>', N'? >');

    -- retorna como XML (nao sofre o limite de 65.535 caracteres do grid de texto)
    SELECT @json AS [processing-instruction(x)] FOR XML PATH(''), TYPE;
END
GO
