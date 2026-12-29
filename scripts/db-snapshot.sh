#!/bin/bash
# Saves the whole database under a name, and puts it back later, for example to repeat a
# test without importing again. Snapshots are kept in DATA_DIR/db-snapshots.
#
#   ./scripts/db-snapshot.sh save NAME      # save the database as it is now
#   ./scripts/db-snapshot.sh restore NAME   # go back to NAME; later changes are lost
#   ./scripts/db-snapshot.sh list
#   ./scripts/db-snapshot.sh delete NAME
#
# Save and restore stop everything first, and afterwards start what was running before:
# Siebel and the database, or only the database. A snapshot contains the real data.
export MSYS_NO_PATHCONV=1
set -euo pipefail
cd "$(dirname "$0")/.."
set -a; source .env; set +a

usage() { sed -n '2,11s/^# \{0,1\}//p' "$0"; exit 1; }
fail() { echo "ERROR: $1" >&2; exit 1; }

ACTION="${1:-}"
NAME="${2:-}"
LIVE="${ORACLE_DATA_DIR:-./oracle-data}"
LIVE="${LIVE%/}"
STORE="${DATA_DIR:-./data}/db-snapshots"
SNAP="${STORE}/${NAME}"
case "$ACTION" in
    list) ;;
    save|restore|delete) [[ "$NAME" =~ ^[A-Za-z0-9_][A-Za-z0-9_-]*$ ]] || usage ;;
    *) usage ;;
esac

sudo -v
exists() { sudo test -e "$1"; }
confirm() {
    local answer
    read -rp "$1 Type yes to continue: " answer
    [ "$answer" = yes ] || { echo "Nothing was changed."; exit 1; }
}

if [ "$ACTION" = list ]; then
    exists "$STORE" || { echo "No snapshots yet."; exit 0; }
    # .part is a save that did not finish, so it cannot be restored.
    sudo find "$STORE" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort | while IFS= read -r s; do
        note=$(sudo cat "${STORE}/${s}/.snapshot" 2>/dev/null || true)
        [[ "$s" != *.part ]] || note="unfinished, safe to delete"
        printf '%8s  %-24s %s\n' "$(sudo du -sh "${STORE}/${s}" | cut -f1)" "$s" "$note"
    done
    df -h "$STORE" | awk 'NR == 2 { print $4 " free" }'
    exit 0
fi

if [ "$ACTION" = delete ]; then
    # A name left over from an unfinished save is listed as NAME.part.
    exists "$SNAP" || exists "${SNAP}.part" || fail "there is no snapshot called ${NAME}"
    confirm "This deletes the snapshot ${NAME}. The running database is not affected."
    sudo rm -rf "${SNAP:?}" "${SNAP:?}.part"
    echo "==> Deleted ${NAME}"
    exit 0
fi

command -v rsync > /dev/null || fail "rsync is not installed. On Oracle Linux: sudo dnf install rsync"
exists "${LIVE}/ORCLCDB" || [ "$ACTION" = restore ] || fail "there is no database in ${LIVE}"

if [ "$ACTION" = save ]; then
    ! exists "$SNAP" || fail "${NAME} already exists. Choose another name, or delete it first."
    sudo mkdir -p "$STORE"
    sudo chmod 700 "$STORE"
    sudo rm -rf "${SNAP:?}.part"
    need=$(sudo du -s -B1 "$LIVE" | cut -f1)
    free=$(df --output=avail -B1 "$STORE" | tail -1)
    [ "$free" -gt "$((need + 2000000000))" ] \
        || fail "the snapshot needs $((need / 1000000000)) GB, but only $((free / 1000000000)) GB is free in ${STORE}"
    echo "==> Saving $((need / 1000000000)) GB. The database is down until this finishes."
else
    exists "${SNAP}/.snapshot" || fail "there is no finished snapshot called ${NAME}. See: ./scripts/db-snapshot.sh list"
    exists "${SNAP}/ORCLCDB" || fail "${SNAP} does not contain a database"
    mkdir -p "$LIVE" 2>/dev/null || sudo mkdir -p "$LIVE"
    confirm "This replaces the database with ${NAME} ($(sudo cat "${SNAP}/.snapshot")). Every change since then is lost."
fi

# Keep sudo fresh, because a large copy can take longer than it lasts.
while sleep 60 && kill -0 $$ 2>/dev/null && sudo -n -v 2>/dev/null; do :; done > /dev/null 2>&1 &
KEEPALIVE=$!
trap 'kill $KEEPALIVE 2>/dev/null || true' EXIT

running() { [ -n "$(docker ps -q --filter "name=^${1}\$")" ]; }
siebel_was_up=false
if running "$MDE_HOSTNAME" && docker compose exec -T mde pgrep -f '[s]iebsvc.*siebsrvr' > /dev/null 2>&1; then
    siebel_was_up=true
fi

start_again() {
    if [ "$siebel_was_up" = true ]; then
        ./scripts/restart.sh
        return
    fi
    echo "==> Starting the database"
    docker compose start oracle19c
    ./scripts/block-outbound.sh
    local waited=0
    until docker compose exec -T -e ORACLE_SID=ORCLCDB -e ORACLE_PDB_SID=ORCLPDB1 oracle19c bash -c \
        'echo "select open_mode from v\$pdbs;" | timeout 30 sqlplus -s / as sysdba' 2>/dev/null | grep -q 'READ WRITE'; do
        [ "$waited" -lt 1200 ] || fail "the database did not open. See: docker compose logs --tail 50 oracle19c"
        sleep 5; waited=$((waited + 5))
    done
    echo "    Database open. Siebel was not running before, so it was not started."
}

echo "==> Stopping everything"
./scripts/stop.sh
# Files copied while Oracle is writing to them are useless.
! running "$DB_HOST" || fail "the database container is still running, so nothing was copied"

copy() { sudo rsync -aXS --delete --exclude=/lost+found "$@"; }
if [ "$ACTION" = save ]; then
    echo "==> Copying the database"
    if copy --exclude=/.snapshot "${LIVE}/" "${SNAP}.part/"; then
        date '+saved %Y-%m-%d %H:%M' | sudo tee "${SNAP}.part/.snapshot" > /dev/null
        sudo mv "${SNAP}.part" "$SNAP"
        echo "==> Saved as ${NAME}"
    else
        sudo rm -rf "${SNAP:?}.part"
        echo "ERROR: the copy failed, so there is no snapshot. The database itself is unchanged." >&2
        start_again
        exit 1
    fi
else
    echo "==> Copying ${NAME} back"
    copy --exclude=/.snapshot "${SNAP}/" "${LIVE}/" \
        || fail "the copy failed and the database is incomplete. It was not started. Run the same command again."
    echo "==> Restored ${NAME}"
fi
start_again
