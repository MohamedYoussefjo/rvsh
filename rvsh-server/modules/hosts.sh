#!/usr/bin/env bash
# =============================================================================
#  modules/hosts.sh — machines gérées : ajout/suppression/modification,
#  exécution distante par SSH depuis hostroot, disponibilité, métriques.
#
#  Les clients RVSH ne parlent JAMAIS directement aux VM : seul hostroot,
#  avec sa clé SSH, exécute les opérations autorisées.
# =============================================================================

# Commande distante de collecte de métriques (POSIX sh, sans dépendance).
METRICS_CMD='printf "load=%s\n" "$(cut -d" " -f1 /proc/loadavg)";
free | awk "/^Mem:/ {printf \"mem=%d\n\", \$3*100/\$2}";
df -P / | awk "NR==2 {gsub(\"%\",\"\",\$5); print \"disk=\" \$5}";
printf "uptime=%s\n" "$(uptime -p 2>/dev/null || uptime)";
printf "cpus=%s\n" "$(nproc 2>/dev/null)"'

ssh_base_opts() {
    SSH_OPTS=(-i "$SSH_KEY"
              -o BatchMode=yes
              -o ConnectTimeout="$SSH_TIMEOUT"
              -o StrictHostKeyChecking=accept-new
              -o UserKnownHostsFile="$KNOWN_HOSTS"
              -o LogLevel=ERROR
              -o ServerAliveInterval=15)
}

# host_load NOM -> H_ID H_NAME H_ADDR H_PORT H_USER H_STATUS H_DESC
host_load() {
    local row
    is_valid_hostname "$1" || return 1
    row=$(db "SELECT id, name, address, port, ssh_user, status, description
              FROM hosts WHERE name = $(sql_quote "$1");") || return 1
    [[ -n $row ]] || return 1
    IFS=$DB_SEP read -r H_ID H_NAME H_ADDR H_PORT H_USER H_STATUS H_DESC <<<"$row"
}

host_names() { db "SELECT name FROM hosts ORDER BY name;"; }

# remote_exec NOM COMMANDE [tty]
# Exécute COMMANDE (chaîne interprétée par le shell distant) sur la machine.
# Avec "tty", un pseudo-terminal est alloué si on est en interactif.
remote_exec() {
    local name=$1 cmd=$2 tty=${3:-} tflag=()
    host_load "$name" || { msg_err "Machine inconnue : $name"; return 255; }
    ssh_base_opts
    [[ $tty == tty && -t 0 && -t 1 ]] && tflag=(-tt)
    ssh "${SSH_OPTS[@]}" "${tflag[@]}" -p "$H_PORT" "$H_USER@$H_ADDR" -- "$cmd"
}

# Vérifie qu'une machine répond en SSH et met à jour son état.
host_check() {
    local name=$1 status old
    host_load "$name" || { msg_err "Machine inconnue : $name"; return 1; }
    old=$H_STATUS
    if remote_exec "$name" 'true' </dev/null >/dev/null 2>&1; then status=up; else status=down; fi
    db "UPDATE hosts SET status = $(sql_quote "$status"), last_check = datetime('now','localtime')
        WHERE id = $(sql_int "$H_ID");"
    if [[ $old == up && $status == down ]]; then
        alert_raise WARN "" "La machine $name ($H_ADDR) ne répond plus."
    elif [[ $old == down && $status == up ]]; then
        log_event INFO host_up "$name de nouveau joignable" "" "$name"
    fi
    printf '%-20s %-25s %s\n' "$name" "$H_ADDR:$H_PORT" \
        "$([[ $status == up ]] && printf '%sjoignable%s' "$C_GRN" "$C_RST" || printf '%sindisponible%s' "$C_RED" "$C_RST")"
    [[ $status == up ]]
}

host_check_all() {
    local n
    while IFS= read -r n; do
        [[ -n $n ]] && host_check "$n"
    done < <(host_names)
    return 0
}

# Collecte CPU/RAM/disque/uptime et les enregistre dans "metrics".
host_metrics() {
    local name=$1 out load='' mem='' disk='' up='' cpus='' line
    out=$(remote_exec "$name" "$METRICS_CMD" </dev/null 2>/dev/null) || { msg_err "$name injoignable."; return 1; }
    while IFS= read -r line; do
        case $line in
            load=*)   load=${line#load=} ;;
            mem=*)    mem=${line#mem=} ;;
            disk=*)   disk=${line#disk=} ;;
            uptime=*) up=${line#uptime=} ;;
            cpus=*)   cpus=${line#cpus=} ;;
        esac
    done <<<"$out"
    [[ $load =~ ^[0-9.]+$ ]] || load=''
    is_int "$mem"  || mem=''
    is_int "$disk" || disk=''
    db "INSERT INTO metrics(host_id, load1, mem_pct, disk_pct, uptime) VALUES (
          $(sql_int "$H_ID"), ${load:-NULL}, ${mem:-NULL}, ${disk:-NULL}, $(sql_quote "$up"));"
    printf '%sÉtat de %s%s\n' "$C_BLD" "$name" "$C_RST"
    printf '  CPU      : %s cœur(s), charge 1 min = %s\n' "${cpus:-?}" "${load:-?}"
    printf '  RAM      : %s %% utilisée\n' "${mem:-?}"
    printf '  Disque / : %s %% utilisé\n' "${disk:-?}"
    printf '  Uptime   : %s\n' "${up:-?}"
}

