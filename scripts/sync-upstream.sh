#!/bin/bash
# Bring upstream (sw33tLie/macshot) into this fork on a tested branch.
#
#   scripts/sync-upstream.sh             fetch upstream, fast-forward the fork's main
#                                        mirror, merge upstream/main into a new sync
#                                        branch made from production-ready, and run the
#                                        tests there
#   scripts/sync-upstream.sh --no-push   leave origin's main alone (no GitHub write)
#   scripts/sync-upstream.sh --no-tests  merge, but leave the tests to you
#
# Branch model (docs/fork.md): main is an exact fast-forward mirror of
# upstream's main. production-ready is the fork's default branch, upstream
# plus the fork's own commits, and is only ever updated by merging a
# sync/upstream-<DD-MM-YY> branch through a pull request, so fork CI runs on
# it first. It is never rebased and sync pull requests are never squashed:
# keeping upstream's commits as they are is what keeps the next sync small.
#
# Git only. It refuses to run with uncommitted changes and never rebases,
# resets or force-pushes. What it changes: the upstream remote (fetch only:
# push URL disabled, no tags), refs/remotes/*, origin's main and the local
# main branch (fast-forwards only), and the new sync branch and worktree in
# ~/Developer/worktrees/<repository>/ (MACSHOT_WORKTREE_ROOT overrides that).
set -euo pipefail

upstream_url=https://github.com/sw33tLie/macshot.git
base=production-ready

usage() {
  awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "${BASH_SOURCE[0]}"
}
die() { printf 'sync-upstream: %s\n' "$*" >&2; exit 1; }
step() { printf '\n== %s\n' "$*"; }
ref_exists() { git rev-parse --verify --quiet "$1^{commit}" >/dev/null; }

# Fetch-only upstream remote that never brings in upstream's release tags
# (a pushed tag would match the release workflow's trigger).
configure_upstream_remote() {
  local url
  if url=$(git remote get-url upstream 2>/dev/null); then
    case $url in
      https://github.com/sw33tLie/macshot|https://github.com/sw33tLie/macshot.git) ;;
      git@github.com:sw33tLie/macshot.git|ssh://git@github.com/sw33tLie/macshot.git) ;;
      *) die "remote 'upstream' is $url, not sw33tLie/macshot; fix or remove it first" ;;
    esac
  else
    git remote add upstream "$upstream_url"
  fi
  if [[ $(git config --get remote.upstream.pushurl || true) != DISABLED* ]]; then
    git config remote.upstream.pushurl DISABLED-do-not-push-upstream
  fi
  git config remote.upstream.tagOpt --no-tags
}

# owner/repo of origin on GitHub, for the gh commands printed at the end.
origin_slug() {
  git remote get-url origin 2>/dev/null \
    | sed -nE 's#^(https://github\.com/|git@github\.com:|ssh://git@github\.com/)([^/]+/[^/]+)$#\2#p' \
    | sed 's/\.git$//'
}

update_main_mirror() { # <push 0|1>
  step "Mirror: main = upstream/main ($(git rev-parse --short upstream/main))"
  if (( $1 )); then
    if ! ref_exists origin/main || git merge-base --is-ancestor origin/main upstream/main; then
      if ref_exists origin/main && [[ "$(git rev-parse origin/main)" == "$(git rev-parse upstream/main)" ]]; then
        echo "origin/main is already up to date."
      else
        # A plain push: GitHub refuses anything but a fast-forward.
        git push origin "upstream/main:refs/heads/main"
      fi
    else
      die "origin/main has commits that upstream/main doesn't. main must mirror upstream, so nothing was pushed; see git log upstream/main..origin/main"
    fi
  else
    echo "Left origin/main alone (--no-push)."
  fi
  if ref_exists refs/heads/main; then
    if git merge-base --is-ancestor main upstream/main; then
      # Refuses when main is checked out in some worktree; that's fine.
      git fetch --quiet . "upstream/main:main" 2>/dev/null \
        || echo "Local main is checked out somewhere; update it there with: git merge --ff-only upstream/main"
    else
      echo "Warning: local main has commits upstream/main doesn't; left alone."
    fi
  fi
}

preview_conflicts() {
  step "Conflict preview"
  local output status=0
  output=$(git merge-tree --write-tree --name-only --no-messages "$base" upstream/main) || status=$?
  case $status in
    0) echo "upstream/main merges into $base without conflicts." ;;
    1) echo "These files will conflict:"
       printf '%s\n' "$output" | sed -n '2,$s/^/  /p' ;;
    *) die "git merge-tree failed (status $status); git 2.38 or later is needed" ;;
  esac
}

