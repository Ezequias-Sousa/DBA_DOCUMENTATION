# 🔄 Guia de Bolso: Do AWS Athena (Trino/Presto) para o T-SQL (SQL Server)

Como você já domina a sintaxe do **AWS Athena** (baseado no motor distribuído **Trino / PrestoDB**), sua base de SQL analítico (CTEs, Window Functions, Joins complexos, agregações) já está pronta.

Porém, o **T-SQL (Microsoft SQL Server)** possui diferenças sutis de sintaxe e de comportamento de execução que costumam pegar quem vem do Athena. Abaixo está o mapa completo das diferenças + onde treinar.

---

## 1. Tabela Comparativa Rápida (Sintaxe Dia a Dia)

| Operação / Conceito | AWS Athena (Trino / Presto) | SQL Server (T-SQL) | ⚠️ Ponto de Atenção no T-SQL |
| :--- | :--- | :--- | :--- |
| **Limitar linhas** | `SELECT ... LIMIT 100` | `SELECT TOP (100) ...` ou `OFFSET 0 ROWS FETCH NEXT 100 ROWS ONLY` | No T-SQL o `TOP` vai logo após o `SELECT` (ou `SELECT DISTINCT TOP (10)`). Não existe a palavra `LIMIT`. |
| **Data/Hora Atual** | `current_timestamp`, `now()`, `current_date` | `SYSDATETIME()`, `GETDATE()`, `CAST(GETDATE() AS DATE)` | Prefira `SYSDATETIME()` para maior precisão ou `GETDATE()` no dia a dia. |
| **Soma/Subtração de Datas** | `date_add('day', -7, current_date)` ou `current_date - interval '7' day` | `DATEADD(DAY, -7, GETDATE())` | No T-SQL o primeiro parâmetro **não tem aspas**: é `DAY`, `MONTH`, `YEAR`, `HOUR`, `MINUTE`. |
| **Diferença entre Datas** | `date_diff('day', dt_ini, dt_fim)` | `DATEDIFF(DAY, dt_ini, dt_fim)` | Mesma ordem lógica (`dt_ini`, `dt_fim`), mas o intervalo `DAY` vai sem aspas. |
| **Truncar Data (ex: 1º dia do mês)** | `date_trunc('month', coluna_data)` | `DATETRUNC(MONTH, coluna_data)` *(SQL 2022+)* ou `DATEADD(MONTH, DATEDIFF(MONTH, 0, col), 0)` | No SQL Server 2022/2025, `DATETRUNC(MONTH, col)` funciona igualzinho ao Athena (só sem aspas no `MONTH`)! |
| **Formatar Data p/ String** | `date_format(col, '%Y-%m-%d')` | `CONVERT(VARCHAR(10), col, 120)` ou `FORMAT(col, 'yyyy-MM-dd')` | 🚨 **Armadilha de DBA:** Evite `FORMAT()` em milhões de linhas no SQL Server (usa CLR/.NET e consome muita CPU). Prefira `CONVERT(..., 120)`. |
| **Conversão Segura (Sem Erro)** | `TRY_CAST(x AS BIGINT)` / `TRY(CAST(...))` | `TRY_CAST(x AS BIGINT)` / `TRY_CONVERT(BIGINT, x)` | Ambos têm `TRY_CAST`! Muito útil para dados sujos. |
| **Concatenar Strings** | `'a' \|\| 'b'` ou `concat('a', 'b')` | `'a' + 'b'` ou `CONCAT('a', 'b')` *(ou `||` apenas no SQL 2025)* | No T-SQL clássico, `'texto' + NULL` resulta em `NULL`! Já `CONCAT('texto', NULL)` trata `NULL` como vazio `''`. |
| **Agrupar Strings (Lista)** | `array_join(array_agg(col), ', ')` ou `listagg` | `STRING_AGG(col, ', ') WITHIN GROUP (ORDER BY col)` | Disponível desde o SQL Server 2017. Muito mais limpo que o antigo `FOR XML PATH`. |
| **Explodir Arrays / JSON** | `CROSS JOIN UNNEST(meu_array) AS t(item)` | `CROSS APPLY OPENJSON(col_json)` ou `CROSS APPLY STRING_SPLIT(col, ',')` | No SQL Server, o `CROSS APPLY` (e `OUTER APPLY`) substitui o `CROSS JOIN LATERAL` / `UNNEST` e é uma das ferramentas mais poderosas da linguagem. |
| **Extrair Valor de JSON** | `json_extract_scalar(col, '$.cliente.id')` | `JSON_VALUE(col, '$.cliente.id')` | Para objetos/arrays inteiros, use `JSON_QUERY()`. |
| **Divisão de Inteiros** | `5 / 2` (depende da versão) | `5 / 2` = **`2`** (Trunca para inteiro!) | Para ter decimal no T-SQL, ao menos um lado precisa ser decimal/float: `5 * 1.0 / 2` = `2.5`. |
| **Filtro em Agregação** | `COUNT(*) FILTER (WHERE status = 'OK')` | `SUM(CASE WHEN status = 'OK' THEN 1 ELSE 0 END)` | O T-SQL **não suporta** a cláusula `FILTER (WHERE ...)` nas funções de agregação; usa-se `CASE WHEN` dentro do `SUM`/`COUNT`. |
| **Agrupar por Posição** | `GROUP BY 1, 2` | `GROUP BY col1, col2` *(Proibido usar números!)* | No Athena é comum usar `GROUP BY 1, 2`. No T-SQL isso gera erro de sintaxe; você **deve** repetir as colunas ou expressões no `GROUP BY` (no `ORDER BY 1, 2` funciona, mas no `GROUP BY` não). |
| **Ponto e Vírgula antes de CTE** | `WITH cte AS (...)` | `;WITH cte AS (...)` | Se houver outra instrução antes da CTE no mesmo lote T-SQL, o SQL Server exige `;` antes do `WITH`. Por isso todo DBA SQL começa CTE com `;WITH`. |

