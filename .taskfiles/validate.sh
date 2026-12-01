#!/usr/bin/env bash
# Render and check what the current branch changes, compared with origin/main.
# Usage: validate.sh [--all]
#   (default) kustomization directories affected by changed files under kubernetes/
#   --all     every kustomization directory under kubernetes/
# Needs no cluster access. Flux variables (${SECRET_DOMAIN} ...) are left as they are.
# Exit: non-zero on a build that worked on the base but fails on the branch,
# a kubeconform error, or a shellcheck warning. A diff alone exits 0.
set -euo pipefail

all=false
case "${1:-}" in
  "") ;;
  --all) all=true ;;
  *) echo "usage: $0 [--all]" >&2; exit 2 ;;
esac

root=$(git rev-parse --show-toplevel)
cd "$root"

base_ref=${VALIDATE_BASE_REF:-origin/main}
base=$(git merge-base "$base_ref" HEAD)
echo "Base: $base_ref (merge base ${base:0:12})"

tmp=$(mktemp -d)
wt="$tmp/base"
cleanup() {
  git worktree remove --force "$wt" >/dev/null 2>&1 || true
  git worktree prune >/dev/null 2>&1 || true
  rm -rf "$tmp"
}
trap cleanup EXIT
git worktree add --detach "$wt" "$base" >/dev/null 2>&1

# Changed files: committed, staged, unstaged and untracked, against the merge base.
changed=$({ git diff --name-only --no-renames "$base"; git ls-files --others --exclude-standard; } | sort -u)

# --- Affected kustomization directories ---
dirs=()
if $all; then
  while IFS= read -r f; do dirs+=("$(dirname "$f")"); done \
    < <(find kubernetes -name kustomization.yaml -not -path '*/node_modules/*' | sort)
else
  while IFS= read -r f; do
    [[ $f == kubernetes/* ]] || continue
    d=$(dirname "$f")
    while [[ $d != . && $d != / ]]; do
      if [[ -f $root/$d/kustomization.yaml || -f $wt/$d/kustomization.yaml ]]; then
        dirs+=("$d")
        break
      fi
      d=$(dirname "$d")
    done
  done <<<"$changed"
  if ((${#dirs[@]})); then
    mapfile -t dirs < <(printf '%s\n' "${dirs[@]}" | sort -u)
  fi
fi

fail=0

if ((${#dirs[@]} == 0)); then
  echo "No kustomization directories affected."
else
  echo "Kustomization directories to check: ${#dirs[@]}"
fi

for d in "${dirs[@]}"; do
  echo
  echo "=== $d ==="
  key=${d//\//__}
  out_branch="$tmp/$key.branch.yaml"
  out_base="$tmp/$key.base.yaml"

  base_ok=false
  base_exists=false
  [[ -f $wt/$d/kustomization.yaml ]] && base_exists=true
  if [[ -f $wt/$d/kustomization.yaml ]] && kustomize build "$wt/$d" >"$out_base" 2>"$tmp/base.err"; then
    base_ok=true
  fi

  if [[ ! -f $root/$d/kustomization.yaml ]]; then
    echo "kustomization removed on this branch; nothing to build."
    continue
  fi

  if ! kustomize build "$root/$d" >"$out_branch" 2>"$tmp/branch.err"; then
    if $base_ok || ! $base_exists; then
      echo "FAIL: kustomize build fails on the branch (it worked on the base, or the directory is new):"
      sed 's/^/  /' "$tmp/branch.err"
      fail=1
    else
      echo "WARN: kustomize build fails on the branch and did not work on the base either:"
      sed 's/^/  /' "$tmp/branch.err"
    fi
    continue
  fi

  # SOPS-encrypted documents carry a top-level `sops` key no schema allows; skip them.
  if ! yq 'select(has("sops") | not)' "$out_branch" >"$out_branch.filtered" 2>"$tmp/kc.out"; then
    echo "FAIL: could not filter SOPS documents from the rendered output:"
    sed 's/^/  /' "$tmp/kc.out"
    fail=1
  elif ! kubeconform -strict -ignore-missing-schemas -summary - <"$out_branch.filtered" >"$tmp/kc.out" 2>&1; then
    echo "FAIL: kubeconform:"
    sed 's/^/  /' "$tmp/kc.out"
    fail=1
  else
    echo "kubeconform: $(tail -n1 "$tmp/kc.out")"
  fi

  if ! $base_ok; then
    echo "Rendered difference: new kustomization (no build on the base); $(grep -c '^kind:' "$out_branch" || true) resources rendered."
  elif diff -u --label "base/$d" --label "branch/$d" "$out_base" "$out_branch" >"$tmp/d.diff"; then
    echo "rendered output identical"
  else
    cat "$tmp/d.diff"
  fi
done

# --- shellcheck on changed shell scripts ---
echo
sh_files=()
while IFS= read -r f; do
  [[ $f == *.sh && -f $f ]] && sh_files+=("$f")
done <<<"$changed"
if ((${#sh_files[@]})); then
  echo "=== shellcheck -S warning (${#sh_files[@]} files) ==="
  if shellcheck -S warning "${sh_files[@]}"; then
    echo "shellcheck: clean"
  else
    fail=1
  fi
else
  echo "No shell scripts to check."
fi

echo
if ((fail)); then
  echo "validate: FAILED"
  exit 1
fi
echo "validate: OK"
