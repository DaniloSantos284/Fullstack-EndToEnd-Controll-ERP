# Persistência MySQL

O Compose usa MySQL 9.7.4 LTS fixado por digest; os overlays 8.0 e 8.4 também são fixados, mas servem somente à manutenção/validação de cópias. Nunca abra um volume 9.7 com uma imagem anterior. `products.quantity` continua materializado e cada movimento usa uma transação com `SELECT ... FOR UPDATE` para manter saldo e histórico coerentes.

## Histórico e migrations

`db/init.sql` só executa em volume vazio e cria o schema final com `schema_migrations(version, description, checksum, applied_at, execution_ms)`. Ele registra os baselines `001_harden_inventory` e `002_schema_history_integrity`, ambos com SHA-256 e `execution_ms=0`.

Em volume existente, `db/migrations/migrate.sh` descobre primárias `NNN_descricao.sql` em ordem numérica contínua; a identidade persistida é o nome completo sem `.sql`. Cada primária exige os companions `.verify.sql` e `.legacy.sql`. O executor tira um snapshot privado dos artefatos, mantém uma única sessão MySQL/FIFO e named lock durante leitura, verificação, DDL e gravação de history. Antes de qualquer DDL pendente, compara descrição e SHA-256 de todas as migrations registradas.

`001_harden_inventory` permanece um adapter especial: verifica o estado final antes de recuperar marcador e somente reaplica a partir do estado legado compatível. `002_schema_history_integrity` preserva o marcador/timestamp de 001 e acrescenta seus metadados; não reaplica 001. Se um DDL terminar antes do marcador, uma nova execução só registra recuperação após o verificador confirmar o estado final. Divergência de checksum, lacuna, migration ausente/mais nova ou estado parcial falha fechado e não tenta rollback automático: diagnostique, restaure backup comprovado ou entregue migration corretiva forward-only.

Não há dados reais persistentes a migrar nesta branch. Em qualquer volume relevante, faça backup e restauração de teste antes da janela de DDL. Não use `docker compose down --volumes` fora de ambiente descartável.

## Acesso da aplicação

O pool em `backend/src/infra/db/mysql/connection.ts` usa somente `DB_USER`/`DB_PASSWORD`; `decimalNumbers: false` preserva `DECIMAL` como string. A conta runtime tem apenas `SELECT`, `INSERT`, `UPDATE` e `DELETE` em `products` e `stock_movements`: não pode executar `CREATE`, `ALTER`, `DROP` nem escrever `schema_migrations`. A CI prova as duas negações e, depois da migration, executa a integração real de DML.