---

## 2. A Diferença Mais Importante para Tuning (SARGability)

No **Athena**, como ele lê arquivos colunares (Parquet/ORC) no S3 fazendo scan nas partições, você muitas vezes coloca funções no `WHERE` sem sentir tanto impacto fora da coluna de partição.

No **SQL Server** (B-Tree Indexes — que você vai ver a fundo no livro do *Dmitri Korotkevitch* e do *Grant Fritchey*), aplicar função na coluna do `WHERE` **mata o Índice (Non-SARGable)** e força um *Index Scan* (leitura da tabela inteira):

```sql
-- ❌ RUIM NO SQL SERVER (Mata o Index Seek, faz Scan na tabela toda):
WHERE YEAR(DataPedido) = 2026 AND MONTH(DataPedido) = 11

-- ✅ BOM NO SQL SERVER (SARGable -> Faz Index Seek direto no intervalo!):
WHERE DataPedido >= '2026-11-01'
  AND DataPedido <  '2026-12-01'
```

---

## 3. Melhores Sites para Treinar Desafios de SQL (Suportam MS SQL Server / T-SQL)

Se você quer praticar resolvendo problemas reais e já acostumar os dedos a digitar em **T-SQL** (trocando a chavinha do Athena para o SQL Server), sempre selecione **"MS SQL Server"** ou **"T-SQL"** no menu de linguagem desses sites:

1. **[DataLemur](https://datalemur.com/questions)** *(Muito Recomendado para quem vem de Data/Athena)*
   * **O que tem:** Desafios reais de entrevistas de empresas de tecnologia (Amazon, Microsoft, Uber, Stripe) focados em Window Functions, CTEs, análises temporais e agregações.
2. **[StrataScratch](https://www.stratascratch.com/)**
   * **O que tem:** Centenas de problemas práticos com datasets reais. Você pode escolher **MS SQL Server** no editor para se forçar a usar `TOP`, `DATEADD`, `DATEDIFF`, `STRING_AGG` e `CAST` no padrão T-SQL.
3. **[LeetCode - Database (Study Plan SQL 50)](https://leetcode.com/studyplan/top-sql-50/)**
   * **O que tem:** Permite escolher **MS SQL Server** no seletor de linguagem. Excelente para pegar memória muscular de onde o T-SQL difere do Presto/Trino (como não poder usar `GROUP BY 1` ou `FILTER (WHERE ...)`).
4. **[HackerRank - SQL](https://www.hackerrank.com/domains/sql)**
   * **O que tem:** Do básico ao avançado (Pivot, Window Functions, Hierarquias), com suporte nativo ao motor **MS SQL Server**.
5. **[8 Week SQL Challenge (Danny Ma)](https://8weeksqlchallenge.com/)**
   * **O que tem:** 8 estudos de caso completos de banco de dados (ótimo para você baixar os scripts, subir no seu SQL Server local de laboratório e analisar os **Planos de Execução** enquanto resolve!).
