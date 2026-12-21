#!/usr/bin/env bash
# =============================================================================
#  modules/automation.sh — opérations d'installation/configuration sur les
#  machines gérées, exécution groupée, transferts de fichiers validés.
# =============================================================================

# --- Déploiement ---------------------------------------------------------------

# Copie la clé publique de hostroot sur la VM (mot de passe du compte
# de service demandé une seule fois par ssh-copy-id).
deploy_key() {
    local name=$1
    host_load "$name" || { msg_err "Machine inconnue : $name"; return 1; }
    [[ -r $SSH_KEY.pub ]] || { msg_err "Clé publique absente : $SSH_KEY.pub (relancer install.sh)"; return 1; }
    printf 'Copie de la clé de hostroot vers %s@%s:%s\n' "$H_USER" "$H_ADDR" "$H_PORT"
    printf 'Le mot de passe du compte %s sur %s va être demandé.\n' "$H_USER" "$name"
    if ssh-copy-id -i "$SSH_KEY.pub" -p "$H_PORT" \
            -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$KNOWN_HOSTS" \
            "$H_USER@$H_ADDR"; then
        log_event INFO deploy_key "$name"
        host_check "$name"
    else
        log_event ERROR deploy_key "échec sur $name"
        msg_err "Échec de la copie de la clé."; return 1
    fi
}

# Installe et lance l'agent OCS Inventory sur la VM.
# Nécessite la règle sudo restreinte posée par scripts/prepare_vm.sh.
deploy_agent() {
    local name=$1 server_url
    host_load "$name" || { msg_err "Machine inconnue : $name"; return 1; }
    server_url="${OCS_AGENT_SERVER:-http://$(hostname -I 2>/dev/null | awk '{print $1}'):8080/ocsinventory}"
    printf 'Installation de l agent OCS sur %s (serveur : %s)...\n' "$name" "$server_url"
    if remote_exec "$name" "sudo -n /usr/local/sbin/rvsh-ocs-agent $(sh_quote "$server_url")" tty; then
        log_event INFO deploy_agent "$name -> $server_url"
        msg_ok "Agent OCS installé et inventaire envoyé depuis $name."
    else
        log_event ERROR deploy_agent "échec sur $name"
        msg_err "Échec. La VM a-t-elle été préparée avec scripts/prepare_vm.sh ?"; return 1
    fi
}

# Exécute une commande sur une machine, plusieurs (a,b,c) ou toutes (all).
deploy_run() {
    local target=$1 cmd=${*:2} names=() n rc ok=0 ko=0
    [[ -n $target && -n $cmd ]] || { msg_err "Usage : run <machine|m1,m2|all> <commande>"; return 1; }
    if [[ $target == all ]]; then
        mapfile -t names < <(host_names)
    else
        IFS=',' read -ra names <<<"$target"
    fi
    log_event INFO run "[$target] $cmd"
    for n in "${names[@]}"; do
        [[ -n $n ]] || continue
        printf '%s==== %s ====%s\n' "$C_BLD" "$n" "$C_RST"
        remote_exec "$n" "$cmd" </dev/null; rc=$?
        if (( rc == 0 )); then ok=$((ok + 1)); else ko=$((ko + 1)); printf '%s(code retour %s)%s\n' "$C_RED" "$rc" "$C_RST"; fi
    done
    printf 'Terminé : %d succès, %d échec(s).\n' "$ok" "$ko"
}

# --- Transferts de fichiers (soumis à l'accord de l'administrateur) ---------

# transfer_request USER_ID ROLE MACHINE_SOURCE CHEMIN_SOURCE MACHINE_DEST CHEMIN_DEST
transfer_request() {
    local uid=$1 role=$2 src=$3 spath=$4 dst=$5 dpath=$6 sid did
    is_safe_path "$spath" && is_safe_path "$dpath" || {
        msg_err "Chemin invalide (caractères autorisés : lettres, chiffres . _ / ~ + -)"; return 1; }
    host_load "$src" || { msg_err "Machine inconnue : $src"; return 1; }; sid=$H_ID
    host_load "$dst" || { msg_err "Machine inconnue : $dst"; return 1; }; did=$H_ID
    perm_can_access "$uid" "$role" "$sid" && perm_can_access "$uid" "$role" "$did" || {
        msg_err "Vous devez avoir accès aux deux machines."; return 1; }
    local id
    id=$(db "INSERT INTO transfers(user_id, src_host_id, src_path, dst_host_id, dst_path) VALUES (
               $(sql_int "$uid"), $(sql_int "$sid"), $(sql_quote "$spath"),
               $(sql_int "$did"), $(sql_quote "$dpath"));
             SELECT last_insert_rowid();") || return 1
    log_event INFO transfer_request "#$id $src:$spath -> $dst:$dpath"
    alert_raise INFO "${CUR_USER:-}" "Demande de transfert #$id : $src:$spath -> $dst:$dpath"
    msg_ok "Demande de transfert #$id enregistrée ; en attente de validation par l'administrateur."
}

