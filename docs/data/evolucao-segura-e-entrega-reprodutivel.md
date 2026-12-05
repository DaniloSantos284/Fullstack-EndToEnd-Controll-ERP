# Rota 1 — Evolução segura de dados e entrega reprodutível

> **Status:** candidata de implementação; os gates de migração, integração e
> gateway em Docker/CI continuam obrigatórios antes de considerá-la entregue.

## Estado da implementação

- O executor genérico, a bridge de history 001→002, credenciais separadas e
  imagens fixadas por digest estão presentes no código.
- Esta máquina não dispõe de Docker; portanto, a evidência de MySQL, grants,
  Compose, integração e gateway ainda depende da CI Docker-capable.
- Não há rollback automático de DDL. O procedimento de falha permanece:
  diagnosticar, restaurar backup comprovado ou aplicar migration corretiva.

## 1. Objetivo

Esta rota torna a evolução do schema MySQL repetível, verificável e de menor
privilégio, sem alterar o contrato HTTP de estoque nem substituir o monólito
modular atual. O resultado esperado é que um artefato de aplicação conhecido,
com uma imagem e uma sequência de migrations identificáveis, possa ser levado
de um banco em versão suportada para a próxima versão sem depender de edição
manual, de ordem implícita de arquivos ou de permissões excessivas da API.

Ela resolve quatro riscos que já existem na base:

1. `db/migrations/migrate.sh` conhece explicitamente apenas
   `001_harden_inventory` e seus arquivos auxiliar/verificador. Cada migration
   nova exigiria editar o executor, o que cresce em risco e impede um fluxo
   genérico de releases.
2. `schema_migrations` registra somente `version` e `applied_at`. Não há
   checksum nem descrição; uma SQL já aplicada pode mudar no Git sem que o
   banco detecte a divergência.
3. O serviço `migrate` e a API recebem as mesmas credenciais `DB_USER` /
   `DB_PASSWORD`. No Compose atual, esse usuário precisa de DDL para a
   migration, embora o processo HTTP precise apenas de DML.
4. As imagens `mysql:9.7`, `node:22-slim` e `nginx:stable-alpine` são tags
   mutáveis. Uma reconstrução em data diferente pode não reproduzir o mesmo
   runtime, mesmo usando o mesmo commit.

O plano preserva os acertos já existentes: InnoDB, saldo materializado,
transação com `SELECT ... FOR UPDATE`, migration protegida por named lock,
verificação pós-DDL e recusa de estados parcialmente aplicados.

## 2. Estado de partida

### Schema e bootstrap

- `db/init.sql` constrói diretamente o schema final para volumes vazios e
  insere o marcador `001_harden_inventory`.
- Em volumes existentes, `migrate.sh` executa preflight, reconcilia saldo a
  partir de `stock_movements`, aplica `001_harden_inventory.sql`, verifica o
  resultado e só então grava o marcador.
- O DDL MySQL não é transacional. A estratégia atual de `001` é corretamente
  conservadora: se o estado não for nem final verificado nem legado
  compatível, a execução falha fechada para reparo ou restauração manual.

### Segurança de credenciais

`docker-compose.yml` cria `stock_user` pelo mecanismo de inicialização da
imagem MySQL. Esse mesmo usuário é encaminhado ao serviço `migrate` e à API.
Logo, qualquer comprometimento do processo HTTP pode usar privilégios que
incluem alteração de schema. A senha root permanece fora da API, o que é
positivo, mas não é uma separação suficiente entre runtime e deploy.

### Entrega e evidência

- A CI já executa migration sobre fixture legada, dois runners concorrentes,
  matriz normal/rerun/failpoint/timeout, integração MySQL e E2E do gateway.
- A CI também possui cache pnpm, timeout, cancelamento de execuções
  supersedidas e checks rápidos de configuração.
- Esta máquina WSL não possui Docker integrado; portanto, o workflow hospedado
  é a evidência obrigatória para qualquer alteração que dependa de MySQL,
  Compose, Nginx ou TLS.

## 3. Decisões de desenho

### 3.1 Migrations são forward-only e imutáveis

Uma migration aplicada nunca é editada, renomeada ou apagada. Correções são
novas migrations, mesmo quando o DDL anterior estiver errado. Não haverá
arquivos `down`: rollback de DDL MySQL não é garantido, e um falso rollback é
mais perigoso que uma migration corretiva explícita.

