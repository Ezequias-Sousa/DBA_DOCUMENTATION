/*==============================================================================
  Arquivo:      02_ESTIMAR_E_EXECUTAR_COMPRESSAO.SQL
  Categoria:    04-Manutencao / Compactacao / Data-Compression
  Objetivo:     1) Simula quanto espaço será economizado na tabela ANTES de
                   comprimir (usando sp_estimate_data_compression_savings);
                2) Executa a compressão PAGE ou ROW de forma segura.
  Compatível:   SQL Server 2016+
  Autor:        Ezequias Sousa
  Data Criação: 12/11/2026
  Impacto:      Moderado (A estimativa faz uma amostra no TempDB; o Rebuild aplica)
  Tags:         #compression #estimate #page #row #rebuild
==============================================================================*/

USE [HubPagamentoOnline]; -- Altere para o banco desejado
GO

-- Trava de segurança: selecione apenas o bloco que deseja rodar!
RETURN;
GO

-- =============================================================================
-- PASSO 1: SIMULAR QUANTO ESPAÇO VOCÊ VAI GANHAR ANTES DE COMPRIMIR
-- (Mostra o tamanho atual vs o tamanho estimado após compressão PAGE)
-- =============================================================================
EXEC sys.sp_estimate_data_compression_savings
    @schema_name      = 'dbo',
    @object_name      = 'NomeDaTabelaAqui', -- Coloque aqui a maior tabela que aparecer no script 01
    @index_id         = NULL,               -- NULL = Testa a tabela e todos os seus índices
    @partition_number = NULL,
    @data_compression = 'PAGE';             -- Opções: 'PAGE' ou 'ROW'
GO


-- =============================================================================
-- PASSO 2: EXECUTAR A COMPRESSÃO NA TABELA (CLUSTERED INDEX OU HEAP)
-- =============================================================================
ALTER TABLE [dbo].[NomeDaTabelaAqui]
REBUILD PARTITION = ALL
WITH (
    DATA_COMPRESSION = PAGE,
    ONLINE = ON (
        WAIT_AT_LOW_PRIORITY (
            MAX_DURATION = 5 MINUTES,
            ABORT_AFTER_WAIT = SELF
        )
    ),
    SORT_IN_TEMPDB = ON,
    MAXDOP = 4
);
GO


-- =============================================================================
-- PASSO 3: EXECUTAR A COMPRESSÃO EM TODOS OS ÍNDICES NONCLUSTERED DA TABELA
-- (Ou copie o comando individual de cada índice gerado na última coluna do script 01)
-- =============================================================================
ALTER INDEX ALL
ON [dbo].[NomeDaTabelaAqui]
REBUILD PARTITION = ALL
WITH (
    DATA_COMPRESSION = PAGE,
    ONLINE = ON (
        WAIT_AT_LOW_PRIORITY (
            MAX_DURATION = 5 MINUTES,
            ABORT_AFTER_WAIT = SELF
        )
    ),
    SORT_IN_TEMPDB = ON,
    MAXDOP = 4
);
GO
