
#!/usr/bin/env bash
# =============================================================================
# modules/vmware.sh — Gestion VMware Workstation via REST API
# Réservé aux administrateurs RVSH.
# =============================================================================

VMWARE_CONFIG="/etc/rvsh-vmware.conf"

vmware_load_config() {
    if [[ ! -r "$VMWARE_CONFIG" ]]; then
        msg_err "Configuration VMware inaccessible."
        return 1
    fi

    # Fichier root-owned et non modifiable par rvsh.
    source "$VMWARE_CONFIG"

    if [[ -z ${VMWARE_API_URL:-} ||
          -z ${VMWARE_API_USER:-} ||
          -z ${VMWARE_API_PASS:-} ]]; then
        msg_err "Configuration VMware incomplète."
        return 1
    fi

    VMWARE_API_URL=${VMWARE_API_URL%/}
}

vmware_valid_id() {
    [[ "$1" =~ ^[A-Za-z0-9]+$ ]]
}

vmware_request() {
    local method=$1 endpoint=$2 payload=${3:-}
    local response rc

    vmware_load_config || return 1

    if [[ -n "$payload" ]]; then
        response=$(curl -sS --fail-with-body \
            --connect-timeout 5 --max-time 60 \
            -u "$VMWARE_API_USER:$VMWARE_API_PASS" \
            -H "Accept: application/vnd.vmware.vmw.rest-v1+json" \
            -H "Content-Type: application/vnd.vmware.vmw.rest-v1+json" \
            -X "$method" \
            --data "$payload" \
            "$VMWARE_API_URL/api$endpoint" 2>&1)
        rc=$?
    else
        response=$(curl -sS --fail-with-body \
            --connect-timeout 5 --max-time 60 \
            -u "$VMWARE_API_USER:$VMWARE_API_PASS" \
            -H "Accept: application/vnd.vmware.vmw.rest-v1+json" \
            -X "$method" \
            "$VMWARE_API_URL/api$endpoint" 2>&1)
        rc=$?
    fi

    if (( rc != 0 )); then
        msg_err "Échec de la requête VMware (code curl $rc)."
        log_event ERROR vmware_api_error "method=$method endpoint=$endpoint code=$rc"
        return 1
    fi

    [[ -n "$response" ]] && printf '%s\n' "$response"
    return 0
}

vmware_list() {
    local response

    response=$(vmware_request GET "/vms") || return 1

    echo "===== MACHINES VIRTUELLES VMWARE ====="
    if ! jq -e 'type == "array"' >/dev/null <<<"$response"; then
        msg_err "Réponse VMware invalide."
        return 1
    fi

    jq -r '.[] | "ID: \(.id)\nChemin: \(.path)\n"' <<<"$response"
    log_event INFO vmware_list "liste des VM consultée"
}

vmware_info() {
    local id=$1 response

    if ! vmware_valid_id "$id"; then
        msg_err "Identifiant VM invalide."
        return 1
    fi

    response=$(vmware_request GET "/vms/$id") || return 1
    jq . <<<"$response" 2>/dev/null || printf '%s\n' "$response"
    log_event INFO vmware_info "consultation VM $id"
}


vmware_status() {
    local id=$1 response state

    if ! vmware_valid_id "$id"; then
        msg_err "Identifiant VM invalide."
        return 1
    fi

    response=$(vmware_request GET "/vms/$id/power") || return 1

    state=$(jq -r '.power_state // empty' <<<"$response")

    case "$state" in
        poweredOn)
            msg_ok "VM $id : DÉMARRÉE (poweredOn)"
            ;;
        poweredOff)
            msg_warn "VM $id : ARRÊTÉE (poweredOff)"
            ;;
        suspended)
            msg_warn "VM $id : SUSPENDUE"
            ;;
        *)
            msg_warn "VM $id : état inconnu ($state)"
            ;;
    esac

    log_event INFO vmware_status "VM=$id state=$state"
}



vmware_power() {
    local id=$1 operation=$2 payload

    if ! vmware_valid_id "$id"; then
        msg_err "Identifiant VM invalide."
        return 1
    fi

    case "$operation" in
        on|shutdown|off|suspend|pause|unpause) ;;
        *)
            msg_err "Opération VMware invalide."
            return 1
            ;;
    esac

    payload="$operation"

    vmware_request PUT "/vms/$id/power" "$payload" >/dev/null || return 1

    msg_ok "Commande VMware envoyée : $operation ($id)."
    log_event INFO "vmware_$operation" "VM=$id"
}

vmware_clone() {
    local id=$1 name=$2 payload

    if ! vmware_valid_id "$id" || [[ -z "$name" ]]; then
        msg_err "Usage : vm clone <ID> <nom>"
        return 1
    fi

    payload=$(jq -n --arg id "$id" --arg name "$name" \
        '{name:$name,parentId:$id}')

    vmware_request POST "/vms" "$payload" || return 1

    msg_ok "Demande de clonage envoyée : $name."
    log_event INFO vmware_clone "source=$id name=$name"
}

vmware_delete() {
    local id=$1 answer

    if ! vmware_valid_id "$id"; then
        msg_err "Identifiant VM invalide."
        return 1
    fi

    msg_warn "ATTENTION : suppression de la VM $id."
    read -r -p "Confirmer la suppression ? (oui/non) : " answer

    [[ "$answer" == "oui" ]] || {
        msg_warn "Suppression annulée."
        log_event INFO vmware_delete_cancelled "VM=$id"
        return 0
    }

    vmware_request DELETE "/vms/$id" >/dev/null || return 1

    msg_ok "Demande de suppression envoyée."
    log_event WARN vmware_delete "VM=$id"
}

vmware_dispatch() {
    local sub=${1:-}
    shift 2>/dev/null || true

    case "$sub" in
        list)
            vmware_list
            ;;
        info)
            [[ -n ${1:-} ]] || {
                msg_err "Usage : vm info <ID>"
                return 1
            }
            vmware_info "$1"
            ;;
                status)
            [[ -n ${1:-} ]] || {
                msg_err "Usage : vm status <ID>"
                return 1
            }
            vmware_status "$1"
            ;;
        start)
            [[ -n ${1:-} ]] || {
                msg_err "Usage : vm start <ID>"
                return 1
            }
            vmware_power "$1" on
            ;;
        stop)
            [[ -n ${1:-} ]] || {
                msg_err "Usage : vm stop <ID>"
                return 1
            }
            vmware_power "$1" shutdown
            ;;
        force-stop)
            [[ -n ${1:-} ]] || {
                msg_err "Usage : vm force-stop <ID>"
                return 1
            }
            vmware_power "$1" off
            ;;
        suspend)
            [[ -n ${1:-} ]] || {
                msg_err "Usage : vm suspend <ID>"
                return 1
            }
            vmware_power "$1" suspend
            ;;
        clone)
            [[ -n ${1:-} && -n ${2:-} ]] || {
                msg_err "Usage : vm clone <ID> <nom>"
                return 1
            }
            vmware_clone "$1" "$2"
            ;;
        delete)
            [[ -n ${1:-} ]] || {
                msg_err "Usage : vm delete <ID>"
                return 1
            }
            vmware_delete "$1"
            ;;
        *)
            msg_err "Usage : vm list|info|start|stop|force-stop|suspend|clone|delete"
            return 1
            ;;
    esac
}
