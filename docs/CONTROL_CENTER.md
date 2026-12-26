# Centre de contrôle

> Mise à jour : 2026-12-26 · Responsable : @mathiasseguincadiche
> Dernière vérification : 2026-12-26 — route `doctor ntfs` ajoutée ; vérification précédente (2026-12-08) : menu interactif, tableau de bord et routes de validation ; périmètre des mises à jour — matériel : non vérifié

`./control.sh` est le point d'entrée unique de l'opérateur. C'est une façade mince : l'installation, les sauvegardes Borg, les mises à jour DNF5, le cycle de vie du noyau, KVM et les diagnostics restent implémentés dans leurs moteurs dédiés. Cette page fait foi pour la liste des commandes `./control.sh`.

```bash
./control.sh
./control.sh help
```

Sans argument, `./control.sh` ouvre le menu interactif ; `help` affiche la liste des commandes et de leurs actions, sans rien exécuter. `./menu.sh` lance la même interface pour compatibilité.

Dans le menu, une consultation qui se termine en erreur (aucune transaction DNF5, profil désactivé) affiche son code de retour puis revient au menu ; elle ne ferme pas le centre de contrôle.

Avant les premiers enrôlements matériels, `./control.sh install prepare-tools` installe explicitement les outils de baseline. Cette préparation est proposée dans le menu Installation ; elle ne lance aucune mesure ni certification.

## Une façade, des moteurs spécialisés

<picture>
  <source media="(min-width: 1600px)" srcset="assets/diagrams/centre-de-controle.svg">
  <img src="assets/diagrams/centre-de-controle-mobile.svg" alt="Schéma simplifié du centre de contrôle : opérateur, façade control.sh et exemples de domaines et moteurs spécialisés.">
</picture>

L'opérateur peut passer par `./control.sh`, une façade sans logique métier. Les **huit blocs du schéma sont des regroupements pédagogiques, pas une liste exhaustive** des commandes et sous-commandes : `./control.sh help` présente les routes disponibles. Chaque domaine délègue à son moteur : `install.sh` pour le dry-run et l'APPLY, `scripts/maintenance/update-system.sh` pour les mises à jour, le cycle de vie du noyau, les scripts de sauvegarde, la création Rocky et le garde réseau KVM, les doctors en mode observation, puis la validation Live, la Gate 3 et la certification. Certains modes actifs des diagnostics effectuent des essais ou produisent des fichiers : consulter leur aide et la [qualification](QUALIFICATION.md) avant de les lancer.

**Schémas :** [version mobile (lecture à 300 px)](assets/diagrams/centre-de-controle-mobile.svg) · [version large](assets/diagrams/centre-de-controle.svg). Sources éditables : [mobile `.drawio`](assets/diagrams/centre-de-controle-mobile.drawio) · [large `.drawio`](assets/diagrams/centre-de-controle.drawio).

`control.sh` expose des commandes lisibles mais **ne retire aucun garde-fou**. Les moteurs `install.sh`, mises à jour, sauvegardes, virtualisation et diagnostics restent séparés, vérifiables et soumis aux mêmes préconditions.

| Intention | Exemple | Effet et garde principal |
|---|---|---|
| Comprendre l'état | `./control.sh status` | lecture du système et des preuves existantes |
| Diagnostiquer | `./control.sh doctor all` | observations ; ne répare pas le système |
| Collecter une preuve | `./control.sh logs boot-failure` | **écrit un rapport** dans `reports/`, sans réparer le démarrage |
| Préparer une installation | `./control.sh install dry-run` | n'applique pas les mutations des modules ; **révoque l'ancienne preuve et écrit des journaux**, publie une nouvelle preuve si le contrôle complet réussit |
| Modifier un profil courant | `./control.sh perf balanced` | **bascule TuneD** sur le PC physique ; pas d'APPLY, ni de sauvegarde pré-APPLY obligatoire pour cette action |
| Préparer une mise à jour | `./control.sh update all` | sauvegarde complète Borg, puis préparation de la transaction DNF5 hors ligne |
| Installer la configuration | `./control.sh install apply` | **mutation protégée** : preuve Gate 2 importée, baseline, dry-run, sauvegarde pré-APPLY, confirmation et PC physique |
| Nettoyer des artefacts transitoires | `./control.sh logs prune` | **suppression explicite**, limitée par la politique de rétention ; les preuves Golden restent protégées |