Formato proposto:

```text
db/migrations/
  001_harden_inventory.sql
  001_harden_inventory.verify.sql
  001_harden_inventory.legacy.sql       # somente compatibilidade da 001
  002_schema_history_integrity.sql
  003_<descricao_curta>.sql
  003_<descricao_curta>.verify.sql      # obrigatório quando houver invariantes materiais
```

- O prefixo é numérico, com largura fixa e ordem estritamente crescente.
- O nome é descritivo, mas a identidade persistida é o prefixo completo, por
  exemplo `003_add_supplier_reference`.
- O executor descobre somente `NNN_*.sql`, ignorando explicitamente
  `*.verify.sql` e `*.legacy.sql`.
- Cada arquivo recebe SHA-256 calculado no container. O checksum é comparado
  antes de qualquer nova migration.
- SQL deve ser autocontido, idempotente apenas quando a própria operação
  permitir e seguro para ser repetido pelo executor somente após a history
  indicar que ainda não foi aplicado.

### 3.2 Histórico de schema é parte do produto de dados

O alvo é uma tabela de histórico com identidade, checksum e metadados mínimos:

```sql
CREATE TABLE schema_migrations (
  version VARCHAR(128) NOT NULL PRIMARY KEY,
  description VARCHAR(255) NOT NULL,
  checksum CHAR(64) NOT NULL,
  applied_at TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  execution_ms INT UNSIGNED NOT NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;
```

`execution_ms` é observabilidade de deploy, não mecanismo de timeout. A
trava, o timeout e a decisão de abortar continuam no executor. O histórico
não registra segredos, SQL inteiro ou parâmetros de ambiente.

Há compatibilidade a tratar: o banco atual contém uma tabela com somente
`version` e `applied_at`, e um volume novo já recebe o marcador 001 de
`init.sql`. A primeira implementação deve ser uma transição deliberada, não
uma reescrita do histórico:

1. manter o fluxo seguro e específico de `001` durante a janela de suporte;
2. introduzir `002_schema_history_integrity` para ampliar a tabela e
   preencher a checksum conhecida de `001` depois de verificar o estado final;
3. atualizar `init.sql` para criar o histórico final e inserir o mesmo
   registro de baseline, incluindo a checksum versionada;
4. fazer o executor genérico processar `002` e posteriores; remover o adapter
   temporário de 001 somente quando não houver mais volumes legados suportados.

O checksum de uma migration histórica precisa ser constante e revisado no
mesmo PR que a migration. Não deve ser calculado em um computador local e
copiado sem revisão. A CI deve confirmar que bootstrap e upgrade produzem o
mesmo histórico.

### 3.3 Menor privilégio: três responsabilidades, três credenciais

| Papel | Uso | Privilégios esperados | Onde pode existir |
| --- | --- | --- | --- |
| Root/bootstrap | Criação inicial de banco e usuários | Administração apenas durante bootstrap | Container MySQL e procedimento controlado de provisão |
| Migrator | Executa DDL, backfill e altera `schema_migrations` | Apenas no schema da aplicação; DDL/DML necessários à migration | Serviço `migrate` e job de deploy |
| Application | Executa casos de uso HTTP | `SELECT`, `INSERT`, `UPDATE`, `DELETE` no schema da aplicação | Somente API e testes de integração que simulam a API |

Variáveis propostas:

```dotenv
DB_USER=stock_user
DB_PASSWORD=<segredo-runtime>
DB_MIGRATION_USER=stock_migrator
DB_MIGRATION_PASSWORD=<segredo-deploy>
```

`DB_ROOT_PASSWORD` não entra na API nem no serviço de migration. Em Compose,
um script de bootstrap montado como init SQL cria `stock_migrator` limitado ao
banco da aplicação e concede DDL apenas nesse banco. Para bancos existentes,
a criação/rotação desse usuário é uma etapa administrativa única, validada em
cópia restaurável antes do primeiro deploy com separação de papéis.

O teste de autorização deve tentar `CREATE TABLE` com a credencial da
aplicação e exigir falha; depois deve executar uma migration com a credencial
do migrator e exigir sucesso. Não é suficiente apenas inspecionar o YAML.

### 3.4 Imagens e build são entradas versionadas

- Manter a linha MySQL 9.7 LTS, agora fixada por patch e digest, para não
  abrir um volume 9.7 com imagem anterior. O overlay 8.4 permanece apenas
  para validação controlada de cópia/upgrade, nunca para downgrade.
