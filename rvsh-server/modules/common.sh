#!/usr/bin/env bash
# =============================================================================
#  modules/common.sh — fonctions communes à tous les modules
#  (affichage, validation des entrées, citation pour le shell distant)
# =============================================================================

RVSH_VERSION="1.0.0"

if [[ -t 1 ]]; then
    C_RED=$'\e[31m'; C_GRN=$'\e[32m'; C_YEL=$'\e[33m'
    C_BLU=$'\e[34m'; C_CYA=$'\e[36m'; C_BLD=$'\e[1m'; C_RST=$'\e[0m'
else
    C_RED=''; C_GRN=''; C_YEL=''; C_BLU=''; C_CYA=''; C_BLD=''; C_RST=''
fi

msg_info() { printf '%s\n' "$*"; }
msg_ok()   { printf '%s[OK]%s %s\n'     "$C_GRN" "$C_RST" "$*"; }
msg_warn() { printf '%s[!]%s %s\n'      "$C_YEL" "$C_RST" "$*" >&2; }
msg_err()  { printf '%s[ERREUR]%s %s\n' "$C_RED" "$C_RST" "$*" >&2; }
die()      { msg_err "$*"; exit 1; }

# --- Validation des entrées --------------------------------------------------
# Toutes les données saisies sont validées AVANT d'être utilisées dans une
# requête SQL, une commande SSH ou un nom de fichier.

is_valid_login()    { [[ $1 =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; }
is_valid_hostname() { [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$ ]]; }
is_valid_address()  { [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9.:-]{0,252}$ ]]; }
is_int()            { [[ $1 =~ ^[0-9]+$ ]]; }
is_valid_port()     { is_int "$1" && (( 10#$1 >= 1 && 10#$1 <= 65535 )); }
is_valid_role()     { [[ $1 == user || $1 == admin ]]; }
is_valid_email()    { [[ -z $1 || $1 =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]]; }
# Texte libre (nom complet, description, message) : imprimable, sans retour ligne.
is_safe_text()      { [[ ${#1} -le ${2:-200} && $1 != *[[:cntrl:]]* ]]; }
# Chemin pour les transferts : jeu de caractères restreint volontairement.
is_safe_path()      { [[ ${#1} -le 1024 && $1 =~ ^[A-Za-z0-9._/~+-]+$ && $1 != *..* ]]; }

# Citation POSIX pour le shell distant (fonctionne avec sh/dash, pas seulement bash).
sh_quote() {
    local s=${1//\'/\'\\\'\'}
    printf "'%s'" "$s"
}

now() { date '+%Y-%m-%d %H:%M:%S'; }

# Lecture d'un mot de passe sans écho.
read_secret() {
    local __var=$1 __prompt=$2 __val=''
    IFS= read -rs -p "$__prompt" __val || { printf '\n' >&2; return 1; }
    printf '\n' >&2
    printf -v "$__var" '%s' "$__val"
}

# Confirmation o/N.
confirm() {
    local ans
    read -r -p "$1 [o/N] " ans || return 1
    [[ $ans =~ ^[oOyY]$ ]]
}

# Adresse du client SSH (pour la traçabilité).
client_address() {
    if [[ -n ${SSH_CONNECTION:-} ]]; then
        printf '%s' "${SSH_CONNECTION%% *}"
    else
        printf 'local'
    fi
}
