# AI Shadow Vault

[![CI](https://github.com/diogocnunes/ai-shadow-vault/actions/workflows/ci.yml/badge.svg)](https://github.com/diogocnunes/ai-shadow-vault/actions/workflows/ci.yml)

Mantém ficheiros privados de instruções para assistentes de programação fora do Git, ligados a todas as worktrees de um repositório sem aparecerem no `git status`.

[English](README.md)

## Instalar

Com Homebrew (macOS e Linux):

```sh
brew install diogocnunes/tap/ai-vault
```

Em alternativa, copie `bin/ai-vault` para uma pasta do seu `PATH`. Requer Bash 3.2+ e Git 2.31+.

## Exemplo

```sh
cd ~/code/my-app
ai-vault init
```

```text
vault: /Users/me/.ai-shadow-vault-data/my-app-8d828758
linked   AGENTS.md
linked   CLAUDE.md
linked   GEMINI.md
```

Escreva as instruções em `AGENTS.md`. `CLAUDE.md` e `GEMINI.md` apontam para o mesmo ficheiro, e uma edição numa worktree aparece nas outras.

Crie uma segunda worktree e ligue-a ao mesmo cofre:

```sh
git worktree add ../my-app-login -b feat/login
cd ../my-app-login
ai-vault init
```

```text
vault: /Users/me/.ai-shadow-vault-data/my-app-8d828758
linked   AGENTS.md
linked   CLAUDE.md
linked   GEMINI.md
```

O Git não mostra alterações em nenhuma das worktrees:

```sh
git status --short
# (sem saída)
```

## Comandos

- `ai-vault init [NAME...]`: liga a worktree atual ao cofre do repositório. Sem nomes, reutiliza os nomes já ligados ou geridos para o repositório, ou usa `AGENTS.md`, `CLAUDE.md` e `GEMINI.md` por omissão.
- `ai-vault status`: mostra o caminho do cofre e o estado de cada nome: `linked`, `missing`, `visible` ou `skipped`. Se não houver nomes para mostrar, escreve `not linked`. Não altera nada.
- `ai-vault unlink`: remove os links desta worktree para o cofre. A regra no exclude fica enquanto outra worktree tiver um link com o mesmo nome. Nunca apaga ficheiros do cofre.

Nomes suportados (sempre por esta ordem): `AGENTS.md`, `CLAUDE.md`, `CLAUDE.local.md`, `GEMINI.md`. Dentro do cofre, `CLAUDE.md` e `GEMINI.md` são criados como links relativos para `AGENTS.md` quando `AGENTS.md` está disponível.

Códigos de saída: `0` quando tudo correu bem; `1` quando o `init` salta um nome, quando o `status` mostra algo diferente de `linked` ou quando a operação é recusada; `2` em caso de uso errado, sem alterar nada.

Motivos possíveis de `skipped`: `tracked by Git`, `already exists`, `links to <destino>`, `exists in <worktree>`, `re-included by <ficheiro>:<linha>`, `not a regular file in the vault`, `run init in the main worktree first`.

## Onde ficam os ficheiros

Por omissão, os cofres ficam em `~/.ai-shadow-vault-data/<slug>-<hash>`. Cada repositório tem uma pasta derivada do caminho do repositório, pelo que todas as worktrees partilham os mesmos ficheiros.

Para definir outra base (global ou por repositório), configure `ai-vault.path`. Tem de ser um caminho absoluto para uma pasta que já exista.

```sh
git config --global ai-vault.path "/caminho/para/cofre"
```

## Novas worktrees

Para ligar automaticamente novas worktrees, guarde este hook em `.git/hooks/post-checkout`, no checkout principal, e dê-lhe permissão de execução (`chmod +x`):

```sh
#!/bin/sh
# The previous HEAD is all zeros only for a new worktree or clone.
case "$1" in *[!0]*) exit 0 ;; esac
command -v ai-vault >/dev/null 2>&1 && ai-vault init
exit 0
```

## Quando não precisa dele

- **Só Claude Code**: use `CLAUDE.local.md` e mantenha-o fora do Git. Para partilhar as mesmas instruções entre worktrees, importe um ficheiro da sua pasta pessoal com `@`. A memória automática já é partilhada. Ver [memória do Claude Code](https://code.claude.com/docs/en/memory).
- **Gerar configurações para muitos assistentes**: o [Ruler](https://github.com/intellectronica/ruler) gera ficheiros para vários agentes a partir de uma única origem em `.ruler/` e pode escrever exclusões em `.git/info/exclude`.
- **Apenas exclusões locais no Git**: o [git-layer](https://github.com/aungsiminhtet/git-layer) gere `.git/info/exclude` para ficheiros pessoais de IA sem tocar no `.gitignore`.

## Limites

- O Git partilha o `.git/info/exclude` entre todas as worktrees. Uma regra gerida pode esconder um ficheiro não versionado com o mesmo nome, criado mais tarde noutra worktree.
- Se uma worktree ligada for apagada sem correr `ai-vault unlink`, a sua regra pode ficar no `.git/info/exclude` e nenhum comando a retira. Apague à mão as linhas entre os marcadores `ai-shadow-vault`, incluindo os marcadores.
- Se o diretório Git da worktree principal foi movido para outra pasta e continua a chamar-se `.git`, o Git não indica onde está essa worktree principal. A ferramenta não consegue proteger os ficheiros aí quando corre a partir de uma worktree ligada.
- Mover ou renomear o repositório altera o caminho de identidade e, por isso, a pasta do cofre. Para manter os ficheiros, apague os links antigos, renomeie a pasta antiga do cofre para o caminho mostrado por `ai-vault status` e corra `ai-vault init`.
- Apenas macOS e Linux (sem suporte para Windows).
- Não sincroniza nem cifra o cofre.

## Atualizar da versão 6

A versão 7 é um único executável Bash focado em ligar ficheiros. Saíram da versão 6: o assistente interativo `install`, a configuração em JSON (`config.json`), a deteção de stack/plugins, os modelos de instruções por stack e plugin e a gestão de `.ai/docs` e `.ai/plans`.

O que continua a funcionar: cofres da versão 6 de clones normais na base por omissão, ficheiros já existentes no cofre (nunca são alterados) e linhas legadas `/.ai/` ou `/docs/superpowers/` dentro do bloco gerido. Se usava outra base na versão 6, configure-a com:

```sh
git config --global ai-vault.path "<vault_base_path>"
```

Aviso: a versão 6 tinha um defeito ao reescrever `.git/info/exclude` que podia apagar regras locais preexistentes. Verifique o `.git/info/exclude` nos repositórios onde usou a versão 6.

## Testes

Para rodar os testes:

```sh
bash tests/run.sh
```

## Licença

MIT. Ver [LICENSE](LICENSE).
