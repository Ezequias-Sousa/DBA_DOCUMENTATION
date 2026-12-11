# 📚 Estudos e Referências Técnicas (DBA SQL Server)

Diretório central para a trilha de estudos avançados de **SQL Server**, combinando obras de referência da **O'Reilly Learning**, documentações oficiais (Microsoft Learn / SQLSkills) e transição prática do dialeto **AWS Athena (Trino/Presto)** para **T-SQL**.

---

## 🎯 Trilha Oficial de Livros (Ordem de Estudo)

### Fase 1: A Base do Motor (Storage Engine, Índices e Concorrência)
* 📖 **[Pro SQL Server Internals, 2nd Edition](https://learning.oreilly.com/library/view/-/9781484219645/?orm_source=mcp)** — *Dmitri Korotkevitch (Apress, 804 págs)*
  * **Foco:** Estrutura física de páginas (8KB), Extents, Heaps, Índices B-Tree e Columnstore, TempDB, Buffer Pool, Transaction Log, Locks, Latches e Níveis de Isolamento (RCSI/Snapshot).
  * 📂 Pasta: [`01-Pro-SQL-Server-Internals/`](./01-Pro-SQL-Server-Internals/)

### Fase 2: Planos de Execução, Query Store e Otimização de Queries
* 📖 **[SQL Server 2025 Query Performance Tuning](https://learning.oreilly.com/library/view/-/9798868818653/?orm_source=mcp)** — *Grant Fritchey (Apress, 768 págs)*
  * **Foco:** Leitura avançada de Execution Plans, operadores físicos/lógicos, Query Store, Intelligent Query Processing (IQP), Parameter Sniffing / Parameter Sensitive Plan (PSP), Estatísticas e reescrita de T-SQL.
  * 📂 Pasta: [`02-SQL-Server-2025-Query-Performance-Tuning/`](./02-SQL-Server-2025-Query-Performance-Tuning/)

### Fase 3: Diagnóstico de Gargalos por Métricas de Espera
* 📖 **[Pro SQL Server 2022 Wait Statistics](https://learning.oreilly.com/library/view/-/9781484287712/?orm_source=mcp)** — *Thomas LaRock & Enrico van de Laar (Apress, 412 págs)*
  * **Foco:** Ciclo de vida das threads (Running, Runnable, Suspended), análise de `sys.dm_os_wait_stats`, diagnósticos de CPU (`SOS_SCHEDULER_YIELD`, `CXPACKET`/`CXCONSUMER`), I/O (`PAGEIOLATCH_*`, `WRITELOG`), Memória (`RESOURCE_SEMAPHORE`) e Locks (`LCK_M_*`).
  * 📂 Pasta: [`03-Pro-SQL-Server-2022-Wait-Statistics/`](./03-Pro-SQL-Server-2022-Wait-Statistics/)

---

## 🔄 Transição e Prática de Sintaxe: AWS Athena (Trino/Presto) ➔ T-SQL (SQL Server)
* 📄 **[Guia Rápido: AWS Athena vs. T-SQL (Diferenças Sutis e Armadilhas)](./00-Athena-para-TSQL-CheatSheet.md)**
  * Comparativo direto de paginação, datas, strings, arrays/JSON, `CROSS APPLY` vs `UNNEST`, e dicas de performance para quem vem do Athena.
