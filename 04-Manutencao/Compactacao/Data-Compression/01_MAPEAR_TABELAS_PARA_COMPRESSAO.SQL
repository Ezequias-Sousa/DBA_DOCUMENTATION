/*==============================================================================
  Arquivo:      01_MAPEAR_TABELAS_PARA_COMPRESSAO.SQL
  Categoria:    04-Manutencao / Compactacao / Data-Compression
  Objetivo:     1) Verifica espaço livre interno do .mdf/.ndf/.ldf e espaço no disco;
                2) Lista as maiores tabelas e índices do banco (separando dados
                   In-Row de LOB/MAX), mostra se já estão comprimidos ou não e
                   já gera o comando de COMPRESSÃO PAGE ONLINE pronto!
  Compatível:   SQL Server 2016+
  Autor:        Ezequias Sousa
  Data Criação: 12/11/2026
  Impacto:      Muito Baixo (Consulta apenas catálogos de alocação em memória)
  Tags:         #compression #mdf #espaco #tabelas #pagecompression
==============================================================================*/

SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
SET NOCOUNT ON;

USE [HubPagamentoOnline];
GO

DECLARE @FiltroTabela SYSNAME = NULL; -- NULL = Lista TODAS as tabelas do banco HubPagamentoOnline!

-- =============================================================================
-- PARTE 1: RAIO-X DOS ARQUIVOS DO BANCO (.MDF / .NDF / .LDF) E DISCO DO WINDOWS
-- =============================================================================
SELECT
    DB_NAME()                                                               AS [Banco],
    df.name                                                                 AS [Nome_Logico_Arquivo],
    df.type_desc                                                            AS [Tipo],
    vs.volume_mount_point                                                   AS [Disco],
    CAST(df.size / 128.0 AS DECIMAL(18, 2))                                 AS [Tamanho_Alocado_MB],
    CAST(FILEPROPERTY(df.name, 'SpaceUsed') / 128.0 AS DECIMAL(18, 2))      AS [Espaco_Usado_Interno_MB],
    CAST((df.size - FILEPROPERTY(df.name, 'SpaceUsed')) / 128.0 AS DECIMAL(18, 2)) AS [Espaco_Livre_Interno_MB],
    CAST((FILEPROPERTY(df.name, 'SpaceUsed') * 100.0) / NULLIF(df.size, 0) AS DECIMAL(5, 2)) AS [Ocupacao_Interna_Pct],
    CASE
        WHEN df.max_size = -1 THEN 'Ilimitado (Ate encher o disco)'
        ELSE CONCAT(CAST(df.max_size / 128.0 AS DECIMAL(18, 2)), ' MB')
    END                                                                     AS [Limite_MaxSize_Arquivo],
    CASE
        WHEN df.is_percent_growth = 1 THEN CONCAT(df.growth, '%')
        ELSE CONCAT(CAST(df.growth / 128.0 AS DECIMAL(18, 2)), ' MB')
    END                                                                     AS [Autogrowth_Configurado],
    CAST(vs.available_bytes / 1024.0 / 1024.0 / 1024.0 AS DECIMAL(18, 2))   AS [Livre_No_Disco_Windows_GB],
    df.physical_name                                                        AS [Caminho_Fisico]
FROM
    sys.database_files AS df
CROSS APPLY
    sys.dm_os_volume_stats(DB_ID(), df.file_id) AS vs;


-- =============================================================================
-- PARTE 2: VISÃO CONSOLIDADA POR TABELA (MAIORES TABELAS DO BANCO)
-- =============================================================================
SELECT TOP (50)
    s.name                                                                  AS [Schema],
    t.name                                                                  AS [Tabela],
    MAX(p.rows)                                                             AS [Qtd_Linhas],
    CAST(SUM(a.total_pages) * 8.0 / 1024.0 AS DECIMAL(18, 2))               AS [Total_Reservado_MB],
    CAST(SUM(a.used_pages)  * 8.0 / 1024.0 AS DECIMAL(18, 2))               AS [Total_Usado_MB],
    CAST(SUM(CASE WHEN a.type = 1 THEN a.used_pages ELSE 0 END) * 8.0 / 1024.0 AS DECIMAL(18, 2)) AS [Dados_InRow_Comprimiveis_MB],
    CAST(SUM(CASE WHEN a.type = 2 THEN a.used_pages ELSE 0 END) * 8.0 / 1024.0 AS DECIMAL(18, 2)) AS [Dados_LOB_Max_NaoComprimiveis_MB],
    MIN(p.data_compression_desc)                                            AS [Menor_Compressao_Atual],
    MAX(p.data_compression_desc)                                            AS [Maior_Compressao_Atual],
    COUNT(DISTINCT i.index_id)                                              AS [Qtd_Indices]
