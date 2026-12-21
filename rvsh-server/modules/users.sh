#!/usr/bin/env bash
# =============================================================================
#  modules/users.sh — utilisateurs RVSH : mots de passe, authentification,
#  gestion des comptes (ajout, suppression, modification, profil).
#
#  Les mots de passe sont stockés sous forme de hash SHA-512 crypt salé
#  ($6$sel$hash, même format que /etc/shadow), via "openssl passwd -6".
#  Le mot de passe passe par l'entrée standard : il n'apparaît jamais dans
#  la liste des processus (ps).
# =============================================================================

hash_password() {
    local salt
    salt=$(openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | head -c 16)
    printf '%s\n' "$1" | openssl passwd -6 -salt "$salt" -stdin
}

verify_password() {
    local password=$1 stored=$2 salt computed
    [[ $stored == \$6\$*\$* ]] || return 1
    salt=${stored#\$6\$}; salt=${salt%%\$*}
    computed=$(printf '%s\n' "$password" | openssl passwd -6 -salt "$salt" -stdin) || return 1
    [[ $computed == "$stored" ]]
}

password_policy_ok() {
    local p=$1
    if (( ${#p} < MIN_PASSWORD_LENGTH )); then
        msg_err "Le mot de passe doit contenir au moins $MIN_PASSWORD_LENGTH caractères."; return 1
    fi
    if [[ ! $p =~ [A-Za-z] || ! $p =~ [0-9] ]]; then
        msg_err "Le mot de passe doit contenir au moins une lettre et un chiffre."; return 1
    fi
    if [[ $p == *$'\n'* ]]; then
        msg_err "Caractère interdit dans le mot de passe."; return 1
    fi
    return 0
}

# Saisie d'un nouveau mot de passe avec confirmation. Résultat dans NEW_PASSWORD.
prompt_new_password() {
    local p1 p2
    read_secret p1 "Nouveau mot de passe : " || return 1
    password_policy_ok "$p1" || return 1
    read_secret p2 "Confirmation : " || return 1
    [[ $p1 == "$p2" ]] || { msg_err "Les mots de passe ne correspondent pas."; return 1; }
    NEW_PASSWORD=$p1
}

# --- Lecture des comptes -----------------------------------------------------

# user_load LOGIN -> remplit U_ID U_LOGIN U_ROLE U_LOCKED U_FULLNAME U_EMAIL U_HASH
user_load() {
    local row
    is_valid_login "$1" || return 1
    row=$(db "SELECT id, login, role, locked, fullname, email, pass_hash
              FROM users WHERE login = $(sql_quote "$1");") || return 1
    [[ -n $row ]] || return 1
    IFS=$DB_SEP read -r U_ID U_LOGIN U_ROLE U_LOCKED U_FULLNAME U_EMAIL U_HASH <<<"$row"
}

user_exists() { is_valid_login "$1" && [[ -n $(db_scalar "SELECT 1 FROM users WHERE login = $(sql_quote "$1");") ]]; }

admin_count() { db_scalar "SELECT COUNT(*) FROM users WHERE role = 'admin' AND locked = 0;"; }

# --- Authentification --------------------------------------------------------

# Hash factice : on vérifie quand même un mot de passe si le compte n'existe
# pas, pour que le temps de réponse ne révèle pas les logins valides.
DUMMY_HASH='$6$rvshdummysalt00$0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000'

# authenticate LOGIN PASSWORD -> 0 si OK (et U_* rempli), 1 sinon.
authenticate() {
    local login=$1 password=$2 failures
    if ! user_load "$login"; then
        verify_password "$password" "$DUMMY_HASH"
        log_event WARN login_failed "compte inconnu depuis $(client_address)" "$login" ""
        return 1
    fi
    if (( U_LOCKED == 1 )); then
        verify_password "$password" "$DUMMY_HASH"
        log_event WARN login_locked "tentative sur compte verrouillé depuis $(client_address)" "$login" ""
        return 1
    fi
    if verify_password "$password" "$U_HASH"; then
        db "UPDATE users SET last_login = datetime('now','localtime') WHERE id = $(sql_int "$U_ID");"
        log_event INFO login_ok "depuis $(client_address)" "$login" ""
        return 0
    fi

    log_event WARN login_failed "mot de passe incorrect depuis $(client_address)" "$login" ""
    failures=$(db_scalar "SELECT COUNT(*) FROM logs WHERE action = 'login_failed'
                          AND user = $(sql_quote "$login")
                          AND ts >= datetime('now','localtime','-$(sql_int "$FAILED_LOGIN_WINDOW") minutes');")
    if (( failures >= MAX_FAILED_LOGINS )); then
        db "UPDATE users SET locked = 1 WHERE id = $(sql_int "$U_ID");"
        alert_raise ALERT "$login" "Compte verrouillé après $failures échecs de connexion en $FAILED_LOGIN_WINDOW min (dernier client : $(client_address))"
    fi
    return 1
}

# Invite de connexion interactive (3 essais). LOGIN optionnel en $1.
# En cas de succès : U_* rempli.
login_prompt() {
    local login=${1:-} password attempt
    for attempt in 1 2 3; do
        if [[ -z $login ]]; then
            read -r -p "login : " login || return 1
        fi
        read_secret password "mot de passe RVSH pour $login : " || return 1
        if authenticate "$login" "$password"; then
            unset password
            return 0
        fi
        unset password
        sleep 2   # ralentit le bruteforce
        msg_err "Authentification refusée."
        login=''
    done
    return 1
}

# --- Gestion des comptes (mode admin) ---------------------------------------

user_add() {
    local login=$1 role=${2:-user} fullname email
    is_valid_login "$login" || { msg_err "Login invalide (minuscules, chiffres, _ ou -, 32 car. max)."; return 1; }
    is_valid_role "$role"   || { msg_err "Rôle invalide : user ou admin."; return 1; }
    user_exists "$login"    && { msg_err "L'utilisateur $login existe déjà."; return 1; }

    read -r -p "Nom complet : " fullname
    is_safe_text "$fullname" 100 || { msg_err "Nom invalide."; return 1; }
    read -r -p "E-mail (facultatif) : " email
    is_valid_email "$email" || { msg_err "E-mail invalide."; return 1; }
    prompt_new_password || return 1

    db "INSERT INTO users(login, fullname, email, role, pass_hash) VALUES (
          $(sql_quote "$login"), $(sql_quote "$fullname"), $(sql_quote "$email"),
          $(sql_quote "$role"), $(sql_quote "$(hash_password "$NEW_PASSWORD")"));" || return 1
    unset NEW_PASSWORD
    log_event INFO user_add "$login ($role)"
    msg_ok "Utilisateur $login créé (rôle : $role)."
}

user_del() {
    local login=$1
    user_load "$login" || { msg_err "Utilisateur inconnu : $login"; return 1; }
    if [[ $U_ROLE == admin && $(admin_count) -le 1 ]]; then
        msg_err "Impossible de supprimer le dernier administrateur."; return 1
    fi
    [[ $login == "${CUR_USER:-}" ]] && { msg_err "Vous ne pouvez pas supprimer votre propre compte."; return 1; }
    confirm "Supprimer $login, ses droits et son historique de sessions ?" || return 1
    db "UPDATE sessions SET status = 'killed', ended_at = datetime('now','localtime')
        WHERE user_id = $(sql_int "$U_ID") AND status = 'active';
        DELETE FROM users WHERE id = $(sql_int "$U_ID");" || return 1
    log_event INFO user_del "$login"
    msg_ok "Utilisateur $login supprimé."
}

# user_mod LOGIN CHAMP VALEUR   (champ : fullname, email, role, locked)
user_mod() {
    local login=$1 field=$2 value=${*:3}
    user_load "$login" || { msg_err "Utilisateur inconnu : $login"; return 1; }
    case $field in
        fullname) is_safe_text "$value" 100 || { msg_err "Nom invalide."; return 1; } ;;
        email)    is_valid_email "$value"   || { msg_err "E-mail invalide."; return 1; } ;;
        role)     is_valid_role "$value"    || { msg_err "Rôle : user ou admin."; return 1; }
                  if [[ $U_ROLE == admin && $value == user && $(admin_count) -le 1 ]]; then
                      msg_err "Il doit rester au moins un administrateur."; return 1
                  fi ;;
        locked)   [[ $value == 0 || $value == 1 ]] || { msg_err "locked : 0 ou 1."; return 1; }
                  if [[ $value == 1 && $U_ROLE == admin && $(admin_count) -le 1 ]]; then
                      msg_err "Impossible de verrouiller le dernier administrateur."; return 1
                  fi ;;
        *) msg_err "Champ modifiable : fullname, email, role, locked"; return 1 ;;
    esac
    # Le nom de colonne vient de la liste blanche du case ci-dessus.
    db "UPDATE users SET $field = $(sql_quote "$value") WHERE id = $(sql_int "$U_ID");" || return 1
    log_event INFO user_mod "$login $field=$value"
    msg_ok "Utilisateur $login modifié ($field)."
}