main() {
  local push=1 tests=1 arg
  for arg in "$@"; do
    case $arg in
      --no-push) push=0 ;;
      --no-tests) tests=0 ;;
      -h|--help) usage; return 0 ;;
      *) die "unknown option: $arg (see --help)" ;;
    esac
  done

  cd "$(dirname "${BASH_SOURCE[0]}")/.."
  [[ -z $(git status --porcelain) ]] || die "this working tree has uncommitted changes; commit or stash them first"
  ref_exists "refs/heads/$base" || die "there is no local $base branch"

  configure_upstream_remote
  step "Fetching upstream and origin"
  git fetch --no-tags upstream main
  git fetch --no-tags origin
  if ref_exists "origin/$base" && ! git merge-base --is-ancestor "origin/$base" "$base"; then
    die "$base lacks commits that origin/$base has; bring it up to date first (git merge --ff-only origin/$base where it is checked out)"
  fi

  local incoming
  incoming=$(git rev-list --count "$base..upstream/main")
  step "Upstream commits not in $base: $incoming"
  git log --oneline --no-decorate -n 200 "$base..upstream/main"

  update_main_mirror "$push"
  if (( incoming == 0 )); then
    echo
    echo "$base already contains upstream/main. Nothing to merge."
    return 0
  fi
  preview_conflicts

  local stamp branch primary root worktree upstream_short
  stamp=$(date +%d-%m-%y)
  branch="sync/upstream-$stamp"
  primary=$(git worktree list --porcelain | sed -n '1s/^worktree //p')
  root=${MACSHOT_WORKTREE_ROOT:-$HOME/Developer/worktrees/$(basename "$primary")}
  worktree="$root/sync-upstream-$stamp"
  upstream_short=$(git rev-parse --short upstream/main)
  if ref_exists "refs/heads/$branch"; then
    die "branch $branch already exists (an earlier sync today?); finish it, or remove it with: git worktree remove \"$worktree\" && git branch -D $branch"
  fi
  if [[ -e $worktree ]]; then
    die "$worktree already exists"
  fi

  step "Merging upstream/main into $branch"
  mkdir -p "$root"
  git worktree add -b "$branch" "$worktree" "$base"
  if ! git -C "$worktree" merge --no-ff --no-edit \
      -m "Merge upstream sw33tLie/macshot main ($upstream_short) into $base" upstream/main; then
    cat <<EOF

The merge stopped on conflicts in $worktree.
Resolve them there, keeping the fork's build and signing changes and
upstream's fixes (Localizable.strings files merge as a union), then:
  git -C "$worktree" add <files> && git -C "$worktree" merge --continue
  (cd "$worktree" && scripts/run-tests.sh && scripts/run-tests.sh --offline)
EOF
    return 1
  fi
  if grep -nE 'DEVELOPMENT_TEAM = [A-Z0-9]{10};' "$worktree/macshot.xcodeproj/project.pbxproj"; then
    echo "Warning: upstream pinned a development team again (lines above). Set it to \"\" in"
    echo "the sync branch, or Cmd+R and BuildConfigurationTests fail."
  fi

  local tests_passed=1
  if (( tests )); then
    step "Tests"
    (cd "$worktree" && scripts/run-tests.sh) || tests_passed=0
    step "Tests (offline variant)"
    (cd "$worktree" && scripts/run-tests.sh --offline) || tests_passed=0
  fi

  local slug
  slug=$(origin_slug)
  step "Next"
  if (( ! tests )); then
    echo "Run the tests first: (cd \"$worktree\" && scripts/run-tests.sh && scripts/run-tests.sh --offline)"
  elif (( ! tests_passed )); then
    echo "Tests failed: fix them on $branch in $worktree before opening the pull request."
  fi
  cat <<EOF
1. Push the branch and open a pull request into $base (fork CI runs on it):
     git -C "$worktree" push -u origin $branch
     gh pr create --repo ${slug:-<owner>/<repo>} --base $base --head $branch --fill
2. Merge it with "Create a merge commit", never squash or rebase.
3. Update the installed app from the checkout that has $base:
     git -C "$primary" pull --ff-only && "$primary/scripts/build-local.sh"
4. Clean up: git worktree remove "$worktree" && git branch -d $branch
EOF
  (( tests_passed ))
}

main "$@"
