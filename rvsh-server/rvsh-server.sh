#!/usr/bin/env bash
# =============================================================================
#  rvsh-server.sh — point d'entrée du serveur RVSH (machine hostroot)
#
#  Appelé de deux façons :
#   1. À distance, par le client RVSH : sshd lance ce script pour le compte
#      « rvsh » grâce à ForceCommand. La demande du client se trouve dans
#      $SSH_ORIGINAL_COMMAND (jamais évaluée, seulement découpée en mots).
#   2. En local, par l'administrateur système, cron ou install.sh
#      (init-db, bootstrap-admin, check-hosts, backup, cleanup).
#
#  Demandes acceptées depuis un client :
#     ping | version
#     connect [machine] [login]
#     admin [login]
#     exec <machine> <commande encodée base64> [login]
#     hosts [login]
# =============================================================================
set -o pipefail
umask 077

RVSH_HOME=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)
export RVSH_HOME

# --- Configuration -------------------------------------------------------------
CONF_FILE="${RVSH_CONF:-$RVSH_HOME/config/rvsh-server.conf}"
[[ -r $CONF_FILE ]] || { echo "rvsh-server : configuration illisible ($CONF_FILE)" >&2; exit 1; }
# shellcheck source=config/rvsh-server.conf
source "$CONF_FILE"
DB_FILE=${DB_FILE:-$RVSH_HOME/database/rvsh.db}
LOG_FILE=${LOG_FILE:-$RVSH_HOME/logs/rvsh.log}
BACKUP_DIR=${BACKUP_DIR:-$RVSH_HOME/backups}
KNOWN_HOSTS=${KNOWN_HOSTS:-$RVSH_HOME/config/known_hosts}
: "${MIN_PASSWORD_LENGTH:=8}" "${MAX_FAILED_LOGINS:=5}" "${FAILED_LOGIN_WINDOW:=10}"
: "${MAX_DENIED_COMMANDS:=3}" "${SESSION_IDLE_TIMEOUT:=900}" "${SSH_TIMEOUT:=5}"
: "${DEFAULT_SSH_USER:=rvsh}" "${DEFAULT_SSH_PORT:=22}" "${BACKUP_KEEP:=7}"

# --- Modules -------------------------------------------------------------------
source "$RVSH_HOME/modules/common.sh"
source "$RVSH_HOME/database/db.sh"
for _m in logs users hosts permissions sessions inventory automation connect vmware admin; do
    # shellcheck disable=SC1090
    source "$RVSH_HOME/modules/$_m.sh" || { echo "Module manquant : $_m" >&2; exit 1; }
done
unset _m

CUR_USER=''; CUR_HOST=''

# --- Fermeture propre ------------------------------------------------------------
on_exit() { sessions_close_mine; }
trap on_exit EXIT
trap 'exit 129' HUP
trap 'exit 143' TERM

# --- Analyse de la demande ---------------------------------------------------------
if [[ -n ${SSH_ORIGINAL_COMMAND+x} ]]; then
    # Découpage simple en mots : pas d'eval, pas de développement.
    read -ra REQ <<<"$SSH_ORIGINAL_COMMAND"
else
    REQ=("$@")
