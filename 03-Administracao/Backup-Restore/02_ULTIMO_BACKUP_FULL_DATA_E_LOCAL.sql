/*==============================================================================
  Arquivo:      02_ULTIMO_BACKUP_FULL_DATA_E_LOCAL.sql
  Categoria:    03-Administracao / Backup-Restore
  Objetivo:     Consultar a data (início e fim), o local físico do arquivo e o
                tamanho em MB do último backup FULL (type = 'D') de cada banco
                de dados da instância.
  Compatível:   SQL Server 2012+
  Autor:        Ezequias Pereira
  Data Criação: 2026-12-04
  Impacto:      Baixo (Leitura em msdb com READ UNCOMMITTED)
  Tags:         #backup #backup_full #ultimo_backup #local_backup #msdb #backupset #backupmediafamily #restore
==============================================================================*/

SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
SET NOCOUNT ON;

-- =============================================================================
-- PARÂMETROS DE FILTRO (Opcional - deixe NULL para listar todos os bancos)
-- =============================================================================
DECLARE @DatabaseName SYSNAME = NULL; -- Ex: N'NomeDoBanco' ou NULL para todos

-- =============================================================================
-- CONSULTA PRINCIPAL: Data e local do último backup FULL
--   Tipos de backup (bs.type):
--     'D' = Full (Database)
--     'I' = Diferencial (Differential)
--     'L' = Log de Transações (Transaction Log)
-- =============================================================================
SELECT
    bs.database_name,
    bs.backup_start_date,
    bs.backup_finish_date,
    bmf.physical_device_name,
    bs.backup_size / 1024 / 1024 AS tamanho_mb
FROM msdb.dbo.backupset bs
INNER JOIN msdb.dbo.backupmediafamily bmf
    ON bs.media_set_id = bmf.media_set_id
WHERE bs.type = 'D'
  AND (@DatabaseName IS NULL OR bs.database_name = @DatabaseName)
  AND bs.backup_finish_date = (
        SELECT MAX(backup_finish_date)
        FROM msdb.dbo.backupset bs2
        WHERE bs2.database_name = bs.database_name
          AND bs2.type = 'D'
    )
ORDER BY bs.backup_finish_date DESC;
GO