- Fixar tag de patch e digest para MySQL, Node e Nginx. Renovação é um PR
  revisável, com CI executando a matriz relevante.
- Construir a imagem da API uma vez por commit, dar a ela uma tag imutável
  baseada no SHA e reutilizá-la nos testes Compose. Não permitir que o E2E
  reconstrua uma imagem diferente da validada no estágio de build.
- Manter o lockfile como fonte de dependências e publicar artefatos de
  cobertura, logs de Compose em falha e metadados do build.

## 4. Fluxo operacional alvo

1. O pipeline valida formato, tipo, testes unitários/HTTP e build a partir do
   lockfile.
2. A imagem imutável é construída e identificada pelo commit.
3. Uma base MySQL descartável sobe com a imagem fixada.
4. O job de migration recebe apenas a credencial de migrator, obtém a named
   lock e lê o histórico completo.
5. Antes de aplicar qualquer SQL, o job falha se uma migration registrada tiver
   checksum diferente, se houver lacuna de ordem ou se a base estiver em uma
   versão mais nova que o artefato.
6. Cada migration pendente executa, passa pelo seu verificador quando houver,
   e só então recebe registro com checksum e duração.
7. A API inicia com a credencial runtime, aguarda `/health/ready`, executa
   integração MySQL e o E2E Nginx contra a mesma imagem.
8. Em produção, o mesmo artefato e a mesma sequência são promovidos depois de
   backup verificável e de uma janela de manutenção compatível com o DDL.

Um deploy que falhe após DDL não tenta “desfazer” automaticamente. Ele mantém
o banco protegido por: diagnóstico do estado, restore comprovado ou migration
corretiva forward-only. A decisão de recuperação deve registrar o incident ID,
a versão observada e o backup usado.

## 5. Plano de execução

### Fase 0 — Baseline e decisões de segurança

**Saídas:** ADR aprovada, matriz de versões e procedimento de backup/restauração.

1. Inventariar todos os volumes suportados: vazio, legado pré-001 e final 001.
2. Definir a linha MySQL de suporte, janela de manutenção e política de fim de
   vida; nenhum upgrade de major ocorre sobre o único volume disponível.
3. Criar e restaurar um backup descartável para comprovar tempo e procedimento.
4. Especificar privilégios do migrator e da aplicação e revisar onde cada
   segredo será injetado em CI e produção.
5. Registrar a estratégia de compatibilidade de `001` e o critério objetivo
   para remover o adapter legado.

**Gate:** nenhuma alteração de executor é aceita sem cópia de banco e sem
procedimento de retorno documentado.

### Fase 1 — Executor genérico com compatibilidade de 001

**Pastas principais:** `db/migrations/`, `db/init.sql`,
`db/migrations/tests/migrate.sh` e `.github/workflows/backend-ci.yml`.

1. Extrair descoberta ordenada e validação de nomes para funções POSIX shell
   testáveis; preservar `set -eu`, FIFO, sessão única e lock atual.
2. Implementar leitura e comparação de checksums para migrations já gravadas.
3. Criar `002_schema_history_integrity.sql` e verificador que transforme o
   histórico legado de forma explícita e validável.
4. Atualizar `init.sql` para que o bootstrap registre exatamente o baseline
   que o executor espera.
5. Conservar verificadores específicos de 001 enquanto necessário; migrations
   posteriores usam a interface genérica.

**Gate:** volumes vazio, legado e 001 final chegam ao mesmo histórico e schema
final. Alterar um byte de SQL já aplicado falha antes de novo DDL.

### Fase 2 — Separação de credenciais e privilégios

**Pastas principais:** `docker-compose.yml`, `db/`, `.env.example`,
`.env.mock`, documentação operacional e configurações de segredo da CI.

1. Adicionar criação controlada de `stock_migrator` para ambiente novo.
2. Encaminhar credenciais de migrator somente para o serviço `migrate`.
3. Remover permissões DDL do usuário usado por `backend/src/infra/db/mysql`.
4. Fornecer procedimento administrativo idempotente para bancos existentes e
   rotação de senhas sem indisponibilidade desnecessária.
5. Garantir que arquivos de ambiente não contenham segredos reais e continuem
   ignorados pelo Git.

**Gate:** runtime não altera schema; migrator aplica migration; API continua a
executar transações de estoque e readiness com DML somente.

