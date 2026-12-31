#!/bin/bash
# Test functions and cleanup_test_env are invoked indirectly via declare -F and trap EXIT.
# shellcheck disable=SC2317,SC2329

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
AI_VAULT_BIN="${AI_VAULT_BIN:-$REPO_ROOT/bin/ai-vault}"
REAL_HOME="${HOME:-}"
FILTER="${1:-}"

if [[ $# -gt 1 ]]; then
    printf 'Usage: %s [filter]\n' "$0" >&2
    exit 2
fi

if [[ ! -x "$AI_VAULT_BIN" ]]; then
    printf 'tests/run.sh: executable not found: %s\n' "$AI_VAULT_BIN" >&2
    exit 1
fi

# Clear Git repository environment variables that could leak from a parent hook or shell.
while IFS= read -r _git_var; do
    if [[ -n "$_git_var" ]]; then unset "$_git_var"; fi
done <<EOF
$(git rev-parse --local-env-vars)
EOF
unset _git_var

if stat -c '%a' / >/dev/null 2>&1; then
    STAT_FLAVOR="gnu"
else
    STAT_FLAVOR="bsd"
fi

# ---------------------------------------------------------------------------
# Portable helpers
# ---------------------------------------------------------------------------

phys_dir() {
    (cd "$1" && pwd -P)
}

phys_path() {
    local target="$1"
    local dir base
    if [[ -d "$target" && ! -L "$target" ]]; then
        phys_dir "$target"
        return 0
    fi
    dir="$(dirname "$target")"
    base="$(basename "$target")"
    printf '%s/%s\n' "$(phys_dir "$dir")" "$base"
}

sha1_str() {
    if command -v shasum >/dev/null 2>&1; then
        printf '%s' "$1" | shasum -a 1 | awk '{print $1}'
    elif command -v sha1sum >/dev/null 2>&1; then
        printf '%s' "$1" | sha1sum | awk '{print $1}'
    else
        printf '%s' "$1" | openssl sha1 | awk '{print $NF}'
    fi
}

sha1_file() {
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 1 "$1" | awk '{print $1}'
    elif command -v sha1sum >/dev/null 2>&1; then
        sha1sum "$1" | awk '{print $1}'
    else
        openssl sha1 "$1" | awk '{print $NF}'
    fi
}

slugify() {
    LC_ALL=C printf '%s' "$1" \
        | LC_ALL=C tr '[:upper:]' '[:lower:]' \
        | LC_ALL=C sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//'
}

compute_vault_name() {
    local identity="$1"
    local hash slug
    hash="$(sha1_str "$identity" | cut -c1-8)"
    slug="$(slugify "$(basename "$identity")")"
    [[ -n "$slug" ]] || slug="repo"
    printf '%s-%s\n' "$slug" "$hash"
}

file_mode() {
    if [[ "$STAT_FLAVOR" == "gnu" ]]; then
        stat -c '%a' "$1"
    else
        stat -f '%Lp' "$1"
    fi
}

file_mtime_inode() {
    if [[ "$STAT_FLAVOR" == "gnu" ]]; then
        stat -c '%Y:%i' "$1"
    else
        stat -f '%m:%i' "$1"
    fi
}

expected_template() {
    cat <<'EOF'
# Private instructions

Write here what your coding assistants should know about this repository.
This file lives outside the repository and is shared by all its worktrees.
EOF
}

# ---------------------------------------------------------------------------
# Per-test environment and assertions
# ---------------------------------------------------------------------------

OUT=""
ERR=""
CODE=0
TEST_TMP=""
TEST_HOME=""

fail() {
    printf '  FAIL: %s\n' "$1" >&2
    exit 1
}

init_test_env() {
    TEST_TMP="$(mktemp -d)"
    TEST_HOME="$TEST_TMP/home"
    mkdir -p "$TEST_HOME" "$TEST_HOME/.config"

    if [[ -n "$REAL_HOME" && "$(phys_dir "$TEST_HOME")" == "$(phys_dir "$REAL_HOME")" ]]; then
        fail "test HOME matches real HOME"
    fi

    export HOME="$TEST_HOME"
    export XDG_CONFIG_HOME="$TEST_HOME/.config"
    export GIT_CONFIG_GLOBAL="$TEST_HOME/.gitconfig"
    export GIT_CONFIG_NOSYSTEM=1

    git config --global user.name "Test User"
    git config --global user.email "test@example.invalid"
    git config --global init.defaultBranch main
    git config --global protocol.file.allow always
    git config --global core.excludesFile "$TEST_HOME/empty-excludes"
    : >"$TEST_HOME/empty-excludes"
}

cleanup_test_env() {
    if [[ -n "${TEST_TMP:-}" && -d "$TEST_TMP" ]]; then
        rm -rf "$TEST_TMP"
    fi
}

new_repo() {
    local dir="$1"
    mkdir -p "$dir"
    git -C "$dir" init -q -b main
    printf 'seed\n' >"$dir/README.md"
    git -C "$dir" add README.md
    git -C "$dir" commit -q -m "initial"
}

run_in() {
    local dir="$1"
    shift
    local out_file err_file
    out_file="$TEST_TMP/.run.out"
    err_file="$TEST_TMP/.run.err"
    : >"$out_file"
    : >"$err_file"
    if (cd "$dir" && "$AI_VAULT_BIN" "$@") >"$out_file" 2>"$err_file"; then
        CODE=0
    else
        CODE=$?
    fi
    OUT="$(cat "$out_file")"
    ERR="$(cat "$err_file")"
}

assert_code() {
    local want="$1"
    if [[ "$CODE" -ne "$want" ]]; then
        fail "expected exit code $want, got $CODE (stdout: [$OUT], stderr: [$ERR])"
    fi
}

assert_out_empty() {
    if [[ -n "$OUT" ]]; then
        fail "expected empty stdout, got: [$OUT]"
    fi
}

assert_err_empty() {
    if [[ -n "$ERR" ]]; then
        fail "expected empty stderr, got: [$ERR]"
    fi
}

assert_line() {
    local expected="$1"
    if ! printf '%s\n' "$OUT" | grep -Fxq -- "$expected"; then
        fail "expected exact line [$expected] in stdout, got: [$OUT]"
    fi
}

assert_not_line_contains() {
    local needle="$1"
    if printf '%s\n' "$OUT" | grep -Fq -- "$needle"; then
        fail "did not expect [$needle] in stdout, got: [$OUT]"
    fi
}

assert_out_contains() {
    local needle="$1"
    if ! printf '%s\n' "$OUT" | grep -Fq -- "$needle"; then
        fail "expected [$needle] in stdout, got: [$OUT]"
    fi
}

assert_err() {
    local needle="$1"
    if ! printf '%s\n' "$ERR" | grep -Fq -- "$needle"; then
        fail "expected [$needle] in stderr, got: [$ERR]"
    fi
}

assert_err_prefix() {
    local prefix="$1"
    case "$ERR" in
        "$prefix"*) ;;
        *) fail "expected stderr to start with [$prefix], got: [$ERR]" ;;
    esac
}

assert_clean() {
    local dir="$1"
    local st
    st="$(git -C "$dir" status --porcelain)"
    if [[ -n "$st" ]]; then
        fail "expected clean git status in $dir, got: [$st]"
    fi
}

assert_same_file() {
    local left="$1"
    local right="$2"
    if ! cmp -s "$left" "$right"; then
        fail "files differ: $left vs $right"
    fi
}

vault_from_out() {
    local line
    line="$(printf '%s\n' "$OUT" | grep -E '^vault: ' | head -n 1 || true)"
    [[ -n "$line" ]] || fail "missing 'vault: ' line in stdout: [$OUT]"
    printf '%s\n' "${line#vault: }"
}