# --- Administration des machines --------------------------------------------

# host_add NOM ADRESSE [PORT] [UTILISATEUR_SSH] [DESCRIPTION...]
host_add() {
    local name=$1 addr=$2 port=${3:-$DEFAULT_SSH_PORT} user=${4:-$DEFAULT_SSH_USER} desc=${*:5}
    is_valid_hostname "$name" || { msg_err "Nom de machine invalide."; return 1; }
    is_valid_address "$addr"  || { msg_err "Adresse invalide."; return 1; }
    is_valid_port "$port"     || { msg_err "Port invalide."; return 1; }
    is_valid_login "$user"    || { msg_err "Utilisateur SSH invalide."; return 1; }
    is_safe_text "$desc" 200  || { msg_err "Description invalide."; return 1; }
    host_load "$name" && { msg_err "La machine $name existe déjà."; return 1; }
    db "INSERT INTO hosts(name, address, port, ssh_user, description) VALUES (
          $(sql_quote "$name"), $(sql_quote "$addr"), $(sql_int "$port"),
          $(sql_quote "$user"), $(sql_quote "$desc"));" || return 1
    log_event INFO host_add "$name $user@$addr:$port"
    msg_ok "Machine $name ajoutée."
    host_check "$name" || msg_warn "Machine injoignable pour l'instant (pensez à « deploy key $name »)."
    return 0
}

host_del() {
    local name=$1
    host_load "$name" || { msg_err "Machine inconnue : $name"; return 1; }
    local active
    active=$(db_scalar "SELECT COUNT(*) FROM sessions WHERE host_id = $(sql_int "$H_ID") AND status = 'active';")
    (( active > 0 )) && msg_warn "$active session(s) active(s) sur $name seront terminées."
    confirm "Retirer $name du réseau géré ?" || return 1
    db "UPDATE sessions SET status = 'killed', ended_at = datetime('now','localtime')
        WHERE host_id = $(sql_int "$H_ID") AND status = 'active';
        DELETE FROM hosts WHERE id = $(sql_int "$H_ID");" || return 1
    log_event INFO host_del "$name"
    msg_ok "Machine $name retirée."
}

# host_mod NOM CHAMP VALEUR  (champ : address, port, ssh_user, description, name)
host_mod() {
    local name=$1 field=$2 value=${*:3}
    host_load "$name" || { msg_err "Machine inconnue : $name"; return 1; }
    case $field in
        address)     is_valid_address "$value"  || { msg_err "Adresse invalide."; return 1; } ;;
        port)        is_valid_port "$value"     || { msg_err "Port invalide."; return 1; } ;;
        ssh_user)    is_valid_login "$value"    || { msg_err "Utilisateur invalide."; return 1; } ;;
        description) is_safe_text "$value" 200  || { msg_err "Description invalide."; return 1; } ;;
        name)        is_valid_hostname "$value" || { msg_err "Nom invalide."; return 1; }
                     host_load "$value" && { msg_err "Ce nom est déjà utilisé."; return 1; } ;;
        *) msg_err "Champ modifiable : name, address, port, ssh_user, description"; return 1 ;;
    esac
    db "UPDATE hosts SET $field = $(sql_quote "$value") WHERE name = $(sql_quote "$name");" || return 1
    log_event INFO host_mod "$name $field=$value"
    msg_ok "Machine $name modifiée ($field)."
}

host_list() {
    db_table "SELECT h.name AS machine, h.address AS adresse, h.port, h.ssh_user AS compte,
                     h.status AS etat, COALESCE(h.last_check, '-') AS verifiee,
                     (SELECT COUNT(*) FROM sessions s WHERE s.host_id = h.id AND s.status = 'active') AS sessions,
                     h.description
              FROM hosts h ORDER BY h.name;"
}
