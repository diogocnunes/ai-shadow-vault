# AI Shadow Vault

[![CI](https://github.com/diogocnunes/ai-shadow-vault/actions/workflows/ci.yml/badge.svg)](https://github.com/diogocnunes/ai-shadow-vault/actions/workflows/ci.yml)

Keep private coding-assistant instructions outside Git, linked into every worktree of a repository without showing up in `git status`.

[Português](README_PT.md)

## Install

With Homebrew (macOS and Linux):

```sh
brew install diogocnunes/tap/ai-vault
```

Or copy `bin/ai-vault` into a directory in your `PATH`. Requires Bash 3.2+ and Git 2.31+.

## Example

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

Write your instructions in `AGENTS.md`. `CLAUDE.md` and `GEMINI.md` read the same file, and an edit in one worktree shows up in the others.

Create a second worktree and link it to the same vault:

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

Both worktrees stay clean:

```sh
git status --short
# (no output)
```

## Commands

- `ai-vault init [NAME...]`: link the current worktree to the repository vault. Without names, reuses the names already linked or managed for the repository, or defaults to `AGENTS.md`, `CLAUDE.md` and `GEMINI.md`.
- `ai-vault status`: show the vault path and the state of each name: `linked`, `missing`, `visible` or `skipped`. With no names to show it prints `not linked`. It changes nothing.
- `ai-vault unlink`: remove this worktree's links to the vault. The exclude rule stays while another worktree still has a link with the same name. Vault files are never deleted.

Supported names (always processed in this order): `AGENTS.md`, `CLAUDE.md`, `CLAUDE.local.md`, `GEMINI.md`. Inside the vault, `CLAUDE.md` and `GEMINI.md` are created as relative symlinks to `AGENTS.md` when `AGENTS.md` is available.

Exit codes: `0` on success; `1` when `init` skips a name, when `status` shows anything other than `linked`, or when an operation is refused; `2` on usage errors, with nothing changed.

Possible `skipped` reasons: `tracked by Git`, `already exists`, `links to <target>`, `exists in <worktree>`, `re-included by <file>:<line>`, `not a regular file in the vault`, `run init in the main worktree first`.

## Where files live

By default, vaults are stored under `~/.ai-shadow-vault-data/<slug>-<hash>`. Each repository gets one folder derived from the path of the repository, so all worktrees share the same files.

To use another base directory (globally or per repository), set `ai-vault.path`. It must be an absolute path to a directory that already exists.

```sh
git config --global ai-vault.path "/path/to/vault"
```

## New worktrees

To link new worktrees automatically, save this hook as `.git/hooks/post-checkout` in the main checkout and make it executable (`chmod +x`):

```sh
#!/bin/sh
# The previous HEAD is all zeros only for a new worktree or clone.
case "$1" in *[!0]*) exit 0 ;; esac
command -v ai-vault >/dev/null 2>&1 && ai-vault init
exit 0
```

## When you do not need it

- **Claude Code only**: use `CLAUDE.local.md` and keep it out of Git. To share the same instructions across worktrees, import a file from your home directory with `@`. Auto memory is already shared. See [Claude Code memory](https://code.claude.com/docs/en/memory).
- **Generating configs for many coding agents**: [Ruler](https://github.com/intellectronica/ruler) generates agent files from a single `.ruler/` source and can write exclusions to `.git/info/exclude`.
- **Local Git exclusions only**: [git-layer](https://github.com/aungsiminhtet/git-layer) manages `.git/info/exclude` for personal AI files without touching `.gitignore`.

## Limits

- Git shares `.git/info/exclude` across all worktrees. A managed rule can hide an untracked file created later with the same name in another worktree.
- If a linked worktree is deleted without running `ai-vault unlink`, its rule can stay in `.git/info/exclude` and no command removes it. Delete the lines between the `ai-shadow-vault` markers by hand, including the markers.
- If the Git directory of the main worktree was moved to another folder and is still called `.git`, Git does not report where that main worktree is. The tool cannot protect files there when run from a linked worktree.
- Moving or renaming the repository changes its identity path and therefore its vault directory. To keep the files, delete the old links, rename the old vault folder to the path shown by `ai-vault status` and run `ai-vault init`.
- macOS and Linux only (no Windows support).
- Does not sync or encrypt vault files.

## Upgrading from version 6

Version 7 is a single-file Bash linker. Removed from version 6: the interactive `install` wizard, JSON config (`config.json`), stack/plugin detection, templates for each stack and plugin, and `.ai/docs` and `.ai/plans` management.

What keeps working: existing vaults for normal clones at the default base, existing files in the vault (never overwritten), and legacy `/.ai/` or `/docs/superpowers/` lines inside the managed exclude block. If you used a custom base path in version 6, set it with:

```sh
git config --global ai-vault.path "<vault_base_path>"
```

Warning: version 6 had a bug in `.git/info/exclude` rewriting that could erase pre-existing local exclude rules. Inspect `.git/info/exclude` in repositories where you ran version 6.

## Tests

```sh
bash tests/run.sh
```

## License

MIT. See [LICENSE](LICENSE).