snapshot() {
    local dir="$1"
    local out_file="$2"
    local rel full mode hash target
    : >"$out_file"

    if [[ ! -d "$dir" ]]; then
        printf 'MISSING %s\n' "$dir" >"$out_file"
        return 0
    fi

    while IFS= read -r rel; do
        [[ -n "$rel" ]] || continue
        full="$dir/$rel"
        if [[ -L "$full" ]]; then
            target="$(readlink "$full")"
            printf 'L %s -> %s\n' "$rel" "$target"
        elif [[ -d "$full" ]]; then
            mode="$(file_mode "$full")"
            printf 'D %s %s\n' "$rel" "$mode"
        elif [[ -f "$full" ]]; then
            mode="$(file_mode "$full")"
            hash="$(sha1_file "$full")"
            printf 'F %s %s %s\n' "$rel" "$mode" "$hash"
        else
            printf 'O %s\n' "$rel"
        fi
    done <<EOF >>"$out_file"
$(cd "$dir" && find . -mindepth 1 \( -path './.git' -o -path './.git/*' \) -prune -o -print | sed 's|^\./||' | LC_ALL=C sort)
EOF

    if [[ -d "$dir/.git/info" || -L "$dir/.git/info" ]]; then
        if [[ -L "$dir/.git/info" ]]; then
            printf 'GIT_INFO L -> %s\n' "$(readlink "$dir/.git/info")" >>"$out_file"
        else
            printf 'GIT_INFO D %s\n' "$(file_mode "$dir/.git/info")" >>"$out_file"
            if [[ -L "$dir/.git/info/exclude" ]]; then
                printf 'GIT_EXCLUDE L -> %s\n' "$(readlink "$dir/.git/info/exclude")" >>"$out_file"
            elif [[ -d "$dir/.git/info/exclude" ]]; then
                printf 'GIT_EXCLUDE D %s\n' "$(file_mode "$dir/.git/info/exclude")" >>"$out_file"
            elif [[ -f "$dir/.git/info/exclude" ]]; then
                printf 'GIT_EXCLUDE F %s %s\n' "$(file_mode "$dir/.git/info/exclude")" "$(sha1_file "$dir/.git/info/exclude")" >>"$out_file"
            else
                printf 'GIT_EXCLUDE MISSING\n' >>"$out_file"
            fi
        fi
    fi
}

assert_snapshot_eq() {
    local before="$1"
    local after="$2"
    if ! cmp -s "$before" "$after"; then
        diff -u "$before" "$after" >&2 || true
        fail "snapshot changed unexpectedly"
    fi
}

assert_linked_to_vault() {
    local dir="$1"
    local vault="$2"
    shift 2
    local name target
    for name in "$@"; do
        [[ -L "$dir/$name" ]] || fail "$dir/$name is not a symlink"
        [[ -f "$vault/$name" ]] || fail "$vault/$name does not resolve to a regular file"
        target="$(readlink "$dir/$name")"
        [[ "$(phys_path "$target")" == "$(phys_path "$vault/$name")" ]] \
            || fail "$dir/$name points to $target, expected $vault/$name"
    done
}

# ---------------------------------------------------------------------------
# Tests T01 .. T39
# ---------------------------------------------------------------------------

test_init_links_default_names() {
    local repo="$TEST_TMP/repo"
    local vault
    new_repo "$repo"

    run_in "$repo" init
    assert_code 0
    vault="$(vault_from_out)"
    assert_line "linked   AGENTS.md"
    assert_line "linked   CLAUDE.md"
    assert_line "linked   GEMINI.md"
    assert_not_line_contains "CLAUDE.local.md"

    assert_linked_to_vault "$repo" "$vault" AGENTS.md CLAUDE.md GEMINI.md
    [[ ! -e "$repo/CLAUDE.local.md" && ! -L "$repo/CLAUDE.local.md" ]] || fail "CLAUDE.local.md should not exist"
    assert_clean "$repo"
}

test_vault_adapters_point_to_agents() {
    local repo="$TEST_TMP/repo"
    local vault tmpl
    new_repo "$repo"

    run_in "$repo" init
    assert_code 0
    vault="$(vault_from_out)"

    [[ -f "$vault/AGENTS.md" && ! -L "$vault/AGENTS.md" ]] || fail "vault AGENTS.md must be a regular file"
    [[ -L "$vault/CLAUDE.md" ]] || fail "vault CLAUDE.md must be a symlink"
    [[ -L "$vault/GEMINI.md" ]] || fail "vault GEMINI.md must be a symlink"
    [[ "$(readlink "$vault/CLAUDE.md")" == "AGENTS.md" ]] || fail "vault CLAUDE.md must be relative symlink to AGENTS.md"
    [[ "$(readlink "$vault/GEMINI.md")" == "AGENTS.md" ]] || fail "vault GEMINI.md must be relative symlink to AGENTS.md"

    tmpl="$TEST_TMP/expected-template.md"
    expected_template >"$tmpl"
    assert_same_file "$vault/AGENTS.md" "$tmpl"
}

test_init_keeps_user_exclude_rules() {
    local repo="$TEST_TMP/repo"
    local exclude orig prefix_len
    new_repo "$repo"
    exclude="$repo/.git/info/exclude"
    orig="$TEST_TMP/orig-exclude"

    printf '*.tmp\nlocal-notes/\n\n' >"$exclude"
    cp "$exclude" "$orig"

    run_in "$repo" init
    assert_code 0

    prefix_len="$(wc -c <"$orig" | tr -d ' ')"
    head -c "$prefix_len" "$exclude" >"$TEST_TMP/head-exclude"
    assert_same_file "$orig" "$TEST_TMP/head-exclude"
    grep -Fxq "# >>> ai-shadow-vault >>>" "$exclude" || fail "missing start marker"
    grep -Fxq "# <<< ai-shadow-vault <<<" "$exclude" || fail "missing end marker"
}

test_init_adds_only_missing_newline() {
    local repo="$TEST_TMP/repo"
    local exclude expected
    new_repo "$repo"
    exclude="$repo/.git/info/exclude"
    expected="$TEST_TMP/expected-exclude"

    printf 'foo' >"$exclude"
    run_in "$repo" init
    assert_code 0

    printf 'foo\n# >>> ai-shadow-vault >>>\n/AGENTS.md\n/CLAUDE.md\n/GEMINI.md\n# <<< ai-shadow-vault <<<\n' >"$expected"
    assert_same_file "$exclude" "$expected"
}

test_round_trip_restores_exclude() {
    local r1="$TEST_TMP/r1"
    local r2="$TEST_TMP/r2"
    local r3="$TEST_TMP/r3"
    local orig1 exp2

    # Case 1: existing exclude with trailing newline
    new_repo "$r1"
    orig1="$TEST_TMP/orig1"
    printf '*.log\nbuild/\n' >"$r1/.git/info/exclude"
    cp "$r1/.git/info/exclude" "$orig1"
    run_in "$r1" init
    assert_code 0
    run_in "$r1" unlink
    assert_code 0
    assert_same_file "$r1/.git/info/exclude" "$orig1"

    # Case 2: existing exclude without trailing newline -> gains one trailing newline
    new_repo "$r2"
    exp2="$TEST_TMP/exp2"
    printf 'foo' >"$r2/.git/info/exclude"
    printf 'foo\n' >"$exp2"
    run_in "$r2" init
    assert_code 0
    run_in "$r2" unlink
    assert_code 0
    assert_same_file "$r2/.git/info/exclude" "$exp2"

    # Case 3: exclude file did not exist -> ends up empty
    new_repo "$r3"
    rm -f "$r3/.git/info/exclude"
    run_in "$r3" init
    assert_code 0
    run_in "$r3" unlink
    assert_code 0
    [[ -f "$r3/.git/info/exclude" ]] || fail "exclude file should exist after round trip"
    [[ ! -s "$r3/.git/info/exclude" ]] || fail "exclude file should be empty after round trip"
}

test_exclude_mode_is_kept() {
    local repo="$TEST_TMP/repo"
    local exclude
    new_repo "$repo"
    exclude="$repo/.git/info/exclude"
    printf 'local\n' >"$exclude"
    chmod 640 "$exclude"

    run_in "$repo" init
    assert_code 0
    [[ "$(file_mode "$exclude")" == "640" ]] || fail "mode changed after init: $(file_mode "$exclude")"

    run_in "$repo" unlink
    assert_code 0
    [[ "$(file_mode "$exclude")" == "640" ]] || fail "mode changed after unlink: $(file_mode "$exclude")"
}

test_worktree_status_is_clean() {
    local main="$TEST_TMP/main"
    local wt="$TEST_TMP/wt"
    local v1 v2
    new_repo "$main"

    run_in "$main" init
    assert_code 0
    v1="$(vault_from_out)"
    assert_clean "$main"

    git -C "$main" worktree add -q -b feat "$wt"
    run_in "$wt" init
    assert_code 0
    v2="$(vault_from_out)"

    [[ "$(phys_dir "$v1")" == "$(phys_dir "$v2")" ]] || fail "worktree uses different vault: $v1 vs $v2"
    assert_linked_to_vault "$main" "$v1" AGENTS.md CLAUDE.md GEMINI.md
    assert_linked_to_vault "$wt" "$v2" AGENTS.md CLAUDE.md GEMINI.md
    assert_clean "$main"
    assert_clean "$wt"

    printf 'shared edit\n' >>"$wt/AGENTS.md"
    grep -Fxq "shared edit" "$main/AGENTS.md" || fail "edit in worktree not reflected in main"
}

