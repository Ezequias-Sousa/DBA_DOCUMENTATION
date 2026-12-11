/*==============================================================================
  Arquivo:      01_DIAGNOSTICO_FRAGMENTACAO.SQL
  Categoria:    04-Manutencao / Index-Rebuild
  Objetivo:     Analisa a fragmentação dos índices do banco atual aplicando as
                recomendações oficiais da Microsoft (page_count >= 1000,
                10%-30% Reorganize, >30% Rebuild) e já gera o script pronto.
  Compatível:   SQL Server 2016+
  Autor:        Ezequias Sousa
  Data Criação: 09/11/2026
  Impacto:      Baixo (Usa modo LIMITED na sys.dm_db_index_physical_stats)
  Tags:         #index #rebuild #reorganize #fragmentacao #dm_db_index_physical_stats
==============================================================================*/

SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
SET NOCOUNT ON;

USE [XXXX]; -- Altere para o banco desejado
GO

-- =============================================================================
-- PARÂMETROS BASEADOS NAS RECOMENDAÇÕES DA MICROSOFT
-- =============================================================================
DECLARE @MinPageCount        INT   = 1000; -- Mínimo de páginas (1000 págs = ~8 MB)
DECLARE @LimiteReorganizePct FLOAT = 10.0; -- Entre 10% e 30% -> REORGANIZE
DECLARE @LimiteRebuildPct    FLOAT = 30.0; -- Acima de 30%    -> REBUILD
DECLARE @TableName           SYSNAME = NULL; -- NULL = Todas as tabelas ou informe 'NomeTabela'

-- =============================================================================
-- CONSULTA DE DIAGNÓSTICO + GERAÇÃO AUTOMÁTICA DO COMANDO
-- =============================================================================
SELECT
    DB_NAME()                                                AS [Banco],
    s.name                                                   AS [Schema],
    t.name                                                   AS [Tabela],
    i.name                                                   AS [Indice],
    i.type_desc                                              AS [Tipo_Indice],
    ips.index_level                                          AS [Nivel],
    ips.page_count                                           AS [Qtd_Paginas],
    CAST((ips.page_count * 8.0) / 1024.0 AS DECIMAL(18, 2))  AS [Tamanho_MB],
    CAST(ips.avg_fragmentation_in_percent AS DECIMAL(5, 2))  AS [Fragmentacao_Pct],
    i.fill_factor                                            AS [Fill_Factor],

    -- Classificação Oficial Microsoft
    CASE
        WHEN ips.page_count < @MinPageCount
            THEN '0 - IGNORAR (< 1000 paginas)'
        WHEN ips.avg_fragmentation_in_percent < @LimiteReorganizePct
            THEN '0 - SAUDAVEL (< 10%)'
        WHEN ips.avg_fragmentation_in_percent >= @LimiteReorganizePct
         AND ips.avg_fragmentation_in_percent <  @LimiteRebuildPct
            THEN '1 - REORGANIZE (10% a 30%)'
        WHEN ips.avg_fragmentation_in_percent >= @LimiteRebuildPct
            THEN '2 - REBUILD (> 30%)'
    END                                                      AS [Recomendacao_Microsoft],

    -- Comando pronto para copiar e executar no script 02
    CASE
        WHEN ips.page_count < @MinPageCount OR ips.avg_fragmentation_in_percent < @LimiteReorganizePct
            THEN '-- Nenhuma acao necessaria'
        WHEN ips.avg_fragmentation_in_percent >= @LimiteReorganizePct
         AND ips.avg_fragmentation_in_percent <  @LimiteRebuildPct
            THEN CONCAT(
                'ALTER INDEX ', QUOTENAME(i.name),
                ' ON ', QUOTENAME(s.name), '.', QUOTENAME(t.name),
                ' REORGANIZE; ',
                'UPDATE STATISTICS ', QUOTENAME(s.name), '.', QUOTENAME(t.name), ' ', QUOTENAME(i.name), ';'
            )
        WHEN ips.avg_fragmentation_in_percent >= @LimiteRebuildPct
            THEN CONCAT(
                'ALTER INDEX ', QUOTENAME(i.name),
                ' ON ', QUOTENAME(s.name), '.', QUOTENAME(t.name),
                ' REBUILD WITH (ONLINE = ON (WAIT_AT_LOW_PRIORITY (MAX_DURATION = 5 MINUTES, ABORT_AFTER_WAIT = SELF)), SORT_IN_TEMPDB = ON, MAXDOP = 4);'
            )
    END                                                      AS [Comando_Sugerido]
FROM
    sys.dm_db_index_physical_stats(DB_ID(), OBJECT_ID(@TableName), NULL, NULL, 'LIMITED') AS ips
INNER JOIN
    sys.tables AS t ON ips.object_id = t.object_id
INNER JOIN
    sys.schemas AS s ON t.schema_id = s.schema_id
INNER JOIN
    sys.indexes AS i ON ips.object_id = i.object_id AND ips.index_id = i.index_id
WHERE
    ips.index_id > 0                -- Ignora Heaps (tabelas sem índice clusterizado)
    AND i.is_disabled = 0           -- Ignora índices desabilitados
    AND ips.alloc_unit_type_desc = 'IN_ROW_DATA'
    AND ips.page_count >= @MinPageCount
ORDER BY
    ips.avg_fragmentation_in_percent DESC,
    ips.page_count DESC;
GO

