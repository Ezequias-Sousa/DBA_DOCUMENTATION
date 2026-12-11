# Padrões e "Pulos do Gato" em SQL (Álgebra Relacional na Prática)

Anotações de estudo sobre padrões clássicos de SQL que aparecem tanto em desafios (LeetCode) quanto no dia a dia de análise de dados e administração de bancos de dados (SQL Server / AWS Athena).

---

## 1. Divisão Relacional ("Quem comprou TODOS os X?")

Na disciplina de Banco de Dados / Álgebra Relacional, existe o operador de **Divisão** ($\div$), usado para responder perguntas do tipo:
* *"Quais clientes compraram **todos** os produtos cadastrados?"*
* *"Quais alunos fizeram **todas** as provas?"*
* *"Quais funcionários trabalharam em **todos** os projetos?"*

O SQL não tem um comando `DIVIDE BY`, mas o "pulo do gato" é traduzir essa ideia usando **contagem distinta** no `HAVING`:

```sql
SELECT ct.customer_id
FROM Customer ct
GROUP BY ct.customer_id
HAVING COUNT(DISTINCT ct.product_key) = (
    SELECT COUNT(*) FROM Product
);
```

### Por que funciona?
1. **`GROUP BY ct.customer_id`**: Agrupa os registros por cliente.
2. **`COUNT(DISTINCT ct.product_key)`**: Conta quantos produtos **únicos** aquele cliente comprou (ignorando compras repetidas do mesmo produto).
3. **`= (SELECT COUNT(*) FROM Product)`**: Compara se a quantidade de produtos únicos comprados pelo cliente é igual ao total de produtos existentes na tabela de referência.

> **Atenção:** Esse padrão funciona de forma exata quando existe uma **Foreign Key** garantindo que o cliente só pode comprar produtos que existem na tabela `Product`. Caso a tabela possa conter códigos de produtos que não existem em `Product`, basta fazer um `INNER JOIN Product` antes de agrupar.

---

## 2. Grade Completa com `CROSS JOIN` + `LEFT JOIN` ("Incluindo quem tem zero")

Usado quando o resultado precisa listar **todas as combinações possíveis** entre duas dimensões (ex.: Todos os Alunos × Todas as Matérias, ou Todas as Lojas × Todos os Dias do Mês), mesmo quando não houve movimento/evento (retornando `0`).

```sql
SELECT 
    st.student_id,
    st.student_name,
    sb.subject_name,
    COUNT(ex.subject_name) AS attended_exams
FROM Students st
CROSS JOIN Subjects sb
LEFT JOIN Examinations ex
    ON st.student_id = ex.student_id
   AND sb.subject_name = ex.subject_name
GROUP BY st.student_id, st.student_name, sb.subject_name
ORDER BY st.student_id, sb.subject_name;
```

### Pulos do gato aqui:
* **`CROSS JOIN`** (Produto Cartesiano da Álgebra Relacional): Não usa `ON`. Multiplica todas as linhas da Tabela A por todas as linhas da Tabela B para criar a grade completa.
* **`LEFT JOIN` com condição composta (`AND`)**: Liga a tabela de fatos (`Examinations`) usando os apelidos das duas tabelas anteriores (`st` e `sb`) ao mesmo tempo.
* **`COUNT(ex.coluna)` em vez de `COUNT(*)`**: O `COUNT(*)` conta a linha mesmo quando o `LEFT JOIN` não encontra nada (retornaria `1` em vez de `0`). Já o `COUNT(ex.subject_name)` ignora valores `NULL`, retornando `0` corretamente.

---

## 3. Anti-Join ("Quem está na Tabela A, mas NÃO está na Tabela B")

Na Álgebra Relacional, isso equivale à **Diferença de Conjuntos** ($A - B$). Muito comum para achar registros órfãos, clientes que nunca compraram ou funcionários cujo gerente saiu da empresa.

### Forma A: `LEFT JOIN` + `IS NULL` (Melhor performance em tabelas grandes)
```sql
SELECT e.employee_id
FROM Employees e
LEFT JOIN Employees m
    ON e.manager_id = m.employee_id
WHERE e.salary < 30000
  AND e.manager_id IS NOT NULL
  AND m.employee_id IS NULL
ORDER BY e.employee_id;
```

### Forma B: `NOT EXISTS` (Seguro mesmo com valores `NULL`)
```sql
SELECT e.employee_id
FROM Employees e
WHERE e.salary < 30000
  AND e.manager_id IS NOT NULL
  AND NOT EXISTS (
      SELECT 1
      FROM Employees m
      WHERE m.employee_id = e.manager_id
  )
ORDER BY e.employee_id;
```

> **Cuidado com `NOT IN`:** O `NOT IN (SELECT ...)` é fácil de ler, mas se a subquery retornar **um único valor `NULL`**, a consulta inteira retorna vazio (0 linhas). Por isso, em produção, prefira `LEFT JOIN ... IS NULL` ou `NOT EXISTS`.

---

## 4. Diferenças Rápidas: AWS Athena (Presto/Trino) vs SQL Server (T-SQL)

| Recurso | AWS Athena (Presto/Trino) | SQL Server (T-SQL) |
| :--- | :--- | :--- |
| **Datas literais** | `WHERE dt BETWEEN DATE '2019-06-28' AND DATE '2019-07-27'` | `WHERE dt BETWEEN '2019-06-28' AND '2019-07-27'` |
| **Apelido no `GROUP BY`** | Aceita apelido (`GROUP BY day`) ou posição (`GROUP BY 1`) | Exige o nome real da coluna (`GROUP BY activity_date`) |
| **Limitar linhas** | `LIMIT 10` (no final da query) | `SELECT TOP 10 ...` (no início da query) |
| **Diferença de datas** | `date_diff('day', dt1, dt2)` | `DATEDIFF(day, dt1, dt2)` |
