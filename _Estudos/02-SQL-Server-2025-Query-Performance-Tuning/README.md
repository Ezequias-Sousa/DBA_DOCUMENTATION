# 📖 Fase 2: SQL Server 2025 Query Performance Tuning — Grant Fritchey

* 🔗 **Link O'Reilly:** [SQL Server 2025 Query Performance Tuning](https://learning.oreilly.com/library/view/-/9798868818653/?orm_source=mcp)
* 👤 **Autor:** Grant Fritchey

---

## 🗺️ Mapa de Estudo (Capítulos Essenciais para DBA)

1. **Metodologia de Tuning e Coleta de Métricas**
   - Extended Events (XEvents) vs SQL Trace/Profiler.
   - DMVs essenciais de execução (`sys.dm_exec_query_stats`, `sys.dm_exec_requests`).
2. **Dominando Planos de Execução (Execution Plans)**
   - Planos Estimados vs. Planos Reais.
   - Operadores críticos: Scans vs Seeks, Key Lookups, Nested Loops, Merge Join, Hash Match, Sort, Spools e Warnings (Spills para o `tempdb`, Conversão Implícita).
3. **Query Store e Intelligent Query Processing (IQP)**
   - Regressão de Planos e Forçamento de Planos (Plan Forcing).
   - Novidades do SQL Server 2022/2025: Parameter Sensitive Plan (PSP) Optimization, Memory Grant Feedback, Cardinality Estimation (CE) Feedback, DOP Feedback.
4. **Estatísticas, Índices e Reescrita de T-SQL**
   - Histogramas, Densidade, Ascending Key Problem e Estimativa de Cardinalidade.
   - SARGability, armadilhas de UDFs escalares, variáveis de tabela e cursores.
