#!/usr/bin/env bash
# =============================================================================
#  scripts/backup.sh — sauvegarde quotidienne (cron) de la base SQLite et de
#  la configuration, avec rotation. Lancé en tant qu'utilisateur « rvsh ».
#  Pour l'inventaire OCS (volume MySQL), voir la section Sauvegarde du README.
# =============================================================================
HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
"$HERE/../rvsh-server.sh" backup && exec "$HERE/../rvsh-server.sh" cleanup