test_worktree_only() {
    local main="$TEST_TMP/main"
    local wt="$TEST_TMP/wt"
    local vault
    new_repo "$main"
    git -C "$main" worktree add -q -b feat "$wt"

    run_in "$wt" init
    assert_code 0
    vault="$(vault_from_out)"
    assert_linked_to_vault "$wt" "$vault" AGENTS.md CLAUDE.md GEMINI.md
    assert_clean "$wt"
    assert_clean "$main"
    [[ ! -e "$main/AGENTS.md" && ! -L "$main/AGENTS.md" ]] || fail "main should not receive links"
    [[ ! -e "$main/CLAUDE.md" && ! -L "$main/CLAUDE.md" ]] || fail "main should not receive links"
    [[ ! -e "$main/GEMINI.md" && ! -L "$main/GEMINI.md" ]] || fail "main should not receive links"
}

test_second_worktree_gets_same_names() {
    local main="$TEST_TMP/main"
    local wt="$TEST_TMP/wt"
    local vault
    new_repo "$main"

    run_in "$main" init CLAUDE.local.md CLAUDE.local.md
    assert_code 0
    assert_line "linked   CLAUDE.local.md"

    git -C "$main" worktree add -q -b feat "$wt"
    run_in "$wt" init
    assert_code 0
    vault="$(vault_from_out)"
    assert_line "linked   CLAUDE.local.md"
    assert_not_line_contains "AGENTS.md"
    assert_not_line_contains "CLAUDE.md"
    assert_not_line_contains "GEMINI.md"
    assert_linked_to_vault "$wt" "$vault" CLAUDE.local.md
    [[ ! -L "$wt/AGENTS.md" && ! -L "$wt/CLAUDE.md" && ! -L "$wt/GEMINI.md" ]] || fail "unexpected extra links in second worktree"
    assert_clean "$wt"
}

test_tracked_file_is_untouched() {
    local repo="$TEST_TMP/repo"
    local vault
    new_repo "$repo"
    printf 'team claude\n' >"$repo/CLAUDE.md"
    git -C "$repo" add CLAUDE.md
    git -C "$repo" commit -q -m "track claude"

    run_in "$repo" init
    assert_code 1
    vault="$(vault_from_out)"
    assert_line "linked   AGENTS.md"
    assert_line "skipped  CLAUDE.md (tracked by Git)"
    assert_line "linked   GEMINI.md"

    [[ -f "$repo/CLAUDE.md" && ! -L "$repo/CLAUDE.md" ]] || fail "tracked CLAUDE.md must stay a regular file"
    [[ "$(cat "$repo/CLAUDE.md")" == "team claude" ]] || fail "tracked CLAUDE.md content changed"
    [[ ! -e "$vault/CLAUDE.md" && ! -L "$vault/CLAUDE.md" ]] || fail "skipped CLAUDE.md must not be created in vault"
    if grep -Fxq "/CLAUDE.md" "$repo/.git/info/exclude"; then
        fail "/CLAUDE.md must not be added to exclude"
    fi
    assert_clean "$repo"
}

test_tracked_but_deleted_file() {
    local repo="$TEST_TMP/repo"
    local vault
    new_repo "$repo"
    printf 'tracked\n' >"$repo/CLAUDE.md"
    git -C "$repo" add CLAUDE.md
    git -C "$repo" commit -q -m "track claude"
    rm "$repo/CLAUDE.md"

    run_in "$repo" init
    assert_code 1
    vault="$(vault_from_out)"
    assert_line "skipped  CLAUDE.md (tracked by Git)"
    [[ ! -e "$repo/CLAUDE.md" && ! -L "$repo/CLAUDE.md" ]] || fail "deleted tracked file must not be replaced by a link"
    [[ ! -e "$vault/CLAUDE.md" && ! -L "$vault/CLAUDE.md" ]] || fail "vault CLAUDE.md must not be created"
}

test_existing_paths_are_untouched() {
    local repo="$TEST_TMP/repo"
    local other="$TEST_TMP/other-file.md"
    local broken="$TEST_TMP/no-such-target.md"
    new_repo "$repo"
    printf 'other\n' >"$other"

    printf 'loose\n' >"$repo/AGENTS.md"
    mkdir -p "$repo/CLAUDE.md"
    printf 'inside\n' >"$repo/CLAUDE.md/note.md"
    ln -s "$other" "$repo/CLAUDE.local.md"
    ln -s "$broken" "$repo/GEMINI.md"

    snapshot "$repo" "$TEST_TMP/snap-before"
    run_in "$repo" init AGENTS.md CLAUDE.md CLAUDE.local.md GEMINI.md
    assert_code 1
    assert_line "skipped  AGENTS.md (already exists)"
    assert_line "skipped  CLAUDE.md (already exists)"
    assert_line "skipped  CLAUDE.local.md (links to $other)"
    assert_line "skipped  GEMINI.md (links to $broken)"

    snapshot "$repo" "$TEST_TMP/snap-after"
    assert_snapshot_eq "$TEST_TMP/snap-before" "$TEST_TMP/snap-after"
}

test_loose_file_in_other_worktree_stays_visible() {
    local wt_a="$TEST_TMP/wt-a"
    local wt_b="$TEST_TMP/wt-b"
    local st_b
    new_repo "$wt_a"
    git -C "$wt_a" worktree add -q -b other "$wt_b"
    printf 'loose in b\n' >"$wt_b/AGENTS.md"

    run_in "$wt_a" init
    assert_code 1
    assert_out_contains "skipped  AGENTS.md (exists in "
    assert_line "linked   CLAUDE.md"
    assert_line "linked   GEMINI.md"

    if grep -Fxq "/AGENTS.md" "$wt_a/.git/info/exclude"; then
        fail "/AGENTS.md rule must not be added when loose in another worktree"
    fi
    st_b="$(git -C "$wt_b" status --porcelain)"
    printf '%s\n' "$st_b" | grep -Fxq "?? AGENTS.md" || fail "loose AGENTS.md in B was hidden: [$st_b]"
}

test_gitignore_negation() {
    local r1="$TEST_TMP/r1"
    local r2="$TEST_TMP/r2"

    # Case 1: .gitignore negation
    new_repo "$r1"
    printf '!CLAUDE.md\n' >"$r1/.gitignore"
    git -C "$r1" add .gitignore
    git -C "$r1" commit -q -m "add gitignore"

    run_in "$r1" init
    assert_code 1
    assert_line "skipped  CLAUDE.md (re-included by .gitignore:1)"
    [[ ! -L "$r1/CLAUDE.md" ]] || fail "CLAUDE.md must not be linked when negated in .gitignore"
    if grep -Fxq "/CLAUDE.md" "$r1/.git/info/exclude"; then
        fail "/CLAUDE.md must not be added to exclude"
    fi
    assert_clean "$r1"

    # Case 2: info/exclude negation
    new_repo "$r2"
    printf '!/CLAUDE.md\n' >"$r2/.git/info/exclude"

    run_in "$r2" init
    assert_code 1
    assert_out_contains "skipped  CLAUDE.md (re-included by "
    assert_out_contains "exclude:1)"
    [[ ! -L "$r2/CLAUDE.md" ]] || fail "CLAUDE.md must not be linked when negated in info/exclude"
    if grep -Fxq "/CLAUDE.md" "$r2/.git/info/exclude"; then
        fail "/CLAUDE.md must not be added to exclude when user negated it"
    fi
    assert_clean "$r2"
}

test_excludesfile_negation_does_not_count() {
    local repo="$TEST_TMP/repo"
    new_repo "$repo"
    printf '!CLAUDE.md\n' >"$TEST_HOME/empty-excludes"

    run_in "$repo" init
    assert_code 0
    assert_line "linked   CLAUDE.md"
    [[ -L "$repo/CLAUDE.md" ]] || fail "CLAUDE.md should be linked despite core.excludesFile negation"
    assert_clean "$repo"
}

test_v6_vault_is_reused() {
    local repo="$TEST_TMP/repo"
    local id vname vault exclude
    new_repo "$repo"
    id="$(phys_dir "$repo")"
    vname="$(compute_vault_name "$id")"
    vault="$TEST_HOME/.ai-shadow-vault-data/$vname"

    mkdir -p "$vault/docs" "$repo/.ai"
    printf 'v6 agents\n' >"$vault/AGENTS.md"
    printf '@AGENTS.md\n' >"$vault/CLAUDE.md"
    ln -s "$vault/AGENTS.md" "$vault/GEMINI.md"

    ln -s "$vault/AGENTS.md" "$repo/AGENTS.md"
    ln -s "$vault/CLAUDE.md" "$repo/CLAUDE.md"
    ln -s "$vault/GEMINI.md" "$repo/GEMINI.md"
    ln -s "$vault/docs" "$repo/.ai/docs"

    exclude="$repo/.git/info/exclude"
    cat >"$exclude" <<'EOF'
# >>> ai-shadow-vault >>>
/.ai/
/AGENTS.md
/CLAUDE.md
/GEMINI.md
/docs/superpowers/
# <<< ai-shadow-vault <<<
EOF

    run_in "$repo" init
    assert_code 0
    assert_line "linked   AGENTS.md"
    assert_line "linked   CLAUDE.md"
    assert_line "linked   GEMINI.md"

    grep -Fxq "/.ai/" "$exclude" || fail "/.ai/ must be preserved"
    grep -Fxq "/docs/superpowers/" "$exclude" || fail "/docs/superpowers/ must be preserved"
    [[ "$(cat "$vault/AGENTS.md")" == "v6 agents" ]] || fail "v6 AGENTS.md content altered"
    [[ "$(cat "$vault/CLAUDE.md")" == "@AGENTS.md" ]] || fail "v6 CLAUDE.md content altered"
    [[ -L "$repo/.ai/docs" ]] || fail "v6 .ai/docs symlink must remain untouched"
    assert_clean "$repo"
}

