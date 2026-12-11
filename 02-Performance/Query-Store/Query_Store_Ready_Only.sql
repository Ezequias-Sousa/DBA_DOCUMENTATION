/*==============================================================================
  Arquivo:      Destravar_Query_Store.SQL
  Categoria:    04-Manutencao / Index-Rebuild
  Objetivo:     Remover QS do read_only
  Compatível:   SQL Server 2016+
  Autor:        Ezequias Sousa
  Data Criação: 09/11/2026
  Impacto:      Baixo
  Tags:     QueryStore #Read_Onlyline
==============================================================================*/


ALTER DATABASE [XXXXX]
SET QUERY_STORE (OPERATION_MODE = READ_WRITE);