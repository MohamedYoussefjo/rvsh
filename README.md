# RVSH — administration d'un réseau virtuel de machines Linux

Projet LO14 (UTT). `rvsh` est une commande Bash pour se connecter aux machines
d'un réseau virtuel (mode **connect**) et l'administrer (mode **admin**).
L'architecture suit le premier rapport : un client léger, un serveur central
sur **hostroot**, SQLite pour les données propres à RVSH, OCS Inventory (dans
Docker) pour l'inventaire et SSH vers les machines gérées.

```
 Poste client F                 hostroot                                VM1, VM2, VM3...
┌──────────────┐  SSH (compte  ┌────────────────────────────────┐  SSH  ┌──────────────┐
│ rvsh.sh      │──passerelle──▶│ sshd ─ForceCommand─▶ rvsh-server│──────▶│ compte rvsh  │
│ (client)     │   « rvsh »)   │  ├ SQLite (users, droits, logs)  │ clé   │ (service)    │
└──────────────┘               │  ├ cron (dispo, métriques, backup)│ed25519└──────────────┘
                               │  └ Docker : OCS Inventory + MySQL │◀── agents OCS
                               └────────────────────────────────┘
```

Les clients ne parlent **jamais** directement aux VM. hostroot authentifie
l'utilisateur, vérifie ses droits, journalise l'opération, puis l'exécute par SSH.

## Protocole client ↔ serveur (choix de conception)

Le rapport laissait ouverts le protocole, le chiffrement et l'authentification.
Le choix retenu est **SSH avec `ForceCommand`** :

- le client lance `ssh -t rvsh@hostroot <demande>` ;
- `sshd` impose au compte `rvsh` d'exécuter **uniquement** `rvsh-server.sh`,
  sans shell, sans redirection de ports ni agent ;