Un garde-fou se décrit **par opération**, pas par une promesse globale. Les commandes de consultation peuvent créer un **rapport** sans modifier la configuration du système ; les commandes de maintenance disposent de leurs préconditions spécifiques. Les opérations manuelles de partitionnement du [guide d'installation](INSTALLATION_GUIDE.md) ne passent pas par la façade.

Fedora 45 / GNOME 51 est la cible sélectionnée et son profil est promu (`ready`) ; l'APPLY reste soumis à ses autres gardes. Le [schéma d'architecture expliqué](ARCHITECTURE.md) détaille les relations entre commandes et moteurs.

## Tableau de bord

```bash
./control.sh status
```

Le tableau de bord affiche :

- version et SHA Git ;
- Fedora / environnement runtime ;
- noyau courant et politique **N / N-1 · max 2 par canal** ;
- Intel Arc B580 / `xe` ;
- état Git ;
- second T705 `/data` EXT4 ;
- profil Gaming / Steam / Vulkan ;
- état Performance Fedora Linux et profil TuneD actif ;
- sauvegarde Borg ;
- certification Golden ;
- KVM / `devops-nat` ;
- besoin de reboot.

Une certification dont le fingerprint runtime, la configuration effective ou le plan de modules ne correspond plus est affichée `STALE`. Le certificat doit également contenir le contrat performance Golden.

