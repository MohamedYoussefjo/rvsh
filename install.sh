#!/usr/bin/env bash
# =============================================================================
#  install.sh — installation automatisée de RVSH sur hostroot
#
#  Rejouable sans risque : ne recrée pas la base, n'écrase pas la
#  configuration, ne régénère pas les clés existantes.
#
# Usage : sudo ./install.sh [--with-ocs] [--with-vmware] [--prefix /opt/rvsh]
#
#  Étapes :
#   1. vérification du système et des privilèges
#   2. dépendances (Git, OpenSSH, SQLite, OpenSSL, jq, curl, cron [+ Docker])
#   3. compte système « rvsh » et clé SSH ed25519 de hostroot
#   4. copie du serveur dans le préfixe, répertoires et permissions
#   5. initialisation du schéma SQLite et du premier administrateur
#   6. configuration de sshd (ForceCommand) pour l'accès des clients
#   7. tâches cron (disponibilité, métriques, sauvegardes)
#   8. [option] déploiement d'OCS Inventory avec Docker Compose
# =============================================================================
set -euo pipefail

SRC=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
PREFIX=/opt/rvsh
WITH_OCS=0
WITH_VMWARE=0
SVC_USER=rvsh
SVC_HOME=/var/lib/rvsh

while (( $# )); do
    case $1 in
        --with-ocs) WITH_OCS=1 ;;
        --with-vmware) WITH_VMWARE=1 ;;
        --prefix)   PREFIX=${2:?}; shift ;;
        -h|--help)  sed -n '2,22p' "$0"; exit 0 ;;
        *) echo "Option inconnue : $1" >&2; exit 1 ;;
    esac
    shift
done
SERVER_DIR="$PREFIX/rvsh-server"

step() { printf '\n\e[1;34m==> %s\e[0m\n' "$*"; }
ok()   { printf '\e[32m[OK]\e[0m %s\n' "$*"; }

# --- 1. Vérifications -----------------------------------------------------------------
step "1/8 Vérification du système"
[[ $EUID -eq 0 ]] || { echo "Ce script doit être lancé en root : sudo $0" >&2; exit 1; }
[[ -r /etc/os-release ]] && . /etc/os-release && ok "Système : ${PRETTY_NAME:-inconnu}"
[[ -d $SRC/rvsh-server ]] || { echo "Dossier rvsh-server introuvable à côté d'install.sh" >&2; exit 1; }

# --- 2. Dépendances -------------------------------------------------------------------
step "2/8 Dépendances"
if (( WITH_OCS )); then
    bash "$SRC/rvsh-server/scripts/install_deps.sh" --with-docker
else
    bash "$SRC/rvsh-server/scripts/install_deps.sh"
fi

# --- 3. Compte de service et clé SSH -----------------------------------------------------
step "3/8 Compte système $SVC_USER"
if ! id "$SVC_USER" >/dev/null 2>&1; then
    useradd --system --create-home --home-dir "$SVC_HOME" --shell /bin/bash \
            --comment "Passerelle RVSH" "$SVC_USER"
    ok "Compte $SVC_USER créé (home $SVC_HOME)"
else
    ok "Compte $SVC_USER déjà présent"
fi
install -d -m 700 -o "$SVC_USER" -g "$SVC_USER" "$SVC_HOME/.ssh"
if [[ ! -f $SVC_HOME/.ssh/id_ed25519 ]]; then
    sudo -u "$SVC_USER" ssh-keygen -q -t ed25519 -N '' -C "rvsh@$(hostname)" -f "$SVC_HOME/.ssh/id_ed25519"
    ok "Clé SSH de hostroot générée"
else
    ok "Clé SSH de hostroot déjà présente"
fi

# --- 4. Copie des fichiers ----------------------------------------------------------------
step "4/8 Installation dans $SERVER_DIR"
install -d -m 755 "$PREFIX" "$SERVER_DIR"
for d in modules database scripts docker; do
    install -d -m 755 "$SERVER_DIR/$d"
    # Code : copié à chaque installation (mise à jour), base et .env préservés.
    find "$SRC/rvsh-server/$d" -maxdepth 1 -type f ! -name '*.db' ! -name '.env' \
        -exec install -m 644 {} "$SERVER_DIR/$d/" \;