FROM
    sys.tables AS t
INNER JOIN
    sys.schemas AS s ON t.schema_id = s.schema_id
INNER JOIN
    sys.indexes AS i ON t.object_id = i.object_id
INNER JOIN
    sys.partitions AS p ON i.object_id = p.object_id AND i.index_id = p.index_id
INNER JOIN
    sys.allocation_units AS a ON p.partition_id = a.container_id
WHERE
    t.is_ms_shipped = 0
    AND (@FiltroTabela IS NULL OR t.name = @FiltroTabela)
GROUP BY
    s.name,
    t.name
ORDER BY
    [Total_Reservado_MB] DESC;


-- =============================================================================
-- PARTE 3: DETALHAMENTO POR TABELA / ÍNDICE + GERADOR DE COMANDO DE COMPRESSÃO
-- (Foca nos objetos ainda SEM compressão [NONE] para você ganhar espaço no .MDF)
-- =============================================================================
SELECT TOP (100)
    s.name                                                                  AS [Schema],
    t.name                                                                  AS [Tabela],
    ISNULL(i.name, '(HEAP - Tabela sem Cluster)')                           AS [Indice],
    i.type_desc                                                             AS [Tipo_Objeto],
    p.partition_number                                                      AS [Particao],
    p.rows                                                                  AS [Qtd_Linhas],
    p.data_compression_desc                                                 AS [Compressao_Atual],
    CAST(SUM(a.total_pages) * 8.0 / 1024.0 AS DECIMAL(18, 2))               AS [Total_MB],
    CAST(SUM(CASE WHEN a.type = 1 THEN a.used_pages ELSE 0 END) * 8.0 / 1024.0 AS DECIMAL(18, 2)) AS [InRow_Comprimivel_MB],
    CAST(SUM(CASE WHEN a.type = 2 THEN a.used_pages ELSE 0 END) * 8.0 / 1024.0 AS DECIMAL(18, 2)) AS [LOB_NaoComprimivel_MB],

    -- Comando pronto para comprimir (ONLINE com proteção de Lock)
    CASE
        WHEN p.data_compression_desc <> 'NONE'
            THEN '-- Ja possui compressao (' + p.data_compression_desc + ')'
        WHEN i.index_id IN (0, 1) -- Heap ou Clustered Index -> ALTER TABLE
            THEN CONCAT(
                'ALTER TABLE ', QUOTENAME(s.name), '.', QUOTENAME(t.name),
                ' REBUILD PARTITION = ALL WITH (DATA_COMPRESSION = PAGE, ONLINE = ON (WAIT_AT_LOW_PRIORITY (MAX_DURATION = 5 MINUTES, ABORT_AFTER_WAIT = SELF)), SORT_IN_TEMPDB = ON, MAXDOP = 4);'
            )
        ELSE -- Nonclustered Index -> ALTER INDEX
            CONCAT(
                'ALTER INDEX ', QUOTENAME(i.name),
                ' ON ', QUOTENAME(s.name), '.', QUOTENAME(t.name),
                ' REBUILD PARTITION = ALL WITH (DATA_COMPRESSION = PAGE, ONLINE = ON (WAIT_AT_LOW_PRIORITY (MAX_DURATION = 5 MINUTES, ABORT_AFTER_WAIT = SELF)), SORT_IN_TEMPDB = ON, MAXDOP = 4);'
            )
    END                                                                     AS [Comando_Comprimir_PAGE]
FROM
    sys.tables AS t
INNER JOIN
    sys.schemas AS s ON t.schema_id = s.schema_id
INNER JOIN
    sys.indexes AS i ON t.object_id = i.object_id
INNER JOIN
    sys.partitions AS p ON i.object_id = p.object_id AND i.index_id = p.index_id
INNER JOIN
    sys.allocation_units AS a ON p.partition_id = a.container_id
WHERE
    t.is_ms_shipped = 0
    AND i.is_disabled = 0
    AND (@FiltroTabela IS NULL OR t.name = @FiltroTabela)
GROUP BY
    s.name,
    t.name,
    i.name,
    i.index_id,
    i.type_desc,
    p.partition_number,
    p.rows,
    p.data_compression_desc
HAVING
    (@FiltroTabela IS NOT NULL OR SUM(a.total_pages) * 8.0 / 1024.0 >= 50) -- Se não filtrar tabela, exibe apenas objetos >= 50 MB
ORDER BY
    CASE WHEN p.data_compression_desc = 'NONE' THEN 0 ELSE 1 END,
    [InRow_Comprimivel_MB] DESC;
GO
