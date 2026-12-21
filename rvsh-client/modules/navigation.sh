#!/usr/bin/env bash
# =============================================================================
#  modules/navigation.sh (client) — liste des machines accessibles
#  La navigation entre machines (connect / exit) se fait ensuite dans le
#  shell RVSH, côté serveur, sans rouvrir de connexion depuis le client.
# =============================================================================

# rvsh hosts [login]
rvsh_hosts() {
    local login=${1:-${RVSH_DEFAULT_LOGIN:-}}
    [[ -z $login ]] || valid_login "$login" || { echo "rvsh : login invalide." >&2; return 1; }
    rvsh_request tty hosts $login
}
