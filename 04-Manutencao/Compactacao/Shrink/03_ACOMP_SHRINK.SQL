/*==============================================================================
  Arquivo:      [03_ACOMP_SHRINK].sql
  Categoria:    [Compactação]
  Objetivo:   [Acompanho o so Shrink no Banco.]
  Compatível:   SQL Server 2016+
  Autor:        [Ezequias Sousa]
  Data Criação: [09/11/2026]
  Impacto:      Baixo ( Se executado em DW ).
  Tags:         #SHRINK #S/O #sys.dm_exec_requests
==============================================================================*/

SELECT r.session_id,
       DB_NAME(r.database_id)                          AS banco,
       r.command,
       r.status,
       r.percent_complete,
       r.start_time,
       r.estimated_completion_time/60000.0             AS min_restantes,
       DATEADD(MILLISECOND, r.estimated_completion_time, GETDATE()) AS previsao_fim,
       r.wait_type,
       r.wait_time,
       r.blocking_session_id
FROM sys.dm_exec_requests r
WHERE r.command LIKE 'Dbcc%';
