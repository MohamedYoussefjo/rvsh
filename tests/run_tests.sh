#!/usr/bin/env bash
# =============================================================================
#  tests/run_tests.sh — tests automatiques de RVSH (sans VM ni réseau)
#
#  Teste la logique du serveur sur une base SQLite temporaire : validation
#  des entrées, injection SQL, mots de passe, verrouillage, droits, sessions,
#  messages, contrôle des commandes, transferts, protocole client/serveur.
#  Prérequis : bash, sqlite3, openssl.     Usage : ./tests/run_tests.sh
# =============================================================================
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SERVER="$ROOT/rvsh-server"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS + 1)); printf '  \e[32m✔\e[0m %s\n' "$1"; }
ko()   { FAIL=$((FAIL + 1)); printf '  \e[31m✘ %s\e[0m\n' "$1"; }
check() { local d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else ko "$d"; fi; }
refute() { local d=$1; shift; if "$@" >/dev/null 2>&1; then ko "$d"; else ok "$d"; fi; }
assert() { if eval "$2"; then ok "$1"; else ko "$1"; fi; }
eq() { if [[ $2 == "$3" ]]; then ok "$1"; else ko "$1 (attendu « $3 », obtenu « $2 »)"; fi; }

# --- Environnement de test : copie du serveur dans un dossier temporaire ---
cp -r "$SERVER" "$TMP/srv"
export RVSH_HOME="$TMP/srv"
mkdir -p "$RVSH_HOME/logs"
source "$RVSH_HOME/config/rvsh-server.conf"
# Sous Git Bash (Windows), sqlite3.exe ne comprend pas les chemins /tmp : cygpath -m.
winpath() { cygpath -m "$1" 2>/dev/null || printf '%s' "$1"; }
DB_FILE="$TMP/test.db"; LOG_FILE="$TMP/test.log"; BACKUP_DIR=$(winpath "$TMP/bk")
KNOWN_HOSTS="$TMP/kh"; MAX_FAILED_LOGINS=3; FAILED_LOGIN_WINDOW=10
for m in common; do source "$RVSH_HOME/modules/$m.sh"; done
source "$RVSH_HOME/database/db.sh"
for m in logs users hosts permissions sessions inventory automation connect admin; do
    source "$RVSH_HOME/modules/$m.sh"
done
CUR_USER=test; CUR_HOST=''
# Les VM ne sont pas disponibles : on simule l'exécution distante.
remote_exec() { host_load "$1" >/dev/null || return 255; echo "SIMULE:$2"; }
sleep() { :; }   # pas d'attente anti-bruteforce pendant les tests

printf '\n\e[1mBase de données\e[0m\n'
check "initialisation du schéma"           db_init
check "réinitialisation idempotente"       db_init
check "base prête"                         db_ready
eq    "version du schéma"                  "$(db_scalar "SELECT value FROM config WHERE key='schema_version';")" "1"

printf '\n\e[1mValidation des entrées\e[0m\n'
check  "login valide"                      is_valid_login alice
refute "login avec majuscule"              is_valid_login Alice
refute "login avec ;"                      is_valid_login "a;rm"
refute "login vide"                        is_valid_login ""
check  "nom de machine valide"             is_valid_hostname vm-1.lab
refute "nom de machine avec espace"        is_valid_hostname "vm 1"
check  "port valide"                       is_valid_port 2222
refute "port 0"                            is_valid_port 0
refute "port 70000"                        is_valid_port 70000
check  "chemin sûr"                        is_safe_path /home/rvsh/notes.txt
refute "chemin avec .."                    is_safe_path ../../etc/shadow
refute "chemin avec espace"                is_safe_path "/tmp/a b"
check  "e-mail valide"                     is_valid_email a.b@utt.fr
refute "e-mail invalide"                   is_valid_email "pas un mail"

printf '\n\e[1mInjection SQL\e[0m\n'
eq "échappement des quotes" "$(sql_quote "O'Brien")" "'O''Brien'"
eq "sql_int refuse le texte" "$(sql_int "1; DROP TABLE users")" "NULL"
db "INSERT INTO messages(from_user, to_user, body) VALUES ('x', 'y', $(sql_quote "'); DROP TABLE users; --"));"
check "la table users existe toujours"     db "SELECT COUNT(*) FROM users;"
eq    "le texte malveillant est stocké tel quel" \
      "$(db_scalar "SELECT body FROM messages WHERE from_user='x';")" "'); DROP TABLE users; --"

