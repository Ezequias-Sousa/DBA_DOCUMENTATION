/*==============================================================================
  Arquivo:      [02_EXEC_SHRINK].sql
  Categoria:    [Compactação]
  Objetivo:     [Executo Shrink no Banco.]
  Compatível:   SQL Server 2016+
  Autor:        [Ezequias Sousa]
  Data Criação: [09/11/2026]
  Impacto:      Baixo ( Se executado em DW ).
  Tags:         #SHRINK #S/O #DBCC SHRINKFILE
==============================================================================*/

USE [XXXX];

GO

ALTER DATABASE [XXXX] SET READ_WRITE WITH ROLLBACK IMMEDIATE --Retira o banco do modo somente leitura.

GO

-- P.S : existe a possibilidade de executar em etapas, dividindo em partes o tamanho final.

DBCC SHRINKFILE (N'XXXX', 1000000); --  (,'ARQUIVO', 'TAMANHO_FINAL_EM_MB_ARQUIVO_FINAL')

GO
