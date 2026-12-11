# 📌 Guia Essencial: Data Compression (`ROW` e `PAGE`) no SQL Server

Este documento explica como utilizar a **Compressão de Dados** para liberar espaço interno dentro do arquivo `.mdf`/`.ndf` e melhorar a performance de leitura/memória.

---

## 1. Por que fazer `Data Compression` SEM fazer `Shrink` depois?

Quando você recebe um alerta de **`.mdf` ficando cheio** em um banco transacional que continua crescendo (como o `HubPagamentoOnline`):

1. **Antes da Compressão:** O arquivo `.mdf` tem, por exemplo, 100 GB alocados e 98 GB ocupados (98% cheio). Se passar de 100 GB, ele vai disparar *Autogrowth* (crescimento no disco).
2. **Após aplicar `DATA_COMPRESSION = PAGE` nas maiores tabelas:** Os dados que ocupavam 98 GB passam a ocupar, por exemplo, **45 GB**.
3. **Resultado dentro do `.mdf`:** O arquivo continua com 100 GB no Windows, mas agora tem **55 GB de espaço livre interno**!
4. **Por que NÃO fazer Shrink nesse cenário?**
   * Como o banco vai continuar recebendo novos registros todos os dias, ele vai usar esses **55 GB livres internos** sem precisar crescer no disco por muitos meses.
   * Você evita o custo pesado de I/O e Log do Shrink e **não fragmenta** os índices que acabou de comprimir!

---

## 2. Diferença entre Compressão `ROW` vs `PAGE`

| Tipo | Como funciona | Economia média de espaço | Custo extra de CPU | Quando usar |
| :--- | :--- | :--- | :--- | :--- |
| **`NONE`** | Sem compressão (tamanho fixo ocupando todos os bytes). | 0% | 0% | Apenas quando a CPU do servidor já vive em 90%+ constantemente. |
| **`ROW`** | Remove zeros à esquerda de números (`INT`, `BIGINT`, `DECIMAL`) e espaços em branco de textos fixos (`CHAR`). | **20% a 40%** | Muito baixo (~2% a 5%) | Tabelas com altíssima taxa de `UPDATE` por segundo e CPU sensível. |
| **`PAGE`** | Inclui tudo da `ROW` + **Prefix Compression** e **Dictionary Compression** (substitui valores repetidos na mesma página de 8KB por ponteiros curtos). | **50% a 75%** | Baixo/Moderado (~5% a 10%) | **Padrão recomendado** para a grande maioria das tabelas grandes (logs, transações de pagamento, histórico, auditoria, pedidos). |

> **Benefício Oculto (Memória RAM):** Páginas comprimidas permanecem **comprimidas dentro da memória RAM (Buffer Pool)**! Isso significa que cabem 2x a 3x mais dados no cache de memória do SQL Server, reduzindo drasticamente leituras físicas de disco (`PAGEIOLATCH`).

---

## 3. O que NÃO é comprimido pelo `PAGE` / `ROW`?

* Colunas `VARCHAR(MAX)`, `NVARCHAR(MAX)`, `VARBINARY(MAX)` ou `XML` que ficam **fora da linha (*Off-Row / LOB_DATA*)** não sofrem compressão `PAGE`/`ROW`.
* Na query de diagnóstico (`01_MAPEAR_TABELAS_PARA_COMPRESSAO.SQL`), existe a coluna **`Dados_InRow_MB`** vs **`Dados_LOB_OffRow_MB`**:
  * Foque a compressão nas tabelas onde o maior volume está em **`Dados_InRow_MB`**!

---

## 4. Cuidados na Execução em Produção

* Comprimir uma tabela ou índice é, na prática, um **`REBUILD`** com a cláusula `DATA_COMPRESSION = PAGE`.
* Portanto, utilize sempre:
  * `ONLINE = ON (WAIT_AT_LOW_PRIORITY (MAX_DURATION = 5 MINUTES, ABORT_AFTER_WAIT = SELF))`
  * `SORT_IN_TEMPDB = ON`
  * `MAXDOP = 4`
* Atenção ao **Transaction Log (`.ldf`)** e à fila do **Always On**: comprima uma tabela/índice grande por vez e acompanhe o espaço do Log entre uma e outra.

