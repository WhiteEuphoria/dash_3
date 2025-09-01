#!/usr/bin/env bash
set -euo pipefail

# Fast SSH deploy for this project (Laravel + Vite assets)
# - Uses rsync over SSH
# - Optional remote post-deploy steps
#
# Configure via environment or .deploy.env next to this script.
# Required: DEPLOY_HOST (user@host), DEPLOY_PATH (absolute path on server)
# Optional: DEPLOY_PORT (default 22), DEPLOY_FAST=1 to skip composer/npm on server

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")"/.. && pwd)"
cd "$ROOT_DIR"

# Load .deploy.env if present
if [[ -f .deploy.env ]]; then
  # shellcheck disable=SC1091
  source .deploy.env
fi

DEPLOY_HOST=${DEPLOY_HOST:-}
DEPLOY_PATH=${DEPLOY_PATH:-}
DEPLOY_PORT=${DEPLOY_PORT:-22}
DEPLOY_FAST=${DEPLOY_FAST:-1}

if [[ -z "${DEPLOY_HOST}" || -z "${DEPLOY_PATH}" ]]; then
  echo "[deploy] Please set DEPLOY_HOST and DEPLOY_PATH (or create .deploy.env)." >&2
  echo "Example .deploy.env:\nDEPLOY_HOST=user@your-server\nDEPLOY_PORT=22\nDEPLOY_PATH=/var/www/dash_3\nDEPLOY_FAST=1" >&2
  exit 1
fi

echo "[deploy] Host=$DEPLOY_HOST Port=$DEPLOY_PORT Path=$DEPLOY_PATH Fast=$DEPLOY_FAST"

# Ensure target path exists
ssh -p "$DEPLOY_PORT" "$DEPLOY_HOST" "mkdir -p '$DEPLOY_PATH'"

# Default rsync excludes (safe & fast). Adjust as needed in .deploy.env via RSYNC_EXCLUDES
RSYNC_EXCLUDES=(
  ".git/"
  "node_modules/"
  "storage/framework/cache/"
  "storage/logs/"
  "storage/debugbar/"
  ".env"                # keep server .env intact
)

# If custom excludes provided, override
if [[ -n "${RSYNC_EXCLUDES:-}" ]]; then
  # Space-separated list in env -> array
  read -r -a RSYNC_EXCLUDES <<< "$RSYNC_EXCLUDES"
fi

RSYNC_ARGS=(-az --delete --info=progress2 -e "ssh -p $DEPLOY_PORT")
for ex in "${RSYNC_EXCLUDES[@]}"; do RSYNC_ARGS+=(--exclude "$ex"); done

# In FAST mode, include vendor to avoid composer install on server
if [[ "$DEPLOY_FAST" == "1" ]]; then
  echo "[deploy] FAST mode: vendor/ will be synced."
else
  RSYNC_ARGS+=(--exclude "vendor/")
fi

echo "[deploy] Syncing files…"
rsync "${RSYNC_ARGS[@]}" ./ "$DEPLOY_HOST:$DEPLOY_PATH/"

echo "[deploy] Running remote post-deploy steps…"
REMOTE_CMDS=$(cat <<'REMOTE'
set -e
cd "$DEPLOY_PATH"
if [[ "$DEPLOY_FAST" != "1" ]]; then
  if command -v composer >/dev/null 2>&1; then
    composer install --no-dev --prefer-dist -o --ansi
  fi
fi
php -r "file_exists('.env') || copy('.env.example','.env');" || true
php artisan key:generate --ansi || true
php artisan migrate --force --ansi || true
php artisan storage:link --ansi || true
php artisan optimize --ansi || true
chmod -R ug+rw bootstrap/cache storage || true
REMOTE
)

# Pass variables into remote context
ssh -p "$DEPLOY_PORT" "$DEPLOY_HOST" \
  DEPLOY_PATH="$DEPLOY_PATH" DEPLOY_FAST="$DEPLOY_FAST" "bash -s" <<< "$REMOTE_CMDS"

echo "[deploy] Done."

