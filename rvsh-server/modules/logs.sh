#!/usr/bin/env bash
# =============================================================================
#  modules/logs.sh — journalisation, alertes et reporting
#
#  Chaque opération est écrite à deux endroits :
#    - la table SQLite "logs" (requêtes, filtres, rapports) ;
#    - le fichier texte $LOG_FILE (lisible avec tail/grep, survit à la base).
# =============================================================================

# log_event NIVEAU ACTION DETAIL [UTILISATEUR] [MACHINE]
log_event() {
    local level=$1 action=$2 detail=${3:-} user=${4:-${CUR_USER:-}} host=${5:-${CUR_HOST:-}}
    detail=${detail//$'\n'/ }
    db "INSERT INTO logs(level, user, host, action, detail) VALUES (
          $(sql_quote "$level"), $(sql_quote "$user"), $(sql_quote "$host"),
          $(sql_quote "$action"), $(sql_quote "$detail"));" 2>/dev/null
    printf '%s [%s] pid=%s user=%s host=%s action=%s %s\n' \
        "$(now)" "$level" "$$" "${user:--}" "${host:--}" "$action" "$detail" \
        >> "$LOG_FILE" 2>/dev/null
    return 0
}

# alert_raise NIVEAU UTILISATEUR MESSAGE
alert_raise() {
    local level=$1 user=$2 message=$3
    db "INSERT INTO alerts(level, user, message) VALUES (
          $(sql_quote "$level"), $(sql_quote "$user"), $(sql_quote "$message"));"
    log_event ALERT alert "$message" "$user"
    if [[ -n ${ALERT_EMAIL:-} ]] && command -v mail >/dev/null 2>&1; then
        printf '%s\n\nhostroot : %s\nDate : %s\n' "$message" "$(hostname)" "$(now)" \
            | mail -s "[RVSH][$level] $user" "$ALERT_EMAIL" 2>/dev/null &
    fi
}

alerts_pending_count() {
    db_scalar "SELECT COUNT(*) FROM alerts WHERE ack = 0;"
}

alerts_list() {
    local filter="WHERE ack = 0"
    [[ ${1:-} == all ]] && filter=""
    db_table "SELECT id, ts, level, user, message, CASE ack WHEN 1 THEN 'oui' ELSE 'non' END AS acquittee
              FROM alerts $filter ORDER BY id DESC LIMIT 50;"
}

alerts_ack() {
    local id=$1
    if [[ $id == all ]]; then
        db "UPDATE alerts SET ack = 1 WHERE ack = 0;"
    elif is_int "$id"; then
        db "UPDATE alerts SET ack = 1 WHERE id = $(sql_int "$id");"
    else
        msg_err "Usage : alert ack <id|all>"; return 1
    fi
    msg_ok "Alerte(s) acquittée(s)."
}

# logs_show [N] [filtre] — filtre sur utilisateur, machine ou action.
logs_show() {
    local n=${1:-30} filter=${2:-} where=""
    is_int "$n" || { filter=$n; n=30; }
    if [[ -n $filter ]]; then
        local q; q=$(sql_quote "%$filter%")
        where="WHERE user LIKE $q OR host LIKE $q OR action LIKE $q OR detail LIKE $q"
    fi
    db_table "SELECT * FROM (SELECT id, ts, level, user, host, action, substr(detail, 1, 60) AS detail
              FROM logs $where ORDER BY id DESC LIMIT $(sql_int "$n")) ORDER BY id;"
}

# Rapport sur l'état du réseau (évolution "génération de rapports").
# report [csv] : affichage terminal, ou export CSV dans logs/.
report_generate() {
    if [[ ${1:-} == csv ]]; then
        local out; out="$RVSH_HOME/logs/report-$(date +%Y%m%d-%H%M%S)"
        mkdir -p "$out"
        local t
        for t in hosts sessions transfers alerts; do
            sqlite3 -batch -header -csv "$DB_FILE" "SELECT * FROM $t;" > "$out/$t.csv"
        done
        sqlite3 -batch -header -csv "$DB_FILE" \
            "SELECT id, login, fullname, email, role, locked, created_at, last_login FROM users;" > "$out/users.csv"
        sqlite3 -batch -header -csv "$DB_FILE" \
            "SELECT * FROM logs WHERE ts >= datetime('now','localtime','-7 days');" > "$out/logs_7j.csv"
        msg_ok "Rapport CSV exporté dans $out"
        log_event INFO report "export csv $out"
        return 0
    fi

    printf '\n%s=== Rapport RVSH — %s ===%s\n' "$C_BLD" "$(now)" "$C_RST"
    printf '\n%s-- Machines --%s\n' "$C_CYA" "$C_RST"
    db_table "SELECT h.name AS machine, h.address AS adresse, h.status AS etat, h.last_check AS verifiee,
                     (SELECT load1 FROM metrics m WHERE m.host_id = h.id ORDER BY m.id DESC LIMIT 1) AS charge,
                     (SELECT mem_pct FROM metrics m WHERE m.host_id = h.id ORDER BY m.id DESC LIMIT 1) AS 'ram%',
                     (SELECT disk_pct FROM metrics m WHERE m.host_id = h.id ORDER BY m.id DESC LIMIT 1) AS 'disque%'
              FROM hosts h ORDER BY h.name;"
    printf '\n%s-- Utilisateurs --%s\n' "$C_CYA" "$C_RST"
    db_table "SELECT role, COUNT(*) AS nombre, SUM(locked) AS verrouilles FROM users GROUP BY role;"
    printf '\n%s-- Activité des dernières 24 h --%s\n' "$C_CYA" "$C_RST"
    db_table "SELECT action, COUNT(*) AS nombre FROM logs
              WHERE ts >= datetime('now','localtime','-1 day')
              GROUP BY action ORDER BY nombre DESC LIMIT 15;"
    printf '\n%s-- Sessions actives --%s\n' "$C_CYA" "$C_RST"
    db_table "SELECT s.id, u.login, COALESCE(h.name, 'hostroot') AS machine, s.client, s.started_at
              FROM sessions s JOIN users u ON u.id = s.user_id LEFT JOIN hosts h ON h.id = s.host_id
              WHERE s.status = 'active' ORDER BY s.id;"
    printf '\n%s-- Commandes les plus utilisées (7 j) --%s\n' "$C_CYA" "$C_RST"
    db_table "SELECT substr(detail, 1, instr(detail || ' ', ' ') - 1) AS commande, COUNT(*) AS nombre
              FROM logs WHERE action = 'cmd' AND ts >= datetime('now','localtime','-7 days')
              GROUP BY commande ORDER BY nombre DESC LIMIT 10;"
    printf '\nAlertes non acquittées : %s\n\n' "$(alerts_pending_count)"
    log_event INFO report "affichage terminal"
}