user_set_password() {
    local login=$1
    user_load "$login" || { msg_err "Utilisateur inconnu : $login"; return 1; }
    prompt_new_password || return 1
    db "UPDATE users SET pass_hash = $(sql_quote "$(hash_password "$NEW_PASSWORD")")
        WHERE id = $(sql_int "$U_ID");" || return 1
    unset NEW_PASSWORD
    log_event INFO passwd "mot de passe de $login réinitialisé"
    msg_ok "Mot de passe de $login modifié."
}

user_list() {
    db_table "SELECT u.login, u.fullname AS nom, u.email, u.role,
                     CASE u.locked WHEN 1 THEN 'oui' ELSE 'non' END AS verrouille,
                     COALESCE(u.last_login, '-') AS derniere_connexion,
                     (SELECT group_concat(h.name, ',') FROM user_hosts uh JOIN hosts h ON h.id = uh.host_id
                      WHERE uh.user_id = u.id) AS machines
              FROM users u ORDER BY u.login;"
}

# --- Fonctions utilisateur (mode connect) ----------------------------------

# Changement de son propre mot de passe (ancien mot de passe exigé).
self_passwd() {
    local login=$1 old
    user_load "$login" || return 1
    read_secret old "Mot de passe actuel : " || return 1
    if ! verify_password "$old" "$U_HASH"; then
        log_event WARN passwd_failed "ancien mot de passe incorrect" "$login"
        msg_err "Mot de passe actuel incorrect."; return 1
    fi
    prompt_new_password || return 1
    db "UPDATE users SET pass_hash = $(sql_quote "$(hash_password "$NEW_PASSWORD")")
        WHERE id = $(sql_int "$U_ID");" || return 1
    unset NEW_PASSWORD old
    log_event INFO passwd "changement de mot de passe" "$login"
    msg_ok "Mot de passe modifié."
}

