---
name: relatorio-html-paguemenos
description: >-
  Use esta skill sempre que o usuário pedir para gerar, atualizar ou padronizar
  um relatório, parecer ou comparativo em HTML no padrão visual da Pague Menos
  (cores oficiais e logo). Cobre os dois modelos oficiais do time DBA:
  (1) Parecer de Trace / Teste de Carga para GMUD (Aprovar/Reprovar, completo
  ou versão reduzida em 2 páginas) e (2) Tuning / Correção de Queries
  Exploratórias estilo Pull Request (diff lado a lado com alterações em verde).
---

# Relatórios HTML no Padrão Visual Pague Menos (Time DBA)

## 1. Regras Obrigatórias (Válidas para Todos os Modelos)

1. **Destino padrão:** salvar **sempre** dentro da pasta `99-Apresentação/` (nunca deixar `.html` solto na raiz do repositório).
2. **Cabeçalho oficial:**
   - Logo oficial Pague Menos à esquerda;
   - Metadados à direita contendo **`DBA Responsável: Ezequias Sousa`** e a data de emissão (`DD/MM/AAAA`);
   - Barra bicolor logo abaixo: `21%` vermelho `#e31837` + `79%` azul `#0000c1`.
3. **Extração da logo (regra crítica):**
   - **Nunca** transcrever o base64 da logo manualmente (risco de truncar/corromper os ~14 KB).
   - Sempre gerar o HTML com um placeholder (ex.: `<!-- LOGO_PAGUEMENOS -->`) ou tag temporária e **injetar a tag exata `<img src="data:image/png;base64,..." alt="Pague Menos">` via script PowerShell** extraída diretamente de `99-Apresentação/templete.html`:
     ```powershell
     $tpl = Get-Content -Path '99-Apresentação\templete.html' -Raw -Encoding UTF8
     $logoTag = [regex]::Match($tpl, '<img src="data:image/png;base64,[^"]+" alt="Pague Menos">').Value
     ```
4. **Paleta oficial da empresa:**
   - Azul principal: `#0000c1` (títulos `h1`/`h2`, cabeçalho de tabelas `th`, destaques)
   - Vermelho institucional: `#e31837` (21% da barra do cabeçalho, destaques críticos/reprovação)
   - Texto principal: `#1b1f3b` | Texto secundário: `#5b6078`
   - Fundo de linhas pares / cards suaves: `#f4f6fa` | Rótulos: `#f1f4f9`
   - Bordas: `#d1d5db` / `#e5e7eb`
   - Verde (Aprovação / Melhoria / Diff `+`): fundo `#f0fdf4`, destaque `#bbf7d0`, badge `#dcfce7`, borda `#16a34a`, texto `#166534`
   - Vermelho suave (Reprovação / Diff `-`): fundo `#fff1f2`, destaque `#fecdd3`, borda `#e31837`, texto `#9f1239`
   - Âmbar (Ressalva / Atenção): fundo `#fffbeb`, badge `#fef3c7`, borda `#d97706`, texto `#92400e`
5. **Autocontido (standalone):** CSS e JS inline, sem dependências externas (deve abrir perfeito offline no navegador e imprimir limpo em PDF).

---

## 2. Modelo 1 — Parecer de Trace / Teste de Carga (GMUD)

Usar para entregas de análise de trace / Extended Events em STG com decisão de **APROVAR**, **APROVAR COM RESSALVAS** ou **REPROVAR** GMUD.

- **Referência de layout:** `99-Apresentação/templete.html`.
- **Formato físico:** páginas **A4** (`@page { size: A4; margin: 0; }`, `.page { width: 210mm; min-height: 297mm; }`) prontas para exportar em PDF (`Ctrl + P`), com cabeçalho oficial e rodapé (`Página X de Y`) em cada página.
- **Variantes:**
  - **Versão Completa (várias páginas, ex.: 3–4 páginas):** storytelling do fluxo, tabela completa de custo por query, más práticas, tipos de parâmetro / `CONVERT_IMPLICIT`, compatibilidade com nível 100 e plano de ação detalhado.
  - **Versão Reduzida / Executiva (2 páginas):** enxuta para envio ao responsável/gestor — Página 1 com metadados + box de parecer + top queries/gargalos; Página 2 com achados críticos, ações obrigatórias/recomendadas e critérios de revalidação.
- **Box de Parecer (`.parecer-box`):**
  - `PARECER: APROVAR` → estilo verde (`#f0fdf4` / `#16a34a`)
  - `PARECER: REPROVAR` → estilo vermelho (`#fff1f2` / `#e31837`)
  - `PARECER: APROVAR COM RESSALVAS` → estilo âmbar (`#fffbeb` / `#d97706`)

---

## 3. Modelo 2 — Tuning / Correção de Queries Exploratórias (Estilo Pull Request)

Usar para entregas pontuais de tuning, correção de query lenta em produção, investigação de waits do DPA ou otimização de relatórios.

- **Referência de layout:** `99-Apresentação/otimizacao_produto_deposito_pr.html`.
- **Estrutura obrigatória:**
  1. **Cabeçalho oficial Pague Menos** (`DBA Responsável: Ezequias Sousa` + data + barra bicolor).
  2. **Tabela de Metadados** (`.info-table`): banco/tabelas, origem e frequência, perfil de espera no DPA, alterações estruturais (ex.: sem novos índices).
  3. **Box de Resumo / Parecer** destacando o ganho geral e garantia de mesma saída.
  4. **4 Cards de KPI** (ex.: CPU Time, Elapsed Time, Logical Reads Totais, Reads da tabela crítica).
  5. **Diff Lado a Lado estilo Pull Request (Antes × Depois):**
     - Esquerda: **Query Original (Antes)** com linhas alteradas/removidas em vermelho suave (`-`).
     - Direita: **Query Otimizada (Depois)** com linhas adicionadas/corrigidas destacadas em **verde** (`+`), incluindo `WITH (NOLOCK)` quando adicionado.
     - Botão funcional **Copiar Query Otimizada** (JS inline).
  6. **Tabela de Comparativo Real (`SET STATISTICS TIME, IO ON`):** Original × Otimizada × Ganho (com badges verdes).
  7. **Tabela de Contextualização das Melhorias:** 3 colunas — *Alteração* | *Diagnóstico na Query Original* | *Ganho Obtido*.
  8. **Bloco de Observações / Próximos Passos** (quando houver espera externa como `ASYNC_NETWORK_IO`, recomendação de arquitetura ou filtro de negócio).
  9. **Rodapé oficial** com nome do banco/consulta e assinatura `Pague Menos | Time DBA | DD/MM/AAAA`.

---

## 4. Checklist Antes de Entregar o HTML
- [ ] Arquivo salvo dentro de `99-Apresentação/` com nome descritivo.
- [ ] Logo base64 injetada via script a partir de `99-Apresentação/templete.html` (tamanho ~14 KB verificado).
- [ ] Cabeçalho contém `DBA Responsável: Ezequias Sousa` e data correta.
- [ ] Se Modelo 2 (PR), botão **Copiar Query Otimizada** contém exatamente a mesma query exibida no diff da direita (incluindo `WITH (NOLOCK)` e hints).
