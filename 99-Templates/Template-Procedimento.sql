/*==============================================================================
  Procedure:    [schema].[usp_NomeDaProcedure]
  Categoria:    [Ex: 04-Manutencao / Index-Rebuild]
  Objetivo:     [Descreva o propósito da procedure, parâmetros e efeitos]
  Compatível:   SQL Server 2016+
  Autor:        [Seu Nome]
  Data Criação: [AAAA-MM-DD]
  Tags:         #procedure #automacao #manutencao
==============================================================================
  Exemplo de Execução:
  EXEC dbo.usp_NomeDaProcedure
      @DatabaseName = 'MeuBanco',
      @Debug        = 1; -- 1 = Apenas exibe os comandos (Dry Run) | 0 = Executa
==============================================================================*/

USE [master]; -- Altere para o banco onde a procedure será criada (ex: DBA_Admin)
GO

CREATE OR ALTER PROCEDURE dbo.usp_NomeDaProcedure
(
    @DatabaseName SYSNAME = NULL,
    @Debug        BIT     = 1 -- Por segurança, padrão = 1 (apenas imprime na tela)
)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @DataInicio DATETIME2(3) = SYSDATETIME();
    DECLARE @MsgErro    NVARCHAR(4000);

    BEGIN TRY
        IF @Debug = 1
        BEGIN
            PRINT '--- [MODO DEBUG ATIVADO: Nenhuma alteração será persistida] ---';
        END

        -- =====================================================================
        -- LÓGICA PRINCIPAL AQUI
        -- =====================================================================
        

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;

        SET @MsgErro = CONCAT(
            'Erro na Procedure: ', ERROR_PROCEDURE(),
            ' | Linha: ', ERROR_LINE(),
            ' | Número: ', ERROR_NUMBER(),
            ' | Mensagem: ', ERROR_MESSAGE()
        );

        RAISERROR(@MsgErro, 16, 1);
        RETURN -1;
    END CATCH;
END;
GO

