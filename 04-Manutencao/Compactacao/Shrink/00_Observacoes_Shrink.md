# 📌 Guia e Observações Essenciais: Operação de SHRINK (SQL Server)

Este documento reúne os conceitos fundamentais, pré-requisitos e cuidados obrigatórios antes, durante e após executar um `DBCC SHRINKFILE` ou `DBCC SHRINKDATABASE`.

---

## 1. Recovery Model: `FULL` vs `SIMPLE` vs `BULK_LOGGED`

O **Recovery Model** define como o SQL Server gerencia o Transaction Log (`.ldf`) e como os dados podem ser recuperados:

| Recovery Model | Como o Log funciona | Impacto no Shrink de Log (`.ldf`) | Quando usar |
| :--- | :--- | :--- | :--- |
| **SIMPLE** | O SQL Server reutiliza o espaço do Log automaticamente a cada `CHECKPOINT` (após a transação commitar). Não permite backup de Log. | **Mais simples:** Basta rodar um `CHECKPOINT` e em seguida o `DBCC SHRINKFILE` no arquivo de Log. | Ambientes de Homologação/Dev, Stage/DW ou bancos que podem tolerar perda de dados desde o último backup Full/Diff. |
| **FULL** | Registra todas as transações integralmente. O espaço no Log **só é liberado após um Backup de Log (`BACKUP LOG`)**. | **Atenção:** Fazer Shrink sem antes rodar Backup de Log **não vai reduzir o arquivo** (veja `log_reuse_wait_desc`). Nunca mude um banco crítico de produção de `FULL` para `SIMPLE` sem alinhamento, pois isso **quebra a cadeia de Log (Log Chain)** e invalida o restore Point-in-Time! | Bancos de Produção (OLTP) onde não pode haver perda de dados e onde há Always On Availability Groups / Log Shipping. |
| **BULK_LOGGED** | Faz log mínimo para operações em massa (Bulk Insert, Rebuild de Índice), mas exige Backup de Log igual ao `FULL`. | Igual ao `FULL` (requer Backup de Log para liberar VLFs inativos). | Janelas específicas de carga em massa onde não há Always On configurado. |

### 🔍 Por que o Arquivo de Log (`.ldf`) não diminui no Shrink?
Antes de tentar encolher um arquivo `.ldf`, sempre consulte o motivo pelo qual o Log está preso:

```sql
SELECT name AS Banco,
       recovery_model_desc AS Recovery_Model,
       log_reuse_wait_desc AS Motivo_Retencao_Log
FROM sys.databases
WHERE name = 'NomeDoBanco';
```
* **`NOTHING`**: O espaço está livre para reutilização — o `DBCC SHRINKFILE` vai funcionar!
* **`LOG_backup`**: O banco está em `FULL` e precisa de um `BACKUP LOG` antes do Shrink (às vezes são necessários 2 backups de log seguidos para mover o VLF ativo).
* **`ACTIVE_TRANSACTION`**: Existe uma transação aberta segurando o Log (verifique com `DBCC OPENTRAN`).
* **`AVAILABILITY_REPLICA` / `DATABASE_MIRRORING`**: Uma réplica do Always On ainda não recebeu/aplicou os blocos de log.
* **`REPLICATION`**: O Log Reader Agent da replicação/CDC ainda não leu as transações.

---

## 2. Diferença entre Compactação de Dados (Data Compression) e Shrink

No universo de **Compactação**, existem dois conceitos distintos no SQL Server:

1. **Data Compression (`PAGE` / `ROW` / `COLUMNSTORE`):**
   * Compacta os dados **dentro** das páginas (8KB) de tabelas e índices.
   * **Melhora a performance** (menos leitura de disco I/O e mais dados cabendo na memória RAM / Buffer Pool).
   * Ao comprimir uma tabela grande, o espaço fica **livre dentro do arquivo `.mdf/.ndf`**, mas o arquivo no Windows continua do mesmo tamanho.
2. **Shrink (`DBCC SHRINKFILE`):**
   * Pega o espaço livre interno do arquivo `.mdf/.ndf/.ldf` e **devolve para o Sistema Operacional (Disco)**.
   * É frequentemente o **passo final** após um expurgo de dados (Delete/Truncate) ou após aplicar Data Compression (`PAGE`/`ROW`).

---

## 3. Impactos e Efeitos Colaterais do Shrink em Arquivos de Dados (`.mdf` / `.ndf`)

1. **Fragmentação Severa de Índices:**
   * O `DBCC SHRINKFILE` move páginas do final do arquivo para o início, invertendo a ordem lógica das páginas. Isso causa **fragmentação próxima de 99%** nos índices.
   * **Cuidado:** Se você fizer Shrink e logo depois rodar um Job de `ALTER INDEX ... REBUILD`, o banco vai **crescer tudo de volta**! Prefira `REORGANIZE` após o Shrink ou faça o Shrink já deixando uma folga de 15% a 20% de espaço livre.
2. **Alto Consumo de I/O e Transaction Log:**
   * Toda página movida pelo Shrink em arquivo de dados é registrada no Transaction Log. Um Shrink de 500 GB pode gerar centenas de GBs de Log e encher o disco do `.ldf`!
3. **Lentidão com Colunas LOB (`VARCHAR(MAX)`, `NVARCHAR(MAX)`, `VARBINARY(MAX)`, `XML`):**
   * O Shrink de páginas LOB é extremamente lento porque o SQL Server precisa varrer a tabela para atualizar os ponteiros de páginas LOB (single-threaded).
4. **Bloqueios em Sessões Concorrentes:**
   * Embora não trave o banco inteiro, o movimento de páginas pode gerar esperas de `LCK_M_SCH_M` ou contenção de latches se houver queries pesadas rodando ao mesmo tempo.

---

## 4. Boas Práticas na Execução do Shrink

* **Sempre use `DBCC SHRINKFILE` em vez de `DBCC SHRINKDATABASE`:** O `SHRINKFILE` dá controle exato sobre qual arquivo (`.mdf`, `.ndf` ou `.ldf`) e qual o tamanho alvo em MB.
* **Faça o Shrink em Etapas (Chunks):**
  * Em arquivos de dados muito grandes (ex: reduzir de 2 TB para 1.2 TB), nunca tente reduzir 800 GB de uma só vez. Reduza de **10 GB em 10 GB** (ou 50 GB em 50 GB).
  * Se precisar cancelar (`Stop`) no meio, você não perde o trabalho das etapas que já terminaram (pois o Shrink commita por página/etapa).
* **Use `TRUNCATEONLY` primeiro:**
  * `DBCC SHRINKFILE (N'Arquivo', TRUNCATEONLY)` libera apenas o espaço vazio que já está no final do arquivo instantaneamente, **sem mover páginas e sem fragmentar índices**.
* **Deixe uma margem de segurança (Espaço Livre):**
  * Nunca encolha o arquivo de dados até ficar com 0% de espaço livre. Deixe pelo menos **10% a 20% livre** para evitar *Autogrowth* imediato no dia seguinte.

