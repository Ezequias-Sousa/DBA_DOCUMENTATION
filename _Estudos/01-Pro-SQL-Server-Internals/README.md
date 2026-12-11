# 📖 Fase 1: Pro SQL Server Internals (2nd Edition) — Dmitri Korotkevitch

* 🔗 **Link O'Reilly:** [Pro SQL Server Internals, Second Edition](https://learning.oreilly.com/library/view/-/9781484219645/?orm_source=mcp)
* 👤 **Autor:** Dmitri Korotkevitch

---

## 🗺️ Mapa de Estudo (Capítulos Essenciais para DBA)

1. **Armazenamento Físico e Tabelas (Storage Engine)**
   - Páginas de 8KB, Extents (Uniform vs Mixed), GAM, SGAM, PFS, IAM.
   - Tabelas Heap vs. Clustered Indexes (B-Tree).
   - *Data Modification Internals* e Fragmentação (Page Splits).
2. **Índices e Estratégias de Acesso**
   - Nonclustered Indexes, Bookmark Lookups (Key Lookup / RID Lookup).
   - Índices Filtrados, Índices Cobertos (`INCLUDE`) e Columnstore Indexes.
3. **Tipos de Dados Especiais e Armazenamento In-Row vs Off-Row**
   - `IN_ROW_DATA`, `ROW_OVERFLOW_DATA` (8.060 bytes limit) e `LOB_DATA`.
4. **Concorrência, Transações e Isolamento**
   - ACID, Transaction Log Internals e Write-Ahead Logging (WAL).
   - Locks, Escalonamento de Locks e Deadlocks.
   - Optimistic Isolation Levels (`READ_COMMITTED_SNAPSHOT` - RCSI e `SNAPSHOT`) e o impacto no Version Store do `tempdb`.
5. **Subsistema de Execução e TempDB**
   - Query Optimizer, Plan Caching, Parameter Sniffing.
   - Internals do `tempdb` (#temp tables vs @table variables, contenção de alocação PAGELATCH).
