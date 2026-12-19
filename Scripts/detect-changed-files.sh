#!/usr/bin/env bash
#
# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT
#

set -euo pipefail

is_commit() {
  [[ "$1" =~ ^[0-9a-f]{40}$ ]] && [ "$(git cat-file -t "$1" 2>/dev/null)" = "commit" ]
}

# A failed ancestry lookup (exit > 1) is not evidence of non-ancestry.
not_ancestor() {
  if git merge-base --is-ancestor "$1" "$2"; then
    return 1
  else
    [ "$?" -eq 1 ]
  fi
}

merge_parents() {
  local parents merge first second remaining
  parents="$(git rev-list --parents -n 1 "$1")" || return 1
  read -r merge first second remaining <<< "$parents" || return 1
  [ "$merge" = "$1" ] && [ "$first" != "$second" ] && [ -z "$remaining" ] || return 1
  is_commit "$first" && is_commit "$second" && not_ancestor "$second" "$first" || return 1
  printf '%s %s\n' "$first" "$second"
}

first_parent_contains() {
  # A trunk commit must be on the fetched branch's first-parent history.
  # Let grep consume the whole stream so pipefail also detects an incomplete history.
  [ "$1" = "$2" ] || git rev-list --first-parent "$2" | grep -Fx "$1" >/dev/null
}

verify_stack_parent() {
  local trunk="$1" event_base="$2" upper_head="$3"
  local position="${GROVE_CI_STACK_POSITION:-}"
  local stack_ref="${GROVE_CI_STACK_BASE_REF:-}"
  local stack_base="${GROVE_CI_STACK_BASE_SHA:-}"
  local remote_ref="refs/remotes/origin/$stack_ref"
  local tip trunk_history parents first second expected="$event_base"

  # Bound the parsed integer before shell arithmetic. Use only the already fetched remote ref.
  [[ "$position" =~ ^[1-9][0-9]{0,8}$ ]] && [ -n "$stack_ref" ] || return 1
  is_commit "$stack_base" && git check-ref-format "refs/heads/$stack_ref" || return 1
  if git symbolic-ref -q "$remote_ref" >/dev/null; then
    return 1
  else
    [ "$?" -eq 1 ] || return 1
  fi
  tip="$(git show-ref --verify --hash "$remote_ref")" || return 1
  is_commit "$tip" || return 1
  trunk_history="$(git rev-list --first-parent "$tip")" || return 1

  if [ "$position" = "1" ]; then
    first_parent_contains "$event_base" "$trunk" || return 1
  fi
  # Walk exactly the preceding layers. The immediate prior merge must name the event's raw base;
  # earlier raw heads must be ancestors of their successive raw heads.
  while [ "$position" -gt 1 ]; do
    # Reaching the attested trunk early contradicts the reported stack position.
    if grep -Fxq "$trunk" <<< "$trunk_history"; then
      return 1
    fi
    parents="$(merge_parents "$trunk")" || return 1
    read -r first second <<< "$parents" || return 1
    [ -z "$expected" ] || [ "$second" = "$expected" ] || return 1
    git merge-base --is-ancestor "$second" "$upper_head" || return 1
    trunk="$first"
    upper_head="$second"
    expected=""
    position=$((position - 1))
  done
  grep -Fxq "$trunk" <<< "$trunk_history" || return 1
  first_parent_contains "$stack_base" "$trunk" || return 1
  git merge-base --is-ancestor "$stack_base" "$upper_head"
}

pr_base() {
  local checkout parents first_parent second_parent
  local event_base="${GROVE_CI_PR_BASE_SHA:-}"
  local event_head="${GROVE_CI_PR_HEAD_SHA:-}"
  local event_merge="${GITHUB_SHA:-}"

  [[ "${GITHUB_REF:-}" =~ ^refs/pull/[0-9]+/merge$ ]] || return 1
  [ "$(git rev-parse --is-shallow-repository)" = "false" ] || return 1
  is_commit "$event_merge" && is_commit "$event_head" && is_commit "$event_base" || return 1
  checkout="$(git rev-parse --verify HEAD)" || return 1
  [ "$checkout" = "$event_merge" ] || return 1
  parents="$(merge_parents "$checkout")" || return 1
  read -r first_parent second_parent <<< "$parents" || return 1
  [ "$second_parent" = "$event_head" ] || return 1

  case "${GROVE_CI_STACK_PRESENT:-}" in
    true)
      verify_stack_parent "$first_parent" "$event_base" "$event_head" || return 1
      ;;
    false)
      [ -z "${GROVE_CI_STACK_POSITION:-}${GROVE_CI_STACK_BASE_REF:-}${GROVE_CI_STACK_BASE_SHA:-}" ] || return 1
      [ "$first_parent" = "$event_base" ] || return 1
      ;;
    *)
      return 1
      ;;
  esac
  # The two-tree diff includes the current layer's merge resolutions.
  printf '%s\n' "$first_parent"
}

BASE_SHA=""
if [ "${GROVE_CI_RUN_ALL:-}" = "true" ]; then
  echo "__ALL__" > changed.txt
elif [ "${GITHUB_EVENT_NAME:-}" = "pull_request" ]; then
  if BASE_SHA="$(pr_base)" && git diff --name-only "$BASE_SHA" "$GITHUB_SHA" > changed.txt; then
    echo "Using verified pull request merge parent $BASE_SHA"
  else
    echo "::warning::Could not verify the pull request merge baseline or diff; testing every package."
    BASE_SHA=""
    echo "__ALL__" > changed.txt
  fi
elif [ "${GITHUB_REF:-}" != "refs/heads/${GROVE_CI_DEFAULT_BRANCH:-}" ]; then
  # A branch is measured against where it left the default branch, so its first push, a
  # force-push and a rebase all schedule what the branch changes.
  git fetch --no-tags origin "$GROVE_CI_DEFAULT_BRANCH"
  BASE_SHA="$(git merge-base "origin/$GROVE_CI_DEFAULT_BRANCH" HEAD || true)"
  if [ -n "$BASE_SHA" ]; then
    git diff --name-only "$BASE_SHA...HEAD" > changed.txt
  else
    echo "__ALL__" > changed.txt
  fi
elif [ -n "${GROVE_CI_BEFORE_SHA:-}" ] && [ "$GROVE_CI_BEFORE_SHA" != "0000000000000000000000000000000000000000" ] \
    && git cat-file -e "$GROVE_CI_BEFORE_SHA^{commit}" 2>/dev/null; then
  BASE_SHA="$GROVE_CI_BEFORE_SHA"
  git diff --name-only "$BASE_SHA" "$GITHUB_SHA" > changed.txt
else
  echo "__ALL__" > changed.txt
fi

echo "base_sha=$BASE_SHA" >> "$GITHUB_OUTPUT"
if grep -Eq '^Package(@[^/]*)?\.swift$' changed.txt; then
  echo "manifest_changed=true" >> "$GITHUB_OUTPUT"
else
  echo "manifest_changed=false" >> "$GITHUB_OUTPUT"
fi
if grep -Fxq "packages.toml" changed.txt; then
  echo "packages_changed=true" >> "$GITHUB_OUTPUT"
else
  echo "packages_changed=false" >> "$GITHUB_OUTPUT"
fi
if grep -Fxq "Tests/UITestProjects.toml" changed.txt; then
  echo "ui_test_projects_changed=true" >> "$GITHUB_OUTPUT"
else
  echo "ui_test_projects_changed=false" >> "$GITHUB_OUTPUT"
fi
echo "Changed files:"
cat changed.txt
