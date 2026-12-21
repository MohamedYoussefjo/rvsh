#!/usr/bin/env bash
# =============================================================================
#  modules/connect.sh — shell utilisateur RVSH (mode connect)
#
#  Pile de navigation : chaque « connect » ou « su » empile un niveau
#  (utilisateur, machine, session, répertoire courant) ; « exit » dépile et
#  revient au niveau précédent (connexion successive A -> B -> C, figure 6).
#
#  Chaque commande Linux est envoyée par hostroot à la machine courante via
#  SSH. Le répertoire courant est mémorisé côté serveur car chaque appel SSH
#  démarre un nouveau shell distant.
# =============================================================================

declare -a LV_USER=() LV_UID=() LV_ROLE=() LV_HOST=() LV_HID=() LV_SID=() LV_CWD=() LV_DENIED=()

lv_top() { echo $(( ${#LV_SID[@]} - 1 )); }

# Met à jour les variables globales utilisées par log_event.
lv_sync_current() {
    local t; t=$(lv_top)
    if (( t >= 0 )); then CUR_USER=${LV_USER[t]}; CUR_HOST=${LV_HOST[t]}; else CUR_HOST=''; fi
}

# lv_push UID LOGIN ROLE HOST_ID HOST_NAME
lv_push() {
    local uid=$1 login=$2 role=$3 hid=$4 hname=$5 parent='' sid cwd t
    t=$(lv_top); (( t >= 0 )) && parent=${LV_SID[t]}
    sid=$(session_open "$uid" "$hid" "$parent") || { msg_err "Impossible de créer la session."; return 1; }
    cwd=$(remote_exec "$hname" 'pwd' </dev/null 2>/dev/null) || cwd='~'
    LV_USER+=("$login"); LV_UID+=("$uid"); LV_ROLE+=("$role")
    LV_HOST+=("$hname"); LV_HID+=("$hid"); LV_SID+=("$sid"); LV_CWD+=("$cwd"); LV_DENIED+=(0)
    lv_sync_current
    log_event INFO connect "session $sid${parent:+ (parent $parent)}" "$login" "$hname"
    printf '%sConnecté à %s en tant que %s (session %s).%s\n' "$C_GRN" "$hname" "$login" "$sid" "$C_RST"
}

lv_pop() {
    local t; t=$(lv_top)
    (( t >= 0 )) || return 0
    session_close "${LV_SID[t]}"
    log_event INFO disconnect "session ${LV_SID[t]}" "${LV_USER[t]}" "${LV_HOST[t]}"
    unset 'LV_USER[t]' 'LV_UID[t]' 'LV_ROLE[t]' 'LV_HOST[t]' 'LV_HID[t]' 'LV_SID[t]' 'LV_CWD[t]' 'LV_DENIED[t]'
    LV_USER=("${LV_USER[@]}"); LV_UID=("${LV_UID[@]}"); LV_ROLE=("${LV_ROLE[@]}")
    LV_HOST=("${LV_HOST[@]}"); LV_HID=("${LV_HID[@]}"); LV_SID=("${LV_SID[@]}")
    LV_CWD=("${LV_CWD[@]}"); LV_DENIED=("${LV_DENIED[@]}")
    lv_sync_current
    t=$(lv_top)
    (( t >= 0 )) && printf 'Retour sur %s (%s).\n' "${LV_HOST[t]}" "${LV_USER[t]}"
    return 0
}

# connect MACHINE : contrôle des droits et de la disponibilité, puis empilement.
shell_connect() {
    local name=$1 uid=$2 login=$3 role=$4
    [[ -n $name ]] || { msg_err "Usage : connect <machine>"; return 1; }
    host_load "$name" || { msg_err "Machine inconnue : $name"; return 1; }
    if ! perm_can_access "$uid" "$role" "$H_ID"; then
        log_event WARN connect_denied "accès refusé à $name" "$login" "$name"
        msg_err "Vous n'avez pas accès à la machine $name."; return 1
    fi
    if ! remote_exec "$name" 'true' </dev/null >/dev/null 2>&1; then
        db "UPDATE hosts SET status = 'down', last_check = datetime('now','localtime') WHERE id = $(sql_int "$H_ID");"
        log_event WARN connect_failed "$name injoignable" "$login" "$name"
        msg_err "La machine $name est injoignable."; return 1
    fi
    db "UPDATE hosts SET status = 'up', last_check = datetime('now','localtime') WHERE id = $(sql_int "$H_ID");"
    lv_push "$uid" "$login" "$role" "$H_ID" "$name"
}

# su LOGIN : change d'utilisateur sur la machine courante (après authentification).
shell_su() {
    local target=$1 t hid hname
    t=$(lv_top); hid=${LV_HID[t]}; hname=${LV_HOST[t]}
    [[ -n $target ]] || { msg_err "Usage : su <utilisateur>"; return 1; }
    is_valid_login "$target" || { msg_err "Login invalide."; return 1; }
    login_prompt "$target" || { log_event WARN su_failed "vers $target"; return 1; }
    if ! perm_can_access "$U_ID" "$U_ROLE" "$hid"; then
        log_event WARN su_denied "$target n'a pas accès à $hname" "$target" "$hname"
        msg_err "$target n'a pas accès à la machine $hname."; return 1
    fi
    log_event INFO su "${LV_USER[t]} -> $target"
    lv_push "$U_ID" "$U_LOGIN" "$U_ROLE" "$hid" "$hname"
}

# cd : calcule le nouveau répertoire sur la machine distante.
shell_cd() {
    local arg=${1:-} t new base
    t=$(lv_top)
    # Le chemin est toujours cité (sh_quote) : aucune injection possible.
    # Le « ~ » n'étant pas développé entre quotes, on le traite ici.
    if [[ -z $arg || $arg == '~' ]]; then
        new=$(remote_exec "${LV_HOST[t]}" 'cd && pwd' </dev/null)
    else
        base="cd -- $(sh_quote "${LV_CWD[t]}")"
        if [[ $arg == '~/'* ]]; then base='cd'; arg=${arg#'~/'}; fi
        new=$(remote_exec "${LV_HOST[t]}" "$base && cd -- $(sh_quote "$arg") && pwd" </dev/null)
    fi
    [[ -n $new ]] && LV_CWD[t]=$new
}

# Exécution d'une commande Linux sur la machine courante.
shell_exec() {
    local line=$1 t rc
    t=$(lv_top)
    if ! command_allowed "${LV_ROLE[t]}" "$line"; then
        LV_DENIED[t]=$(( LV_DENIED[t] + 1 ))
        log_event WARN cmd_denied "$line ($DENY_REASON)"
        msg_err "Refusé : $DENY_REASON"
        if (( LV_DENIED[t] == MAX_DENIED_COMMANDS )); then
            alert_raise WARN "${LV_USER[t]}" "${LV_DENIED[t]} commandes refusées dans la session ${LV_SID[t]} sur ${LV_HOST[t]} (dernière : $line)"
        fi
        return 1
    fi
    log_event INFO cmd "$line"
    remote_exec "${LV_HOST[t]}" "cd -- $(sh_quote "${LV_CWD[t]}") 2>/dev/null; $line" tty
    rc=$?
    (( rc == 255 )) && msg_err "Connexion à ${LV_HOST[t]} perdue."
    return $rc
}

# transfer <chemin_source> <machine>:<chemin_dest>
shell_transfer() {
    local src=$1 dest=$2 t dhost dpath
    t=$(lv_top)
    if [[ -z $src || $dest != *:* ]]; then
        msg_err "Usage : transfer <fichier> <machine>:<chemin_destination>"; return 1
    fi
    dhost=${dest%%:*}; dpath=${dest#*:}
    [[ $src == /* || $src == ~* ]] || src="${LV_CWD[t]}/$src"
    transfer_request "${LV_UID[t]}" "${LV_ROLE[t]}" "${LV_HOST[t]}" "$src" "$dhost" "$dpath"
}

shell_help() {
    cat <<EOF
${C_BLD}Commandes RVSH (mode connect)${C_RST}
  ${C_CYA}Navigation${C_RST}
    connect <machine>      se connecter à une autre machine (empile la session)
    exit                   quitter la machine courante (retour à la précédente)
    su <utilisateur>       changer d'utilisateur après authentification
    rhost [-c]             machines accessibles (-c : vérifier leur disponibilité)
  ${C_CYA}Informations${C_RST}
    who                    utilisateurs connectés à la machine courante
    rusers                 utilisateurs connectés sur tout le réseau
    finger [utilisateur]   informations sur un utilisateur
    status                 état de la machine (CPU, RAM, disque, uptime)
  ${C_CYA}Compte${C_RST}
    passwd                 changer son mot de passe
    profile                modifier ses informations personnelles
  ${C_CYA}Communication et fichiers${C_RST}
    write <util.> <msg>    envoyer un message à un utilisateur
    transfer <f> <m>:<d>   demander la copie d'un fichier vers une autre machine
    requests               suivre ses demandes de transfert
  ${C_CYA}Linux${C_RST}
    cd, ls, cat, ...       commandes Linux exécutées sur la machine courante
    commands               liste des commandes Linux autorisées
    clear, help
EOF
}

# Boucle principale. Prérequis : U_* rempli par login_prompt.
# $1 = machine de départ (facultatif, sinon demandée).
shell_run() {
    local start=${1:-} line cmd args t rc
    local -a w

    if [[ -z $start ]]; then
        printf 'Machines accessibles :\n'; perm_accessible_hosts "$U_ID" "$U_ROLE"
        read -r -p "Machine : " start || return 1
    fi
    shell_connect "$start" "$U_ID" "$U_LOGIN" "$U_ROLE" || return 1

    HISTFILE=''; set -o history 2>/dev/null
    trap 'printf "\n"' INT

    while (( ${#LV_SID[@]} > 0 )); do
        t=$(lv_top)
        # Session terminée par un administrateur ?
        if [[ $(session_status "${LV_SID[t]}") == killed ]]; then
            msg_warn "Votre session a été terminée par un administrateur."
            exit 0
        fi
        msg_show_unread "${LV_USER[t]}"

        local prompt="${C_GRN}${LV_USER[t]}@${LV_HOST[t]}${C_RST}:${C_BLU}${LV_CWD[t]}${C_RST}> "
        if (( SESSION_IDLE_TIMEOUT > 0 )); then
            IFS= read -r -e -t "$SESSION_IDLE_TIMEOUT" -p "$prompt" line; rc=$?
        else
            IFS= read -r -e -p "$prompt" line; rc=$?
        fi
        if (( rc != 0 )); then
            if (( rc > 128 )) && [[ -z $line ]]; then
                # -t expiré (rc 142) ou Ctrl-C
                if (( rc == 142 )); then
                    msg_warn "Déconnexion après $SESSION_IDLE_TIMEOUT s d'inactivité."
                    log_event INFO idle_timeout "session ${LV_SID[t]}"
                    exit 0
                fi
                continue
            fi
            printf 'exit\n'; line=exit          # Ctrl-D
        fi

        [[ -z ${line//[[:space:]]/} ]] && continue
        history -s -- "$line"
        read -r cmd args <<<"$line"
        read -ra w <<<"$args"

        case $cmd in
            exit|logout|quit) lv_pop ;;
            help|guide|'?')   shell_help ;;
            commands)         printf 'Commandes Linux autorisées (rôle %s) : %s\n' "${LV_ROLE[t]}" \
                                  "$([[ ${LV_ROLE[t]} == admin ]] && echo 'toutes' || echo "$ALLOWED_COMMANDS" | tr -s ' \\' ' ')" ;;
            connect)          shell_connect "${w[0]:-}" "${LV_UID[t]}" "${LV_USER[t]}" "${LV_ROLE[t]}" ;;
            su)               shell_su "${w[0]:-}" ;;
            who)              sessions_who "${LV_HID[t]}" ;;
            rusers)           sessions_rusers ;;
            rhost)            if [[ ${w[0]:-} == -c ]]; then
                                  local n
                                  while IFS= read -r n; do [[ -n $n ]] && host_check "$n"; done < <(
                                      if [[ ${LV_ROLE[t]} == admin ]]; then host_names; else
                                      db "SELECT h.name FROM hosts h JOIN user_hosts uh ON uh.host_id = h.id
                                          WHERE uh.user_id = $(sql_int "${LV_UID[t]}") ORDER BY h.name;"; fi)
                              else
                                  perm_accessible_hosts "${LV_UID[t]}" "${LV_ROLE[t]}"
                              fi ;;
            finger)           user_finger "${w[0]:-${LV_USER[t]}}" ;;
            status)           log_event INFO status ""; host_load "${LV_HOST[t]}" && host_metrics "${LV_HOST[t]}" ;;
            passwd)           self_passwd "${LV_USER[t]}" ;;
            profile)          self_profile "${LV_USER[t]}" ;;
            write)            msg_send "${LV_USER[t]}" "${w[0]:-}" "$(sed -E 's/^[^ ]+ *//' <<<"$args")" ;;
            transfer)         shell_transfer "${w[0]:-}" "${w[1]:-}" ;;
            requests)         transfer_list "${LV_UID[t]}" ;;
            cd)               shell_cd "$args" ;;
            clear)            clear ;;
            *)                shell_exec "$line" ;;
        esac
    done
    log_event INFO logout "fin de la session RVSH"
    printf 'Déconnexion de RVSH.\n'
}

# Exécution d'une seule commande (rvsh exec <machine> <commande>).
shell_oneshot() {
    local name=$1 line=$2 rc
    host_load "$name" || { msg_err "Machine inconnue : $name"; return 1; }
    perm_can_access "$U_ID" "$U_ROLE" "$H_ID" || {
        log_event WARN connect_denied "exec refusé sur $name" "$U_LOGIN" "$name"
        msg_err "Vous n'avez pas accès à la machine $name."; return 1; }
    CUR_USER=$U_LOGIN; CUR_HOST=$name
    command_allowed "$U_ROLE" "$line" || {
        log_event WARN cmd_denied "$line ($DENY_REASON)"
        msg_err "Refusé : $DENY_REASON"; return 1; }
    local sid; sid=$(session_open "$U_ID" "$H_ID" "")
    log_event INFO cmd "[exec] $line"
    remote_exec "$name" "$line" tty; rc=$?
    session_close "$sid"
    return $rc
}
