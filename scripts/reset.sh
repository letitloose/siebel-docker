#!/bin/bash
# Destroy all runtime state and rebuild the environment from scratch.
# Use this to verify the full setup process is repeatable, or to start
# from a fresh database after updating the dump file.
#
# What it destroys:
#   - Oracle data directory (the entire database)
#   - MDE container writable layer (gtwysrvr + bootstrap state)
#
# What it preserves:
#   - Docker images (expensive to rebuild — pass --rebuild-images to force)
#   - Dump files in data/dumps/
#   - siebel-volumes/ (SFS file shares, webroot)
#
# Usage:
#   ./scripts/reset.sh                  # wipe state, rebuild env
#   ./scripts/reset.sh --rebuild-images # also force-rebuild Docker images
#
export MSYS_NO_PATHCONV=1
set -euo pipefail

cd "$(dirname "$0")/.."
set -a; source .env; set +a

REBUILD_IMAGES=false
for arg in "$@"; do
    case "$arg" in
        --rebuild-images) REBUILD_IMAGES=true ;;
        *) echo "Unknown argument: $arg"; exit 1 ;;
    esac
done

ORACLE_DATA="${ORACLE_DATA_DIR:-./oracle-data}"

echo "==> Stopping and removing all containers (clears MDE bootstrap state)"
docker compose down

echo "==> Wiping Oracle data directory: ${ORACLE_DATA}"
# Empty the directory rather than remove it: on OCI it is a mount point.
if [ -d "${ORACLE_DATA}" ]; then
    sudo find "${ORACLE_DATA}" -mindepth 1 -delete
fi

echo "==> Done. Starting fresh environment..."
echo ""

if [ "$REBUILD_IMAGES" = true ]; then
    export BUILD_NO_CACHE=1
fi

exec ./scripts/start.sh
