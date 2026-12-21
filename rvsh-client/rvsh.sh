#!/usr/bin/env bash
# =============================================================================
#  rvsh.sh — client RVSH (poste utilisateur, ex. machine F)
#
#  Le client ne parle qu'à hostroot, par SSH (chiffrement + authentification
#  de la passerelle). Il transmet la demande, le serveur fait le reste.
#  Le même client sert aux utilisateurs et aux administrateurs : les droits
#  sont vérifiés côté serveur.
#
#  Usage : rvsh connect [machine] [login]     (ou : rvsh -connect ...)
#          rvsh admin [login]                 (ou : rvsh -admin)
#          rvsh exec <machine> <commande...>
#          rvsh hosts | ping | version | help [commande]
# =============================================================================
set -o pipefail

RVSH_CLIENT_HOME=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)
RVSH_CLIENT_VERSION="1.0.0"

# --- Configuration : celle de l'utilisateur prime sur celle du client ------
for _c in "$RVSH_CLIENT_HOME/config/rvsh.conf" "${XDG_CONFIG_HOME:-$HOME/.config}/rvsh/rvsh.conf"; do
    # shellcheck disable=SC1090
    [[ -r $_c ]] && source "$_c"
done
unset _c
: "${RVSH_SERVER:=hostroot}" "${RVSH_PORT:=22}" "${RVSH_GATEWAY_USER:=rvsh}"
RVSH_CLIENT_LOG=${RVSH_CLIENT_LOG:-$RVSH_CLIENT_HOME/logs/rvsh-client.log}

# --- Modules -----------------------------------------------------------------
for _m in help connect commands navigation; do
    # shellcheck disable=SC1090
    source "$RVSH_CLIENT_HOME/modules/$_m.sh" || { echo "Module manquant : $_m" >&2; exit 1; }
done
unset _m

client_log() {
    mkdir -p "$(dirname "$RVSH_CLIENT_LOG")" 2>/dev/null
    printf '%s %s@%s %s\n' "$(date '+%F %T')" "${USER:-?}" "$RVSH_SERVER" "$*" >> "$RVSH_CLIENT_LOG" 2>/dev/null
}

command -v ssh >/dev/null 2>&1 || { echo "rvsh : client OpenSSH (ssh) introuvable." >&2; exit 1; }

action=${1:-help}; shift 2>/dev/null
action=${action#-}

case $action in
    connect)       rvsh_connect "$@" ;;
    admin)         rvsh_admin "$@" ;;
    exec)          rvsh_exec "$@" ;;
    hosts)         rvsh_hosts "$@" ;;
    ping)          rvsh_ping ;;
    version)       echo "rvsh client $RVSH_CLIENT_VERSION"; rvsh_remote_version ;;
    help|h|-help)  rvsh_help "$@" ;;
    *)             echo "rvsh : action inconnue « $action »" >&2; rvsh_help; exit 1 ;;
esac
