#!/usr/bin/env bash
# Checks worktrunk.sh on a throwaway repository: what the pickers list, and
# what a pick or a removal hands back to Rex. git, jq and wt are real; fzf and
# rex are stand-ins that answer with $FZF_ANSWER and write down their arguments.
#
#   bash test/worktrunk_test.sh

set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
script=$root/worktrunk.sh

for tool in git jq wt; do
    command -v "$tool" >/dev/null 2>&1 || { echo "skip: $tool is not installed"; exit 0; }
done

tmp=$(mktemp -d "${TMPDIR:-/tmp}/rex-worktrunk-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
tmp=$(cd "$tmp" && pwd -P)   # the path git and wt report

# Keep the user's worktrunk config, and any hooks in it, out of the test.
: >"$tmp/worktrunk.toml"
export WORKTRUNK_CONFIG_PATH=$tmp/worktrunk.toml
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com

mkdir "$tmp/bin"
cat >"$tmp/bin/fzf" <<'STUB'
#!/usr/bin/env bash
# Answers like fzf: prints $FZF_ANSWER and exits $FZF_STATUS.
cat >/dev/null
[[ -n ${FZF_ANSWER:-} ]] && printf '%s\n' "$FZF_ANSWER"
exit "${FZF_STATUS:-0}"
STUB
cat >"$tmp/bin/rex" <<'STUB'
#!/usr/bin/env bash
# Writes its arguments to $REX_LOG, one line per call.
echo "$*" >>"$REX_LOG"
STUB
chmod +x "$tmp/bin/fzf" "$tmp/bin/rex"
export PATH=$tmp/bin:$PATH
export REX_LOG=$tmp/rex.log

repo=$tmp/repo
mkdir "$repo"
git -C "$repo" init -q -b main
git -C "$repo" commit -q --allow-empty -m init
git -C "$repo" branch stale-branch
command wt switch --create feat/demo --no-cd --no-hooks -y -C "$repo" >/dev/null 2>&1
# worktrunk prints a bare array with .path, or schema 2's {items: [...]} with .worktree.path.
worktree=$(command wt list --format=json -C "$repo" |
    jq -r '(if type == "array" then . else .items end)[] | select(.branch == "feat/demo") | .path // .worktree.path')

failed=0

# same LABEL GOT EXPECTED...
# sed indents every line of multi-line output, which ${var//…} can't anchor.
# shellcheck disable=SC2001
same() {
    local label=$1 got=$2
    shift 2
    local expected
    expected=$(printf '%s\n' "$@")
    if [[ $got == "$expected" ]]; then
        echo "ok   $label"
    else
        echo "FAIL $label"
        echo "  expected:"; sed 's/^/    /' <<<"$expected"
        echo "  got:";      sed 's/^/    /' <<<"$got"
        failed=1
    fi
}

# Run the script in DIR with fzf answering ANSWER, and print what it asked of
# rex. Its own output is kept out of the way; stdin is not a terminal, so an
# error is printed without waiting for a key.
handed_back() {
    local dir=$1 answer=$2
    shift 2
    : >"$REX_LOG"
    (cd "$dir" && FZF_ANSWER=$answer "$script" "$@" >"$tmp/out.log" 2>&1 </dev/null) || true
    cat "$REX_LOG"
}

echo "the lists"
same "pick lists worktrees and branches" "$(cd "$repo" && "$script" pick --list)" feat/demo main stale-branch
same "pick works from inside a worktree" "$(cd "$worktree" && "$script" pick --list)" feat/demo main stale-branch
same "remove offers worktrees, never main" "$(cd "$repo" && "$script" remove --list)" feat/demo

if (cd "$tmp" && "$script" remove --list >/dev/null 2>&1 </dev/null); then
    echo "FAIL outside a repository should fail"; failed=1
else
    echo "ok   outside a repository fails"
fi

echo
echo "listing with and without wt list --minimal"
# Stand-ins that sit in front of the installed wt, so both kinds of worktrunk
# are checked whichever one is installed.
REAL_WT=$(command -v wt)
export REAL_WT WT_LOG=$tmp/wt.log
mkdir "$tmp/old-wt" "$tmp/new-wt"
cat >"$tmp/old-wt/wt" <<'STUB'
#!/usr/bin/env bash
# A worktrunk from before --minimal: refuses the flag the way wt does.
for arg in "$@"; do
    if [[ $arg == --minimal ]]; then
        echo "error: unexpected argument '--minimal' found" >&2
        exit 2
    fi
done
exec "$REAL_WT" "$@"
STUB
cat >"$tmp/new-wt/wt" <<'STUB'
#!/usr/bin/env bash
# A worktrunk with --minimal: writes down each list it is asked for in
# $WT_LOG, and fails a list without the flag, so asking for one shows.
args=()
minimal=false
for arg in "$@"; do
    if [[ $arg == --minimal ]]; then minimal=true; else args+=("$arg"); fi
done
if [[ ${1:-} == list ]]; then
    echo "$*" >>"$WT_LOG"
    $minimal || { echo "asked for the full list" >&2; exit 1; }
fi
exec "$REAL_WT" "${args[@]}"
STUB
chmod +x "$tmp/old-wt/wt" "$tmp/new-wt/wt"

# with_wt KIND COMMAND...: run COMMAND with the old or new stand-in as wt.
with_wt() {
    local kind=$1
    shift
    PATH=$tmp/$kind-wt:$PATH "$@"
}

same "an older wt, which refuses --minimal, lists for the switch picker" \
    "$(cd "$repo" && with_wt old "$script" pick --list)" feat/demo main stale-branch
same "and for the remove picker" "$(cd "$repo" && with_wt old "$script" remove --list)" feat/demo
same "and a pick opens its worktree" \
    "$(with_wt old handed_back "$repo" $'dem\nfeat/demo' pick)" \
    "do worktree_go path=$worktree from=$repo branch=feat/demo main=$repo"

: >"$WT_LOG"
same "a wt with --minimal lists for the switch picker" \
    "$(cd "$repo" && with_wt new "$script" pick --list)" feat/demo main stale-branch
same "and for the remove picker" "$(cd "$repo" && with_wt new "$script" remove --list)" feat/demo
same "and a pick opens its worktree" \
    "$(with_wt new handed_back "$repo" $'dem\nfeat/demo' pick)" \
    "do worktree_go path=$worktree from=$repo branch=feat/demo main=$repo"
# The pick lists twice: for fzf, then for the worktree's path and main checkout.
same "asking only for the minimal list" "$(sort -u "$WT_LOG") $(wc -l <"$WT_LOG" | tr -d ' ')" \
    "list --format=json --minimal 4"

echo
echo "picking"
# fzf --print-query prints the query, then the selection if there is one.
same "a match opens its worktree, saying where the pick came from" \
    "$(handed_back "$repo" $'dem\nfeat/demo' pick)" \
    "do worktree_go path=$worktree from=$repo branch=feat/demo main=$repo"
same "the main checkout's branch opens the main checkout" \
    "$(handed_back "$worktree" $'mai\nmain' pick)" \
    "do worktree_go path=$repo from=$worktree branch=main main=$repo"
same "a branch without a worktree gets one" \
    "$(handed_back "$repo" $'stale\nstale-branch' pick)" \
    "do worktree_go path=$repo.stale-branch from=$repo branch=stale-branch main=$repo"
same "a new name creates a branch and its worktree" \
    "$(handed_back "$repo" 'new-idea' pick --base @)" \
    "do worktree_go path=$repo.new-idea from=$repo branch=new-idea main=$repo"
same "a new branch starts from --base" \
    "$(git -C "$repo" rev-parse new-idea)" "$(git -C "$repo" rev-parse main)"
same "--slugify turns a typed title into a branch name" \
    "$(handed_back "$repo" 'Fix Login Bug' pick --slugify)" \
    "do worktree_go path=$repo.fix-login-bug from=$repo branch=fix-login-bug main=$repo"
same "a worktrunk shortcut passes through, with the branch it stands for" \
    "$(handed_back "$worktree" '^' pick)" \
    "do worktree_go path=$repo from=$worktree branch=main main=$repo"
same "cancelling hands nothing back" "$(FZF_STATUS=130 handed_back "$repo" '' pick)" ""

echo
echo "switching to a name chosen in Rex's palette"
# fzf would answer with a branch that isn't asked for, so using it shows.
same "an existing worktree opens without fzf" \
    "$(handed_back "$repo" stale-branch switch feat/demo)" \
    "do worktree_go path=$worktree from=$repo branch=feat/demo main=$repo"
same "a new name creates a branch and its worktree" \
    "$(handed_back "$worktree" stale-branch switch palette-idea --base main)" \
    "do worktree_go path=$repo.palette-idea from=$worktree branch=palette-idea main=$repo"
same "it starts from --base" \
    "$(git -C "$repo" rev-parse palette-idea)" "$(git -C "$repo" rev-parse main)"
same "--slugify turns a typed title into a branch name" \
    "$(handed_back "$repo" stale-branch switch 'Palette Title' --slugify)" \
    "do worktree_go path=$repo.palette-title from=$repo branch=palette-title main=$repo"
same "a worktrunk shortcut passes through, with the branch it stands for" \
    "$(handed_back "$worktree" stale-branch switch '^')" \
    "do worktree_go path=$repo from=$worktree branch=main main=$repo"
same "no name hands nothing back" "$(handed_back "$repo" stale-branch switch)" ""

echo
echo "creating without opening"
# --no-open is the plugin's open_new = false: a worktree that had to be
# created is not handed to rex, and one that was already there still is.
same "a new name is created and not opened" \
    "$(handed_back "$repo" 'quiet-idea' pick --base @ --no-open)$([[ -d $repo.quiet-idea ]] && echo there)" there
same "nor is a new worktree for an existing branch" \
    "$(git -C "$repo" branch quiet-branch; handed_back "$repo" $'quiet-b\nquiet-branch' pick --no-open)$([[ -d $repo.quiet-branch ]] && echo there)" \
    there
same "nor one for a name chosen in Rex's palette" \
    "$(handed_back "$repo" stale-branch switch quiet-palette --base main --no-open)$([[ -d $repo.quiet-palette ]] && echo there)" \
    there
same "a worktree that already exists still opens" \
    "$(handed_back "$repo" $'dem\nfeat/demo' pick --no-open)" \
    "do worktree_go path=$worktree from=$repo branch=feat/demo main=$repo"
same "as does the one just created, picked again" \
    "$(handed_back "$repo" stale-branch switch quiet-idea --no-open)" \
    "do worktree_go path=$repo.quiet-idea from=$repo branch=quiet-idea main=$repo"
same "and a shortcut for a worktree that exists" \
    "$(handed_back "$worktree" stale-branch switch '^' --no-open)" \
    "do worktree_go path=$repo from=$worktree branch=main main=$repo"

echo
echo "removing"
same "a removed worktree's session is closed" \
    "$(handed_back "$repo" 'new-idea' remove)" \
    "do worktree_close path=$repo.new-idea main=$repo"
same "and the worktree is gone" "$([[ -d $repo.new-idea ]] && echo there || echo gone)" gone
same "cancelling removes nothing" \
    "$(handed_back "$repo" '' remove)$([[ -d $worktree ]] && echo there)" there
# fzf would answer feat/demo, so a removal that used it would show.
same "a removal by name skips fzf" \
    "$(handed_back "$repo" feat/demo remove palette-idea)$([[ -d $worktree ]] && echo ' there')" \
    "do worktree_close path=$repo.palette-idea main=$repo there"
same "a name that isn't a removable worktree removes nothing" \
    "$(handed_back "$repo" feat/demo remove main)$(handed_back "$repo" feat/demo remove nope)$([[ -d $worktree ]] && echo there)" \
    there

exit $failed