transfer_list() {
    local where=""
    [[ -n ${1:-} ]] && where="WHERE t.user_id = $(sql_int "$1")"
    [[ ${2:-} == pending ]] && where="WHERE t.status = 'pending'"
    db_table "SELECT t.id, u.login AS demandeur, hs.name || ':' || t.src_path AS source,
                     hd.name || ':' || t.dst_path AS destination, t.status AS etat,
                     t.requested_at AS demande, COALESCE(t.decided_by, '-') AS par
              FROM transfers t JOIN users u ON u.id = t.user_id
              JOIN hosts hs ON hs.id = t.src_host_id JOIN hosts hd ON hd.id = t.dst_host_id
              $where ORDER BY t.id DESC LIMIT 50;"
}

# Copie src -> dst en passant par hostroot (les VM ne se parlent pas).
transfer_execute() {
    local id=$1 row src spath dst dpath status
    row=$(db "SELECT hs.name, t.src_path, hd.name, t.dst_path, t.status FROM transfers t
              JOIN hosts hs ON hs.id = t.src_host_id JOIN hosts hd ON hd.id = t.dst_host_id
              WHERE t.id = $(sql_int "$id");")
    [[ -n $row ]] || { msg_err "Transfert #$id introuvable."; return 1; }
    IFS=$DB_SEP read -r src spath dst dpath status <<<"$row"
    [[ $status == pending ]] || { msg_err "Le transfert #$id est déjà « $status »."; return 1; }
    # Revalidation défensive : les chemins viennent de la base.
    is_safe_path "$spath" && is_safe_path "$dpath" || { msg_err "Chemins invalides."; return 1; }

    db "UPDATE transfers SET status = 'approved', decided_at = datetime('now','localtime'),
        decided_by = $(sql_quote "$CUR_USER") WHERE id = $(sql_int "$id");"
    printf 'Copie %s:%s -> %s:%s ...\n' "$src" "$spath" "$dst" "$dpath"
    if remote_exec "$src" "cat -- $(sh_quote "$spath")" </dev/null \
        | remote_exec "$dst" "cat > $(sh_quote "$dpath")"; then
        db "UPDATE transfers SET status = 'done' WHERE id = $(sql_int "$id");"
        log_event INFO transfer_done "#$id $src:$spath -> $dst:$dpath"
        msg_ok "Transfert #$id effectué."
    else
        db "UPDATE transfers SET status = 'failed' WHERE id = $(sql_int "$id");"
        log_event ERROR transfer_failed "#$id"
        msg_err "Échec du transfert #$id."; return 1
    fi
}

transfer_reject() {
    local id=$1
    is_int "$id" || { msg_err "Usage : transfer reject <id>"; return 1; }
    [[ $(db_scalar "SELECT status FROM transfers WHERE id = $(sql_int "$id");") == pending ]] \
        || { msg_err "Aucun transfert en attente avec l'id $id."; return 1; }
    db "UPDATE transfers SET status = 'rejected', decided_at = datetime('now','localtime'),
        decided_by = $(sql_quote "$CUR_USER") WHERE id = $(sql_int "$id");"
    log_event INFO transfer_rejected "#$id"
    msg_ok "Transfert #$id refusé."
}

# --- Sauvegarde -----------------------------------------------------------------
backup_run() {
    local dir=${BACKUP_DIR} stamp file
    stamp=$(date +%Y%m%d-%H%M%S)
    mkdir -p "$dir" && chmod 700 "$dir"
    file="$dir/rvsh-$stamp.db"
    sqlite3 "$DB_FILE" ".backup '$file'" || { msg_err "Échec de la sauvegarde SQLite."; return 1; }
    tar -czf "$dir/rvsh-config-$stamp.tar.gz" -C "$RVSH_HOME" config 2>/dev/null
    gzip -f "$file"
    # Rotation : on garde les BACKUP_KEEP plus récentes de chaque type.
    ls -1t "$dir"/rvsh-2*.db.gz 2>/dev/null | tail -n +$((BACKUP_KEEP + 1)) | xargs -r rm -f
    ls -1t "$dir"/rvsh-config-*.tar.gz 2>/dev/null | tail -n +$((BACKUP_KEEP + 1)) | xargs -r rm -f
    log_event INFO backup "$file.gz" "${CUR_USER:-cron}" ""
    msg_ok "Sauvegarde : $file.gz"
}
