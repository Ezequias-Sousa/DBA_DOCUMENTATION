# 📖 Fase 3: Pro SQL Server 2022 Wait Statistics — Thomas LaRock & Enrico van de Laar

* 🔗 **Link O'Reilly:** [Pro SQL Server 2022 Wait Statistics](https://learning.oreilly.com/library/view/-/9781484287712/?orm_source=mcp)
* 👤 **Autores:** Thomas LaRock & Enrico van de Laar

---

## 🗺️ Mapa de Estudo (Capítulos Essenciais para DBA)

1. **Arquitetura do SQLOS e Ciclo de Threads**
   - Schedulers, Workers, Tasks e o ciclo: `RUNNING` ➔ `SUSPENDED` (Wait Time) ➔ `RUNNABLE` (Signal Wait Time).
   - Consultando `sys.dm_os_wait_stats` e `sys.dm_exec_session_wait_stats` (filtrando esperas benignas/background).
2. **Waits de CPU e Paralelismo**
   - `SOS_SCHEDULER_YIELD`, `CXPACKET`, `CXCONSUMER`, `CXSYNC_PORT`, `THREADPOOL` (perigo crítico de esgotamento de workers).
3. **Waits de I/O e Buffer Pool**
   - `PAGEIOLATCH_SH` / `PAGEIOLATCH_EX` (leitura de disco para memória), `WRITELOG` (latência no disco de Transaction Log), `ASYNC_IO_COMPLETION`, `IO_COMPLETION`.
4. **Waits de Memória e Latches**
   - `RESOURCE_SEMAPHORE` (queries aguardando Memory Grant para Sort/Hash), `RESOURCE_SEMAPHORE_QUERY_COMPILE`.
   - `PAGELATCH_EX` / `PAGELATCH_UP` (contenção em páginas quentes em memória ou alocação de `tempdb`).
5. **Waits de Locks e Rede**
   - Família `LCK_M_S`, `LCK_M_U`, `LCK_M_X`, `LCK_M_SCH_M` e o enganoso `ASYNC_NETWORK_IO` (aplicação lenta consumindo o resultado).
