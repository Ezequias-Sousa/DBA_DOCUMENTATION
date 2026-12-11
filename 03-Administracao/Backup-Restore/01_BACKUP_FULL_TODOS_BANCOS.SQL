/*==============================================================================
  Arquivo:      01_BACKUP_FULL_TODOS_BANCOS.SQL
  Categoria:    03-Administracao / Backup-Restore
  Objetivo:     Gerar backup FULL de todos os bancos de usuário da instância
                para um compartilhamento de rede (Exagrid).
  Compatível:   SQL Server 2012+ (2016+ para fn_hadr_is_primary_replica)
  Autor:        Ezequias Sousa
  Data Criação: 03/12/2026
  Impacto:      Alto (I/O de leitura em todos os bancos + tráfego de rede)
  Tags:         #backup #full #exagrid #sp_MSforeachdb #manutencao
==============================================================================*/

-- Trava de segurança: Evita rodar o script inteiro por engano com F5.
-- Selecione apenas o bloco desejado para executar!
RETURN;
GO

-- =============================================================================
-- VERSÃO 1: ORIGINAL (sp_MSforeachdb)
-- -----------------------------------------------------------------------------
-- Gera 1 arquivo por banco: \\10.62.150.14\SQL_Exagrid_01\<Banco>_dd-mm-aaaa.bak
--
-- ATENÇÃO: o script usa aspas duplas ("...") como delimitador de texto.
-- Isso só funciona com QUOTED_IDENTIFIER OFF. No SSMS o padrão é ON, e sem
-- essa linha o SQL Server trata "texto" como nome de coluna (erro 207).
-- =============================================================================
SET QUOTED_IDENTIFIER OFF;
GO

EXECUTE master.sys.sp_MSforeachdb '
IF (''?'' NOT IN(''MASTER'',''MSDB'',''TEMPDB'',''MODEL''))
BEGIN
DECLARE @PATH VARCHAR(40)
DECLARE @FILEEXTENSION CHAR(4)
DECLARE @DATE VARCHAR(20)
DECLARE @FULLPATH VARCHAR(255)
DECLARE @SQL VARCHAR(MAX)
SET @PATH = "\\10.62.150.14\SQL_Exagrid_01\"
SET @DATE = REPLACE(REPLACE((CONVERT(varchar(10), GETDATE(), 105)),'' '',''_''),'':'',''.'')
SET @FILEEXTENSION = ''.bak''
SET @FULLPATH = @PATH + ''?_''+@DATE+@FILEEXTENSION
SET @SQL = "BACKUP DATABASE ? TO DISK =N''" + @FULLPATH+ "'' WITH NOFORMAT, INIT, NAME = ''?-Full Database Backup'', SKIP, NOREWIND, NOUNLOAD, COMPRESSION, STATS = 10"
EXEC(@SQL)
END'
GO

SET QUOTED_IDENTIFIER ON;
GO

/* Pontos de atenção da versão original:
   1. sp_MSforeachdb não é documentada e pode PULAR bancos silenciosamente.
   2. Bancos com espaço, hífen ou ponto no nome falham (falta [colchetes]).
   3. Tenta fazer backup de bancos OFFLINE / RESTORING e de secundários do AG
      não legíveis -> erro no meio da execução.
   4. Backup FULL sem COPY_ONLY reinicia a base dos backups DIFERENCIAIS
      da rotina oficial (Job de backup) -> pode quebrar a estratégia de restore.
   5. INIT sobrescreve o arquivo se rodar 2x no mesmo dia.
*/


-- =============================================================================
-- VERSÃO 2: RECOMENDADA (cursor sobre sys.databases)
-- -----------------------------------------------------------------------------
-- - Só bancos ONLINE e de usuário (database_id > 4)
-- - Ignora réplicas secundárias de Always On
-- - Nome do banco protegido com QUOTENAME
-- - COPY_ONLY: não interfere na cadeia de backups oficial (FULL/DIFF/LOG)
-- - CHECKSUM: valida páginas durante o backup
-- - Data + hora no nome do arquivo (não sobrescreve execuções do mesmo dia)
-- - @Executar = 0 apenas imprime os comandos (modo simulação)
-- =============================================================================
SET NOCOUNT ON;

DECLARE @Caminho   NVARCHAR(260) = N'\\10.62.150.14\SQL_Exagrid_01\';
DECLARE @Executar  BIT           = 0;   -- 0 = só imprime | 1 = executa
DECLARE @DataHora  VARCHAR(20)   = FORMAT(GETDATE(), 'dd-MM-yyyy_HHmm');
DECLARE @Banco     SYSNAME;
DECLARE @SQL       NVARCHAR(MAX);

DECLARE cur_bancos CURSOR LOCAL FAST_FORWARD FOR
    SELECT d.name
    FROM sys.databases AS d
    WHERE d.database_id > 4                                   -- exclui master, tempdb, model, msdb
      AND d.state_desc = N'ONLINE'
      AND d.is_read_only = 0
      AND ISNULL(sys.fn_hadr_is_primary_replica(d.name), 1) = 1 -- fora de AG ou primária
    ORDER BY d.name;

OPEN cur_bancos;
FETCH NEXT FROM cur_bancos INTO @Banco;

WHILE @@FETCH_STATUS = 0
BEGIN
    SET @SQL = N'BACKUP DATABASE ' + QUOTENAME(@Banco)
             + N' TO DISK = N''' + @Caminho + @Banco + N'_' + @DataHora + N'.bak'''
             + N' WITH COPY_ONLY, NOFORMAT, INIT, SKIP, NOREWIND, NOUNLOAD,'
             + N' COMPRESSION, CHECKSUM, STATS = 10,'
             + N' NAME = N''' + @Banco + N' - Full Database Backup (Copy Only)'';';

    PRINT @SQL;

    IF @Executar = 1
    BEGIN
        BEGIN TRY
            EXEC sys.sp_executesql @SQL;
        END TRY
        BEGIN CATCH
            -- Não interrompe os demais bancos em caso de falha em um deles
            PRINT N'*** ERRO no banco ' + @Banco + N': ' + ERROR_MESSAGE();
        END CATCH
    END

    FETCH NEXT FROM cur_bancos INTO @Banco;
END

CLOSE cur_bancos;
DEALLOCATE cur_bancos;
GO


-- =============================================================================
-- APOIO: Acompanhar progresso do backup em execução
-- =============================================================================
SELECT
    r.session_id,
    DB_NAME(r.database_id)                         AS Banco,
    r.command,
    CAST(r.percent_complete AS DECIMAL(5,2))        AS Pct_Concluido,
    r.total_elapsed_time / 1000 / 60                AS Minutos_Decorridos,
    DATEADD(MILLISECOND, r.estimated_completion_time, GETDATE()) AS Previsao_Termino
FROM sys.dm_exec_requests AS r
WHERE r.command LIKE N'BACKUP%';
GO

-- =============================================================================
-- APOIO: Conferir os backups gerados hoje (histórico no msdb)
-- =============================================================================
SELECT
    bs.database_name,
    bs.backup_start_date,
    bs.backup_finish_date,
    bs.is_copy_only,
    CAST(bs.compressed_backup_size / 1024 / 1024 AS DECIMAL(12,2)) AS Tamanho_MB_Comprimido,
    bmf.physical_device_name
FROM msdb.dbo.backupset AS bs
INNER JOIN msdb.dbo.backupmediafamily AS bmf
    ON bs.media_set_id = bmf.media_set_id
WHERE bs.type = 'D'
  AND bs.backup_start_date >= CAST(GETDATE() AS DATE)
ORDER BY bs.backup_start_date DESC;
GO