### Fase 3 — Reprodutibilidade de imagem e promoção

**Pastas principais:** `backend/Dockerfile`, arquivos Compose e workflow CI.

1. Fixar imagens por patch/digest e criar matriz transitória para a linha atual
   e a linha LTS escolhida.
2. Usar Buildx com cache e tag de SHA; composições de teste consomem a imagem
   já construída.
3. Publicar cobertura e logs de falha como artefatos; adicionar scan de imagem
   e SBOM antes de publicação externa.
4. Só adicionar deploy após existir destino, política de aprovação, rollback
   operacional e gestão de segredos definidos.

**Gate:** dois builds do mesmo commit usam as mesmas entradas versionadas; a
imagem usada no E2E é identificável e é a mesma candidata à promoção.

## 6. Matriz mínima de testes

| Cenário | Evidência exigida |
| --- | --- |
| Volume vazio | `init.sql` cria schema e history final corretos. |
| Legado pré-001 | 001 reconcilia saldo, verifica invariantes e grava history. |
| Volume final 001 | Adapter reconhece estado e aplica 002 sem reaplicar 001. |
| Runner concorrente | Um runner detém lock; o outro relê history e sai com sucesso. |
| Timeout de lock | Segundo runner falha no prazo configurado, sem DDL parcial. |
| Failpoint pós-DDL | Próxima execução verifica ou falha fechada; nunca grava marker cego. |
| Checksum divergente | Execução falha antes de aplicar migrations posteriores. |
| Permissão runtime | `CREATE/ALTER/DROP` falham para `DB_USER`. |
| Permissão migrator | Migration pendente e respectivo verificador completam. |
| Upgrade de imagem | Bootstrap, migration e integração passam na matriz de versões suportadas. |
| API pós-migration | Integração MySQL e gateway HTTPS passam usando a imagem construída no CI. |

Os testes de migration não devem usar o volume local do desenvolvedor. Cada
caso cria volume e projeto Compose descartáveis, com nomes isolados, teardown
em `always()` e logs preservados em falha.

## 7. Riscos e controles

| Risco | Controle |
| --- | --- |
| DDL parcial ou irreversível | Backup restaurável, forward-only, verificador pós-migration e falha fechada. |
| Editar migration já aplicada | SHA-256 obrigatório e CI que prova divergência. |
| Queda durante gravação de history | Registro somente após SQL e verificação; recovery explícito. |
| Privégio excessivo da API | Usuários separados e teste negativo de DDL com credencial runtime. |
| Upgrade de major MySQL | Matriz contra cópia descartável, versão LTS pinada e plano de restore. |
| Deriva entre bootstrap e upgrades | Mesmo histórico/checksum validado em volume novo e legado. |
| CI lento ou instável | Cache, imagem construída uma vez, jobs com timeout e artefatos de diagnóstico. |
| Supor que WSL local valida containers | CI Docker é gate obrigatório enquanto `docker version` não funcionar localmente. |

## 8. Critérios de aceite da rota

A rota só é considerada concluída quando todos os itens abaixo forem verdadeiros:

- [ ] Nenhuma migration nova exige alteração manual do executor.
- [ ] Histórico contém version, checksum, descrição e duração para todas as
      migrations suportadas.
- [ ] Alteração de SQL aplicada falha de modo legível e antes de DDL novo.
- [ ] Bootstrap e upgrade de cada versão suportada convergem para o mesmo
      schema e history.
- [ ] API não possui DDL; migrator não usa root e é limitado ao banco da API.
- [ ] Imagens de produção/teste estão pinadas por digest e identificadas pelo
      commit que as construiu.
- [ ] CI executa migration, integração MySQL e gateway E2E sobre a imagem
      candidata e preserva diagnósticos em falha.
- [ ] Runbook de backup, restore, checksum mismatch, lock timeout e migration
      parcial foi exercitado em ambiente descartável.

## 9. Não objetivos

- Não introduzir microserviços, ORM novo ou reescrever a arquitetura
  hexagonal.
- Não automatizar rollback de DDL MySQL.
- Não migrar dados reais sem backup restaurável e responsável operacional.
- Não publicar imagem ou fazer CD antes de definir ambiente-alvo, segredos,
  aprovação e procedimento de incidente.
- Não mudar o contrato HTTP de produtos e estoque como consequência desta
  rota.
