#!/usr/bin/env bash
# =============================================================================
#  modules/help.sh (client) — aide en ligne
# =============================================================================

rvsh_help() {
    case ${1:-} in
        connect) cat <<'EOF'
rvsh connect [machine] [login]
  Ouvre une session RVSH sur une machine du réseau. Le serveur vérifie votre
  mot de passe RVSH et vos droits sur la machine. Dans la session :
    connect <m>   aller sur une autre machine     exit   revenir en arrière
    su <login>    changer d'utilisateur           help   toutes les commandes
EOF
            ;;
        admin) cat <<'EOF'
rvsh admin [login]
  Interface d'administration (rôle admin requis) : machines, utilisateurs,
  droits, sessions, journaux, inventaire OCS, déploiement, transferts.
  Tapez « help » une fois connecté.
EOF
            ;;
        exec) cat <<'EOF'
rvsh exec <machine> <commande...>
  Exécute une seule commande Linux autorisée sur une machine, puis rend la main.
  Exemple : rvsh exec vm1 df -h
EOF
            ;;
        *) cat <<EOF
RVSH — client $RVSH_CLIENT_VERSION (serveur : ${RVSH_GATEWAY_USER}@${RVSH_SERVER}:${RVSH_PORT})

Usage :
  rvsh connect [machine] [login]   se connecter à une machine du réseau
  rvsh admin [login]               administrer le réseau virtuel
  rvsh exec <machine> <cmd...>     exécuter une seule commande
  rvsh hosts [login]               lister les machines accessibles
  rvsh ping                        tester la joignabilité de hostroot
  rvsh version                     versions du client et du serveur
  rvsh help [connect|admin|exec]   aide détaillée

Formes LO14 acceptées : rvsh -connect <machine> <login>, rvsh -admin
Configuration : $RVSH_CLIENT_HOME/config/rvsh.conf ou ~/.config/rvsh/rvsh.conf
EOF
            ;;
    esac
}
