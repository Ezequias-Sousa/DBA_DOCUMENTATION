# 🗄️ DBA Library - Repositório de Scripts SQL

Biblioteca centralizada de scripts para administração, monitoramento, tuning de performance, manutenção e automação de ambientes **SQL Server**.

---

## 📂 Estrutura de Diretórios

```text
DOC_DBA/
│
├── README.md
├── .gitignore
│
├──  Estudos/                        # Anotações, resumos (O'Reilly / fontes públicas) e labs de estudo
│
├── 00-Emergencia-Troubleshooting/   # Scripts rápidos para incidentes críticos (Locks, CPU 100%, TempDB)
│
├── 01-Monitoramento/                # Acompanhamento em tempo real e saúde da instância
│   ├── CPU/
│   ├── Memoria/
│   ├── IO/
│   ├── Wait-Stats/
│   ├── Sessoes/
│   └── Queries-Ativas/
│
├── 02-Performance/                  # Tuning e diagnóstico de lentidão
│   ├── Query-Store/
│   ├── Indices/
│   ├── Execution-Plans/
│   └── Queries-Custosas/
│
├── 03-Administracao/                # Gestão diária do ambiente
│   ├── Databases/
│   ├── Backup-Restore/
│   ├── Always-On/
│   ├── Jobs/
│   └── Usuarios-Permissoes/
│
├── 04-Manutencao/                   # Rotinas preventivas e corretivas
│   ├── Index-Rebuild/
│   ├── Statistics/
│   ├── DBCC/
│   └── Compactacao/
│       ├── Data-Compression/        # Compressão de tabelas e índices (ROW, PAGE, COLUMNSTORE)
│       └── Shrink/                  # Redução física de arquivos (.mdf, .ndf, .ldf)
│
├── 05-Analise/                      # Mapeamento de objetos, espaço e dependências
│   ├── Tables/
│   ├── Indexes/
│   ├── Stored-Procedures/
│   └── Dependencies/
│
├── 06-Automacao/                    # Scripts agendados, jobs e integrações externas
│   ├── SQL-Agent/
│   ├── PowerShell/
│   └── SQLCMD/
│
└── 99-Templates/                    # Modelos padronizados para criação de novos scripts
    ├── Template-Consulta.sql
    └── Template-Procedimento.sql
```

---

## 🔍 Como encontrar scripts rapidamente no VS Code

1. **Busca por Nome de Arquivo (`Ctrl + P`):** Digite parte do nome do script (ex: `Wait` ou `Backup`) para abrir instantaneamente.
2. **Busca no Conteúdo ou Tags (`Ctrl + Shift + F`):** Busque por DMVs (ex: `dm_exec_requests`) ou por tags do cabeçalho (ex: `#locks`, `#memoria`, `#emergencia`).

---

## 📝 Boas Práticas ao Salvar Novos Scripts

* Utilize sempre os modelos da pasta [`99-Templates/`](./99-Templates/) ao criar um script novo.
* Preencha o cabeçalho com `#tags` para facilitar pesquisas futuras.
* **Segurança:** Nunca salve senhas em texto puro, strings de conexão privadas ou dados sensíveis de clientes nos scripts versionados.

