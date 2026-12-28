#!/usr/bin/env bash
# =============================================================================
#  modules/admin.sh — interface d'administration RVSH (mode admin, figure 8)
#  Accessible uniquement aux comptes de rôle « admin ».
# =============================================================================

admin_help() {
    cat <<EOF
${C_BLD}Commandes d'administration RVSH${C_RST}
  ${C_CYA}Machines${C_RST}
    host list                                   lister les machines
    host add <nom> <adresse> [port] [compte] [description]
    host del <nom>                              retirer une machine
    host mod <nom> <champ> <valeur>             champs : name address port ssh_user description
    host check [nom]                            vérifier la disponibilité (toutes par défaut)
    host status <nom>                           CPU / RAM / disque / uptime
  ${C_CYA}Utilisateurs et droits${C_RST}
    user list | add <login> [user|admin] | del <login>
    user mod <login> <champ> <valeur>           champs : fullname email role locked
    user passwd <login>                         réinitialiser un mot de passe
    perm list [login]
    perm grant <login> <machine|all>            autoriser l'accès
    perm revoke <login> <machine|all>           retirer l'accès
  ${C_CYA}Sessions, journaux, alertes${C_RST}
    session list [all]                          sessions actives (ou historique)
    session kill <id>                           terminer une session
    log [N] [filtre]                            N dernières entrées du journal
    alert list [all] | alert ack <id|all>
    report [csv]                                rapport sur l'état du réseau
    wall <message>                              message à tous les connectés
  ${C_CYA}Inventaire et automatisation${C_RST}
    inventory [machine]                         inventaire (OCS Inventory ou SSH)
    deploy key <machine>                        installer la clé SSH de hostroot
    deploy agent <machine>                      installer l'agent OCS Inventory
    run <machine|m1,m2|all> <commande>          exécuter sur une ou plusieurs machines
    transfer list [pending] | approve <id> | reject <id>
    backup                                      sauvegarder base et configuration
  ${C_CYA}VMware Workstation${C_RST}
    vm list                                     lister les VM
    vm info <ID>                                détails d'une VM
    vm status <ID>                              état actuel d'une VM
    vm start <ID>                               démarrer
    vm stop <ID>                                arrêt propre
    vm force-stop <ID>                          arrêt forcé
    vm suspend <ID>                             suspendre
    vm clone <ID> <nom>                         cloner
    vm delete <ID>                              supprimer avec confirmation
  ${C_CYA}Divers${C_RST}
    connect <machine>                           ouvrir un shell RVSH sur une machine
    help, clear, exit
EOF
}

