# 📌 Guia e Observações Essenciais: Index Rebuild vs Reorganize (SQL Server)

Este documento reúne as diretrizes oficiais da **Microsoft** e as boas práticas modernas de DBA para manutenção de índices no SQL Server.

---

## 1. Recomendações Oficiais da Microsoft (Regras de Decisão)

A Microsoft define a manutenção de índices combinando **dois fatores obrigatórios**: a **Quantidade de Páginas (`page_count`)** e o **Percentual de Fragmentação Lógica (`avg_fragmentation_in_percent`)** obtidos via `sys.dm_db_index_physical_stats`:

| Quantidade de Páginas (`page_count`) | Fragmentação (`avg_fragmentation_in_percent`) | Ação Recomendada | Comando SQL |
| :--- | :--- | :--- | :--- |
| **Menor que 1.000 páginas** *(~8 MB)* | Qualquer `%` (mesmo 90%+) | **NÃO FAZER NADA** | *(Ignorar)* Tabelas pequenas ficam em *Mixed Extents* ou cabem inteiras no cache de memória; desfragmentá-las gasta CPU/Log sem ganho real. |
| **Maior ou igual a 1.000 páginas** | **Menor que 5% a 10%** | **NÃO FAZER NADA** | Fragmentação normal de operação. |
| **Maior ou igual a 1.000 páginas** | **Entre 10% e 30%** | **REORGANIZE** | `ALTER INDEX [Nome] ON [Schema].[Tabela] REORGANIZE;` |
| **Maior ou igual a 1.000 páginas** | **Acima de 30%** | **REBUILD** | `ALTER INDEX [Nome] ON [Schema].[Tabela] REBUILD WITH (...);` |

---

## 2. Diferenças Técnicas: `REORGANIZE` vs `REBUILD`

| Característica | `ALTER INDEX ... REORGANIZE` | `ALTER INDEX ... REBUILD` |
| :--- | :--- | :--- |
| **Como funciona** | Ordena fisicamente as páginas do nível folha (*Leaf Level*) trocando páginas de lugar (*in-place*). | Cria uma estrutura de índice **totalmente nova** e apaga a antiga ao final. |
| **Bloqueios (Concorrência)** | **Sempre Online.** Usa locks leves de página; não bloqueia leituras/escritas de longo prazo. | **Offline por padrão** (trava a tabela inteira!). Use `ONLINE = ON` (Edição Enterprise) para não travar o ambiente. |
| **Atualiza Estatísticas?** | ❌ **NÃO!** Após um `REORGANIZE`, você deve rodar `UPDATE STATISTICS` separadamente. | ✅ **SIM!** Atualiza automaticamente as estatísticas daquele índice (equivalente a `FULLSCAN`, exceto em Rebuild Resumable/Particionado). |
| **Se for cancelado no meio** | ✅ **Não perde o que já fez.** Ele commita página a página; pode parar a qualquer momento. | ❌ Faz **Rollback total** do índice (exceto se usar a opção `RESUMABLE = ON` no SQL Server 2017+). |
| **Consumo de Espaço Temporário** | Muito baixo (não precisa do dobro do espaço da tabela). | Alto: precisa de espaço livre equivalente ao tamanho do índice nos Datafiles ou no TempDB (`SORT_IN_TEMPDB = ON`). |
| **Impacto no Transaction Log** | Baixo/Moderado (registra apenas as movimentações de páginas). | **Muito Alto** em Recovery Model `FULL` (pode encher o disco do `.ldf` rapidamente em índices gigantes). |

---

## 3. Opções Modernas Indispensáveis no `REBUILD`

Ao executar um `REBUILD` em produção, nunca rode apenas `ALTER INDEX ALL ON Tabela REBUILD`. Utilize os parâmetros de proteção abaixo:

### A) `ONLINE = ON` com `WAIT_AT_LOW_PRIORITY` (SQL Server 2014+ Enterprise)
O `REBUILD ONLINE` quase não bloqueia ninguém, **exceto no segundo final**, quando ele precisa de um lock `Sch-M` (Schema Modification) para trocar o índice antigo pelo novo. Se houver uma query longa rodando na tabela, o Rebuild fica na fila esperando e **bloqueia todas as novas queries que chegarem atrás dele** (efeito comboio).
* **Solução:**
  ```sql
  ONLINE = ON (WAIT_AT_LOW_PRIORITY (MAX_duration = 5 MINUTES, ABORT_AFTER_WAIT = SELF))
  ```
  Isso diz ao SQL Server: *"Tente pegar o lock em baixa prioridade por até 5 minutos sem travar a aplicação; se não conseguir, aborte o próprio Rebuild (`SELF`) e proteja a produção"*.

### B) `SORT_IN_TEMPDB = ON`
Faz a ordenação intermediária do índice no `tempdb` em vez do banco de usuário.
* **Vantagens:** Reduz a fragmentação no datafile do banco principal, acelera o Rebuild (se o `tempdb` estiver em discos NVMe/SSD rápidos) e gera menos log no banco de dados principal.

### C) `MAXDOP = N`
Controla quantos núcleos de CPU o Rebuild pode usar. Em horário comercial ou janelas compartilhadas, limite para `MAXDOP = 2` ou `MAXDOP = 4` para não causar *CPU Spike* (100% de CPU) na instância.

### D) `RESUMABLE = ON` (SQL Server 2017+ / 2019+)
Permite **pausar** (`ALTER INDEX ... PAUSE`) e **retomar** (`ALTER INDEX ... RESUME`) um Rebuild gigante em outra janela de manutenção, além de não estourar o Transaction Log (permite que backups de log truncem o `.ldf` enquanto o Rebuild roda!).

---

## 4. Cuidados em Ambientes com Always On Availability Groups

* Um `REBUILD` de uma tabela de 100 GB gera ~100 GB de blocos de Transaction Log que precisam trafegar pela rede para as réplicas secundárias (**Send Queue** e **Redo Queue**).
* **Regra de ouro em Always On:**
  1. Evite fazer Rebuild de todas as tabelas de uma só vez;
  2. Prefira `REORGANIZE` + `UPDATE STATISTICS` quando o impacto de rede for crítico;
  3. Monitore a fila de sincronismo do Always On entre os lotes de Rebuild.