fi
ACTION=${REQ[0]:-connect}
ACTION=${ACTION#-}           # accepte aussi « -connect » / « -admin » (style LO14)

# Sous ForceCommand, les arguments du script sont toujours vides : une action
# locale ne peut donc arriver que par $SSH_ORIGINAL_COMMAND, qu'on refuse.
is_remote() { [[ -n ${SSH_ORIGINAL_COMMAND+x} ]]; }

require_local() {
    if is_remote; then
        echo "Action « $ACTION » réservée à l'administration locale de hostroot." >&2
        exit 1
    fi
}

require_db() {
    db_ready || die "Base RVSH non initialisée : lancer « rvsh-server.sh init-db »."
}

require_tty() {
    [[ -t 0 ]] || die "Terminal requis : utiliser « ssh -t » (le client rvsh le fait automatiquement)."
}

# Valide un login optionnel passé par le client.
opt_login() {
    local l=${1:-}
    [[ -z $l ]] || is_valid_login "$l" || die "Login invalide."
    printf '%s' "$l"
}

banner() {
    printf '%s┌──────────────────────────────────────────┐%s\n' "$C_BLU" "$C_RST"
    printf '%s│%s  RVSH %-6s — réseau virtuel de machines %s│%s\n' "$C_BLU" "$C_RST" "$RVSH_VERSION" "$C_BLU" "$C_RST"
    printf '%s└──────────────────────────────────────────┘%s\n' "$C_BLU" "$C_RST"
}

case $ACTION in
    ping)
        echo pong ;;

    version)
        echo "rvsh-server $RVSH_VERSION" ;;

    connect)
        require_db; require_tty
        machine=${REQ[1]:-}
        [[ -z $machine ]] || is_valid_hostname "$machine" || die "Nom de machine invalide."
        login=$(opt_login "${REQ[2]:-}") || exit 1
        banner
        login_prompt "$login" || exit 1
        shell_run "$machine" ;;

    admin)
        require_db; require_tty
        login=$(opt_login "${REQ[1]:-}") || exit 1
        banner
        login_prompt "$login" || exit 1
        admin_run ;;

    exec)
        require_db; require_tty
        machine=${REQ[1]:-}; encoded=${REQ[2]:-}
        is_valid_hostname "$machine" || die "Usage : exec <machine> <commande>"
        [[ $encoded =~ ^[A-Za-z0-9+/=]+$ ]] || die "Commande mal encodée."
        line=$(printf '%s' "$encoded" | base64 -d 2>/dev/null) || die "Commande mal encodée."
        [[ -n $line && $line != *$'\n'* ]] || die "Commande vide ou multiligne."
        login=$(opt_login "${REQ[3]:-}") || exit 1
        login_prompt "$login" || exit 1
        shell_oneshot "$machine" "$line" ;;

    hosts)
        require_db; require_tty
        login=$(opt_login "${REQ[1]:-}") || exit 1
        login_prompt "$login" || exit 1
        perm_accessible_hosts "$U_ID" "$U_ROLE" ;;

    # ---------------- Actions locales (hostroot uniquement) ----------------
    init-db)
        require_local
        mkdir -p "$(dirname "$LOG_FILE")" "$BACKUP_DIR"
        db_init && msg_ok "Base initialisée : $DB_FILE" ;;

    bootstrap-admin)
        require_local; require_db
        bootstrap_admin ;;

    check-hosts)
        require_local; require_db
        CUR_USER=cron
        host_check_all >/dev/null
        while IFS= read -r h; do
            [[ -n $h ]] && host_load "$h" && [[ $H_STATUS == up ]] && host_metrics "$h" >/dev/null 2>&1
        done < <(host_names)
        sessions_cleanup ;;

    cleanup)
        require_local; require_db
        sessions_cleanup
        db "DELETE FROM metrics WHERE ts < datetime('now','localtime','-30 days');
            DELETE FROM messages WHERE is_read = 1 AND sent_at < datetime('now','localtime','-30 days');"
        msg_ok "Nettoyage effectué." ;;

    backup)
        require_local; require_db
        backup_run ;;

    help|--help|-h)
        cat <<EOF
rvsh-server $RVSH_VERSION
Demandes client : ping | version | connect [machine] [login] | admin [login]
                  exec <machine> <cmd-base64> [login] | hosts [login]
Actions locales : init-db | bootstrap-admin | check-hosts | cleanup | backup
EOF
        ;;

    *)
        log_event WARN bad_request "demande inconnue : ${ACTION:0:50}" "" ""
        die "Demande inconnue : $ACTION (essayer « help »)" ;;
esac
