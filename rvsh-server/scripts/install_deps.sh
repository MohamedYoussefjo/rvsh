#!/usr/bin/env bash
# =============================================================================
#  scripts/install_deps.sh — installe ou vérifie les dépendances de hostroot
#  (Debian / Ubuntu). Idempotent : ne réinstalle pas ce qui est présent.
#  Usage : sudo ./install_deps.sh [--with-docker]
# =============================================================================
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "À lancer en root (sudo)." >&2; exit 1; }
command -v apt-get >/dev/null || { echo "Système non pris en charge (apt-get requis)." >&2; exit 1; }

WITH_DOCKER=0
[[ ${1:-} == --with-docker ]] && WITH_DOCKER=1

PKGS=(bash openssh-server openssh-client sqlite3 openssl git jq curl ca-certificates cron coreutils)
missing=()
for p in "${PKGS[@]}"; do
    dpkg -s "$p" >/dev/null 2>&1 || missing+=("$p")
done

if (( ${#missing[@]} > 0 )); then
    echo "[*] Installation : ${missing[*]}"
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq "${missing[@]}"
else
    echo "[OK] Dépendances de base déjà présentes."
fi

if (( WITH_DOCKER )); then
    if command -v docker >/dev/null && docker compose version >/dev/null 2>&1; then
        echo "[OK] Docker et Docker Compose déjà installés."
    else
        echo "[*] Installation de Docker (paquets de la distribution)"
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -qq
        # Ubuntu 22.04+ : docker.io + docker-compose-v2 ; repli sur le plugin officiel.
        apt-get install -y -qq docker.io \
            && { apt-get install -y -qq docker-compose-v2 2>/dev/null \
                 || apt-get install -y -qq docker-compose-plugin 2>/dev/null || true; }
        systemctl enable --now docker
    fi
    docker compose version >/dev/null 2>&1 \
        || { echo "[ERREUR] « docker compose » indisponible : installer Docker Compose v2." >&2; exit 1; }
    docker run --rm hello-world >/dev/null 2>&1 && echo "[OK] Docker fonctionne." \
        || echo "[!] Docker installé mais le test hello-world a échoué (accès Internet ?)."
fi

# Vérification finale des versions utiles
openssl version
sqlite3 --version | cut -d' ' -f1
ssh -V 2>&1