printf '\n\e[1mMots de passe\e[0m\n'
H=$(hash_password 'Secret123')
assert "format SHA-512 crypt"             '[[ $H == \$6\$*\$* ]]'
check  "bon mot de passe accepté"          verify_password 'Secret123' "$H"
refute "mauvais mot de passe refusé"       verify_password 'secret123' "$H"
H2=$(hash_password 'Secret123')
assert "sel aléatoire (hash différents)"  '[[ $H != "$H2" ]]'
refute "politique : trop court"            password_policy_ok 'a1'
refute "politique : sans chiffre"          password_policy_ok 'abcdefghij'
check  "politique : correct"               password_policy_ok 'abcdefgh1'

printf '\n\e[1mUtilisateurs\e[0m\n'
add_user() {  # login role password
    db "INSERT INTO users(login, fullname, role, pass_hash) VALUES (
          $(sql_quote "$1"), 'Test', $(sql_quote "$2"), $(sql_quote "$(hash_password "$3")"));"
}
add_user admin admin 'Admin1234'
add_user alice user 'Alice1234'
add_user bob   user 'Bob12345'
check  "authentification correcte"         authenticate alice 'Alice1234'
eq     "rôle chargé"                       "$U_ROLE" "user"
refute "mauvais mot de passe"              authenticate alice 'mauvais'
refute "compte inconnu"                    authenticate mallory 'x'
authenticate bob x; authenticate bob y; authenticate bob z
eq     "verrouillage après 3 échecs"       "$(db_scalar "SELECT locked FROM users WHERE login='bob';")" "1"
refute "compte verrouillé refusé même avec le bon mot de passe" authenticate bob 'Bob12345'
assert "alerte créée"                     '[[ $(alerts_pending_count) -ge 1 ]]'
CUR_USER=admin
check  "déverrouillage par l'admin"        user_mod bob locked 0
check  "bob peut se reconnecter"           authenticate bob 'Bob12345'
refute "rôle invalide refusé"              user_mod bob role root
refute "dernier admin non rétrogradable"   user_mod admin role user

printf '\n\e[1mMachines et droits\e[0m\n'
host_check() { return 0; }    # pas de réseau pendant les tests
check  "ajout vm1"                         host_add vm1 192.168.56.11 22 rvsh "Machine A"
check  "ajout vm2"                         host_add vm2 192.168.56.12
refute "doublon refusé"                    host_add vm1 10.0.0.1
refute "adresse invalide refusée"          host_add vm3 'x;reboot'
check  "modification du port"              host_mod vm2 port 2222
eq     "port modifié"                      "$(db_scalar "SELECT port FROM hosts WHERE name='vm2';")" "2222"
host_load vm1; VM1=$H_ID; host_load vm2; VM2=$H_ID
user_load alice; ALICE=$U_ID; user_load admin; ADMIN=$U_ID
refute "alice n'a pas accès à vm1"         perm_can_access "$ALICE" user "$VM1"
check  "attribution du droit"              perm_grant alice vm1
check  "alice a accès à vm1"               perm_can_access "$ALICE" user "$VM1"
refute "alice n'a toujours pas accès à vm2" perm_can_access "$ALICE" user "$VM2"
check  "l'admin a accès à tout"            perm_can_access "$ADMIN" admin "$VM2"
check  "retrait du droit"                  perm_revoke alice vm1
refute "accès retiré"                      perm_can_access "$ALICE" user "$VM1"
perm_grant alice vm1 >/dev/null

printf '\n\e[1mContrôle des commandes\e[0m\n'
check  "ls -la autorisé"                   command_allowed user "ls -la /tmp"
check  "df -h autorisé"                    command_allowed user "df -h"
refute "chaînage ; refusé"                 command_allowed user "ls; rm -rf ~"
refute "pipe refusé"                       command_allowed user "cat /etc/passwd | nc x 1"
refute "substitution \$( ) refusée"        command_allowed user 'echo $(id)'
refute "backquotes refusées"               command_allowed user 'echo `id`'
refute "redirection refusée"               command_allowed user "echo x > /etc/motd"
refute "commande hors liste refusée"       command_allowed user "bash -i"
refute "env refusé"                        command_allowed user "env bash"
check  "admin non restreint"               command_allowed admin "systemctl status ssh | head"

printf '\n\e[1mSessions et navigation\e[0m\n'
S1=$(session_open "$ALICE" "$VM1" "")
S2=$(session_open "$ALICE" "$VM2" "$S1")
eq     "session imbriquée (parent)"        "$(db_scalar "SELECT parent_id FROM sessions WHERE id=$S2;")" "$S1"
eq     "2 sessions actives"                "$(db_scalar "SELECT COUNT(*) FROM sessions WHERE status='active';")" "2"
session_close "$S2"
eq     "fermeture d'un niveau"             "$(session_status "$S2")" "closed"
sessions_close_mine
eq     "fermeture de toutes les sessions du processus" "$(session_status "$S1")" "closed"
db "INSERT INTO sessions(user_id, host_id, pid) VALUES ($ALICE, $VM1, 999999);"
sessions_cleanup
eq     "session orpheline nettoyée"        "$(db_scalar "SELECT COUNT(*) FROM sessions WHERE status='active';")" "0"

