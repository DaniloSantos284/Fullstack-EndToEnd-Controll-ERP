# Decisões técnicas da branch

| Decisão | Motivo e consequência |
| --- | --- |
| Saldo materializado em `products.quantity` | Leitura de listagem barata. Transação com lock mantém saldo e movimento coerentes em cada comando. Migração reconcilia volumes antigos a partir do histórico. |
| Preço em centavos no domínio | Evita aritmética monetária em ponto flutuante; persiste `DECIMAL(10,2)`. O JSON existente continua numérico. Moeda não é inferida. |
| Paginação por página/offset | Contrato simples para o cliente atual. Limites de `page` e `limit` impedem consultas sem teto; páginas muito profundas ainda podem custar mais que cursor. |
| Zod no adaptador HTTP | Erros de forma e campos extras são rejeitados antes dos casos de uso. Invariantes também permanecem no domínio. |
| Erros tipados por camada | `DomainError` não depende de Express; `AppError` representa falhas esperadas; `HttpError` pertence ao transporte. Falhas SQL inesperadas não são devolvidas ao cliente. |
| Autenticação no Nginx com `auth_request` | O gateway consulta o verificador JWT interno por requisição; a API não emite tokens nem implementa cadastro de identidade. A publicação depende de um provedor OIDC/JWKS real e de TLS. |
| Rate limit local + limite no gateway | O limitador em memória é suficiente para uma instância, mas não dá quota global entre réplicas. O gateway público deve aplicar seu próprio limite. |
| CORS configurável no gateway | `FRONTEND_ORIGIN` permite uma origem de navegador explícita. O preflight `OPTIONS` responde sem JWT; as rotas de negócio continuam protegidas por `auth_request`. Sem a variável, navegadores de outra origem não conseguem consumir a API. |
| Sem `/uploads` público | Não existe fluxo de upload autorizado; a rota estática foi removida. |
| Migrations forward-only, com identidade completa e SHA-256 | O executor descobre `NNN_descricao.sql` em ordem contínua, persiste o stem completo (`001_harden_inventory`) e compara o SHA-256 de toda migration já registrada antes de DDL pendente. Cada migration tem verificador e estado legado explícitos para recuperação segura de DDL MySQL não transacional. Não há arquivos `down` nem rollback automático. |
| Bridge temporária da 001 para history íntegro | `002_schema_history_integrity` amplia o marcador legado sem reaplicar 001: preserva o timestamp e a identidade de 001, acrescenta descrição, checksum e duração. Volumes vazios recebem o mesmo baseline 001+002 com duração zero. |
| Credenciais MySQL por responsabilidade | O processo HTTP usa `stock_user` com DML apenas em `products` e `stock_movements`, sem acesso a `schema_migrations`; migrations usam `stock_migrator` com DDL/DML somente no schema da aplicação; root existe somente no bootstrap e no procedimento administrativo de rotação. Provisioning falha fechado se uma das contas herdar role MySQL. |
| MySQL 9.7 LTS e imagens por digest | A linha 9.7 é mantida para não tentar downgrade de volumes existentes; Compose fixa patch e digest. Node e Nginx também são fixados. O CI cria uma vez as imagens candidatas com a SHA do commit e as reutiliza em integração e gateway. |
| Checksum limitado à primária; companions obrigatórios | SHA-256 persistido não inclui `.verify.sql`/`.legacy.sql`. Todos os artefatos já existentes na base da PR/push são protegidos pelo gate Git de imutabilidade e revisão; isso não autentica arquivos adulterados no host. Genéricas registradas não são reverificadas; a 001 é exceção explícita. |
| Suporte de versão restrito à imagem 9.7.4 fixada | Vazio, pré-001 e final-001 são estados de schema suportados, sujeitos ao gate real. Overlays 8.x são ferramentas históricas fora da matriz da entrega, não promessa de upgrade físico entre majors. |
| Adapter explícito para a bridge histórica 002 | O verificador final referencia colunas inexistentes no history legado. O runner classifica o layout apenas para `002_schema_history_integrity`, exige o companion adequado e mantém a verificação pós-DDL; não altera SQL aplicada nem ignora erros genéricos de verificadores. |

Não há banco de produção com dados reais a migrar nesta etapa, conforme informado pelo responsável do projeto. A migração versionada continua disponível para volumes de desenvolvimento antigos. Mudanças de contrato HTTP devem ser coordenadas com futuros consumidores; o repositório ainda não contém frontend.