# Modification des informations personnelles.
self_profile() {
    local login=$1 fullname email
    user_load "$login" || return 1
    printf 'Laisser vide pour conserver la valeur actuelle.\n'
    read -r -p "Nom complet [$U_FULLNAME] : " fullname
    read -r -p "E-mail [$U_EMAIL] : " email
    fullname=${fullname:-$U_FULLNAME}; email=${email:-$U_EMAIL}
    is_safe_text "$fullname" 100 || { msg_err "Nom invalide."; return 1; }
    is_valid_email "$email"     || { msg_err "E-mail invalide."; return 1; }
    db "UPDATE users SET fullname = $(sql_quote "$fullname"), email = $(sql_quote "$email")
        WHERE id = $(sql_int "$U_ID");" || return 1
    log_event INFO profile "mise à jour du profil" "$login"
    msg_ok "Profil mis à jour."
}

# finger [LOGIN] : informations publiques sur un utilisateur.
user_finger() {
    local login=$1
    user_load "$login" || { msg_err "Utilisateur inconnu : $login"; return 1; }
    printf '%sLogin%s      : %s\n' "$C_BLD" "$C_RST" "$U_LOGIN"
    printf '%sNom%s        : %s\n' "$C_BLD" "$C_RST" "${U_FULLNAME:--}"
    printf '%sE-mail%s     : %s\n' "$C_BLD" "$C_RST" "${U_EMAIL:--}"
    printf '%sRôle%s       : %s\n' "$C_BLD" "$C_RST" "$U_ROLE"
    printf '%sMachines%s   : %s\n' "$C_BLD" "$C_RST" \
        "$(db_scalar "SELECT COALESCE(group_concat(h.name, ', '), '-') FROM user_hosts uh
                      JOIN hosts h ON h.id = uh.host_id WHERE uh.user_id = $(sql_int "$U_ID");")"
    printf '%sConnecté%s   : %s\n' "$C_BLD" "$C_RST" \
        "$(db_scalar "SELECT COALESCE(group_concat(COALESCE(h.name,'hostroot'), ', '), 'non') FROM sessions s
                      LEFT JOIN hosts h ON h.id = s.host_id
                      WHERE s.user_id = $(sql_int "$U_ID") AND s.status = 'active';")"
}

# Création du premier administrateur (install.sh).
bootstrap_admin() {
    local login
    if [[ $(admin_count) -gt 0 ]]; then
        msg_info "Un administrateur existe déjà : rien à faire."; return 0
    fi
    printf 'Création du premier administrateur RVSH.\n'
    read -r -p "Login administrateur [admin] : " login
    login=${login:-admin}
    CUR_USER="install" user_add "$login" admin
}