# Pile de navigation du shell (figure 6 : A -> B -> exit -> A)
lv_push "$ALICE" alice user "$VM1" vm1 >/dev/null
lv_push "$ALICE" alice user "$VM2" vm2 >/dev/null
eq     "pile : 2 niveaux"                  "${#LV_SID[@]}" "2"
eq     "machine courante vm2"              "$CUR_HOST" "vm2"
lv_pop >/dev/null
eq     "exit : retour sur vm1"             "$CUR_HOST" "vm1"
lv_pop >/dev/null
eq     "pile vide"                         "${#LV_SID[@]}" "0"

printf '\n\e[1mMessages\e[0m\n'
check  "write vers alice"                  msg_send bob alice "Bonjour Alice"
refute "write vers inconnu"                msg_send bob zorro "x"
OUT=$(msg_show_unread alice)
check  "message affiché"                   grep -q "Bonjour Alice" <<<"$OUT"
eq     "message marqué lu"                 "$(db_scalar "SELECT COUNT(*) FROM messages WHERE to_user='alice' AND is_read=0;")" "0"

printf '\n\e[1mTransferts\e[0m\n'
perm_grant alice vm2 >/dev/null
check  "demande de transfert"              transfer_request "$ALICE" user vm1 /home/rvsh/a.txt vm2 /tmp/a.txt
refute "chemin dangereux refusé"           transfer_request "$ALICE" user vm1 '/tmp/$(reboot)' vm2 /tmp/x
perm_revoke alice vm2 >/dev/null
refute "accès requis aux deux machines"    transfer_request "$ALICE" user vm1 /tmp/a vm2 /tmp/b
eq     "1 transfert en attente"            "$(db_scalar "SELECT COUNT(*) FROM transfers WHERE status='pending';")" "1"
CUR_USER=admin
check  "refus par l'admin"                 transfer_reject 1
eq     "statut rejected"                   "$(db_scalar "SELECT status FROM transfers WHERE id=1;")" "rejected"

printf '\n\e[1mJournalisation\e[0m\n'
assert "logs en base"                     '[[ $(db_scalar "SELECT COUNT(*) FROM logs;") -gt 10 ]]'
check  "fichier de log écrit"              grep -q "login_failed" "$LOG_FILE"
check  "aucun mot de passe en clair dans les logs" bash -c "! grep -q 'Alice1234' '$LOG_FILE'"

printf '\n\e[1mProtocole client / serveur\e[0m\n'
cp "$RVSH_HOME/config/rvsh-server.conf" "$TMP/conf"
printf 'DB_FILE=%q\nLOG_FILE=%q\n' "$DB_FILE" "$LOG_FILE" >> "$TMP/conf"
SRV="$RVSH_HOME/rvsh-server.sh"
eq     "ping"                              "$(RVSH_CONF="$TMP/conf" bash "$SRV" ping)" "pong"
eq     "ping via SSH_ORIGINAL_COMMAND"     "$(SSH_ORIGINAL_COMMAND=ping RVSH_CONF="$TMP/conf" bash "$SRV")" "pong"
refute "init-db interdit à distance"       env SSH_ORIGINAL_COMMAND=init-db RVSH_CONF="$TMP/conf" bash "$SRV"
refute "demande inconnue refusée"          env SSH_ORIGINAL_COMMAND='; reboot' RVSH_CONF="$TMP/conf" bash "$SRV"
refute "connect sans terminal refusé"      env SSH_ORIGINAL_COMMAND='connect vm1' RVSH_CONF="$TMP/conf" bash "$SRV" </dev/null
refute "exec mal encodé refusé"            env SSH_ORIGINAL_COMMAND='exec vm1 $(id)' RVSH_CONF="$TMP/conf" bash "$SRV" </dev/null

printf '\n\e[1mSauvegarde\e[0m\n'
check  "backup SQLite"                     backup_run
check  "fichier de sauvegarde présent"     bash -c "ls '$BACKUP_DIR'/rvsh-2*.db.gz"

printf '\n\e[1mClient\e[0m\n'
CLIENT="$ROOT/rvsh-client/rvsh.sh"
check  "aide du client"                    bash "$CLIENT" help
refute "nom de machine invalide refusé"    bash "$CLIENT" connect 'vm1;id'
refute "login invalide refusé"             bash "$CLIENT" connect vm1 'Root!'

printf '\n%d réussi(s), %d échoué(s)\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