- la demande arrive dans `$SSH_ORIGINAL_COMMAND`. Elle est découpée en mots et
  validée, **jamais évaluée** (`eval` n'est pas utilisé) ;
- le serveur demande alors le **login et le mot de passe RVSH** de l'utilisateur.

Avantages : le chiffrement et l'authentification de la passerelle sont ceux
d'OpenSSH, éprouvés, et il n'y a aucun démon réseau maison à sécuriser.

| Demande client | Rôle |
|---|---|
| `connect [machine] [login]` | shell RVSH interactif |
| `admin [login]` | interface d'administration |
| `exec <machine> <cmd base64> [login]` | une commande ponctuelle (encodée en base64 pour qu'aucun shell intermédiaire ne la réinterprète) |
| `hosts [login]` | machines accessibles |
| `ping`, `version` | tests sans authentification |

## Arborescence

```
rvsh/
├── install.sh                  installation automatisée de hostroot (rejouable)
├── rvsh-client/
│   ├── rvsh.sh                 point d'entrée du client
│   ├── modules/                connect, commands, navigation, help
│   ├── config/rvsh.conf        adresse de hostroot, compte passerelle, clé
│   └── logs/                   journal local (sans mots de passe)
├── rvsh-server/
│   ├── rvsh-server.sh          point d'entrée : analyse et répartit les demandes
│   ├── modules/                common, logs, users, hosts, permissions, sessions,
│   │                           inventory, automation, connect (shell), admin
│   ├── database/               schema.sql + db.sh (accès SQLite)
│   ├── config/                 rvsh-server.conf, known_hosts des VM
│   ├── scripts/                install_deps, init_db, deploy_ocs, prepare_vm,
│   │                           check_hosts (cron), backup (cron)
│   ├── docker/                 docker-compose.yml d'OCS Inventory
│   ├── logs/                   journal texte centralisé
│   └── backups/                sauvegardes avec rotation
└── tests/run_tests.sh          tests automatiques (96 vérifications)
```

## Installation

### 1. hostroot (Ubuntu / Debian)

```bash
sudo ./install.sh              # RVSH seul
sudo ./install.sh --with-ocs   # + Docker et OCS Inventory
```

Le script vérifie le système et installe les dépendances (Git, OpenSSH, SQLite,
OpenSSL, jq, curl, cron, et Docker si demandé). Il crée le compte système
`rvsh` et sa clé ed25519, copie le serveur dans `/opt/rvsh` et initialise la
base. Il crée aussi le premier administrateur, configure `sshd` et installe les
tâches cron. Il est **idempotent** : le relancer met le code à jour sans
toucher à la base, à la configuration ni aux clés.

Si OCS est installé, terminer l'installation web d'OCS comme indiqué à la fin
du script, changer le mot de passe `admin` d'OCS, puis le reporter dans
`OCS_API_PASS` (`/opt/rvsh/rvsh-server/config/rvsh-server.conf`).

### 2. Chaque machine gérée (VM1, VM2, ...)

Copier `rvsh-server/scripts/prepare_vm.sh` sur la VM, puis :

```bash
sudo ./prepare_vm.sh -k "<contenu de /var/lib/rvsh/.ssh/id_ed25519.pub sur hostroot>"
```

Le script installe OpenSSH et crée le compte de service `rvsh`. Il autorise la
clé de hostroot et pose une règle sudo **restreinte** au seul script
d'installation de l'agent OCS. Puis, sur hostroot :

```
$ sudo -u rvsh rvsh-server admin
rvsh-admin@hostroot> host add vm1 192.168.56.11 22 rvsh Machine A
rvsh-admin@hostroot> deploy agent vm1        # si OCS est déployé
```

Si la clé n'a pas été passée avec `-k`, utiliser `deploy key vm1` : le mot de
passe du compte `rvsh` de la VM est demandé une seule fois.

### 3. Poste client

```bash
# renseigner RVSH_SERVER dans rvsh-client/config/rvsh.conf, puis :
sudo ln -s "$PWD/rvsh-client/rvsh.sh" /usr/local/bin/rvsh
rvsh ping
```

Accès à la passerelle : soit le mot de passe défini pendant `install.sh`, soit
une clé (recommandé). Pour une clé, ajouter la clé publique du client dans
`/var/lib/rvsh/.ssh/authorized_keys` sur hostroot et mettre `RVSH_SSH_KEY` dans
la configuration du client.

## Utilisation

```bash
rvsh connect vm1 alice         # ou : rvsh -connect vm1 alice
rvsh admin                     # ou : rvsh -admin
rvsh exec vm2 df -h
rvsh hosts
```

### Mode connect

| Commande | Effet |
|---|---|
| `connect <machine>` | aller sur une autre machine (session imbriquée) |
| `exit` | revenir à la machine précédente, ou quitter RVSH |
| `su <login>` | changer d'utilisateur après authentification |
| `who` / `rusers` | connectés sur la machine courante / sur tout le réseau |
| `rhost [-c]` | machines accessibles (`-c` : tester la disponibilité) |
| `finger [login]` | informations sur un utilisateur |
| `status` | CPU, RAM, disque, uptime de la machine |
| `passwd`, `profile` | mot de passe, informations personnelles |
| `write <login> <msg>` | message à un utilisateur (affiché à son prochain prompt) |
| `transfer <fichier> <machine>:<dest>` | demande de copie, **soumise à l'administrateur** |
| `requests` | suivi de ses demandes de transfert |
| `cd`, `ls`, `cat`… | commandes Linux exécutées sur la machine courante |
| `commands`, `help` | commandes autorisées, aide |

Exemple de navigation (figure 6 du rapport) :

```
alice@vm1:/home/rvsh> connect vm2
alice@vm2:/home/rvsh> connect vm3
alice@vm3:/home/rvsh> exit
Retour sur vm2 (alice).
alice@vm2:/home/rvsh> exit
Retour sur vm1 (alice).
```

### Mode admin

| Domaine | Commandes |
|---|---|
| Machines | `host list/add/del/mod/check/status` |
| Utilisateurs | `user list/add/del/mod/passwd` |
| Droits | `perm list/grant/revoke` (`all` = toutes les machines) |
| Sessions | `session list [all]`, `session kill <id>` |
| Journaux | `log [N] [filtre]`, `alert list/ack`, `report [csv]` |
| Inventaire | `inventory [machine]` (OCS, ou collecte SSH en repli) |
| Automatisation | `deploy key/agent <machine>`, `run <m1,m2|all> <cmd>`, `backup` |
| Transferts | `transfer list [pending]`, `transfer approve/reject <id>` |
| Divers | `wall <msg>`, `connect <machine>`, `help` |

## Sécurité

| Risque | Mesure |
|---|---|
| Interception | Tout passe par SSH (client → hostroot → VM). |
| Évasion de la passerelle | `ForceCommand`, pas de forwarding/tunnel ; la demande n'est jamais évaluée. |
| Injection SQL | Chaînes échappées par `sql_quote`, entiers via `sql_int`, noms de colonnes en liste blanche. Testé avec `'); DROP TABLE users; --`. |
| Injection de commandes | Rôle `user` : liste blanche de commandes (`ALLOWED_COMMANDS`) et refus de `; & \| $ \` < > ( ) { } \`. Les chemins sont toujours cités (`sh_quote`). Commandes permettant de lancer un shell exclues (`env`, `find -exec`, `less`…). |
| Mots de passe | SHA-512 crypt salé (`openssl passwd -6`) passé par stdin (invisible dans `ps`). Politique de longueur et complexité. |
| Bruteforce | Pause de 2 s par échec, verrouillage après `MAX_FAILED_LOGINS` échecs en `FAILED_LOGIN_WINDOW` min, alerte admin. |
| Énumération de comptes | Même temps de réponse pour un login inconnu (hash factice). |
| Abus en session | Alerte après `MAX_DENIED_COMMANDS` refus ; déconnexion après inactivité ; l'admin peut tuer une session. |
| Privilèges sur les VM | Compte de service non root ; sudo limité au script de l'agent OCS. |
| Données | Base, logs et sauvegardes en `700` pour le compte `rvsh` ; config non modifiable par lui. |
| Traçabilité | Chaque action est écrite en base **et** dans `logs/rvsh.log`, sans jamais de mot de passe. |

## Tests

```bash
./tests/run_tests.sh
```

96 vérifications sans VM ni réseau, sur une base temporaire. Elles couvrent la
validation des entrées, l'injection SQL, le hachage, le verrouillage, les
droits, le filtrage des commandes, la pile de sessions, les messages, les
transferts, le protocole, les sauvegardes et le client. Elles passent aussi
sous Git Bash (Windows).

Les tests de bout en bout (vraies VM, SSH, OCS) restent à faire sur
l'environnement VMware : voir le scénario ci-dessous.

### Scénario de recette sur VMware

1. `install.sh --with-ocs` sur hostroot, `prepare_vm.sh` sur vm1, vm2 et vm3.
2. En admin : `host add` ×3, `user add alice`, `perm grant alice vm1`, `perm grant alice vm2`.
3. Depuis F : `rvsh connect vm1 alice`, puis `connect vm2`, `connect vm3` (refusé), `exit`.
4. `ls; id` → refusé, puis 3 refus → alerte visible avec `alert list` en admin.
5. 5 mauvais mots de passe → compte verrouillé, alerte, `user mod alice locked 0`.
6. `transfer notes.txt vm2:/tmp/notes.txt` → `transfer approve <id>` en admin.
7. `session list`, `session kill <id>` → la session d'alice se ferme.
8. `inventory`, `report`, `report csv`, `backup`.

## Correspondance avec le rapport

| Rapport | Réalisation |
|---|---|
| §2 Modes connect / admin | `modules/connect.sh`, `modules/admin.sh` |
| §3 OCS Inventory (API) | `modules/inventory.sh`, `docker/docker-compose.yml`, `scripts/deploy_ocs.sh` |
| §4 SQLite | `database/schema.sql` (users, hosts, user_hosts, sessions, logs, transfers, messages, alerts, metrics, config) |
| §5 Organisation client/serveur | arborescences `rvsh-client/` et `rvsh-server/` |
| §6 Cas d'utilisation | tous implémentés (dont le transfert avec accord admin et le `su`) |
| §8 Automatisation | `install.sh` + `scripts/` (idempotents) |
| Fig. 5 Sessions | `login_prompt` → `session_open` → boucle → `session_close` + logs |
| Fig. 6 Connexions successives | pile de navigation (`lv_push` / `lv_pop`) |
| Fig. 7 Exécution des commandes | `command_allowed` → exécution → logs / proposition de `help` |
| Fig. 9 Alerting (évolution) | table `alerts`, `alert_raise`, mail facultatif |
| §11 Évolutions | disponibilité périodique, métriques, rapports, sauvegardes, exécution groupée (`run`) |

L'évolution « API VMware » (figure 10) n'est pas implémentée. Elle dépend de
VMware Workstation Pro (`vmrest`) et pourrait devenir un module `vmware.sh`
supplémentaire.

## Limites connues

- Les commandes s'exécutent sur la VM sous le compte de service `rvsh`, pas
  sous un compte Linux propre à chaque utilisateur. L'identité RVSH est tracée
  dans les journaux, mais les fichiers créés appartiennent à `rvsh`.
- Le répertoire courant est mémorisé par RVSH : chaque commande ouvre un
  nouveau shell distant, donc les variables d'environnement ne persistent pas
  d'une commande à l'autre.
- Les points d'accès de l'API OCS (`/ocsapi/v1/...`) et l'image Docker sont à
  vérifier selon la version d'OCS installée. Si l'API ne répond pas, RVSH
  bascule automatiquement sur la collecte SSH.



  Avant de lancer le script .ps1 : Set-ExecutionPolicy -Scope Process Bypass
  et la clé publique a copier se trouve dans : cat /var/lib/rvsh/.ssh/vmware_windows.pub
  Il faut aussi verifier le bon fonctionnement de vmrrest.exe :
  Get-ScheduledTask -TaskName "RVSH VMware REST API"
  Test-NetConnection 127.0.0.1 -Port 8697 + verificatino sur linux du tunnel avec sudo systemctl status rvsh-vmware-tunnel 
