#!/usr/bin/env bash
# =============================================================================
#  scripts/check_hosts.sh — tâche périodique (cron, toutes les 5 minutes)
#  Vérifie la disponibilité des machines, collecte les métriques et ferme
#  les sessions orphelines. Lancé en tant qu'utilisateur « rvsh ».
# =============================================================================
HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
exec "$HERE/../rvsh-server.sh" check-hosts
