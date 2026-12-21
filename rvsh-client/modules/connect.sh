#!/usr/bin/env bash
# =============================================================================
#  modules/connect.sh (client) — connexion SSH à hostroot
# =============================================================================

valid_name()  { [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$ ]]; }
valid_login() { [[ $1 =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; }

# Construit la commande ssh vers la passerelle dans le tableau SSH_CMD.
# $1 = "tty" pour forcer un pseudo-terminal (sessions interactives).
build_ssh_cmd() {
    SSH_CMD=(ssh -p "$RVSH_PORT"
             -o ServerAliveInterval=30
             -o StrictHostKeyChecking=ask
             -o ForwardAgent=no -o ForwardX11=no)
    [[ -n ${RVSH_SSH_KEY:-} ]] && SSH_CMD+=(-i "$RVSH_SSH_KEY")
    [[ ${1:-} == tty ]] && SSH_CMD+=(-t)
    SSH_CMD+=("$RVSH_GATEWAY_USER@$RVSH_SERVER")
}

# Envoie une demande (mots déjà validés) au serveur RVSH.
rvsh_request() {
    local tty=$1; shift
    build_ssh_cmd "$tty"
    client_log "$*"
    "${SSH_CMD[@]}" -- "$*"
}

# rvsh connect [machine] [login]
rvsh_connect() {
    local machine=${1:-} login=${2:-${RVSH_DEFAULT_LOGIN:-}}
    if [[ -n $machine ]] && ! valid_name "$machine"; then
        echo "rvsh : nom de machine invalide." >&2; return 1
    fi
    if [[ -n $login ]] && ! valid_login "$login"; then
        echo "rvsh : login invalide." >&2; return 1
    fi
    # Sans machine mais avec login, le serveur demande la machine ensuite.
    if [[ -z $machine && -n $login ]]; then
        echo "rvsh : précisez la machine pour donner un login (rvsh connect <machine> <login>)." >&2
        return 1
    fi
    rvsh_request tty connect $machine $login
}

# rvsh admin [login]
rvsh_admin() {
    local login=${1:-${RVSH_DEFAULT_LOGIN:-}}
    [[ -z $login ]] || valid_login "$login" || { echo "rvsh : login invalide." >&2; return 1; }
    rvsh_request tty admin $login
}

rvsh_ping() {
    build_ssh_cmd
    if "${SSH_CMD[@]}" -o BatchMode=yes -o ConnectTimeout=5 -- ping 2>/dev/null | grep -qx pong; then
        echo "hostroot ($RVSH_SERVER:$RVSH_PORT) : serveur RVSH joignable."
    else
        echo "hostroot ($RVSH_SERVER:$RVSH_PORT) : injoignable sans mot de passe (essayez « rvsh connect »)." >&2
        return 1
    fi
}

rvsh_remote_version() {
    rvsh_request '' version 2>/dev/null || true
}
