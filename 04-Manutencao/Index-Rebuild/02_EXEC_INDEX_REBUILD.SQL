/*==============================================================================
  Arquivo:      02_EXEC_INDEX_REBUILD.SQL
  Categoria:    04-Manutencao / Index-Rebuild
  Objetivo:     Modelos de execução segura de REORGANIZE e REBUILD (Online,
                Baixa Prioridade de Lock, Resumable e Acompanhamento).
  Compatível:   SQL Server 2016+
  Autor:        Ezequias Sousa
  Data Criação: 09/11/2026
  Impacto:      Moderado a Alto (Gera I/O e Transaction Log)
  Tags:         #index #rebuild #reorganize #manutencao #online
==============================================================================*/

USE [XXXX]; -- Altere para o banco desejado
GO

-- Trava de segurança: Evita rodar o script inteiro por engano com F5.
-- Selecione apenas o bloco desejado para executar!
RETURN;
GO

-- =============================================================================
-- CENÁRIO 1: FRAGMENTAÇÃO ENTRE 10% E 30% -> REORGANIZE + UPDATE STATISTICS
-- (Sempre Online, baixo impacto no Log, pode ser cancelado sem perder progresso)
-- =============================================================================
ALTER INDEX [IX_NomeDoIndice]
ON [dbo].[NomeDaTabela]
REORGANIZE WITH (LOB_COMPACTION = ON);
GO

-- Importante: O REORGANIZE NÃO atualiza estatísticas automaticamente!
UPDATE STATISTICS [dbo].[NomeDaTabela] [IX_NomeDoIndice];
GO


-- =============================================================================
-- CENÁRIO 2: FRAGMENTAÇÃO ACIMA DE 30% -> REBUILD SEGURO EM PRODUÇÃO (ENTERPRISE)
-- (Usa ONLINE = ON com WAIT_AT_LOW_PRIORITY para nunca travar a aplicação)
-- =============================================================================
ALTER INDEX [IX_NomeDoIndice]
ON [dbo].[NomeDaTabela]
REBUILD WITH (
    ONLINE = ON (
        WAIT_AT_LOW_PRIORITY (
            MAX_DURATION = 5 MINUTES,
            ABORT_AFTER_WAIT = SELF -- Se não conseguir o lock em 5 min, aborta o Rebuild e protege o banco
        )
    ),
    SORT_IN_TEMPDB = ON,            -- Ordena no TempDB para poupar o datafile principal
    MAXDOP = 4                      -- Limita o uso de CPUs para não gerar 100% de CPU
    -- , DATA_COMPRESSION = PAGE    -- (Opcional) se quiser já comprimir o índice
);
GO


-- =============================================================================
-- CENÁRIO 3: TABELAS GIGANTES -> REBUILD PAUSÁVEL / RETOMÁVEL (SQL 2017 / 2019+)
-- (Não estoura o Transaction Log e permite pausar caso a janela acabe)
-- =============================================================================
ALTER INDEX [IX_NomeDoIndice]
ON [dbo].[NomeDaTabela]
REBUILD WITH (
    ONLINE = ON,
    RESUMABLE = ON,
    MAX_DURATION = 120 MINUTES,     -- Pausa sozinho após 2 horas se não tiver terminado
    MAXDOP = 4
);
GO

-- Comandos úteis para gerenciar um Rebuild Resumable em andamento:
-- ALTER INDEX [IX_NomeDoIndice] ON [dbo].[NomeDaTabela] PAUSE;  -- Pausa manualmente
-- ALTER INDEX [IX_NomeDoIndice] ON [dbo].[NomeDaTabela] RESUME; -- Retoma de onde parou
-- ALTER INDEX [IX_NomeDoIndice] ON [dbo].[NomeDaTabela] ABORT;  -- Cancela e descarta


-- =============================================================================
-- CENÁRIO 4: EDIÇÃO STANDARD (OU ÍNDICE QUE NÃO SUPORTA ONLINE) -> REBUILD OFFLINE
-- ATENÇÃO: Bloqueia a tabela durante a execução! Executar apenas em janela.
-- =============================================================================
ALTER INDEX [IX_NomeDoIndice]
ON [dbo].[NomeDaTabela]
REBUILD WITH (
    ONLINE = OFF,
    SORT_IN_TEMPDB = ON,
    MAXDOP = 4
);
GO


-- =============================================================================
-- BÔNUS: ACOMPANHAR O PROGRESSO DO REBUILD / REORGANIZE (RODAR EM OUTRA ABA)
-- =============================================================================
SELECT
    r.session_id,
    DB_NAME(r.database_id)                                        AS [Banco],
    r.command                                                     AS [Comando],
    r.status                                                      AS [Status],
    CAST(r.percent_complete AS DECIMAL(5, 2))                     AS [Concluido_Pct],
    r.start_time                                                  AS [Inicio],
    CAST(r.estimated_completion_time / 60000.0 AS DECIMAL(10, 2)) AS [Min_Restantes],
    DATEADD(MILLISECOND, r.estimated_completion_time, GETDATE())  AS [Previsao_Fim],
    r.wait_type,
    r.blocking_session_id,
    st.text                                                       AS [Query_Texto]
FROM
    sys.dm_exec_requests AS r
CROSS APPLY
    sys.dm_exec_sql_text(r.sql_handle) AS st
WHERE
    r.command LIKE '%INDEX%'
    OR r.command LIKE 'Dbcc%';
GO