test_v6_hash() {
    local repo="$TEST_TMP/My_Project.Test"
    local link="$TEST_TMP/link-to-project"
    local id expected_name v1 v2
    new_repo "$repo"
    id="$(phys_dir "$repo")"
    expected_name="$(compute_vault_name "$id")"

    run_in "$repo" init
    assert_code 0
    v1="$(vault_from_out)"
    [[ "$v1" == *"/$expected_name" ]] || fail "expected vault ending in /$expected_name, got $v1"

    ln -s "$repo" "$link"
    run_in "$link" status
    assert_code 0
    v2="$(vault_from_out)"
    [[ "$v2" == *"/$expected_name" ]] || fail "via symlink expected vault ending in /$expected_name, got $v2"
}

test_vault_with_other_slug_is_found() {
    local repo="$TEST_TMP/repo"
    local id hash base other second v1
    new_repo "$repo"
    id="$(phys_dir "$repo")"
    hash="$(sha1_str "$id" | cut -c1-8)"
    base="$TEST_HOME/.ai-shadow-vault-data"
    other="$base/outro-$hash"
    mkdir -p "$other"
    printf 'from outro\n' >"$other/AGENTS.md"

    run_in "$repo" init
    assert_code 0
    v1="$(vault_from_out)"
    [[ "$(phys_dir "$v1")" == "$(phys_dir "$other")" ]] || fail "expected vault $other, got $v1"
    [[ "$(cat "$repo/AGENTS.md")" == "from outro" ]] || fail "existing AGENTS.md in outro vault not reused"

    second="$base/segundo-$hash"
    mkdir -p "$second"
    run_in "$repo" status
    assert_code 1
    assert_out_empty
    assert_err_prefix "ai-vault: "
}

test_bare_and_submodule_have_own_vault() {
    local seed="$TEST_TMP/seed"
    local bare_parent="$TEST_TMP/bare-parent"
    local b1="$bare_parent/one.git"
    local b2="$bare_parent/two.git"
    local w1="$TEST_TMP/wt-one"
    local w2="$TEST_TMP/wt-two"
    local v1 v2
    local sub_src="$TEST_TMP/sub-src"
    local super="$TEST_TMP/super"
    local vsup vsub

    new_repo "$seed"
    mkdir -p "$bare_parent"
    git init --bare -q -b main "$b1"
    git init --bare -q -b main "$b2"
    git -C "$seed" push -q "$b1" main
    git -C "$seed" push -q "$b2" main
    git -C "$b1" worktree add -q "$w1" main
    git -C "$b2" worktree add -q "$w2" main

    run_in "$w1" init
    assert_code 0
    v1="$(vault_from_out)"
    assert_linked_to_vault "$w1" "$v1" AGENTS.md CLAUDE.md GEMINI.md
    assert_clean "$w1"

    run_in "$w2" init
    assert_code 0
    v2="$(vault_from_out)"
    assert_linked_to_vault "$w2" "$v2" AGENTS.md CLAUDE.md GEMINI.md
    assert_clean "$w2"
    [[ "$(phys_dir "$v1")" != "$(phys_dir "$v2")" ]] || fail "sibling bare repos must have different vaults"

    new_repo "$sub_src"
    new_repo "$super"
    git -C "$super" submodule add -q "$sub_src" sub
    git -C "$super" commit -q -m "add submodule"

    run_in "$super" init
    assert_code 0
    vsup="$(vault_from_out)"
    assert_linked_to_vault "$super" "$vsup" AGENTS.md CLAUDE.md GEMINI.md
    assert_clean "$super"

    run_in "$super/sub" init
    assert_code 0
    vsub="$(vault_from_out)"
    assert_linked_to_vault "$super/sub" "$vsub" AGENTS.md CLAUDE.md GEMINI.md
    assert_clean "$super/sub"
    [[ "$(phys_dir "$vsup")" != "$(phys_dir "$vsub")" ]] || fail "submodule must have different vault from superproject"
}

test_bare_with_v6_vault_stops() {
    local seed="$TEST_TMP/seed"
    local bare_parent="$TEST_TMP/bare-v6"
    local bare="$bare_parent/proj.git"
    local wt="$TEST_TMP/bare-wt"
    local v6_name v7_name v6_dir v7_dir

    new_repo "$seed"
    mkdir -p "$bare_parent"
    git init --bare -q -b main "$bare"
    git -C "$seed" push -q "$bare" main
    git -C "$bare" worktree add -q "$wt" main

    v6_name="$(compute_vault_name "$(phys_dir "$bare_parent")")"
    v7_name="$(compute_vault_name "$(phys_dir "$bare")")"
    v6_dir="$TEST_HOME/.ai-shadow-vault-data/$v6_name"
    v7_dir="$TEST_HOME/.ai-shadow-vault-data/$v7_name"
    mkdir -p "$v6_dir"

    run_in "$wt" init
    assert_code 1
    assert_out_empty
    assert_err_prefix "ai-vault: "
    assert_err "$v6_name"
    assert_err "$v7_name"
    [[ ! -d "$v7_dir" ]] || fail "v7 vault must not be created when v6 vault exists for old identity"
    [[ ! -L "$wt/AGENTS.md" ]] || fail "no links should be created when stopping for v6 migration"
}

test_unlink_keeps_rule_while_used() {
    local main="$TEST_TMP/main"
    local wt="$TEST_TMP/wt"
    local vault
    new_repo "$main"
    git -C "$main" worktree add -q -b feat "$wt"

    run_in "$main" init
    assert_code 0
    vault="$(vault_from_out)"
    run_in "$wt" init
    assert_code 0

    snapshot "$vault" "$TEST_TMP/vault-before"

    run_in "$main" unlink
    assert_code 0
    assert_line "removed  AGENTS.md"
    assert_line "removed  CLAUDE.md"
    assert_line "removed  GEMINI.md"
    assert_out_contains "vault: "
    [[ ! -L "$main/AGENTS.md" && ! -L "$main/CLAUDE.md" && ! -L "$main/GEMINI.md" ]] || fail "links remained in main"

    assert_clean "$wt"
    run_in "$wt" status
    assert_code 0
    assert_line "linked   AGENTS.md"
    grep -Fxq "/AGENTS.md" "$main/.git/info/exclude" || fail "rule removed while still used by wt"

    run_in "$wt" unlink
    assert_code 0
    if grep -Fq "# >>> ai-shadow-vault >>>" "$main/.git/info/exclude"; then
        fail "exclude block should be removed after last worktree unlinks"
    fi

    snapshot "$vault" "$TEST_TMP/vault-after"
    assert_snapshot_eq "$TEST_TMP/vault-before" "$TEST_TMP/vault-after"
}

test_unlink_ignores_tracked_and_foreign_links() {
    local repo="$TEST_TMP/repo"
    local other="$TEST_TMP/other.md"
    local vault
    new_repo "$repo"
    printf 'other\n' >"$other"

    run_in "$repo" init AGENTS.md
    assert_code 0
    vault="$(vault_from_out)"
    run_in "$repo" unlink
    assert_code 0

    ln -s "$vault/AGENTS.md" "$repo/AGENTS.md"
    git -C "$repo" add AGENTS.md
    git -C "$repo" commit -q -m "track symlink"
    ln -s "$other" "$repo/CLAUDE.md"

    snapshot "$repo" "$TEST_TMP/snap-before"
    run_in "$repo" unlink
    assert_code 0
    [[ "$OUT" == "nothing to unlink" ]] || fail "expected only 'nothing to unlink', got: [$OUT]"
    snapshot "$repo" "$TEST_TMP/snap-after"
    assert_snapshot_eq "$TEST_TMP/snap-before" "$TEST_TMP/snap-after"
}

test_init_twice_changes_nothing() {
    local repo="$TEST_TMP/repo"
    local exclude meta_before meta_after
    new_repo "$repo"
    exclude="$repo/.git/info/exclude"

    run_in "$repo" init
    assert_code 0

    touch -t 202001010000 "$exclude"
    meta_before="$(file_mtime_inode "$exclude")"
    snapshot "$repo" "$TEST_TMP/snap-before"

    run_in "$repo" init
    assert_code 0
    meta_after="$(file_mtime_inode "$exclude")"
    snapshot "$repo" "$TEST_TMP/snap-after"

    [[ "$meta_before" == "$meta_after" ]] || fail "exclude mtime/inode changed on second init: $meta_before -> $meta_after"
    assert_snapshot_eq "$TEST_TMP/snap-before" "$TEST_TMP/snap-after"
}