Dans le menu interactif, ces états sont calculés une fois puis réutilisés d'un écran à l'autre : naviguer reste instantané. Ils sont recalculés après chaque action lancée depuis le menu et au plus tard toutes les 60 secondes (variable d'environnement `CC_DASHBOARD_TTL`). `./control.sh status` les calcule toujours au moment de l'appel.

## Validation : Live USB, puis système installé

La CI vérifie le logiciel ; ces commandes vérifient le PC. L'ordre des étapes fait foi dans le [guide d'installation](INSTALLATION_GUIDE.md#le-parcours).

Depuis le Live :

```bash
./control.sh validate live plan
./control.sh validate live run
./control.sh validate export live /chemin/support-externe-inscriptible
```

Après installation et redémarrage sur SSD :

```bash
./control.sh validate import /chemin/du/dossier-exporte/live-SHA_DU_COMMIT_AUDITE.json
./control.sh validate status
./control.sh validate gate3 status
./control.sh validate help
```

`validate help` rappelle la syntaxe exacte de ces commandes.

Le menu interactif regroupe ces étapes dans l'entrée **11 — Validation Live & Gate 3**, dans le même ordre : état, plan et contrôle Live, export et import de la preuve, état de la Gate 3, puis les essais physiques (GPU, réseau filaire, Wi-Fi, audio, affichage). Les actions qui lancent un essai demandent une confirmation. La certification finale reste dans le menu **Certification**.

La preuve Live porte `PREINSTALL_ONLY`. Les essais du système installé et la certification complète sont décrits dans [le protocole](QUALIFICATION.md), avec les procédures de [préinstallation Live](FEDORA45_LIVE_PREFLIGHT.md) et d'[installation](INSTALLATION_GUIDE.md).

**Entre les deux blocs de commandes se trouve une décision humaine.** L'opérateur exporte le compte rendu Live et fait examiner les résultats. Même si le script affiche `GO`, l'installation sur SSD ne commence qu'après autorisation explicite du propriétaire. La commande `validate import` est utilisée **après** l'installation, jamais comme un raccourci pour contourner cette décision. Voir le [point d'arrêt préinstallation](FEDORA45_LIVE_PREFLIGHT.md#6-décider-avant-toute-installation).

## Installation

```bash
./control.sh install dry-run
./control.sh install backup
./control.sh install apply
```

Ces commandes délèguent à :

```text
install.sh --dry-run
prepare-preapply-backup.sh
install.sh --apply
```

Le chemin APPLY conserve ses protections : PC physique, Git propre, preuve Gate 2 importée et courante, baseline, cohérence entre dry-run, configuration et plan, sauvegarde pré-APPLY relue depuis le dépôt Borg, et phrase de confirmation. Au démarrage de l'APPLY, la preuve de dry-run est consommée. Après une interruption, la revue du registre d'incident est obligatoire avant une nouvelle tentative ([dépannage](TROUBLESHOOTING.md#apply-commencé-puis-interrompu)).

## Mises à jour

```bash
./control.sh update check
./control.sh update scope
./control.sh update all
./control.sh update dnf
./control.sh update flatpak
./control.sh update firmware
./control.sh update status
./control.sh update log
./control.sh update reboot
./control.sh update finalize
```

`update all` et `update dnf` préparent une transaction **DNF5 hors ligne** après une sauvegarde complète Borg.

Le sous-menu interactif **Mises à jour** présente désormais aussi `status`, `log`, `reboot`, `finalize` et `scope` : l'opérateur peut terminer le cycle DNF5 depuis le menu, sans passer obligatoirement par la ligne de commande. Le redémarrage nécessite une confirmation explicite. Une transaction préparée n'est pas encore une mise à jour appliquée.

Pour vérifier quelles mises à jour sont réellement couvertes — **RPM, Steam/Proton, Flatpak, codecs, extensions, AppImage, firmware** — et suivre la procédure étape par étape, voir la [couverture transversale des mises à jour](UPDATE_COVERAGE.md). La [lecture des journaux et bilans](OPERATOR_RELIABILITY.md#4-mettre-à-jour-sans-confondre-noyau-pilotes-et-firmware-matériel) complète cette procédure.

```text
sauvegarde complète Borg
        ↓
résolution latest-stable du canal configuré
        ↓
installonly_limit = 4 (N, N-1, secours Fedora, place d'installation)
        ↓
dnf5 --refresh upgrade --offline
        ↓
./control.sh update reboot
        ↓
N = nouveau noyau par défaut
N-1 = noyau précédent
        ↓
./control.sh update finalize
```

La finalisation vérifie la transaction, `dnf5 check`, le noyau N, le défaut GRUB, retire les noyaux amont plus anciens que N-1 en conservant le noyau Fedora de secours, puis converge Flatpak si nécessaire et lance les diagnostics.

Pour le firmware : **aucun flash automatique**. `fwupdmgr` ne sert qu'à l'inventaire et à la consultation. Une réponse incertaine produit `WARN` et `rc=20` pour `update firmware` ou `update check` ; après une mise à jour logicielle réellement terminée, la finalisation conserve explicitement la mention « firmware non vérifié », sans relancer les paquets.

## Noyau — N / N-1

La politique **Kernel Vanilla stable** suit Linux amont officiel : dernier ensemble stable complet disponible dans le COPR, plafonné par kernel.org, sans rétrogradation, puis rétention N / N-1 et secours Fedora.

- canal unique `vanilla`, RPM sans patch `@kernel-vanilla/stable` ;
- refus des RC, snapshots, autres canaux et ensembles incomplets ; un COPR en retard sur kernel.org fournit sa dernière stable, et l'écart est signalé ;
- N comme défaut GRUB et N-1 pour retour au démarrage précédent ;
- deux versions amont au maximum ; le noyau actuellement démarré n'est jamais retiré ;
- un noyau Fedora signé conservé comme entrée GRUB de secours, jamais par défaut ([ADR 0020](adr/0020-fedora-kernel-boot-fallback.md)) ;
- récupération Fedora complète explicite (`rollback-fedora`).

Le centre de contrôle assure les mises à jour de Fedora 45 dans la version majeure installée. Une future mise à niveau majeure nécessitera une procédure dédiée et son propre profil qualifié.

```bash
./control.sh kernel status
./control.sh kernel probe-latest # vérifie la disponibilité du dernier stable sans installer
./control.sh kernel doctor
./control.sh kernel install-latest
./control.sh kernel prune
./control.sh kernel rollback
./control.sh kernel fallback
./control.sh kernel refresh-fallback
./control.sh kernel rollback-fedora
```

`rollback` sélectionne N-1 sans supprimer N. `fallback` rend le noyau Fedora de secours défaut GRUB sans rien supprimer ; `install-latest` revient ensuite au dernier amont. `refresh-fallback` remplace le secours par le dernier noyau Fedora signé. `rollback-fedora` sert uniquement à une récupération d'urgence : il quitte le canal amont.

Si ni N ni N-1 ne démarrent, maintenir **Maj** ou appuyer sur **Échap** au démarrage pour afficher GRUB, puis choisir l'entrée Fedora sans `vanilla` dans son nom.

## Artefacts des extensions GNOME

Dash to Dock et AppIndicator s'installent depuis un cache local des versions RPM qualifiées ([chaîne d'approvisionnement](SUPPLY_CHAIN.md#cache-des-rpm-dextensions-gnome)) ; Gtk4 DING, Show Desktop Button, Vitals et Tiling Assistant depuis un cache local des archives qualifiées ([cache des archives](SUPPLY_CHAIN.md#cache-des-archives-dextensions-gnome)). Lancer ces commandes avec le compte de bureau.

```bash
./control.sh artifacts fetch   # télécharge et vérifie les versions du verrou (seule commande qui télécharge)
./control.sh artifacts check   # vérifie le cache en lecture seule, sans réseau
```

Le dry-run et la Gate APPLY font la même vérification que `artifacts check` ; les deux étapes s'exécutent toujours, et le code de sortie est celui du premier échec.

## Diagnostics

```bash
./control.sh doctor all
./control.sh doctor baseline
./control.sh doctor kernel
./control.sh doctor graphics
./control.sh doctor storage
./control.sh doctor data
./control.sh doctor ntfs
./control.sh doctor display
./control.sh doctor gnome
./control.sh doctor apps
./control.sh doctor media
./control.sh doctor gaming
./control.sh doctor polish
./control.sh doctor remote
./control.sh doctor kvm
./control.sh doctor backup
```

`doctor all` lance `diagnostic.sh`, qui regroupe plus de vingt doctors sur le PC physique : certains (KVM, jeu, accès distant) ne réussissent qu'une fois la Gate 3 menée. En VM ou conteneur, la qualification est refusée (`KO`, `rc=20`) ; dans la CI, son absence est signalée comme attendue. `doctor data` contrôle le second T705 EXT4 et les racines `/data/Documents`, `/data/Projets`, `/data/ISO`, `/data/Jeux`, `/data/IA/Openclaw`. `doctor polish` contrôle les réglages de finition du bureau ([GNOME](GNOME.md)).

`doctor ntfs` contrôle, sans rien monter, que les volumes NTFS externes ne peuvent utiliser que le pilote noyau natif, et affiche les derniers refus de montage : voir [Disques Windows externes](EXTERNAL_NTFS.md).

`doctor gaming` contrôle le profil de jeu, `/data/Jeux`, Steam et Vulkan, et les invariants Arc, Wayland et affichage observables sur le PC physique.

Le profil facultatif d'accès distant a ses propres commandes, toutes en lecture seule :

```bash
./control.sh remote status
./control.sh remote doctor
./control.sh remote info
```

`remote status`, `remote doctor` et `doctor remote` lancent le même contrôle, `diagnostics/remote-doctor` ; le menu **Diagnostics & santé** le propose aussi, avec les infos Wake-on-LAN et le contrôle des finitions du bureau. `remote info` affiche la MAC, la diffusion LAN et l'adresse Tailscale à reporter sur le relais Wake-on-LAN. Voir l'[accès distant](REMOTE_ACCESS.md).

## Performance Fedora Linux

Le mode normal du poste est `balanced` ; `performance` et `powersave` sont des bascules explicites et réversibles ([performance](PERFORMANCE.md)).

```bash
./control.sh perf status
./control.sh perf balanced
./control.sh perf performance
./control.sh perf powersave
./control.sh perf sched-status
./control.sh perf sched-smoke
./control.sh perf zram
./control.sh perf nvme
./control.sh perf nvme-benchmark
./control.sh perf frametime /chemin/mangohud.csv
./control.sh perf game COMMAND [ARG ...]
```

Le menu interactif **Performance Fedora Linux** expose les mêmes diagnostics et mutations sûres. Le smoke test SCX et le benchmark NVMe demandent une action explicite ; le benchmark restaure toujours le scheduler initial.

La certification finale appelle `performance-doctor --certify` : TuneD doit être revenu sur le profil Golden normal, zram doit respecter le contrat Fedora, SCX reste fail-safe selon sa politique, le scheduler NVMe reste `benchmark-only` et GameMode doit être disponible lorsque le profil de jeu est activé.

## KVM et machines virtuelles

### Diagnostic et réseau

```bash
./control.sh kvm status
./control.sh kvm guard-check
./control.sh kvm guard-reconcile
./control.sh kvm certify
./control.sh kvm nautilus-refresh
```

Le garde réseau échoue fermé. `guard-reconcile` passe d'abord par un état restrictif avant de reconstruire les règles normales ([réseau KVM](KVM_NETWORK.md)).

### Création Rocky DevOps

Dans le menu interactif, **KVM → Créer Rocky DevOps** demande le chemin de l'image cloud et permet de préciser une clé SSH ou une clé Rocky Linux locale.

CLI :

```bash
./control.sh kvm create-rocky \
  --cloud-image /data/libvirt/iso/Rocky-10-GenericCloud-Base-10.3-20261112.0.x86_64.qcow2
```

`CHECKSUM` et `CHECKSUM.asc` sont attendus à côté de l'image par défaut et sont authentifiés avant création du disque.

## Sauvegarde et restauration

```bash
./control.sh backup now
./control.sh backup daily
./control.sh backup list
./control.sh backup check
./control.sh backup deep
./control.sh backup restore latest
./control.sh backup dr-plan
./control.sh backup prune
```

Les restaurations passent par un dossier d'essai (staging) à inspecter avant toute copie. Borg protège l'hôte et les données utilisateur, dont `/data/IA/Openclaw` ; les disques et métadonnées des VM restent exclus et s'exportent à la main. Détail des sources, de la rétention et des restaurations : [sauvegarde et restauration](BACKUP_RESTORE.md).

## Certification

```bash
./control.sh cert status
./control.sh cert record-suspend
./control.sh cert certify
./control.sh cert baseline-status
./control.sh cert baseline-certify
```

La certification finale exige la preuve Live courante importée, les preuves physiques, cinq cycles de veille, le matériel et l'affichage, `/data`, le jeu, la sauvegarde et KVM selon le profil ([qualification](QUALIFICATION.md#certification-finale)).

### Archive Golden longue durée

Après certification réelle :

```bash
./control.sh cert archive /mnt/archive/golden-2026 \
  /chemin/Fedora-Workstation-Live-45.iso \
  /chemin/offline-rpm-flatpak-cache
```

Le moteur exige un certificat PASS courant et scelle les payloads fournis par l'opérateur. Il ne télécharge aucun média externe automatiquement.

## Journaux et rétention

Ces commandes consultent des traces ; les deux premières lisent seulement, tandis que la troisième collecte et **écrit un rapport** dans `reports/` :

```bash
./control.sh logs list
./control.sh logs tail
./control.sh logs boot-failure
```

`logs list` affiche les dix derniers runs, les rapports et les preuves d'état ; `logs tail` choisit la **dernière exécution contenant des traces utiles**, sans sélectionner un dossier vide créé par sa propre invocation. Dans le menu interactif, il peut donc montrer une opération effectuée pendant la session en cours. Il présente d'abord `operator.log` (événements applicatifs horodatés), puis les traces `main.log` et `modules.log` si elles existent. `modules.log` conserve des sorties techniques natives non systématiquement horodatées. `logs boot-failure` lance `scripts/collect-boot-failure.sh`, qui écrit dans `reports/` les avertissements, erreurs noyau, coredumps et unités en échec du **démarrage précédent** : c'est le premier geste après un démarrage raté ([dépannage en urgence](TROUBLESHOOTING.md#en-urgence)).

Les messages du terminal et leurs statuts ne sont pas tous des preuves de certification. Pour comprendre `PASS`, `WARN`, `KO`, les codes de retour, la structure des rapports et les conditions de réexécution, consulter le [guide de fiabilité opérateur](OPERATOR_RELIABILITY.md).

La rétention s'applique aux journaux et rapports transitoires :

```text
logs = 90 jours
reports = 180 jours
state/ = conservé
state/releases/ = conservé
```

La commande manuelle et le mécanisme hebdomadaire **optionnel** lisent désormais la **même politique** (90 jours pour les sessions par défaut). Ils protègent les incidents non résolus et les journaux d'erreurs ; la purge manuelle préserve également les rapports associés à ces incidents ou à des runs échoués. Voir la [politique commune de rétention](OPERATOR_RELIABILITY.md#rétention--une-politique-deux-façons-de-lappliquer).

```bash
./control.sh logs retention
./control.sh logs prune
```

Les preuves Golden et `state/releases/` ne sont jamais supprimées par cette rétention.

## Couleurs

```bash
NO_COLOR=1 ./control.sh status
```

`NO_COLOR=1` désactive les couleurs ANSI.
