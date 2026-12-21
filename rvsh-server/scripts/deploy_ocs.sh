#!/usr/bin/env bash
# =============================================================================
#  scripts/deploy_ocs.sh — déploie OCS Inventory (Docker Compose) sur hostroot
#  Idempotent : réutilise le .env existant et les volumes persistants.
#  Usage : sudo ./deploy_ocs.sh [up|down|status]
# =============================================================================
set -euo pipefail

HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
RVSH_HOME=$(dirname "$HERE")
COMPOSE_DIR="$RVSH_HOME/docker"
ENV_FILE="$COMPOSE_DIR/.env"
CONF="$RVSH_HOME/config/rvsh-server.conf"

[[ $EUID -eq 0 ]] || { echo "À lancer en root (sudo)." >&2; exit 1; }
command -v docker >/dev/null || { echo "Docker absent : lancer install_deps.sh --with-docker" >&2; exit 1; }

gen_pass() { openssl rand -base64 32 | tr -dc 'A-Za-z0-9' | head -c 24; }

compose() { docker compose --project-name rvsh-ocs --env-file "$ENV_FILE" -f "$COMPOSE_DIR/docker-compose.yml" "$@"; }

case ${1:-up} in
    up)
        if [[ ! -f $ENV_FILE ]]; then
            umask 077
            cat > "$ENV_FILE" <<EOF
# Généré par deploy_ocs.sh le $(date '+%F %T') — ne pas versionner
OCS_DB_ROOT_PASS=$(gen_pass)
OCS_DB_PASS=$(gen_pass)
OCS_HTTP_PORT=8080
OCS_IMAGE_TAG=latest
EOF
            echo "[OK] Fichier $ENV_FILE créé (mots de passe aléatoires)."
        fi
        compose up -d
        echo "[*] Attente du démarrage d'OCS..."
        port=$(grep -E '^OCS_HTTP_PORT=' "$ENV_FILE" | cut -d= -f2)
        for _ in $(seq 1 60); do
            curl -fsS -o /dev/null "http://127.0.0.1:${port:-8080}/ocsreports/" 2>/dev/null && break
            sleep 3
        done
        # Active l'inventaire dans la configuration RVSH
        if [[ -f $CONF ]] && grep -q '^OCS_ENABLED=0' "$CONF"; then
            sed -i 's/^OCS_ENABLED=0/OCS_ENABLED=1/' "$CONF"
            sed -i "s|^OCS_URL=.*|OCS_URL=\"http://127.0.0.1:${port:-8080}\"|" "$CONF"
            echo "[OK] OCS activé dans $CONF"
        fi
        cat <<EOF

OCS Inventory est lancé.
 1. Terminer l'installation web : http://<ip-hostroot>:${port:-8080}/ocsreports
    (serveur MySQL : ocsdb, utilisateur : ocs, mot de passe : OCS_DB_PASS dans $ENV_FILE)
 2. Se connecter (admin / admin) puis CHANGER ce mot de passe,
    et reporter le nouveau dans OCS_API_PASS ($CONF).
 3. Supprimer install.php comme demandé par OCS :
    docker exec rvsh-ocs rm -f /usr/share/ocsinventory-reports/ocsreports/install.php
 4. Depuis « rvsh admin » : deploy agent <machine>
EOF
        ;;
    down)   compose down ;;
    status) compose ps ;;
    *)      echo "Usage : $0 [up|down|status]" >&2; exit 1 ;;
esac
