
#!/bin/bash
set -euo pipefail

CONTAINER="rvsh-ocsdb"
DB_NAME="ocsweb"
DB_USER="ocs"

echo "================================"
echo "   OCS MYSQL DATABASE SETUP"
echo "================================"

# 1. Check MySQL container
if ! docker inspect "$CONTAINER" >/dev/null 2>&1; then
    echo "[ERROR] OCS database container not found."
    exit 1
fi

# 2. Wait for MySQL
echo "[1/3] Waiting for MySQL..."

until docker exec "$CONTAINER" \
    mysqladmin ping -h localhost --silent >/dev/null 2>&1
do
    sleep 2
done

# 3. Check existing database tables
echo "[2/3] Checking OCS database..."

TABLE_COUNT=$(docker exec "$CONTAINER" sh -c \
    'mysql -u"$MYSQL_USER" -p"$MYSQL_PASSWORD" "$MYSQL_DATABASE" -Nse \
    "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema=DATABASE();"')

if [ "$TABLE_COUNT" -gt 0 ]; then
    echo "[INFO] OCS database already contains tables."
    echo "[INFO] Skipping initialization."
else
    echo "[INFO] OCS database is empty."
    echo "[INFO] OCS schema initialization is required."
    echo "[ACTION] Run the OCS installation process."
fi

echo "[3/3] Database check completed."
echo "================================"
