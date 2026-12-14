#!/usr/bin/env bash
# Deploys the Worker with the deployment's private values passed as --var, so they never live in
# the (public) repo. Run it from a clean develop worktree, after applying any new D1 migrations:
#
#   git worktree add ../deploy develop && cd ../deploy/web && npm ci && npm run build
#   cd ../worker && npm ci --legacy-peer-deps && ./scripts/deploy.sh
#
# Values come from $DEPLOY_ENV, else ~/.config/tifftok/deploy.env, else worker/.deploy.env
# (gitignored). See .deploy.env.example for the keys. Extra arguments go to `wrangler deploy`.
set -euo pipefail
cd "$(dirname "$0")/.."

env_file="${DEPLOY_ENV:-}"
if [ -z "$env_file" ]; then
  for f in "$HOME/.config/tifftok/deploy.env" ".deploy.env"; do
    if [ -f "$f" ]; then env_file="$f"; break; fi
  done
fi
if [ -z "$env_file" ] || [ ! -f "$env_file" ]; then
  echo "No deploy env file. Copy worker/.deploy.env.example to ~/.config/tifftok/deploy.env and fill it in." >&2
  exit 1
fi

set -a
# shellcheck disable=SC1090
. "$env_file"
set +a

required=(ACCESS_TEAM_DOMAIN ACCESS_AUD)
optional=(VAPID_SUBJECT NOTIFY_EMAILS NOTIFY_FROM APP_URL)
args=()
for key in "${required[@]}"; do
  value="${!key:-}"
  if [ -z "$value" ]; then
    echo "$key is empty in $env_file; refusing to deploy without Access configured." >&2
    exit 1
  fi
  args+=(--var "$key:$value")
done
for key in "${optional[@]}"; do
  value="${!key:-}"
  if [ -n "$value" ]; then args+=(--var "$key:$value"); fi
done

echo "Deploying with values from $env_file (${#args[@]} flags; values not printed)."
exec npx wrangler deploy "${args[@]}" "$@"