test_post_checkout_hook() {
    local main="$TEST_TMP/main"
    local wt="$TEST_TMP/wt"
    local bin_dir="$TEST_TMP/bin"
    local old_path="$PATH"
    local vault
    new_repo "$main"

    mkdir -p "$bin_dir" "$main/.git/hooks"
    ln -s "$AI_VAULT_BIN" "$bin_dir/ai-vault"

    cat >"$main/.git/hooks/post-checkout" <<'EOF'
#!/bin/sh
# The previous HEAD is all zeros only for a new worktree or clone.
case "$1" in *[!0]*) exit 0 ;; esac
command -v ai-vault >/dev/null 2>&1 && ai-vault init
exit 0
EOF
    chmod +x "$main/.git/hooks/post-checkout"

    run_in "$main" init
    assert_code 0
    vault="$(vault_from_out)"

    PATH="$bin_dir:$old_path" git -C "$main" worktree add -q -b feat "$wt"
    assert_linked_to_vault "$wt" "$vault" AGENTS.md CLAUDE.md GEMINI.md
    assert_clean "$wt"

    run_in "$wt" unlink
    assert_code 0
    [[ ! -L "$wt/AGENTS.md" ]] || fail "unlink failed in wt"

    PATH="$bin_dir:$old_path" git -C "$wt" checkout -q -b other-branch
    [[ ! -L "$wt/AGENTS.md" ]] || fail "branch checkout must not run ai-vault init"
}

test_foreign_git_dir() {
    local repo_a="$TEST_TMP/repo-a"
    local repo_b="$TEST_TMP/repo-b"
    new_repo "$repo_a"
    new_repo "$repo_b"
    mkdir -p "$repo_b/sub/dir"

    snapshot "$repo_a" "$TEST_TMP/a-before"

    # Root of B with GIT_DIR and GIT_WORK_TREE pointing to A
    if (cd "$repo_b" && GIT_DIR="$repo_a/.git" GIT_WORK_TREE="$repo_a" "$AI_VAULT_BIN" init) >"$TEST_TMP/.o" 2>"$TEST_TMP/.e"; then
        CODE=0
    else
        CODE=$?
    fi
    OUT="$(cat "$TEST_TMP/.o")"
    ERR="$(cat "$TEST_TMP/.e")"
    assert_code 0
    [[ -L "$repo_b/AGENTS.md" ]] || fail "B root was not linked"
    assert_clean "$repo_b"
    snapshot "$repo_a" "$TEST_TMP/a-after1"
    assert_snapshot_eq "$TEST_TMP/a-before" "$TEST_TMP/a-after1"

    # Unlink B, then run from a subdirectory of B with foreign GIT_DIR/GIT_WORK_TREE
    run_in "$repo_b" unlink
    assert_code 0
    if (cd "$repo_b/sub/dir" && GIT_DIR="$repo_a/.git" GIT_WORK_TREE="$repo_a" "$AI_VAULT_BIN" init) >"$TEST_TMP/.o" 2>"$TEST_TMP/.e"; then
        CODE=0
    else
        CODE=$?
    fi
    OUT="$(cat "$TEST_TMP/.o")"
    ERR="$(cat "$TEST_TMP/.e")"
    assert_code 0
    [[ -L "$repo_b/AGENTS.md" ]] || fail "B root was not linked from subdir"
    [[ ! -L "$repo_b/sub/dir/AGENTS.md" ]] || fail "subdir must not receive links"
    assert_clean "$repo_b"
    snapshot "$repo_a" "$TEST_TMP/a-after2"
    assert_snapshot_eq "$TEST_TMP/a-before" "$TEST_TMP/a-after2"
}

test_config_errors_change_nothing() {
    local repo="$TEST_TMP/repo"
    local missing="$TEST_TMP/does-not-exist"
    new_repo "$repo"
    mkdir -p "$repo/inside-vault"

    # Outside Git working tree
    run_in "$TEST_TMP" init
    assert_code 1
    assert_out_empty
    assert_err "ai-vault: not inside a Git working tree"

    snapshot "$repo" "$TEST_TMP/snap-before"

    # Relative base
    git config --global ai-vault.path "relative/vault"
    run_in "$repo" init
    assert_code 1
    assert_out_empty
    assert_err "ai-vault: vault base must be an absolute path: relative/vault"
    snapshot "$repo" "$TEST_TMP/snap-1"
    assert_snapshot_eq "$TEST_TMP/snap-before" "$TEST_TMP/snap-1"

    # Missing custom base
    git config --global ai-vault.path "$missing"
    run_in "$repo" init
    assert_code 1
    assert_out_empty
    assert_err "ai-vault: vault base does not exist: $missing"
    [[ ! -d "$missing" ]] || fail "missing custom base must not be created"
    snapshot "$repo" "$TEST_TMP/snap-2"
    assert_snapshot_eq "$TEST_TMP/snap-before" "$TEST_TMP/snap-2"

    # Vault inside worktree
    git config --global ai-vault.path "$repo/inside-vault"
    run_in "$repo" init
    assert_code 1
    assert_out_empty
    assert_err_prefix "ai-vault: "
    snapshot "$repo" "$TEST_TMP/snap-3"
    assert_snapshot_eq "$TEST_TMP/snap-before" "$TEST_TMP/snap-3"
}

test_v6_config() {
    local repo="$TEST_TMP/repo"
    local cfg="$XDG_CONFIG_HOME/ai-shadow-vault/config.json"
    local custom_base="$TEST_TMP/custom-base"
    new_repo "$repo"
    mkdir -p "$(dirname "$cfg")" "$custom_base"

    # Default base in root field with trailing comma -> succeeds
    cat >"$cfg" <<EOF
{
  "default_adapters": ["AGENTS.md"],
  "vault_base_path": "$HOME/.ai-shadow-vault-data",
  "extras": {}
}
EOF
    run_in "$repo" init
    assert_code 0
    run_in "$repo" unlink
    assert_code 0

    # Default base in root field without trailing comma -> succeeds
    cat >"$cfg" <<EOF
{
  "default_adapters": ["AGENTS.md"],
  "vault_base_path": "$HOME/.ai-shadow-vault-data"
}
EOF
    run_in "$repo" init
    assert_code 0
    run_in "$repo" unlink
    assert_code 0

    # Another base -> exit 1 + migration command
    cat >"$cfg" <<EOF
{
  "vault_base_path": "$custom_base"
}
EOF
    run_in "$repo" init
    assert_code 1
    assert_out_empty
    assert_err "git config --global ai-vault.path"

    # Default path only in another field -> exit 1
    cat >"$cfg" <<EOF
{
  "other": "$HOME/.ai-shadow-vault-data",
  "vault_base_path": "$custom_base"
}
EOF
    run_in "$repo" init
    assert_code 1
    assert_out_empty
    assert_err "git config --global ai-vault.path"

    # Default path only in nested field (4-space indent) -> exit 1
    cat >"$cfg" <<EOF
{
  "nested": {
    "vault_base_path": "$HOME/.ai-shadow-vault-data"
  }
}
EOF
    run_in "$repo" init
    assert_code 1
    assert_out_empty
    assert_err "git config --global ai-vault.path"

    # Repeated vault_base_path field -> exit 1
    cat >"$cfg" <<EOF
{
  "vault_base_path": "$HOME/.ai-shadow-vault-data",
  "vault_base_path": "$custom_base"
}
EOF
    run_in "$repo" init
    assert_code 1
    assert_out_empty
    assert_err "git config --global ai-vault.path"

    # With ai-vault.path set, config.json is ignored -> succeeds
    git config --global ai-vault.path "$custom_base"
    run_in "$repo" init
    assert_code 0
}

