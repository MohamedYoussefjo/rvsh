#!/usr/bin/env bash
# =============================================================================
#  modules/sessions.sh — sessions RVSH, historique de connexion, messages
#
#  Une "session" correspond à un niveau de navigation : se connecter à A puis
#  à B crée deux sessions, B ayant A pour parent (exit sur B ramène sur A).
#  Toutes les sessions d'un même processus rvsh-server partagent son PID :
#  si le processus disparaît (coupure réseau...), cleanup les ferme.
# =============================================================================

# session_open USER_ID HOST_ID|"" PARENT_ID|"" -> affiche l'id créé
session_open() {
    local uid=$1 hid=${2:-} parent=${3:-}
    db "INSERT INTO sessions(user_id, host_id, parent_id, pid, client) VALUES (
          $(sql_int "$uid"), $(sql_int "$hid"), $(sql_int "$parent"), $$,
          $(sql_quote "$(client_address)"));
        SELECT last_insert_rowid();"
}

session_close() {
    local sid=$1
    db "UPDATE sessions SET status = 'closed', ended_at = datetime('now','localtime')
        WHERE id = $(sql_int "$sid") AND status = 'active';"
}

session_status() { db_scalar "SELECT status FROM sessions WHERE id = $(sql_int "$1");"; }

# Ferme toutes les sessions encore actives du processus courant (trap EXIT).
sessions_close_mine() {
    [[ -n ${DB_FILE:-} && -r ${DB_FILE:-} ]] || return 0
    db "UPDATE sessions SET status = 'closed', ended_at = datetime('now','localtime')
        WHERE pid = $$ AND status = 'active';" 2>/dev/null
}

# Ferme les sessions dont le processus n'existe plus (appelé par cron).
sessions_cleanup() {
    local sid pid n=0
    while IFS=$DB_SEP read -r sid pid; do
        [[ -n $sid ]] || continue
        if ! kill -0 "$pid" 2>/dev/null; then
            db "UPDATE sessions SET status = 'closed', ended_at = datetime('now','localtime')
                WHERE id = $(sql_int "$sid");"
            n=$((n + 1))
        fi
    done < <(db "SELECT id, pid FROM sessions WHERE status = 'active';")
    (( n > 0 )) && log_event INFO session_cleanup "$n session(s) orpheline(s) fermée(s)" "cron" ""
    return 0
}

# who : sessions actives sur une machine donnée.
sessions_who() {
    local hid=$1
    db_table "SELECT u.login AS utilisateur, s.started_at AS depuis, s.client AS depuis_adresse, s.id AS session
              FROM sessions s JOIN users u ON u.id = s.user_id
              WHERE s.status = 'active' AND s.host_id = $(sql_int "$hid") ORDER BY s.started_at;"
}

# rusers : sessions actives sur tout le réseau.
sessions_rusers() {
    db_table "SELECT u.login AS utilisateur, COALESCE(h.name, 'hostroot (admin)') AS machine,
                     s.started_at AS depuis, s.client AS adresse
              FROM sessions s JOIN users u ON u.id = s.user_id LEFT JOIN hosts h ON h.id = s.host_id
              WHERE s.status = 'active' ORDER BY machine, u.login;"
}

# Liste pour l'administrateur : actives, ou historique complet avec "all".
sessions_list() {
    local filter="WHERE s.status = 'active'" limit=""
    if [[ ${1:-} == all ]]; then filter=""; limit="LIMIT 100"; fi
    db_table "SELECT s.id, u.login AS utilisateur, COALESCE(h.name, 'hostroot') AS machine,
                     COALESCE(s.parent_id, '-') AS parent, s.pid, s.client AS adresse,
                     s.started_at AS debut, COALESCE(s.ended_at, '-') AS fin, s.status AS etat
              FROM sessions s JOIN users u ON u.id = s.user_id LEFT JOIN hosts h ON h.id = s.host_id
              $filter ORDER BY s.id DESC $limit;"
}

# Termine une session (et le processus rvsh correspondant).
session_kill() {
    local sid=$1 pid
    is_int "$sid" || { msg_err "Usage : session kill <id>"; return 1; }
    pid=$(db_scalar "SELECT pid FROM sessions WHERE id = $(sql_int "$sid") AND status = 'active';")
    [[ -n $pid ]] || { msg_err "Aucune session active avec l'id $sid."; return 1; }
    [[ $pid == "$$" ]] && { msg_err "Impossible de terminer votre propre session."; return 1; }
    db "UPDATE sessions SET status = 'killed', ended_at = datetime('now','localtime')
        WHERE pid = $(sql_int "$pid") AND status = 'active';"
    kill -TERM "$pid" 2>/dev/null
    log_event WARN session_kill "session $sid (pid $pid) terminée par l'administrateur"
    msg_ok "Session $sid terminée."
}

# --- Messages entre utilisateurs --------------------------------------------

# msg_send DE A TEXTE
msg_send() {
    local from=$1 to=$2 body=$3
    user_exists "$to" || { msg_err "Utilisateur inconnu : $to"; return 1; }
    is_safe_text "$body" 500 && [[ -n $body ]] || { msg_err "Message vide ou trop long."; return 1; }
    db "INSERT INTO messages(from_user, to_user, body) VALUES (
          $(sql_quote "$from"), $(sql_quote "$to"), $(sql_quote "$body"));"
    log_event INFO write "à $to" "$from"
    msg_ok "Message envoyé à $to."
}

# wall : message à tous les utilisateurs connectés.
msg_wall() {
    local from=$1 body=$2 to n=0
    is_safe_text "$body" 500 && [[ -n $body ]] || { msg_err "Message vide ou trop long."; return 1; }
    while IFS= read -r to; do
        [[ -n $to ]] || continue
        db "INSERT INTO messages(from_user, to_user, body) VALUES (
              $(sql_quote "$from"), $(sql_quote "$to"), $(sql_quote "[wall] $body"));"
        n=$((n + 1))
    done < <(db "SELECT DISTINCT u.login FROM sessions s JOIN users u ON u.id = s.user_id
                 WHERE s.status = 'active';")
    log_event INFO wall "$body" "$from"
    msg_ok "Message diffusé à $n utilisateur(s) connecté(s)."
}

# Affiche (et marque comme lus) les messages non lus d'un utilisateur.
msg_show_unread() {
    local login=$1 id from at body shown=0
    while IFS=$DB_SEP read -r id from at body; do
        [[ -n $id ]] || continue
        printf '%s[message de %s, %s]%s %s\n' "$C_YEL" "$from" "$at" "$C_RST" "$body"
        db "UPDATE messages SET is_read = 1 WHERE id = $(sql_int "$id");"
        shown=1
    done < <(db "SELECT id, from_user, sent_at, body FROM messages
                 WHERE to_user = $(sql_quote "$login") AND is_read = 0 ORDER BY id;")
    return 0
}
