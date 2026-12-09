#!/usr/bin/env bash
set -euo pipefail

case "$POLICY" in
  auto|restore-only|trusted|pull-request|disabled) ;;
  *) echo "::error::Invalid Rust cache policy: $POLICY" >&2; exit 1 ;;
esac
case "$ENABLED" in
  true|false) ;;
  *) echo "::error::Invalid Rust cache flag: $ENABLED" >&2; exit 1 ;;
esac

restore=false
save=false
if [[ "$ENABLED" == true && "$POLICY" != disabled ]]; then
  restore=true
  # The PR cache is scoped by GitHub to its synthetic merge ref. Never
  # authorize writes from pull_request_target or from an arbitrary branch.
  if [[ "$EVENT" == pull_request && "$REF" =~ ^refs/pull/[0-9]+/merge$ &&
        -n "$REPOSITORY" && "$HEAD_REPOSITORY" == "$REPOSITORY" &&
        ( "$POLICY" == auto || "$POLICY" == pull-request ) ]]; then
    save=true
  elif [[ -n "$DEFAULT_BRANCH" && "$REF" == "refs/heads/$DEFAULT_BRANCH" ]]; then
    if [[ "$POLICY" == auto && "$EVENT" == push ]]; then
      save=true
    elif [[ "$POLICY" == trusted &&
            ( "$EVENT" == push || "$EVENT" == schedule || "$EVENT" == workflow_dispatch ) ]]; then
      save=true
    fi
  fi
fi
printf 'restore=%s\nsave=%s\n' "$restore" "$save" >> "$GITHUB_OUTPUT"
printf 'Rust cache policy: %s (restore=%s, save=%s)\n' "$POLICY" "$restore" "$save"
