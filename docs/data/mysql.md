# Persistência MySQL

O Compose usa MySQL 9.7.4 LTS fixado por digest. Esse é o único alvo da matriz desta entrega (schema vazio, pré-001 e final-001); upgrades físicos entre majors não estão certificados. Os overlays 8.0 e 8.4 são ferramentas históricas de manutenção de cópias, fora do suporte da entrega. Nunca abra um volume 9.7 com uma imagem anterior. `products.quantity` continua materializado e cada movimento usa uma transação com `SELECT ... FOR UPDATE` para manter saldo e histórico coerentes.

## Histórico e migrations

`db/init.sql` só executa em volume vazio e cria o schema final com `schema_migrations(version, description, checksum, applied_at, execution_ms)`. Ele registra os baselines `001_harden_inventory` e `002_schema_history_integrity`, ambos com SHA-256 e `execution_ms=0`.

Em volume existente, `db/migrations/migrate.sh` descobre primárias `NNN_descricao.sql` em ordem numérica contínua; a identidade persistida é o nome completo sem `.sql`. Cada primária exige os companions `.verify.sql` e `.legacy.sql`. O executor tira um snapshot privado dos artefatos, mantém uma única sessão MySQL/FIFO e named lock durante leitura, verificação, DDL e gravação de history. Antes de qualquer DDL pendente, compara descrição e SHA-256 de todas as migrations registradas.
A identidade deve ter no máximo 128 caracteres, incluindo prefixo/slug,
para caber em `schema_migrations.version`; excesso é recusado antes de conectar.

O SHA-256 cobre somente a primária. Primárias e companions são imutáveis por revisão e pelo gate Git `db/migrations/tests/check-immutable.sh`; o runner não autentica companions adulterados no host. Verificadores/legacy checks devem provar estado final/inicial real, nunca retornar sucesso incondicional. Migrations genéricas já registradas não são reverificadas; a 001 tem revalidação especial a cada execução. Não há garantia geral de detecção de deriva de schema.

`001_harden_inventory` permanece um adapter especial: verifica o estado final antes de recuperar marcador e somente reaplica a partir do estado legado compatível. `002_schema_history_integrity` preserva o marcador/timestamp de 001 e acrescenta seus metadados; não reaplica 001. Se um DDL terminar antes do marcador, uma nova execução só registra recuperação após o verificador confirmar o estado final. Divergência de checksum, lacuna, migration ausente/mais nova ou estado parcial falha fechado e não tenta rollback automático: diagnostique, restaure backup comprovado ou entregue migration corretiva forward-only.

O legado pré-001 suportado é o shape da fixture histórica na imagem pinada:
os três timestamps permitem NULL (reparados pela SQL001 antes do ALTER) e a
FK mantém `DELETE CASCADE`, com `UPDATE NO ACTION` ou `RESTRICT`.
Outros layouts não autorizam a SQL001. Para a bridge conhecida
`002_schema_history_integrity`, o runner classifica o history antes de consultar
seu verificador final: layout legado exige o companion legado; layout final
exige o verificador real, inclusive no recovery. Isso evita consultar colunas
ainda inexistentes, sem ignorar erros de SQL ou dispensar pós-verificação.

O core de workspace/membership ainda não possui persistência MySQL; isso não
significa que volumes existentes de inventário estejam vazios. Em qualquer
volume relevante, siga o [runbook de backup e recuperação](../operations/schema-recovery.md)
antes da janela de DDL. Não use `docker compose down --volumes` fora de ambiente descartável.

Ao atualizar um volume criado antes da separação runtime/migrator, execute
o [provisioning administrativo](../operations/runtime.md#variáveis-da-api)
após o backup e antes de iniciar `migrate` e API com o Compose novo.
Os scripts de initdb não são executados novamente em volumes existentes:
definir `DB_MIGRATION_USER`/`DB_MIGRATION_PASSWORD` no ambiente não cria a
conta no servidor. Preserve as credenciais do healthcheck até concluir a
rotação e recrie os processos conforme o procedimento operacional.

## Acesso da aplicação

O pool em `backend/src/infra/db/mysql/connection.ts` usa somente `DB_USER`/`DB_PASSWORD`; `decimalNumbers: false` preserva `DECIMAL` como string. A conta runtime tem apenas `SELECT`, `INSERT`, `UPDATE` e `DELETE` em `products` e `stock_movements`: não pode executar `CREATE`, `ALTER`, `DROP` nem escrever `schema_migrations`. Novas tabelas de negócio exigem provisionamento explícito. A CI foi configurada para testar negações por autorização e integração real; resultados efetivos estão no guia da branch.
