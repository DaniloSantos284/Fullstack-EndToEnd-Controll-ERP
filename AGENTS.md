# Orientação para agentes

## Branch `feat/safe-data-evolution`

Antes de implementar sua conclusão, leia
[`docs/data/prompt-ia-feat-safe-data-evolution.md`](docs/data/prompt-ia-feat-safe-data-evolution.md).
O guia distingue o que já existe, bloqueios, decisões pendentes e gates de
validação. Revalide o SHA e o estado da árvore antes de usar suas referências.

Não execute testes de migrations contra volumes de trabalho: a suíte apaga
tabelas. Não altere migrations históricas aplicadas nem inclua segredos ou
arquivos locais não rastreados no commit.

## Repository Map

O mapa de entrada está em [`codemap.md`](codemap.md). Leia também o
`codemap.md` da pasta afetada para localizar camadas e integrações; confirme
os detalhes no código atual. Os mapas não substituem os testes ou o guia
de conclusão da branch.
