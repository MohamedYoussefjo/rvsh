#!/usr/bin/env bash
# =============================================================================
#  modules/commands.sh (client) — exécution ponctuelle d'une commande
#
#  La commande est encodée en base64 : elle traverse SSH sans être
#  réinterprétée par aucun shell intermédiaire ; le serveur la décode puis
#  applique les mêmes contrôles que dans le shell interactif.
# =============================================================================

# rvsh exec <machine> <commande...>
rvsh_exec() {
    local machine=${1:-} encoded login=${RVSH_DEFAULT_LOGIN:-}
    shift 2>/dev/null
    if [[ -z $machine || $# -eq 0 ]]; then
        echo "Usage : rvsh exec <machine> <commande...>" >&2; return 1
    fi
    valid_name "$machine" || { echo "rvsh : nom de machine invalide." >&2; return 1; }
    [[ -z $login ]] || valid_login "$login" || { echo "rvsh : login par défaut invalide." >&2; return 1; }
    encoded=$(printf '%s' "$*" | base64 | tr -d '\n')
    rvsh_request tty exec "$machine" "$encoded" $login
}
