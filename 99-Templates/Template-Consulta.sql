/*==============================================================================
  Arquivo:      [Nome-do-Arquivo].sql
  Categoria:    [Ex: 01-Monitoramento / Queries-Ativas]
  Objetivo:     [Descreva de forma clara o que esta consulta retorna e quando usá-la]
  Compatível:   SQL Server 2016+
  Autor:        [Seu Nome]
  Data Criação: [AAAA-MM-DD]
  Impacto:      Baixo (Leitura com NOLOCK / READ UNCOMMITTED)
  Tags:         #tag1 #tag2 #dmv_usada
==============================================================================*/

SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
SET NOCOUNT ON;

-- =============================================================================
-- PARÂMETROS DE FILTRO (Ajuste conforme necessário)
-- =============================================================================
DECLARE @DatabaseName SYSNAME = NULL; -- NULL para todos os bancos
DECLARE @TopN         INT     = 50;   -- Limite de linhas retornadas

-- =============================================================================
-- CONSULTA PRINCIPAL
-- =============================================================================
SELECT TOP (@TopN)
    @@SERVERNAME AS [Instancia],
    DB_NAME()    AS [DatabaseAtual],
    GETDATE()    AS [DataColeta]
    -- Adicione as colunas aqui...
FROM
    sys.databases d
WHERE
    (@DatabaseName IS NULL OR d.name = @DatabaseName)
ORDER BY
    d.name ASC;
GO

