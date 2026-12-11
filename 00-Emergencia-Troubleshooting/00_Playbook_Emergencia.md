# 🚨 Playbook de Emergência e Troubleshooting Rápido (SQL Server)

Este guia foi desenhado para momentos de **incidente crítico** (banco travado, CPU em 100%, fila de conexões estourando na aplicação ou lentidão súbita em query específica).

---

## ⚡ Fluxo de Triagem em 3 Minutos (Ordem de Execução)

```mermaid
flowchart TD
    A["🚨 Alerta de Lentidão / Indisponibilidade"] --> B["Rodar 01_RAIO_X_SESSOES_E_LOCKS.SQL"]
    B --> C{"Existe Bloqueio em Cadeia\n(Head Blocker)?"}
    C -- "Sim" --> D["Identificar a Sessão Raiz (Root Blocker)\nAvaliar KILL da sessão presa"]
    C -- "Não" --> E{"Muitas sessões da mesma App\n(Ex: 60+ SPIDs simultâneos)?"}
    E -- "Sim" --> F["Rodar 02_TEMPESTADE_CONEXOES_APLICACAO.SQL\nVer qual App/Host abriu conexões em excesso\nou qual Query está encavalando"]
    E -- "Não" --> G{"Uma Query específica ficou lenta\nde repente (Perdeu o Plano)?"}
    G -- "Sim" --> H["Rodar 03_REGRESSAO_PLANO_QUERY_STORE.SQL\nComparar Planos (plan_id) no Query Store\ne Forçar o Plano Bom!"]
```

---

## 🛠️ Cenários Clássicos de Incidente e Como Resolver

### Cenário 1: Query da Aplicação "Perdeu o Plano" (Plan Regression / Parameter Sniffing)
* **Sintoma:** Uma query que sempre rodava em milissegundos passa a demorar vários segundos ou dar *timeout* sem que tenha havido deploy na aplicação.
* **Por que acontece:** O SQL Server recompilou o plano usando um parâmetro atípico (*Parameter Sniffing*), estatísticas desatualizadas ou pressão de memória limpou o plano bom do cache.
* **Como agir rápido (Script `03`):**
  1. No script [`03_REGRESSAO_PLANO_QUERY_STORE.SQL`](./03_REGRESSAO_PLANO_QUERY_STORE.SQL), localize a query pelo trecho do texto ou veja o ranking de queries com mais de 1 plano nas últimas horas.
  2. Compare os planos (`plan_id`): veja qual tinha **menor `Media_Duracao_ms` e menor `Media_Logical_Reads`** nos dias anteriores.
  3. Copie o comando gerado na coluna `Comando_Forcar_Plano`:
     ```sql
     EXEC sys.sp_query_store_force_plan @query_id = 1234, @plan_id = 56;
     ```
  4. *(Alternativa se o Query Store estiver desligado)*: Limpe apenas o plano ruim do cache (nunca rode `DBCC FREEPROCCACHE` vazio em produção!):
     ```sql
     DBCC FREEPROCCACHE (0x06000500...); -- Informe o plan_handle específico da query!
     ```

---

### Cenário 2: Aplicação abre dezenas de conexões e disputa recursos entre si (Ex: 64 SPIDs rodando juntos)
* **Sintoma:** O número de conexões sobe drasticamente, dezenas de SPIDs da mesma aplicação ficam com status `suspended` ou `runnable` (esperas `LCK_M_*`, `PAGELATCH_*`, `CXPACKET`, `RESOURCE_SEMAPHORE` ou `THREADPOOL`).
* **Por que acontece:**
  * Uma query central ficou lenta (ex: perdeu o plano ou índice fragmentou) -> a aplicação dá *timeout* na ponta, mas não fecha a conexão ou abre novas tentativas em paralelo -> efeito bola de neve!
  * Ou o *Connection Pool* da aplicação está mal configurado / vazando conexões (`sleeping` com transação aberta).
* **Como agir rápido (Scripts `01` e `02`):**
  1. Rode o [`02_TEMPESTADE_CONEXOES_APLICACAO.SQL`](./02_TEMPESTADE_CONEXOES_APLICACAO.SQL) para ver:
     * Qual `program_name` / `host_name` / `login_name` abriu a enxurrada de conexões;
     * Se as conexões estão `sleeping` (vazamento de pool) ou `running/suspended` (queries encavaladas);
     * Qual é a exata query (`sql_handle`) que está repetida em 20, 40 ou 64 SPIDs ao mesmo tempo.
  2. Verifique se há **1 sessão segurando todas as outras** (Head Blocker no Script `01`). Muitas vezes, matar apenas o **SPID Raiz** destrava todas as outras 63 sessões instantaneamente!

---

### Cenário 3: Fragmentação ou Estatística Defasada Deixando a Query Custosa
* **Sintoma:** A query começa a fazer muitas leituras físicas (`PAGEIOLATCH_SH`) ou o plano de execução estima 1 linha e vêm 5 milhões de linhas.
* **Como agir rápido:**
  * Em emergência (horário comercial), um `ALTER INDEX ... REBUILD` em tabela gigante pode ser pesado demais.
  * **Ação imediata de baixo impacto (Destrava 80% dos casos em segundos):** Atualize as estatísticas da tabela crítica para o otimizador recalcular o plano na hora:
    ```sql
    UPDATE STATISTICS [dbo].[TabelaCritica] WITH FULLSCAN; -- Ou sem FULLSCAN se a tabela for gigante
    ```
  * Depois, agende ou execute o Rebuild Online seguro pela pasta [`04-Manutencao/Index-Rebuild/`](../04-Manutencao/Index-Rebuild/).

---

## ⚠️ Regras de Ouro Durante um Incidente

1. **Nunca rode `DBCC FREEPROCCACHE` sem parâmetro** em horário de pico (força todas as queries do servidor a recompilarem juntas, gerando 100% de CPU). Passe sempre o `plan_handle` ou `sql_handle` dentro dos parênteses!
2. **Antes de dar `KILL` em um SPID**, olhe a coluna `open_transaction_count` e `cmd`: se for um `DELETE`/`UPDATE` gigante que já está rodando há 2 horas, dar `KILL` vai iniciar um **Rollback** que pode demorar mais do que deixar terminar (confira com `KILL <spid> WITH STATUSONLY`).
3. **Olhe sempre o `Wait Type` das sessões ativas:**
   * `LCK_M_*`: Bloqueio de linha/tabela (procure o Head Blocker).
   * `PAGEIOLATCH_*`: Gargalo de leitura em disco (falta de índice, scan pesado ou índice fragmentado).
   * `PAGELATCH_EX` / `PAGELATCH_SH`: Muitas sessões tentando inserir/atualizar a mesma página em memória ao mesmo tempo (ou contenção no TempDB).
   * `RESOURCE_SEMAPHORE`: Queries gigantes esperando memória RAM (*Memory Grant*) para fazer Sort/Hash.
   * `ASYNC_NETWORK_IO`: O SQL Server já processou, mas a aplicação está demorando para consumir os dados (ou deu `SELECT *` sem filtro).

