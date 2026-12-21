#!/usr/bin/env bash
# =============================================================================
#  scripts/init_db.sh — crée ou met à jour le schéma SQLite sans écraser les
#  données existantes (CREATE TABLE IF NOT EXISTS). Lancé en utilisateur rvsh.
# =============================================================================
HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
exec "$HERE/../rvsh-server.sh" init-db
