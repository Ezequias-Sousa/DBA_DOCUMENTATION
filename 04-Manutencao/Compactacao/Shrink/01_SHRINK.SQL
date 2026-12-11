/*==============================================================================
  Arquivo:      [01_SHRINK].sql
  Categoria:    [Compactação]
  Objetivo:     [Retorna informações iniciais sobre o Banco a ser realizado o Shrink.]
  Compatível:   SQL Server 2016+
  Autor:        [Ezequias Sousa]
  Data Criação: [09/11/2026]
  Impacto:      Baixo
  Tags:         #SHRINK #S/O #sys.database_files
==============================================================================*/


USE [XXXX];
GO

-- 1) Todos os arquivos (dados e log), com usado e livre
SELECT name AS arquivo, type_desc, physical_name,
       size/128.0 AS tamanho_mb,
       FILEPROPERTY(name,'SpaceUsed')/128.0 AS usado_mb,
       (size - FILEPROPERTY(name,'SpaceUsed'))/128.0 AS livre_mb
FROM sys.database_files;

-- 2) Tamanho real por tabela/índice (reservado, usado, dados)
EXEC sp_spaceused;  -- visão geral do banco

SELECT SUM(a.total_pages)/128.0 AS reservado_mb,
       SUM(a.used_pages)/128.0  AS usado_mb
FROM sys.allocation_units a;

-- 3) Maior página alocada (indica até onde dá para encolher sem mover muito)
DBCC SHOWFILESTATS;  -- mostra TotalExtents e UsedExtents por arquivo