test_damaged_exclude() {
    local i r exclude target_dir target_file target_file_orig
    target_dir="$TEST_TMP/ext-dir"
    target_file="$TEST_TMP/ext-file"
    target_file_orig="$TEST_TMP/ext-file.orig"
    mkdir -p "$target_dir"
    printf 'keep\n' >"$target_dir/exclude"
    printf 'ext-bytes\n' >"$target_file"
    cp "$target_file" "$target_file_orig"

    for i in 1 2 3 4 5 6 7; do
        r="$TEST_TMP/dmg-$i"
        new_repo "$r"
        exclude="$r/.git/info/exclude"

        case "$i" in
            1) printf '# >>> ai-shadow-vault >>>\n/AGENTS.md\n' >"$exclude" ;;
            2) printf '/AGENTS.md\n# <<< ai-shadow-vault <<<\n' >"$exclude" ;;
            3) printf '# <<< ai-shadow-vault <<<\n# >>> ai-shadow-vault >>>\n' >"$exclude" ;;
            4) printf '# >>> ai-shadow-vault >>>\n/AGENTS.md\n# <<< ai-shadow-vault <<<\n# >>> ai-shadow-vault >>>\n/CLAUDE.md\n# <<< ai-shadow-vault <<<\n' >"$exclude" ;;
            5) rm -rf "$r/.git/info"; ln -s "$target_dir" "$r/.git/info" ;;
            6) rm -f "$exclude"; ln -s "$target_file" "$exclude" ;;
            7) rm -f "$exclude"; mkdir -p "$exclude" ;;
        esac

        snapshot "$r" "$TEST_TMP/dmg-$i-before"
        if [[ "$i" -eq 5 ]]; then
            snapshot "$target_dir" "$TEST_TMP/dmg-5-dir-before"
        fi

        run_in "$r" init
        assert_code 1
        assert_out_empty
        assert_err_prefix "ai-vault: "
        if [[ "$i" -le 4 ]]; then
            assert_err "ai-vault: damaged ai-shadow-vault block in "
        fi
        snapshot "$r" "$TEST_TMP/dmg-$i-after-init"
        assert_snapshot_eq "$TEST_TMP/dmg-$i-before" "$TEST_TMP/dmg-$i-after-init"
        if [[ "$i" -eq 5 ]]; then
            snapshot "$target_dir" "$TEST_TMP/dmg-5-dir-after-init"
            assert_snapshot_eq "$TEST_TMP/dmg-5-dir-before" "$TEST_TMP/dmg-5-dir-after-init"
        elif [[ "$i" -eq 6 ]]; then
            assert_same_file "$target_file_orig" "$target_file"
        fi

        run_in "$r" unlink
        assert_code 1
        assert_out_empty
        assert_err_prefix "ai-vault: "
        if [[ "$i" -le 4 ]]; then
            assert_err "ai-vault: damaged ai-shadow-vault block in "
        fi
        snapshot "$r" "$TEST_TMP/dmg-$i-after-unlink"
        assert_snapshot_eq "$TEST_TMP/dmg-$i-before" "$TEST_TMP/dmg-$i-after-unlink"
        if [[ "$i" -eq 5 ]]; then
            snapshot "$target_dir" "$TEST_TMP/dmg-5-dir-after-unlink"
            assert_snapshot_eq "$TEST_TMP/dmg-5-dir-before" "$TEST_TMP/dmg-5-dir-after-unlink"
        elif [[ "$i" -eq 6 ]]; then
            assert_same_file "$target_file_orig" "$target_file"
        fi
    done
}

test_usage_errors() {
    local repo="$TEST_TMP/repo"
    local dir
    new_repo "$repo"
    snapshot "$repo" "$TEST_TMP/snap-before"

    for dir in "$repo" "$TEST_TMP"; do
        run_in "$dir" init README.md
        assert_code 2
        assert_out_empty
        assert_err "README.md"

        run_in "$dir" status x
        assert_code 2
        assert_out_empty
        assert_err "x"

        run_in "$dir" unlink x
        assert_code 2
        assert_out_empty
        assert_err "x"

        run_in "$dir" foo
        assert_code 2
        assert_out_empty
        assert_err "foo"
    done

    snapshot "$repo" "$TEST_TMP/snap-after"
    assert_snapshot_eq "$TEST_TMP/snap-before" "$TEST_TMP/snap-after"
}

test_informative_commands() {
    local cmd

    # No args, help, -h, --help
    run_in "$TEST_TMP"
    assert_code 0
    assert_err_empty
    case "$OUT" in
        Usage:*) ;;
        *) fail "no-args help must start with 'Usage:', got: [$OUT]" ;;
    esac

    for cmd in help -h --help; do
        run_in "$TEST_TMP" "$cmd"
        assert_code 0
        assert_err_empty
        case "$OUT" in
            Usage:*) ;;
            *) fail "$cmd must start with 'Usage:', got: [$OUT]" ;;
        esac
    done

    for cmd in version --version; do
        run_in "$TEST_TMP" "$cmd"
        assert_code 0
        assert_err_empty
        [[ "$OUT" == "ai-vault 7.0.0" ]] || fail "$cmd expected 'ai-vault 7.0.0', got: [$OUT]"
    done

    run_in "$TEST_TMP" install
    assert_code 0
    assert_err_empty
    assert_out_contains "ai-vault init"

    run_in "$TEST_TMP" update
    assert_code 0
    assert_err_empty
    assert_out_contains "brew upgrade ai-vault"
}

test_empty_base_is_an_error() {
    local repo="$TEST_TMP/repo"
    new_repo "$repo"
    git config --global ai-vault.path ""

    run_in "$repo" init
    assert_code 1
    assert_out_empty
    assert_err "ai-vault: vault base must be an absolute path: "
    [[ ! -e "$HOME/.ai-shadow-vault-data" ]] || fail "default vault base must not be created when ai-vault.path is empty"
}

test_text_after_block_without_newline() {
    local repo="$TEST_TMP/repo"
    local exclude tail5
    new_repo "$repo"
    exclude="$repo/.git/info/exclude"

    run_in "$repo" init AGENTS.md
    assert_code 0
    printf 'resto' >>"$exclude"

    run_in "$repo" init CLAUDE.md
    assert_code 0
    tail5="$(tail -c 5 "$exclude")"
    [[ "$tail5" == "resto" ]] || fail "expected last 5 bytes 'resto' after init, got: [$tail5]"
    grep -Fxq "/CLAUDE.md" "$exclude" || fail "missing /CLAUDE.md rule"

    run_in "$repo" unlink
    assert_code 0
    tail5="$(tail -c 5 "$exclude")"
    [[ "$tail5" == "resto" ]] || fail "expected last 5 bytes 'resto' after unlink, got: [$tail5]"
}

test_separate_git_dir() {
    local git_dir="$TEST_TMP/sep.git"
    local main="$TEST_TMP/sep-main"
    local wt_b="$TEST_TMP/sep-b"
    local vault

    mkdir -p "$main"
    git init -q -b main --separate-git-dir="$git_dir" "$main"
    printf 'seed\n' >"$main/README.md"
    git -C "$main" add README.md
    git -C "$main" commit -q -m "initial"
    git -C "$main" worktree add -q -b feat "$wt_b"

    # In B without existing rules: cannot locate main worktree
    run_in "$wt_b" init
    assert_code 1
    assert_line "skipped  AGENTS.md (run init in the main worktree first)"
    assert_line "skipped  CLAUDE.md (run init in the main worktree first)"
    assert_line "skipped  GEMINI.md (run init in the main worktree first)"
    [[ ! -L "$wt_b/AGENTS.md" ]] || fail "B should not be linked before main"

    # Init in main succeeds, then init in B succeeds
    run_in "$main" init
    assert_code 0
    vault="$(vault_from_out)"
    assert_line "linked   AGENTS.md"
    assert_linked_to_vault "$main" "$vault" AGENTS.md CLAUDE.md GEMINI.md
    assert_clean "$main"

    run_in "$wt_b" init
    assert_code 0
    assert_line "linked   AGENTS.md"
    assert_linked_to_vault "$wt_b" "$vault" AGENTS.md CLAUDE.md GEMINI.md
    assert_clean "$wt_b"

    # Unlink in B leaves rules intact so main stays clean
    run_in "$wt_b" unlink
    assert_code 0
    [[ ! -L "$wt_b/AGENTS.md" ]] || fail "B link should be removed"
    assert_clean "$main"
}

test_submodule_main_is_found() {
    local sub_src="$TEST_TMP/sub-src"
    local super="$TEST_TMP/super"
    local sub_wt="$TEST_TMP/sub-wt"
    local st

    new_repo "$sub_src"
    new_repo "$super"
    git -C "$super" submodule add -q "$sub_src" sub
    git -C "$super" commit -q -m "add sub"
    git -C "$super/sub" worktree add -q -b feat "$sub_wt"

    printf 'loose in sub\n' >"$super/sub/AGENTS.md"

    run_in "$sub_wt" init
    assert_code 1
    assert_out_contains "skipped  AGENTS.md (exists in "
    st="$(git -C "$super/sub" status --porcelain)"
    printf '%s\n' "$st" | grep -Fxq "?? AGENTS.md" || fail "loose AGENTS.md in submodule was hidden: [$st]"
}

test_lock_left_behind() {
    local main="$TEST_TMP/main"
    local lock_dir start elapsed
    new_repo "$main"
    lock_dir="$main/.git/ai-vault.lock"

    mkdir "$lock_dir"
    snapshot "$main" "$TEST_TMP/snap-before"
    start=$SECONDS
    run_in "$main" init
    elapsed=$((SECONDS - start))
    assert_code 1
    (( elapsed >= 8 && elapsed < 15 )) || fail "lock wait expected 8..14s, got ${elapsed}s"
    assert_out_empty
    assert_err "ai-vault.lock"
    [[ -d "$lock_dir" ]] || fail "existing lock directory was removed by timed-out run"
    snapshot "$main" "$TEST_TMP/snap-after"
    assert_snapshot_eq "$TEST_TMP/snap-before" "$TEST_TMP/snap-after"
}

