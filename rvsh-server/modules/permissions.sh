#!/usr/bin/env bash
# =============================================================================
#  modules/permissions.sh — droits d'accès : association utilisateur/machine
#  et contrôle des commandes autorisées.
# =============================================================================

# perm_can_access USER_ID ROLE HOST_ID -> 0 si l'accès est autorisé.
# Un administrateur a accès à toutes les machines.
perm_can_access() {
    local uid=$1 role=$2 hid=$3
    [[ $role == admin ]] && return 0
    [[ -n $(db_scalar "SELECT 1 FROM user_hosts WHERE user_id = $(sql_int "$uid")
                       AND host_id = $(sql_int "$hid");") ]]
}

perm_grant() {
    local login=$1 host=$2
    user_load "$login" || { msg_err "Utilisateur inconnu : $login"; return 1; }
    if [[ $host == all ]]; then
        db "INSERT OR IGNORE INTO user_hosts(user_id, host_id, granted_by)
            SELECT $(sql_int "$U_ID"), id, $(sql_quote "${CUR_USER:-}") FROM hosts;" || return 1
    else
        host_load "$host" || { msg_err "Machine inconnue : $host"; return 1; }
        db "INSERT OR IGNORE INTO user_hosts(user_id, host_id, granted_by)
            VALUES ($(sql_int "$U_ID"), $(sql_int "$H_ID"), $(sql_quote "${CUR_USER:-}"));" || return 1
    fi
    log_event INFO perm_grant "$login -> $host"
    msg_ok "$login peut maintenant accéder à $host."
}

perm_revoke() {
    local login=$1 host=$2
    user_load "$login" || { msg_err "Utilisateur inconnu : $login"; return 1; }
    if [[ $host == all ]]; then
        db "DELETE FROM user_hosts WHERE user_id = $(sql_int "$U_ID");" || return 1
    else
        host_load "$host" || { msg_err "Machine inconnue : $host"; return 1; }
        db "DELETE FROM user_hosts WHERE user_id = $(sql_int "$U_ID") AND host_id = $(sql_int "$H_ID");" || return 1
    fi
    log_event INFO perm_revoke "$login -/-> $host"
    msg_ok "Accès de $login à $host retiré."
}

perm_list() {
    local where=""
    if [[ -n ${1:-} ]]; then
        is_valid_login "$1" || { msg_err "Login invalide."; return 1; }
        where="WHERE u.login = $(sql_quote "$1")"
    fi
    db_table "SELECT u.login, u.role, h.name AS machine, uh.granted_at AS depuis, uh.granted_by AS par
              FROM user_hosts uh JOIN users u ON u.id = uh.user_id JOIN hosts h ON h.id = uh.host_id
              $where ORDER BY u.login, h.name;"
}

# Machines accessibles à un utilisateur, avec leur état.
perm_accessible_hosts() {
    local uid=$1 role=$2
    if [[ $role == admin ]]; then
        db_table "SELECT name AS machine, address AS adresse, status AS etat, description FROM hosts ORDER BY name;"
    else
        db_table "SELECT h.name AS machine, h.address AS adresse, h.status AS etat, h.description
                  FROM hosts h JOIN user_hosts uh ON uh.host_id = h.id
                  WHERE uh.user_id = $(sql_int "$uid") ORDER BY h.name;"
    fi
}

# --- Contrôle des commandes (« Vérification des restrictions ») -------------

# Caractères permettant d'enchaîner, rediriger ou substituer des commandes.
FORBIDDEN_CHARS_RE='[;&|`$<>(){}\\]'

# command_allowed ROLE LIGNE -> 0 si la commande peut être exécutée.
# En cas de refus, la raison est placée dans DENY_REASON.
command_allowed() {
    local role=$1 line=$2 first c
    DENY_REASON=''
    [[ $role == admin ]] && return 0
    if [[ $line == *$'\n'* || $line == *$'\r'* ]]; then
        DENY_REASON="retour à la ligne interdit"; return 1
    fi
    if [[ $line =~ $FORBIDDEN_CHARS_RE ]]; then
        DENY_REASON="caractère interdit (; & | \` \$ < > ( ) { } \\)"; return 1
    fi
    read -r first _ <<<"$line"
    for c in $ALLOWED_COMMANDS; do
        [[ $first == "$c" ]] && return 0
    done
    DENY_REASON="commande « $first » non autorisée (voir « help »)"
    return 1
}
