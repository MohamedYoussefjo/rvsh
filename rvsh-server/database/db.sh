#!/usr/bin/env bash
# =============================================================================
#  database/db.sh — accès à la base SQLite de RVSH
#
#  Règle de sécurité : toute valeur venant d'un utilisateur passe par
#  sql_quote() (chaîne) ou sql_int() (entier) avant d'entrer dans une requête.
# =============================================================================

# Séparateur de colonnes : caractère de contrôle US (0x1F), et non la tabulation :
# avec IFS=tab, « read » fusionne les champs vides consécutifs et décale les colonnes.
DB_SEP=$'\x1f'

# Échappe une chaîne pour SQLite : ' -> '' , puis entoure de quotes.
sql_quote() {
    local s=${1//\'/\'\'}
    printf "'%s'" "$s"
}

# Vérifie qu'une valeur est un entier, sinon renvoie NULL (jamais de texte brut).
sql_int() {
    if [[ $1 =~ ^-?[0-9]+$ ]]; then printf '%s' "$1"; else printf 'NULL'; fi
}

# Exécute une requête ; sortie brute, colonnes séparées par des tabulations.
db() {
    sqlite3 -batch -noheader -separator "$DB_SEP" \
        -cmd '.timeout 5000' -cmd 'PRAGMA foreign_keys = ON;' \
        "$DB_FILE" "$1"
}

# Renvoie la première valeur de la première ligne.
db_scalar() {
    local out
    out=$(db "$1") || return 1
    printf '%s' "${out%%$'\n'*}"
}

# Affichage formaté (tableau aligné) pour les commandes d'administration.
db_table() {
    sqlite3 -batch -header -column \
        -cmd '.timeout 5000' -cmd 'PRAGMA foreign_keys = ON;' \
        "$DB_FILE" "$1"
}

# Crée ou met à jour le schéma sans écraser les données existantes.
db_init() {
    local schema="$RVSH_HOME/database/schema.sql"
    [[ -r $schema ]] || { msg_err "Schéma introuvable : $schema"; return 1; }
    mkdir -p "$(dirname "$DB_FILE")"
    sqlite3 -batch "$DB_FILE" < "$schema" >/dev/null || return 1
    chmod 600 "$DB_FILE" 2>/dev/null
    return 0
}

db_ready() {
    [[ -r $DB_FILE ]] && [[ $(db_scalar "SELECT value FROM config WHERE key='schema_version';" 2>/dev/null) == 1 ]]
}
