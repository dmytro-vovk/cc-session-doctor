#!/usr/bin/env bash
# Publishes site/ as the Cloudflare Worker "cc-session-monitor" (static assets).
# Deploys from main with site/ committed, so what's live is always a commit.
# Needs `npx wrangler login` once and a [[routes]] domain in wrangler.toml.
# Pass --dry-run to check without uploading.
set -euo pipefail
cd "$(dirname "$0")/.."
DRY=0; [ "${1:-}" = "--dry-run" ] && DRY=1

if ! grep -q '^\[\[routes\]\]' wrangler.toml; then
  echo "!! no [[routes]] domain in wrangler.toml; choose one before deploying." >&2
  [ "$DRY" = 1 ] || exit 1
fi
BRANCH="$(git rev-parse --abbrev-ref HEAD)"
if [ "$DRY" = 0 ] && [ "$BRANCH" != "main" ]; then
  echo "!! on '$BRANCH', not main; deploy from main (or pass --dry-run)." >&2
  exit 1
fi
if [ -n "$(git status --porcelain -- site wrangler.toml)" ]; then
  echo "!! site/ has uncommitted changes; commit them first so the deploy matches a commit." >&2
  git status --short -- site wrangler.toml >&2
  exit 1
fi
if [ "$DRY" = 1 ]; then echo "==> dry run: not uploading"; exit 0; fi
npx -y wrangler@4 deploy --message "$(git rev-parse --short HEAD) $(git log -1 --format=%s)"
