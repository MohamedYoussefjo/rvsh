
#!/usr/bin/env bash
# RVSH - Installation de l'intégration VMware Workstation
set -Eeuo pipefail

SVC_USER="rvsh"
SVC_HOME="/var/lib/rvsh"
KEY="$SVC_HOME/.ssh/vmware_windows"
CONFIG="/etc/rvsh-vmware.conf"
SERVICE="/etc/systemd/system/rvsh-vmware-tunnel.service"

step() { echo -e "\n\033[1;34m==> $*\033[0m"; }
die() { echo "[ERREUR] $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "Exécuter ce script en root."
id "$SVC_USER" >/dev/null 2>&1 || die "Compte rvsh absent."
command -v ssh >/dev/null || die "OpenSSH client absent."
command -v ssh-keyscan >/dev/null || die "ssh-keyscan absent."
command -v curl >/dev/null || die "curl absent."

step "1/5 Configuration du PC Windows"

read -rp "Utilisateur Windows [medus] : " WIN_USER
WIN_USER=${WIN_USER:-medus}

read -rp "Adresse IP Windows [192.168.167.1] : " WIN_HOST
WIN_HOST=${WIN_HOST:-192.168.167.1}

read -rp "Port SSH Windows [22] : " WIN_PORT
WIN_PORT=${WIN_PORT:-22}

read -rp "Port VMware REST API [8697] : " API_PORT
API_PORT=${API_PORT:-8697}

[[ "$WIN_USER" =~ ^[a-zA-Z0-9._-]+$ ]] || die "Nom Windows invalide."
[[ "$WIN_HOST" =~ ^[a-zA-Z0-9.-]+$ ]] || die "Adresse Windows invalide."
[[ "$WIN_PORT" =~ ^[0-9]+$ ]] && ((WIN_PORT > 0 && WIN_PORT < 65536)) || die "Port SSH invalide."
[[ "$API_PORT" =~ ^[0-9]+$ ]] && ((API_PORT > 0 && API_PORT < 65536)) || die "Port API invalide."

step "2/5 Génération de la clé SSH"

install -d -m 700 -o "$SVC_USER" -g "$SVC_USER" "$SVC_HOME/.ssh"

if [[ ! -f "$KEY" ]]; then
    sudo -u "$SVC_USER" ssh-keygen -q -t ed25519 -N '' \
        -C "rvsh-vmware-tunnel" -f "$KEY"
fi

chmod 600 "$KEY"
chmod 644 "$KEY.pub"
chown "$SVC_USER:$SVC_USER" "$KEY" "$KEY.pub"

echo
echo "Clé publique à installer sur Windows :"
cat "$KEY.pub"
echo
echo "Ajoute cette clé dans :"
echo 'C:\ProgramData\ssh\administrators_authorized_keys'
read -rp "Appuie sur Entrée après installation de la clé sur Windows..."

step "3/5 Vérification SSH et empreinte Windows"

if ! ssh-keygen -F "[$WIN_HOST]:$WIN_PORT" -f "$SVC_HOME/.ssh/known_hosts" >/dev/null 2>&1; then
    echo "[!] Empreinte SSH non encore connue."
    echo "Vérifie l'empreinte affichée avec celle du serveur Windows."
    ssh-keyscan -p "$WIN_PORT" -t ed25519 "$WIN_HOST" \
        > /tmp/rvsh-vmware-hostkey
    ssh-keygen -lf /tmp/rvsh-vmware-hostkey
    read -rp "Après vérification, confirme l'ajout (oui/non) : " TRUST
    [[ "$TRUST" == "oui" ]] || die "Empreinte SSH non approuvée."
    cat /tmp/rvsh-vmware-hostkey >> "$SVC_HOME/.ssh/known_hosts"
    rm -f /tmp/rvsh-vmware-hostkey
fi

chown "$SVC_USER:$SVC_USER" "$SVC_HOME/.ssh/known_hosts"
chmod 600 "$SVC_HOME/.ssh/known_hosts"

sudo -u "$SVC_USER" ssh -p "$WIN_PORT" \
    -i "$KEY" -o BatchMode=yes -o StrictHostKeyChecking=yes \
    "$WIN_USER@$WIN_HOST" exit \
    || die "Connexion SSH Windows impossible."

step "4/5 Configuration VMware API"

read -rp "Utilisateur VMware REST API : " API_USER
read -rsp "Mot de passe VMware REST API : " API_PASS
echo

[[ -n "$API_USER" && -n "$API_PASS" ]] || die "Identifiants API obligatoires."

umask 077
{
    printf 'VMWARE_API_URL=%q\n' "http://127.0.0.1:$API_PORT"
    printf 'VMWARE_API_USER=%q\n' "$API_USER"
    printf 'VMWARE_API_PASS=%q\n' "$API_PASS"
} > "$CONFIG"

chown root:"$SVC_USER" "$CONFIG"
chmod 640 "$CONFIG"
unset API_PASS

step "5/5 Installation du tunnel systemd"

cat > "$SERVICE" <<EOF
[Unit]
Description=RVSH VMware REST API SSH Tunnel
Wants=network-online.target
After=network-online.target

[Service]
Type=simple
User=$SVC_USER
Group=$SVC_USER
ExecStart=/usr/bin/ssh -N -T -p $WIN_PORT \\
    -i $KEY \\
    -o BatchMode=yes \\
    -o ExitOnForwardFailure=yes \\
    -o StrictHostKeyChecking=yes \\
    -o ServerAliveInterval=30 \\
    -o ServerAliveCountMax=3 \\
    -L 127.0.0.1:$API_PORT:127.0.0.1:$API_PORT \\
    $WIN_USER@$WIN_HOST
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF

chmod 644 "$SERVICE"

systemctl daemon-reload
systemctl enable --now rvsh-vmware-tunnel.service

sleep 2
systemctl is-active --quiet rvsh-vmware-tunnel.service \
    || die "Le tunnel systemd n'a pas démarré."

source "$CONFIG"

curl -fsS --connect-timeout 5 \
    -u "$VMWARE_API_USER:$VMWARE_API_PASS" \
    -H "Accept: application/vnd.vmware.vmw.rest-v1+json" \
    "$VMWARE_API_URL/api/vms" >/dev/null \
    || die "Tunnel actif, mais API VMware inaccessible ou authentification refusée."

echo
echo "[OK] Intégration VMware installée et API accessible."
echo "Service : rvsh-vmware-tunnel.service"
