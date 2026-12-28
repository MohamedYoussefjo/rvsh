
#!/usr/bin/env bash
# =============================================================================
#  modules/inventory.sh — inventaire matériel et logiciel
#
#  Source principale : l'API REST d'OCS Inventory (conteneur Docker sur
#  hostroot). Les données ne sont PAS recopiées dans SQLite.
#  Repli : si OCS est désactivé ou injoignable, RVSH interroge directement
#  la machine par SSH (informations de base).
# =============================================================================

# Appel GET sur l'API OCS.
# Les identifiants passent par l'entrée standard de curl (-K -)
# pour ne pas apparaître dans la liste des processus.
ocs_api() {
    local path=$1

    printf 'user = "%s:%s"\n' "$OCS_API_USER" "$OCS_API_PASS" |
        curl -fsS --max-time 10 -K - \
        -H 'Accept: application/json' \
        "$OCS_URL/ocsapi/v1/$path"
}

# Vérifie si l'API OCS est disponible.
ocs_available() {
    [[ ${OCS_ENABLED:-0} == 1 ]] || return 1

    command -v curl >/dev/null 2>&1 || return 1
    command -v jq >/dev/null 2>&1 || return 1

    ocs_api "computers/listID" >/dev/null 2>&1
}

# =============================================================================
# Inventaire de toutes les machines connues d'OCS.
# =============================================================================
ocs_inventory_all() {
    local ids id

    ids=$(ocs_api "computers/listID" |
        jq -r '.[] | (.ID // .id) // empty') || return 1

    printf '%s%-6s %-18s %-28s %-10s %-34s %s%s\n' \
        "$C_BLD" ID NOM SYSTEME "RAM(Mo)" PROCESSEUR \
        "DERNIER INVENTAIRE" "$C_RST"

    for id in $ids; do
        is_int "$id" || continue

        ocs_api "computer/$id/hardware" 2>/dev/null |
            jq -r --arg id "$id" '
                [.. | objects | select(has("NAME") and has("OSNAME"))][0] // {} |
                [
                    $id,
                    (.NAME // "?"),
                    ((.OSNAME // "?") + " " + (.OSVERSION // "")),
                    (.MEMORY // "?" | tostring),
                    (.PROCESSORT // "?"),
                    (.LASTDATE // "?")
                ] | @tsv
            ' |
            while IFS=$'\t' read -r i n o m p d; do
                printf '%-6s %-18s %-28.28s %-10s %-34.34s %s\n' \
                    "$i" "$n" "$o" "$m" "$p" "$d"
            done
    done
}

# =============================================================================
# Détail OCS d'une machine (recherche par nom).
# =============================================================================
ocs_inventory_host() {
    local name=$1
    local ids id found=''
    local software_json software_count

    # Récupération des identifiants des machines.
    ids=$(ocs_api "computers/listID" |
        jq -r '.[] | (.ID // .id) // empty') || return 1

    # Recherche de la machine par son nom.
    for id in $ids; do
        is_int "$id" || continue

        if ocs_api "computer/$id/hardware" 2>/dev/null |
            jq -e --arg n "$name" '
                [.. | objects | select(has("NAME"))][0].NAME
                | ascii_downcase == ($n | ascii_downcase)
            ' >/dev/null 2>&1; then

            found=$id
            break
        fi
    done

    # Machine non trouvée.
    [[ -n $found ]] || {
        msg_warn "$name absent d'OCS (agent installé ? « deploy agent $name »)"
        return 1
    }

    # -------------------------------------------------------------------------
    # Informations matérielles
    # -------------------------------------------------------------------------
    printf '%s== Matériel ==%s\n' "$C_CYA" "$C_RST"

    ocs_api "computer/$found/hardware" |
        jq -r '
            [.. | objects | select(has("NAME"))][0]
            | to_entries[]
            | select(.value != null and .value != "")
            | "  \(.key): \(.value)"
        ' |
        head -n 30

    # -------------------------------------------------------------------------
    # Informations logicielles
    # IMPORTANT : endpoint correct = computer/ID/software (singulier).
    # Les logiciels sont contenus dans .[ID].software.
    # -------------------------------------------------------------------------
    printf '\n'

    software_json=$(ocs_api "computer/$found/software") || {
        msg_warn "Impossible de récupérer les logiciels depuis OCS."
        return 1
    }

    # Vérification de la présence du tableau des logiciels.
    if ! jq -e --arg id "$found" \
        '(.[$id].software | type) == "array"' \
        <<< "$software_json" >/dev/null 2>&1; then

        msg_warn "Format de réponse OCS inattendu pour les logiciels de $name."
        return 1
    fi

    # Nombre total de logiciels installés.
    software_count=$(jq -r --arg id "$found" \
        '(.[$id].software // []) | length' \
        <<< "$software_json")

    printf '%s== Logiciels (%s installés, 30 premiers) ==%s\n' \
        "$C_CYA" "$software_count" "$C_RST"

    if [[ "$software_count" -eq 0 ]]; then
        printf '  Aucun logiciel trouvé.\n'
        return 0
    fi

    # Affichage des 30 premiers logiciels.
    jq -r --arg id "$found" '
        .[$id].software // []
        | .[:30][]
        | "  \(.NAME // "?") | \(.VERSION // "?") | \(.PUBLISHER // "Inconnu")"
    ' <<< "$software_json"
}

# =============================================================================
# Repli SSH : informations essentielles collectées directement sur la VM.
# =============================================================================
ssh_inventory_host() {
    local name=$1

    printf '%s== Inventaire de %s (collecte directe SSH) ==%s\n' \
        "$C_CYA" "$name" "$C_RST"

    remote_exec "$name" '
        . /etc/os-release 2>/dev/null

        printf "  Nom d hote : %s\n" "$(hostname)"
        printf "  Systeme    : %s\n" "${PRETTY_NAME:-inconnu}"
        printf "  Noyau      : %s (%s)\n" "$(uname -r)" "$(uname -m)"

        printf "  CPU        : %s x %s\n" \
            "$(nproc)" \
            "$(grep -m1 "model name" /proc/cpuinfo | cut -d: -f2 | sed "s/^ //")"

        printf "  RAM totale : %s Mo\n" \
            "$(free -m | awk "/^Mem:/ {print \$2}")"

        printf "  Disque /   : %s\n" \
            "$(df -h / | awk "NR==2 {print \$2 \" (\" \$5 \" utilise)\"}")"

        printf "  Adresses   : %s\n" "$(hostname -I 2>/dev/null)"

        printf "  Paquets    : %s\n" \
            "$( (dpkg -l 2>/dev/null | grep -c "^ii") || (rpm -qa 2>/dev/null | wc -l) )"
    ' </dev/null
}

# =============================================================================
# Point d'entrée : inventory [machine]
# =============================================================================
inventory_show() {
    local name=${1:-}
    local n

    # Priorité à OCS Inventory.
    if ocs_available; then
        log_event INFO inventory "OCS ${name:-toutes}"

        if [[ -z $name ]]; then
            ocs_inventory_all
        else
            ocs_inventory_host "$name"
        fi

        return
    fi

    # Repli SSH si OCS est activé mais indisponible.
    [[ ${OCS_ENABLED:-0} == 1 ]] &&
        msg_warn "API OCS injoignable ($OCS_URL) : repli sur la collecte SSH."

    log_event INFO inventory "SSH ${name:-toutes}"

    if [[ -n $name ]]; then

        host_load "$name" || {
            msg_err "Machine inconnue : $name"
            return 1
        }

        ssh_inventory_host "$name" || msg_err "$name injoignable."

    else

        while IFS= read -r n; do
            [[ -n $n ]] || continue

            ssh_inventory_host "$n" 2>/dev/null ||
                printf '  %s : injoignable\n' "$n"

            printf '\n'
        done < <(host_names)

    fi
}