test_lock_survives_interrupted_wait() {
    local main="$TEST_TMP/main"
    local lock_dir pid sig
    new_repo "$main"
    lock_dir="$main/.git/ai-vault.lock"

    mkdir "$lock_dir"
    for sig in TERM HUP; do
        (cd "$main" && exec "$AI_VAULT_BIN" init >/dev/null 2>&1) &
        pid=$!
        sleep 1
        kill -0 "$pid" 2>/dev/null || fail "process exited before $sig could be sent"
        kill "-$sig" "$pid" || fail "failed to send $sig to waiting process"
        wait "$pid" 2>/dev/null || true
        [[ -d "$lock_dir" ]] || fail "interrupted waiter ($sig) removed another run's lock"
    done
}

test_parallel_runs_keep_both_rules() {
    local main="$TEST_TMP/main"
    local wt="$TEST_TMP/wt"
    local i p1 p2 c1 c2
    new_repo "$main"
    git -C "$main" worktree add -q -b feat "$wt"

    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        (cd "$main" && "$AI_VAULT_BIN" init AGENTS.md >/dev/null 2>&1) &
        p1=$!
        (cd "$wt" && "$AI_VAULT_BIN" init CLAUDE.md >/dev/null 2>&1) &
        p2=$!
        if wait "$p1"; then c1=0; else c1=$?; fi
        if wait "$p2"; then c2=0; else c2=$?; fi
        [[ "$c1" -eq 0 && "$c2" -eq 0 ]] || fail "parallel run $i failed (c1=$c1 c2=$c2)"
        grep -Fxq "/AGENTS.md" "$main/.git/info/exclude" || fail "parallel run $i lost /AGENTS.md"
        grep -Fxq "/CLAUDE.md" "$main/.git/info/exclude" || fail "parallel run $i lost /CLAUDE.md"
        assert_clean "$main"
        assert_clean "$wt"

        run_in "$main" unlink
        assert_code 0
        run_in "$wt" unlink
        assert_code 0
    done
}

test_spaces_and_accents() {
    local base="$TEST_TMP/Cofre é meu"
    local repo="$TEST_TMP/Olá Mundo"
    local wt="$TEST_TMP/B dois"
    local v1 v2

    mkdir -p "$base"
    git config --global ai-vault.path "$base"
    new_repo "$repo"
    git -C "$repo" worktree add -q -b feat "$wt"

    run_in "$repo" init
    assert_code 0
    v1="$(vault_from_out)"
    assert_line "linked   AGENTS.md"
    assert_line "linked   CLAUDE.md"
    assert_line "linked   GEMINI.md"
    assert_linked_to_vault "$repo" "$v1" AGENTS.md CLAUDE.md GEMINI.md
    assert_clean "$repo"

    run_in "$wt" init
    assert_code 0
    v2="$(vault_from_out)"
    assert_line "linked   AGENTS.md"
    assert_line "linked   CLAUDE.md"
    assert_line "linked   GEMINI.md"
    assert_linked_to_vault "$wt" "$v2" AGENTS.md CLAUDE.md GEMINI.md
    assert_clean "$wt"
    [[ "$(phys_dir "$v1")" == "$(phys_dir "$v2")" ]] || fail "accented paths resolved different vaults"
}

test_status_states() {
    local repo="$TEST_TMP/repo"
    local vault expected_vault exclude
    new_repo "$repo"
    exclude="$repo/.git/info/exclude"
    expected_vault="$TEST_HOME/.ai-shadow-vault-data/$(compute_vault_name "$(phys_dir "$repo")")"

    # Never linked -> vault: + not linked, code 1, nothing changed, vault not created
    [[ ! -e "$expected_vault" ]] || fail "vault should not exist before init"
    snapshot "$repo" "$TEST_TMP/s0-before"
    run_in "$repo" status
    assert_code 1
    assert_out_contains "vault: "
    assert_line "not linked"
    snapshot "$repo" "$TEST_TMP/s0-after"
    assert_snapshot_eq "$TEST_TMP/s0-before" "$TEST_TMP/s0-after"
    [[ ! -e "$expected_vault" ]] || fail "status created vault directory on unlinked repo"

    # All linked -> code 0, checkout and vault unchanged
    run_in "$repo" init
    assert_code 0
    vault="$(vault_from_out)"

    snapshot "$repo" "$TEST_TMP/s1-before"
    snapshot "$vault" "$TEST_TMP/v1-before"
    run_in "$repo" status
    assert_code 0
    assert_line "linked   AGENTS.md"
    assert_line "linked   CLAUDE.md"
    assert_line "linked   GEMINI.md"
    snapshot "$repo" "$TEST_TMP/s1-after"
    snapshot "$vault" "$TEST_TMP/v1-after"
    assert_snapshot_eq "$TEST_TMP/s1-before" "$TEST_TMP/s1-after"
    assert_snapshot_eq "$TEST_TMP/v1-before" "$TEST_TMP/v1-after"

    # Missing link in worktree
    rm "$repo/AGENTS.md"
    snapshot "$vault" "$TEST_TMP/v2-before"
    run_in "$repo" status
    assert_code 1
    assert_line "missing  AGENTS.md"
    snapshot "$vault" "$TEST_TMP/v2-after"
    assert_snapshot_eq "$TEST_TMP/v2-before" "$TEST_TMP/v2-after"
    run_in "$repo" init
    assert_code 0

    # Missing file in vault (use CLAUDE.local.md so CLAUDE.md/GEMINI.md symlinks stay valid)
    run_in "$repo" init CLAUDE.local.md
    assert_code 0
    rm "$vault/CLAUDE.local.md"
    snapshot "$vault" "$TEST_TMP/v3-before"
    run_in "$repo" status
    assert_code 1
    assert_line "missing  CLAUDE.local.md"
    snapshot "$vault" "$TEST_TMP/v3-after"
    assert_snapshot_eq "$TEST_TMP/v3-before" "$TEST_TMP/v3-after"
    run_in "$repo" init CLAUDE.local.md
    assert_code 0

    # Visible (rule removed from exclude)
    grep -Fxv "/CLAUDE.md" "$exclude" >"$TEST_TMP/excl.tmp"
    mv "$TEST_TMP/excl.tmp" "$exclude"
    snapshot "$repo" "$TEST_TMP/s2-before"
    snapshot "$vault" "$TEST_TMP/v4-before"
    run_in "$repo" status
    assert_code 1
    assert_line "visible  CLAUDE.md"
    snapshot "$repo" "$TEST_TMP/s2-after"
    snapshot "$vault" "$TEST_TMP/v4-after"
    assert_snapshot_eq "$TEST_TMP/s2-before" "$TEST_TMP/s2-after"
    assert_snapshot_eq "$TEST_TMP/v4-before" "$TEST_TMP/v4-after"

    # Visible (re-included by .gitignore while rule is present)
    run_in "$repo" init CLAUDE.md
    assert_code 0
    printf '!CLAUDE.md\n' >"$repo/.gitignore"
    snapshot "$vault" "$TEST_TMP/v5-before"
    run_in "$repo" status
    assert_code 1
    assert_line "visible  CLAUDE.md"
    snapshot "$vault" "$TEST_TMP/v5-after"
    assert_snapshot_eq "$TEST_TMP/v5-before" "$TEST_TMP/v5-after"
    rm -f "$repo/.gitignore"

    # Skipped (symlink replaced with regular file)
    rm "$repo/GEMINI.md"
    printf 'real\n' >"$repo/GEMINI.md"
    snapshot "$vault" "$TEST_TMP/v6-before"
    run_in "$repo" status
    assert_code 1
    assert_line "skipped  GEMINI.md (already exists)"
    snapshot "$vault" "$TEST_TMP/v6-after"
    assert_snapshot_eq "$TEST_TMP/v6-before" "$TEST_TMP/v6-after"
}

