#!/usr/bin/env bash
# =============================================================================
#  scripts/prepare_vm.sh — à exécuter UNE FOIS sur chaque machine gérée
#  (VM1, VM2, VM3...), en root. Idempotent.
#
#   - installe OpenSSH ;
#   - crée le compte de service « rvsh » utilisé par hostroot ;
#   - autorise la clé publique de hostroot (si fournie) ;
#   - pose une règle sudo RESTREINTE : le compte rvsh ne peut lancer en root
#     que le script d'installation de l'agent OCS (rien d'autre).
#
#  Usage : sudo ./prepare_vm.sh [-k "<clé publique de hostroot>"] [-u rvsh]
#  La clé publique s'affiche sur hostroot avec : sudo cat /var/lib/rvsh/.ssh/id_ed25519.pub
# =============================================================================
set -euo pipefail

SVC_USER=rvsh
PUBKEY=''
while getopts 'k:u:h' opt; do
    case $opt in
        k) PUBKEY=$OPTARG ;;
        u) SVC_USER=$OPTARG ;;
        *) sed -n '2,16p' "$0"; exit 0 ;;
    esac
done

[[ $EUID -eq 0 ]] || { echo "À lancer en root (sudo)." >&2; exit 1; }
[[ $SVC_USER =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || { echo "Nom de compte invalide." >&2; exit 1; }

# 1. OpenSSH
if ! command -v sshd >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq && apt-get install -y -qq openssh-server
fi
systemctl enable --now ssh 2>/dev/null || systemctl enable --now sshd 2>/dev/null || true
echo "[OK] OpenSSH actif."

# 2. Compte de service
if ! id "$SVC_USER" >/dev/null 2>&1; then
    useradd --create-home --shell /bin/bash --comment "Compte de service RVSH" "$SVC_USER"
    echo "[OK] Compte $SVC_USER créé."
    echo "Définissez son mot de passe (utile pour « deploy key » depuis hostroot) :"
    passwd "$SVC_USER" || true
else
    echo "[OK] Compte $SVC_USER déjà présent."
fi
HOME_DIR=$(getent passwd "$SVC_USER" | cut -d: -f6)

# 3. Clé publique de hostroot
if [[ -n $PUBKEY ]]; then
    [[ $PUBKEY =~ ^ssh-(ed25519|rsa)\ [A-Za-z0-9+/=]+(\ .*)?$ ]] || { echo "Clé publique invalide." >&2; exit 1; }
    install -d -m 700 -o "$SVC_USER" -g "$SVC_USER" "$HOME_DIR/.ssh"
    touch "$HOME_DIR/.ssh/authorized_keys"
    grep -qxF "$PUBKEY" "$HOME_DIR/.ssh/authorized_keys" || printf '%s\n' "$PUBKEY" >> "$HOME_DIR/.ssh/authorized_keys"
    chown "$SVC_USER:$SVC_USER" "$HOME_DIR/.ssh/authorized_keys"; chmod 600 "$HOME_DIR/.ssh/authorized_keys"
    echo "[OK] Clé de hostroot autorisée."
fi

# 4. Script d'installation de l'agent OCS + sudo restreint
cat > /usr/local/sbin/rvsh-ocs-agent <<'EOF'
#!/bin/bash
# Installe (si besoin) et lance l'agent OCS Inventory. Appelé par hostroot via sudo.
set -euo pipefail
SERVER=${1:?URL du serveur OCS requise}
[[ $SERVER =~ ^https?://[A-Za-z0-9.:-]+(/[A-Za-z0-9._/-]*)?$ ]] || { echo "URL invalide" >&2; exit 1; }
if ! command -v ocsinventory-agent >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq ocsinventory-agent
fi
mkdir -p /etc/ocsinventory
printf 'server=%s\n' "$SERVER" > /etc/ocsinventory/ocsinventory-agent.cfg
ocsinventory-agent --server="$SERVER" --force
EOF
chmod 755 /usr/local/sbin/rvsh-ocs-agent
printf '%s ALL=(root) NOPASSWD: /usr/local/sbin/rvsh-ocs-agent\n' "$SVC_USER" > /etc/sudoers.d/rvsh
chmod 440 /etc/sudoers.d/rvsh
visudo -cf /etc/sudoers.d/rvsh >/dev/null && echo "[OK] Règle sudo restreinte installée."

echo
echo "Machine prête. Sur hostroot (rvsh admin) :"
echo "   host add <nom> $(hostname -I 2>/dev/null | awk '{print $1}') 22 $SVC_USER"
[[ -z $PUBKEY ]] && echo "   deploy key <nom>"
exit 0