admin_dispatch() {
    local line=$1 cmd sub rest
    local -a w
    read -ra w <<<"$line"
    cmd=${w[0]:-}; sub=${w[1]:-}
    # Texte libre après les deux premiers mots (descriptions, messages).
    rest=$(sed -E 's/^[[:space:]]*[^[:space:]]+[[:space:]]*//' <<<"$line")

    case $cmd in
        help|'?') admin_help ;;
        clear)    clear ;;
        host)
            case $sub in
                list)   host_list ;;
                add)    [[ ${#w[@]} -ge 4 ]] || { msg_err "Usage : host add <nom> <adresse> [port] [compte] [description]"; return 1; }
                        host_add "${w[2]}" "${w[3]}" "${w[4]:-$DEFAULT_SSH_PORT}" "${w[5]:-$DEFAULT_SSH_USER}" "${w[@]:6}" ;;
                del)    host_del "${w[2]:-}" ;;
                mod)    host_mod "${w[2]:-}" "${w[3]:-}" "${w[@]:4}" ;;
                check)  if [[ -n ${w[2]:-} ]]; then host_check "${w[2]}"; else host_check_all; fi ;;
                status) host_load "${w[2]:-}" && host_metrics "${w[2]}" || msg_err "Machine inconnue." ;;
                *)      msg_err "Usage : host list|add|del|mod|check|status" ;;
            esac ;;
        user)
            case $sub in
                list)   user_list ;;
                add)    user_add "${w[2]:-}" "${w[3]:-user}" ;;
                del)    user_del "${w[2]:-}" ;;
                mod)    user_mod "${w[2]:-}" "${w[3]:-}" "${w[@]:4}" ;;
                passwd) user_set_password "${w[2]:-}" ;;
                *)      msg_err "Usage : user list|add|del|mod|passwd" ;;
            esac ;;
        perm)
            case $sub in
                list)   perm_list "${w[2]:-}" ;;
                grant)  perm_grant "${w[2]:-}" "${w[3]:-}" ;;
                revoke) perm_revoke "${w[2]:-}" "${w[3]:-}" ;;
                *)      msg_err "Usage : perm list|grant|revoke" ;;
            esac ;;
        session)
            case $sub in
                list)   sessions_list "${w[2]:-}" ;;
                kill)   session_kill "${w[2]:-}" ;;
                *)      msg_err "Usage : session list [all] | session kill <id>" ;;
            esac ;;
        log|logs)  logs_show "${w[1]:-30}" "${w[2]:-}" ;;
        alert|alerts)
            case $sub in
                ''|list) alerts_list "${w[2]:-}" ;;
                ack)     alerts_ack "${w[2]:-}" ;;
                *)       msg_err "Usage : alert list [all] | alert ack <id|all>" ;;
            esac ;;
        report)    report_generate "$sub" ;;
        wall)      msg_wall "$CUR_USER" "$rest" ;;
        inventory) inventory_show "$sub" ;;
        deploy)
            case $sub in
                key)    deploy_key "${w[2]:-}" ;;
                agent)  deploy_agent "${w[2]:-}" ;;
                *)      msg_err "Usage : deploy key|agent <machine>" ;;
            esac ;;
        run)       deploy_run "$sub" "$(sed -E 's/^[^[:space:]]+[[:space:]]*//' <<<"$rest")" ;;
        transfer)
            case $sub in
                list)    transfer_list "" "${w[2]:-}" ;;
                approve) is_int "${w[2]:-}" && transfer_execute "${w[2]}" || msg_err "Usage : transfer approve <id>" ;;
                reject)  transfer_reject "${w[2]:-}" ;;
                *)       msg_err "Usage : transfer list|approve|reject" ;;
            esac ;;
        backup)    backup_run ;;
        connect)   ( shell_run "$sub" ) ;;
        vm) vmware_dispatch "${w[@]:1}" ;;
        *)         msg_err "Commande inconnue : $cmd (tapez « help »)"; return 1 ;;
    esac
}

# Boucle de l'interface d'administration (U_* rempli par login_prompt).
admin_run() {
    local line rc pending
    if [[ $U_ROLE != admin ]]; then
        log_event WARN admin_denied "accès au mode admin refusé" "$U_LOGIN" ""
        msg_err "Accès refusé : vous n'êtes pas administrateur."
        return 1
    fi
    CUR_USER=$U_LOGIN; CUR_HOST=''
    ADMIN_SID=$(session_open "$U_ID" "" "")
    log_event INFO admin_login "session $ADMIN_SID"

    printf '%sRVSH %s — administration (%s)%s\n' "$C_BLD" "$RVSH_VERSION" "$CUR_USER" "$C_RST"
    pending=$(alerts_pending_count)
    (( pending > 0 )) && msg_warn "$pending alerte(s) non acquittée(s) : « alert list »."
    local tp; tp=$(db_scalar "SELECT COUNT(*) FROM transfers WHERE status = 'pending';")
    (( tp > 0 )) && msg_warn "$tp demande(s) de transfert en attente : « transfer list pending »."
    printf 'Tapez « help » pour la liste des commandes.\n'

    HISTFILE=''; set -o history 2>/dev/null
    trap 'printf "\n"' INT
    while true; do
        [[ $(session_status "$ADMIN_SID") == killed ]] && { msg_warn "Session terminée."; exit 0; }
        msg_show_unread "$CUR_USER"
        if (( SESSION_IDLE_TIMEOUT > 0 )); then
            IFS= read -r -e -t "$SESSION_IDLE_TIMEOUT" -p "${C_RED}rvsh-admin${C_RST}@hostroot> " line; rc=$?
        else
            IFS= read -r -e -p "${C_RED}rvsh-admin${C_RST}@hostroot> " line; rc=$?
        fi
        if (( rc != 0 )); then
            (( rc == 142 )) && { msg_warn "Déconnexion pour inactivité."; break; }
            (( rc > 128 )) && continue
            printf 'exit\n'; break
        fi
        [[ -z ${line//[[:space:]]/} ]] && continue
        history -s -- "$line"
        [[ $line =~ ^[[:space:]]*(exit|quit|logout)[[:space:]]*$ ]] && break
        admin_dispatch "$line"
    done
    session_close "$ADMIN_SID"
    log_event INFO admin_logout "session $ADMIN_SID"
}