test_partial_adapter_text() {
    local r1="$TEST_TMP/r1"
    local r2="$TEST_TMP/r2"
    local v1 v2 id2 vname2 tmpl

    tmpl="$TEST_TMP/expected-template.md"
    expected_template >"$tmpl"

    # Part 1: AGENTS.md tracked and absent from vault -> CLAUDE.md is a regular file with template
    new_repo "$r1"
    printf 'team agents\n' >"$r1/AGENTS.md"
    git -C "$r1" add AGENTS.md
    git -C "$r1" commit -q -m "track agents"

    run_in "$r1" init
    assert_code 1
    v1="$(vault_from_out)"
    assert_line "skipped  AGENTS.md (tracked by Git)"
    assert_line "linked   CLAUDE.md"
    [[ -f "$v1/CLAUDE.md" && ! -L "$v1/CLAUDE.md" ]] || fail "vault CLAUDE.md must be a regular file when AGENTS.md is tracked"
    assert_same_file "$v1/CLAUDE.md" "$tmpl"

    # Part 2: AGENTS.md in vault is a directory -> CLAUDE.md is a regular file with template
    new_repo "$r2"
    id2="$(phys_dir "$r2")"
    vname2="$(compute_vault_name "$id2")"
    v2="$TEST_HOME/.ai-shadow-vault-data/$vname2"
    mkdir -p "$v2/AGENTS.md"

    run_in "$r2" init
    assert_code 1
    assert_line "skipped  AGENTS.md (not a regular file in the vault)"
    assert_line "linked   CLAUDE.md"
    [[ -f "$v2/CLAUDE.md" && ! -L "$v2/CLAUDE.md" ]] || fail "vault CLAUDE.md must be a regular file when vault AGENTS.md is a dir"
    assert_same_file "$v2/CLAUDE.md" "$tmpl"
}

test_dangling_link_recreates_file() {
    local repo="$TEST_TMP/repo"
    local vault tmpl
    new_repo "$repo"

    run_in "$repo" init AGENTS.md
    assert_code 0
    vault="$(vault_from_out)"

    rm "$vault/AGENTS.md"
    [[ -L "$repo/AGENTS.md" && ! -e "$repo/AGENTS.md" ]] || fail "AGENTS.md should be a dangling link"

    run_in "$repo" init
    assert_code 0
    assert_line "linked   AGENTS.md"
    [[ -f "$vault/AGENTS.md" && ! -L "$vault/AGENTS.md" ]] || fail "vault AGENTS.md was not recreated"

    tmpl="$TEST_TMP/expected-template.md"
    expected_template >"$tmpl"
    assert_same_file "$vault/AGENTS.md" "$tmpl"
    assert_clean "$repo"
}

test_bare_moved_to_worktree_config() {
    local src="$TEST_TMP/src"
    local bare="$TEST_TMP/proj/.git"
    local wt_main="$TEST_TMP/proj/main"
    local wt_two="$TEST_TMP/proj/two"
    local v1 v2 entry count=0

    new_repo "$src"
    mkdir -p "$TEST_TMP/proj"
    git clone -q --bare "$src" "$bare"
    git -C "$bare" worktree add -q "$wt_main" main

    run_in "$wt_main" init
    assert_code 0
    v1="$(vault_from_out)"
    printf 'MY NOTES\n' >"$v1/AGENTS.md"

    git -C "$wt_main" sparse-checkout set --no-cone '/*'
    git -C "$wt_main" worktree add -q -b two "$wt_two"

    run_in "$wt_two" init
    assert_code 0
    v2="$(vault_from_out)"
    [[ "$(phys_dir "$v1")" == "$(phys_dir "$v2")" ]] || fail "bare repo switched vault after sparse-checkout: $v1 vs $v2"
    assert_linked_to_vault "$wt_two" "$v2" AGENTS.md CLAUDE.md GEMINI.md
    grep -Fxq "MY NOTES" "$wt_two/AGENTS.md" || fail "notes missing in two/AGENTS.md"

    for entry in "$TEST_HOME/.ai-shadow-vault-data"/*; do
        [[ -d "$entry" ]] || continue
        count=$((count + 1))
    done
    [[ "$count" -eq 1 ]] || fail "expected 1 vault directory in base, found $count"

    run_in "$wt_main" status
    assert_code 0
    assert_line "linked   AGENTS.md"
}

test_core_worktree_is_main() {
    local r1="$TEST_TMP/r1"
    local tree1="$TEST_TMP/tree1"
    local wt1="$TEST_TMP/wt1"
    local r2="$TEST_TMP/r2"
    local tree2="$TEST_TMP/tree2"
    local wt2="$TEST_TMP/wt2"
    local tree1_phys st n vault

    # Part 1: loose AGENTS.md in core.worktree stays visible and triggers skipped
    new_repo "$r1"
    mkdir -p "$tree1"
    mv "$r1/README.md" "$tree1/README.md"
    git -C "$r1" config core.worktree "$tree1"
    git --git-dir="$r1/.git" worktree add -q -b wt "$wt1"
    printf 'loose\n' >"$tree1/AGENTS.md"

    run_in "$wt1" init
    assert_code 1
    tree1_phys="$(phys_dir "$tree1")"
    assert_line "skipped  AGENTS.md (exists in $tree1_phys)"
    if printf '%s\n' "$ERR" | grep -Eiq 'fatal:|not a git repository'; then
        fail "unexpected Git error in stderr: [$ERR]"
    fi
    st="$(git --git-dir="$r1/.git" status --short)"
    printf '%s\n' "$st" | grep -Fxq "?? AGENTS.md" || fail "loose AGENTS.md in core.worktree was hidden: [$st]"

    # Part 2: both worktrees linked -> unlink in wt leaves rules and main clean
    new_repo "$r2"
    mkdir -p "$tree2"
    mv "$r2/README.md" "$tree2/README.md"
    git -C "$r2" config core.worktree "$tree2"
    git --git-dir="$r2/.git" worktree add -q -b wt "$wt2"

    run_in "$wt2" init
    assert_code 0
    vault="$(vault_from_out)"
    for n in AGENTS.md CLAUDE.md GEMINI.md; do
        ln -s "$(readlink "$wt2/$n")" "$tree2/$n"
    done

    run_in "$wt2" unlink
    assert_code 0
    grep -Fxq "/AGENTS.md" "$r2/.git/info/exclude" || fail "/AGENTS.md rule removed while used by core.worktree"
    grep -Fxq "/CLAUDE.md" "$r2/.git/info/exclude" || fail "/CLAUDE.md rule removed while used by core.worktree"
    grep -Fxq "/GEMINI.md" "$r2/.git/info/exclude" || fail "/GEMINI.md rule removed while used by core.worktree"
    assert_linked_to_vault "$tree2" "$vault" AGENTS.md CLAUDE.md GEMINI.md
    st="$(git --git-dir="$r2/.git" status --short)"
    [[ -z "$st" ]] || fail "expected clean main core.worktree after unlink in wt, got: [$st]"
}

test_exclude_text_is_bytes() {
    local repo="$TEST_TMP/repo"
    local exclude orig utf8_loc="" cand
    new_repo "$repo"
    exclude="$repo/.git/info/exclude"
    orig="$TEST_TMP/orig-exclude"

    for cand in en_US.UTF-8 C.UTF-8 C.utf8; do
        if locale -a 2>/dev/null | grep -Fxq "$cand"; then
            utf8_loc="$cand"
            break
        fi
    done
    if [[ -n "$utf8_loc" ]]; then
        export LC_ALL="$utf8_loc"
    fi

    printf '# caf\351\n' >"$exclude"
    run_in "$repo" init
    assert_code 0

    printf '# caf\351 after\n' >>"$exclude"
    printf '# caf\351\n# caf\351 after\n' >"$orig"

    run_in "$repo" init
    assert_code 0
    run_in "$repo" status
    assert_code 0
    run_in "$repo" unlink
    assert_code 0
    assert_same_file "$exclude" "$orig"
}

# ---------------------------------------------------------------------------
# Runner
# ---------------------------------------------------------------------------

TESTS=()
while IFS= read -r _test_fn; do
    if [[ -n "$_test_fn" ]]; then
        TESTS+=("$_test_fn")
    fi
done <<EOF
$(declare -F | awk '$3 ~ /^test_/ { print $3 }')
EOF
unset _test_fn

PASSED=0
FAILED=0
MATCHED=0

for test_name in "${TESTS[@]}"; do
    if [[ -n "$FILTER" && "$test_name" != *"$FILTER"* ]]; then
        continue
    fi
    MATCHED=$((MATCHED + 1))

    err_log="$(mktemp)"
    set +e
    (
        set -euo pipefail
        trap cleanup_test_env EXIT
        init_test_env
        "$test_name"
    ) >"$err_log" 2>&1
    test_rc=$?
    set -e
    if [[ "$test_rc" -eq 0 ]]; then
        printf 'ok %s\n' "$test_name"
        PASSED=$((PASSED + 1))
    else
        printf 'not ok %s\n' "$test_name"
        sed 's/^/  /' "$err_log"
        FAILED=$((FAILED + 1))
    fi
    rm -f "$err_log"
done

if [[ "$MATCHED" -eq 0 ]]; then
    printf 'tests/run.sh: no tests matched filter: %s\n' "$FILTER" >&2
    exit 1
fi

printf '%d passed, %d failed\n' "$PASSED" "$FAILED"
[[ "$FAILED" -eq 0 ]]