done
install -m 755 "$SRC/rvsh-server/rvsh-server.sh" "$SERVER_DIR/rvsh-server.sh"
chmod 755 "$SERVER_DIR"/scripts/*.sh

install -d -m 750 -o root -g "$SVC_USER" "$SERVER_DIR/config"
if [[ ! -f $SERVER_DIR/config/rvsh-server.conf ]]; then
    install -m 640 -o root -g "$SVC_USER" "$SRC/rvsh-server/config/rvsh-server.conf" "$SERVER_DIR/config/"
    ok "Configuration installée"
else
    ok "Configuration existante conservée"
fi
# known_hosts des VM : modifiable par rvsh (accept-new)
touch "$SERVER_DIR/config/known_hosts"
chown "$SVC_USER:$SVC_USER" "$SERVER_DIR/config/known_hosts"; chmod 600 "$SERVER_DIR/config/known_hosts"

# Données : appartiennent au compte rvsh, inaccessibles aux autres.
for d in logs backups; do install -d -m 700 -o "$SVC_USER" -g "$SVC_USER" "$SERVER_DIR/$d"; done
chown "$SVC_USER:$SVC_USER" "$SERVER_DIR/database"; chmod 700 "$SERVER_DIR/database"
chown root:root "$SERVER_DIR/docker"; chmod 700 "$SERVER_DIR/docker"
ln -sf "$SERVER_DIR/rvsh-server.sh" /usr/local/bin/rvsh-server
ok "Fichiers installés"

# --- 5. Base de données -----------------------------------------------------------------
step "5/8 Base SQLite"
sudo -u "$SVC_USER" "$SERVER_DIR/rvsh-server.sh" init-db
if [[ -t 0 ]]; then
    sudo -u "$SVC_USER" "$SERVER_DIR/rvsh-server.sh" bootstrap-admin
else
    echo "[!] Pas de terminal : créer l'administrateur plus tard avec"
    echo "    sudo -u $SVC_USER rvsh-server bootstrap-admin"
fi

# --- 6. sshd ----------------------------------------------------------------------
step "6/8 Configuration de sshd"
SSHD_DROPIN=/etc/ssh/sshd_config.d/rvsh.conf
if ! grep -qE '^\s*Include\s+/etc/ssh/sshd_config.d/\*\.conf' /etc/ssh/sshd_config; then
    sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config
fi
install -d -m 755 /etc/ssh/sshd_config.d
cat > "$SSHD_DROPIN" <<EOF
# RVSH : le compte $SVC_USER ne peut QUE lancer le serveur RVSH.
Match User $SVC_USER
    ForceCommand $SERVER_DIR/rvsh-server.sh
    PasswordAuthentication yes
    AllowTcpForwarding no
    AllowAgentForwarding no
    AllowStreamLocalForwarding no
    X11Forwarding no
    PermitTunnel no
    PermitTTY yes
EOF
chmod 644 "$SSHD_DROPIN"
sshd -t && { systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null || service ssh reload; }
ok "sshd : ForceCommand actif pour $SVC_USER"

if [[ -t 0 ]] && ! passwd -S "$SVC_USER" 2>/dev/null | awk '{exit ($2 == "P") ? 0 : 1}'; then
    echo
    echo "Mot de passe de la passerelle SSH « $SVC_USER » (commun aux clients RVSH)."
    echo "Laisser vide pour n'autoriser que les clés SSH (plus sûr, voir README)."
    read -rs -p "Mot de passe passerelle : " gw; echo
    if [[ -n $gw ]]; then
        printf '%s:%s\n' "$SVC_USER" "$gw" | chpasswd && ok "Mot de passe passerelle défini"
    fi
    unset gw
fi

# --- 7. cron -----------------------------------------------------------------------
step "7/8 Tâches périodiques"
cat > /etc/cron.d/rvsh <<EOF
# RVSH — tâches périodiques
SHELL=/bin/bash
*/5 * * * * $SVC_USER $SERVER_DIR/scripts/check_hosts.sh >/dev/null 2>&1
30 2 * * *  $SVC_USER $SERVER_DIR/scripts/backup.sh >/dev/null 2>&1
EOF
chmod 644 /etc/cron.d/rvsh
ok "cron : vérification toutes les 5 min, sauvegarde à 2h30"

# --- 8. OCS Inventory ------------------------------------------------------------------
# --- 8. OCS Inventory ------------------------------------------------------------------
step "8/8 OCS Inventory"

if (( WITH_OCS )); then

    # 1. Start OCS containers
    step "8.1 Démarrage des conteneurs OCS"
    bash "$SERVER_DIR/scripts/deploy_ocs.sh" up

    # 2. Restore install.php inside OCS container
    step "8.2 Installation du fichier install.php"
    bash "$SERVER_DIR/scripts/init_ocs_installer.sh"

    # 3. Initialize / verify OCS MySQL database
    step "8.3 Initialisation de la base MySQL OCS"
    bash "$SERVER_DIR/scripts/init_dbocs.sh"

else
    echo "Non demandé (relancer avec --with-ocs)"
fi

# --- 9. VMware Workstation ------------------------------------------------
step "9/9 Intégration VMware Workstation"

if (( WITH_VMWARE )); then
    bash "$SERVER_DIR/scripts/install_vmware.sh"
else
    echo "Intégration VMware non demandée."
    echo "Relancer avec --with-vmware pour l'activer."
fi

cat <<EOF

$(printf '\e[1;32m')Installation terminée.$(printf '\e[0m')
  Serveur        : $SERVER_DIR
  Clé publique   : $SVC_HOME/.ssh/id_ed25519.pub  (à installer sur chaque VM)
  Test local     : sudo -u $SVC_USER rvsh-server admin
  Préparer une VM: copier rvsh-server/scripts/prepare_vm.sh sur la VM puis
                   sudo ./prepare_vm.sh -k "\$(cat $SVC_HOME/.ssh/id_ed25519.pub)"
  Côté client    : rvsh-client/rvsh.sh (renseigner config/rvsh.conf)
EOF
