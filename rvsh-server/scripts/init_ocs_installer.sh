#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"

OCS_FILE="$PROJECT_DIR/docker/install.php"
CONTAINER="rvsh-ocs"
DEST="/usr/share/ocsinventory-reports/ocsreports/install.php"

if [ ! -f "$OCS_FILE" ]; then
    echo "[ERROR] install.php not found!"
    exit 1
fi

echo "[RVSH] Copying OCS installer..."

docker cp "$OCS_FILE" "$CONTAINER:$DEST"

docker exec "$CONTAINER" chown www-data:www-data "$DEST"
docker exec "$CONTAINER" chmod 644 "$DEST"

echo "[RVSH] OCS installer copied successfully."
