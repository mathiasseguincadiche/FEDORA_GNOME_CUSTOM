# Dépannage

> Mise à jour : 2026-12-16 · Responsable : @mathiasseguincadiche
> Dernière vérification : 2026-12-16 — refus Secure Boot de la Gate APPLY relu contre `lib/apply_gate.sh` ; lot 5 : renvois vers la procédure de panne de `/data` et exigence d'écran de la baseline relus contre `lib/baseline.sh` ; vérification précédente : 2026-11-09 — restauration d'urgence et distinction diagnostic/préparation APPLY revues contre les scripts — matériel : non vérifié

Ce guide part d'un **symptôme**. Méthode : observer, diagnostiquer, corriger le minimum, puis revalider. Commencer par l'état réel :

```bash
./control.sh status
./control.sh doctor all
```

Chaque ligne `KO` nomme le contrôle en échec. Corriger le **premier** défaut réel, pas le dernier message.

**À ne jamais faire** : désactiver SELinux ou firewalld ; supprimer les règles nftables KVM ; ajouter `force_probe`, ou forcer ASPM, APST, C-States ou un mode de veille sans preuve ; reformater `/data` ; `chmod 777` ; éditer ou recréer un marqueur de preuve à la main ; modifier une configuration avant d'avoir conservé les journaux.

Sauf mention *(modifie le système)*, les commandes de cette page observent sans rien changer au poste ; certaines écrivent seulement un rapport ou une preuve dans le dépôt (`logs/`, `state/`, `reports/`). Une commande marquée change l'état du poste ; la lancer seulement une fois la cause confirmée.

## En urgence

Quand le PC ne démarre plus ou que des données semblent perdues, le but immédiat n'est pas de comprendre la panne : c'est de **retrouver un système démarrable sans rien détruire**. Les gestes ci-dessous n'effacent aucune donnée ; la section indiquée explique ensuite la cause.

| Situation | Gestes, dans l'ordre | Retour à la normale |
|---|---|---|
| Le PC ne démarre plus après un nouveau noyau | 1. Au démarrage, maintenir **Maj** ou appuyer sur **Échap** pour afficher GRUB. 2. Choisir le noyau amont précédent (N-1), sinon l'entrée Fedora sans `vanilla`. 3. Une fois connecté, conserver les journaux du démarrage raté : `./scripts/collect-boot-failure.sh`. 4. `./control.sh kernel rollback`, ou `./control.sh kernel fallback` si N-1 ne démarre pas non plus *(modifie le système)*. | `./control.sh kernel status` montre le noyau choisi par défaut ; suite dans [Noyau](#noyau) |
| Le système démarre, mais la session GNOME ne s'ouvre pas | 1. Ouvrir une console texte (**Ctrl+Alt+F3**) et se connecter. 2. `journalctl -b -p err --no-pager` pour lire les erreurs du démarrage en cours. 3. `./control.sh doctor all` pour trouver le premier défaut. | session GNOME ouverte, `doctor all` sans nouveau `KO` ; suite dans [GPU, écran et veille](#gpu-écran-et-veille) |
| `/data` a disparu | Ne rien formater ni recréer. `findmnt -n -T /data -o SOURCE,FSTYPE` et `lsblk -f`, puis remonter le disque existant. | `./control.sh doctor data` sans `KO` ; suite dans la [procédure de panne de `/data`](DATA_DISK_PREPARATION.md#4-pannes-du-disque-data) |
| Des fichiers ont été effacés ou écrasés | Cesser d'écrire dans le dossier concerné. Lister les archives avec `scripts/backup/restore.sh list`, choisir celle qui contient les fichiers recherchés, puis exécuter `scripts/backup/restore.sh verify`. **Si la vérification échoue, arrêter.** Sinon, restaurer l'archive choisie dans le staging, inspecter et recopier à la main. | Fichiers relus dans le staging ; suite dans [sauvegardes](BACKUP_RESTORE.md#restaurer) |

**Pourquoi conserver les journaux d'abord ?** Un redémarrage ou une correction efface la trace qui explique la panne ; sans elle, le défaut reviendra au prochain noyau. Le piège classique est de tenir le problème pour réglé parce que le poste redémarre : une panne qui disparaît après un redémarrage ne prouve rien.

**Si aucun noyau ne démarre**, le poste se réinstalle depuis le [guide d'installation](INSTALLATION_GUIDE.md#le-parcours), section 2, en conservant le second T705 ; la [reprise après une perte totale](BACKUP_RESTORE.md#reprendre-après-une-perte-totale) décrit la remise en place des données. Après l'incident, consigner la cause et la correction dans la fiche d'incident ([Journaux et incidents](#journaux-et-incidents)).

## Par où commencer

| Symptôme | Première commande | Section |
|---|---|---|
| `install.sh --apply` ou la sauvegarde pré-APPLY refusés | `git status --short`, puis lire le message exact du refus | [Installation et APPLY](#installation-et-apply) |
| `install.sh --apply` a démarré puis échoué | lire le rapport du run en échec, sans relancer l'APPLY | [Installation et APPLY](#installation-et-apply) |
| Gate 2 Live `NO-GO` ou `A_VERIFIER` | lire le TSV `state/validation/live-preflight.tsv` depuis la session Live | [Préinstallation Live](#préinstallation-live-usb) |
| Paquet, dépôt, Flatpak ou codec en échec | `dnf repolist`, `./diagnostics/media-doctor` | [Paquets et applications](#paquets-et-applications) |
| GPU, écran, couleurs ou veille | `./diagnostics/graphics-doctor`, `./diagnostics/display-doctor` | [GPU, écran et veille](#gpu-écran-et-veille) |
| Identité de la carte mère, CPU, mémoire, T705 | `./diagnostics/hardware-components-doctor` | [Carte mère, CPU, mémoire et stockage](#carte-mère-cpu-mémoire-et-stockage) |
| Démarrage sur le mauvais noyau, régression | `./control.sh kernel status` | [Noyau](#noyau) |
| `/data`, XDG Documents, Steam | `./control.sh doctor data` | [Données `/data` et Gaming](#données-data-et-gaming) |
| Disque Windows externe non monté | `./control.sh doctor ntfs` | [Disques Windows externes](EXTERNAL_NTFS.md#le-disque-ne-se-monte-pas) |
| Sauvegarde refusée, restauration | `./diagnostics/backup-doctor --certify-status` | [Sauvegarde et restauration](#sauvegarde-et-restauration) |
| VM, réseau `devops-nat` | `./control.sh kvm guard-check` | [Dépannage KVM](KVM_QUICKSTART.md#dépannage) |
| Contrôle GitHub Actions rouge | page Actions, SHA exact | [Un contrôle GitHub Actions devient rouge](#un-contrôle-github-actions-devient-rouge) |

Les journaux et fiches d'incident sont décrits dans [Journaux et incidents](#journaux-et-incidents) ; ce qu'il faut joindre à une demande d'aide, dans [Avant de demander de l'aide](#avant-de-demander-de-laide).

## Pannes fréquentes

Une cause possible reste une hypothèse tant que la vérification ne l'a pas confirmée. Le détail de chaque cas est dans la section indiquée.

| Symptôme et hypothèses à confirmer | Premier diagnostic | Correction et nouvelle vérification |
|---|---|---|
| APPLY refusé : dépôt modifié, dry-run périmé, sauvegarde manquante ou Secure Boot actif | `git status --short`, `./diagnostics/baseline-doctor status` | Corriger le refus indiqué, puis refaire dans l'ordre le dry-run et la sauvegarde ; les gardes de l'APPLY doivent réussir ([détail](#installation-et-apply)). |
| Arc B580 absente ou rendu instable : carte, ReBAR ou firmware en cause | `lspci -nnk -d 8086:e20b`, `./diagnostics/graphics-doctor` | Vérifier le slot et l'UEFI, sans `force_probe` ; `graphics-doctor` doit être sans `KO` ([détail](#gpu-écran-et-veille)). |
| Affichage dégradé après une veille : mode d'écran possiblement perdu | `./diagnostics/display-doctor` | `./repair.sh display` *(modifie le système)*, puis `display-doctor` sans `KO`. |
| Démarrage sur N-1 au lieu de N : entrée par défaut suspectée | `./control.sh kernel status` | `./control.sh kernel install-latest` *(modifie le système)*, puis redémarrer et vérifier que `kernel status` montre N démarré ([détail](#noyau)). |
| Régression après un nouveau noyau : noyau amont suspecté | `./control.sh kernel doctor`, `journalctl -k -b` | `./control.sh kernel rollback` *(modifie le système)* ; doctors sans `KO` sur N-1, puis nouvelle certification. |
| `/data` absent : montage du second T705 possiblement perdu | `findmnt -n -T /data -o SOURCE,FSTYPE`, `lsblk -f` | Remonter le disque existant, **sans formater** ; `./control.sh doctor data` sans `KO` ([détail](#données-data-et-gaming)). |
| Contexte SELinux incorrect sous `/data` : fichiers copiés avec de mauvais labels | `ls -Zd /data/*` | Suivre la commande ciblée de [Données `/data`](#données-data-et-gaming) *(modifie le système)* ; `./control.sh doctor data` sans `KO`. |
| Sauvegarde refusée : montage `/data` ou support externe suspect | `./diagnostics/backup-doctor --certify-status` | Rétablir le montage ou rebrancher le support ; refaire la sauvegarde, puis `./control.sh backup check` ([détail](#sauvegarde-et-restauration)). |
| VM sans Internet et garde en urgence : conflit LAN ou changement de réseau | `./control.sh kvm guard-check`, `ip -4 route` | `./control.sh kvm guard-reconcile` *(modifie le système)* ; vérifier `guard_mode=normal` ([détail](KVM_QUICKSTART.md#dépannage)). |

## Installation et APPLY

### Préinstallation Live USB

**Aucune installation n'a encore commencé : c'est le bon moment pour s'arrêter.** Si la Gate 2 retourne `NO-GO`, au moins un point a échoué ; si elle retourne `A_VERIFIER`, une observation obligatoire manque. Ne pas lancer l'installateur Fedora pour « voir si cela passe ».

1. Dans la session Live, examiner `state/validation/live-preflight.tsv` et noter les points `FAIL` ou `NOT_TESTED` ; ne jamais remplacer une absence d'essai par une réussite supposée.
2. Vérifier uniquement le composant ou la situation en cause : connexion réseau, réglage d'affichage, périphérique ou essai humain manquant.
3. Refaire les observations concernées avec le [guide Live USB](FEDORA45_LIVE_PREFLIGHT.md) et exporter un nouveau compte rendu si la décision devient `GO`.
4. Transmettre ce compte rendu à la revue du propriétaire. **Même un `GO` technique exige son autorisation avant installation.**

La Gate 3 ne s'exécute pas depuis la clé Live : elle qualifie Fedora **après** installation et configuration. Le [guide de qualification](QUALIFICATION.md) distingue ces preuves.

### APPLY refusé

**`install.sh --apply` refusé.** C'est une protection, pas une panne. Commencer par observer l'état et lire le message exact du refus, **sans refaire d'emblée une sauvegarde ou une tentative APPLY** :

```bash
git status --short
./diagnostics/baseline-doctor status
./control.sh validate status
./diagnostics/backup-doctor --certify-status
```

Causes courantes : exécution hors du PC physique (VM, conteneur, WSL), dépôt Git modifié, dry-run absent ou d'un autre état, baseline incomplète, sauvegarde pré-APPLY absente ou illisible, Secure Boot actif, indéterminé ou non détectable (vérifié avant la confirmation puis juste après, avant tout module ; rien n'est modifié), `REAL_MACHINE_APPROVED=true` absent de `config/local.conf`, phrase de confirmation incorrecte. Changer `config/local.conf` impose de refaire le dry-run puis la sauvegarde.

**Après avoir identifié et corrigé la cause**, et seulement si aucun APPLY n'a encore commencé, reprendre les préparations dans l'ordre :

```bash
./install.sh --dry-run          # écrit des journaux et une nouvelle preuve locale
./prepare-preapply-backup.sh    # écrit une archive Borg et peut installer des dépendances
```

Exiger le succès du dry-run **avant** de lancer la sauvegarde. En cas de modification partielle déjà engagée, suivre la [procédure d'incident](#apply-commencé-puis-interrompu) plutôt que ces deux commandes.

**Sauvegarde pré-APPLY refusée.** Elle exige un dry-run réussi au même état, une cible Borg externe prouvée, un dépôt non chiffré (un dépôt chiffré est refusé), de l'espace libre, `borg check --verify-data` et la restauration réelle d'un canari. Un `borg create` terminé ne suffit pas.

**Marqueur de sauvegarde présent mais archive absente.** L'APPLY reste bloqué : il relit l'archive exacte dans le dépôt. Avant tout APPLY initial, refaire `./prepare-preapply-backup.sh`, et vérifier avec `borg list --glob-archives 'fgc-preapply-*' "$BACKUP_REPOSITORY"`.

**Marqueur de sauvegarde trop ancien.** L'APPLY refuse aussi un marqueur `state/preapply-backup.ok` créé il y a plus de **24 heures par défaut** (`BACKUP_MAX_AGE_HOURS` dans `config/backup.conf`). Si aucune modification APPLY n'a commencé, relancer la sauvegarde après le dry-run valide. Sinon, suivre le diagnostic ci-dessous avant toute nouvelle capture.

### APPLY commencé puis interrompu

Le moteur conserve désormais un registre persistant par utilisateur dans `${XDG_STATE_HOME:-$HOME/.local/state}/fedora-gnome-custom/apply-incidents/`. Avant toute mutation APPLY, il y enregistre le run et le marqueur de sauvegarde original. Une interruption laisse `active.marker` en place et bloque tout nouvel APPLY et toute nouvelle sauvegarde pré-APPLY, même depuis un autre clone du même utilisateur. Lire le registre avec `./scripts/validation/apply-incident.sh status`. Les archives pré-APPLY ne sont jamais soumises à la rétention automatique.

Ce cas **n'est pas un simple refus de la Gate**. `install.sh` s'arrête au premier module en échec ; des modules précédents ont pu modifier Fedora. Le message `REAL APPLY FAILED` indique explicitement que le système peut être **partiellement configuré**. Même si le script est interrompu avant son résumé, ne pas supposer que rien n'a changé.

1. **Arrêter les nouvelles modifications.** Ne pas relancer immédiatement `./install.sh --apply`, ne pas redémarrer uniquement pour « réessayer », ne pas reformater `/data` et ne pas supprimer les preuves ou l'archive pré-APPLY. Si l'hôte est instable, interrompre la procédure et demander une revue technique avant toute action.
2. **Conserver le résultat du run.** Relever l'identifiant affiché par l'installeur, puis examiner `reports/run-<identifiant>.txt`, `reports/run-<identifiant>.json`, `logs/<identifiant>/main.log` et `logs/<identifiant>/modules.log`. Le répertoire peut aussi contenir `operator.log`. Si le processus a été tué avant l'écriture du rapport, les journaux existants restent utiles. Avant tout partage, masquer les chemins personnels et les données sensibles.
3. **Identifier le premier module réellement en échec** et les modules déjà exécutés. Noter la phase (`precheck`, `apply`, `postcheck`), le code retour et la dernière opération documentée. Une ligne `OK` dans un module précédent ne prouve pas que tout le PC est sain. Vérifier l'état réel concerné avec les doctors dédiés ; pour le stockage, commencer en lecture seule par `findmnt --target /data` et `lsblk -f`.
4. **Préserver le point de retour d'origine.** Brancher le support Borg et utiliser `scripts/backup/restore.sh list` puis `scripts/backup/restore.sh verify` pour examiner le dépôt, sans restaurer en place. Si un retour arrière est nécessaire, sélectionner **l'archive pré-APPLY créée avant l'incident** et l'extraire uniquement dans un staging vide selon la [procédure de restauration](BACKUP_RESTORE.md#restaurer). Une nouvelle archive capturée après des modifications partielles ne représente plus l'état initial ; certaines configurations sensibles sont exclues des archives non chiffrées et exigent une remise en place manuelle.
5. **Décider avant de reprendre.** Après identification et correction de la cause, choisir explicitement entre récupération manuelle depuis le staging et nouvel essai de convergence. Ne relancer les étapes 6 à 8 du [guide d'installation](INSTALLATION_GUIDE.md) que si l'état courant, les préconditions, les preuves et la sauvegarde appropriée ont été réévalués. Un nouvel APPLY requiert toujours son GO humain et ne bénéficie d'aucune reprise automatique implicite. Après les étapes de diagnostic et récupération, exécuter `./scripts/validation/apply-incident.sh acknowledge` sur le PC installé : le script vérifie à nouveau l'archive originale (y compris ses données), exige une confirmation interactive nommant cette archive et conserve l'enregistrement dans `history/`. Cette reconnaissance ne certifie pas la réparation. Refaire les préconditions et la sauvegarde adaptées avant tout nouvel APPLY. Ne jamais effacer manuellement `active.marker`. La qualification Gate 3 reste à refaire après résolution.

**Arrêt impératif :** si l'état des disques, l'intégrité de la sauvegarde ou le module ayant échoué ne sont pas établis, ne pas retenter l'APPLY. Faire analyser les journaux et préparer un plan de récupération adapté à l'incident.

## Paquets et applications

**DNF ou un dépôt échoue.** `dnf repolist`, `dnf check`, `dnf repoquery --available bash`. Pour VS Code ou Brave, vérifier le dépôt (`dnf repoquery --available code`, `brave-browser`) plutôt que de télécharger un RPM sur un site tiers. Une rupture côté éditeur peut être temporaire : la CI de préflight des paquets la verrait aussi.

**« vendor key: repository … is not approved ».** La clé d'un dépôt éditeur (VS Code, Brave, Tailscale) n'a pas les empreintes approuvées : rotation chez l'éditeur ou fichier modifié. Le message donne l'empreinte attendue et l'empreinte observée. Ne pas remplacer la clé ni revenir à `gpgkey=https` : suivre la [requalification d'une clé éditeur](SUPPLY_CHAIN.md#requalifier-une-clé-éditeur).

**« verified-rpm: REFUSED » (RPM Fusion, VS Code, Brave, Tailscale).** Un paquet a été refusé avant toute modification : URL non approuvée, téléchargement interrompu, signature absente ou faite par une autre clé, identité inattendue, transaction qui ajouterait ou retirerait un autre paquet. Lire la ligne `REFUSED`, ne pas installer le RPM à la main. Pour un paquet éditeur, `NOKEY` signifie que l'artefact choisi par DNF n'est pas signé par une clé approuvée pour ce dépôt, même si sa clé est déjà dans le trousseau système : suivre la [requalification d'une clé éditeur](SUPPLY_CHAIN.md#requalifier-une-clé-éditeur). Le code 15 signifie que la clé épinglée a été ajoutée au trousseau système, puis qu'un contrôle a échoué : aucun paquet n'est installé, la clé est conservée ; relancer après avoir compris le refus. Les codes 13 (échec pendant l'installation) et 14 (inventaire ou trousseau différent de la transaction validée) signifient que le système a pu changer : l'incident APPLY reste ouvert ; comparer `rpm -qa` aux attentes avant de le clore ([APPLY interrompu](#apply-commencé-puis-interrompu)). Un message « the system keyring gained [...] … not declared » signifie qu'un paquet éditeur a ajouté une clé absente de `config/keys/vendor-scriptlet-keys.tsv` : retirer cette clé seulement après l'avoir identifiée (`rpmkeys --list`), ou la qualifier comme les clés Brave Beta et Nightly ([chaîne d'approvisionnement](SUPPLY_CHAIN.md#installation-initiale-dun-paquet-éditeur--signataire-lié-au-dépôt)).

**Application Flathub absente.** `flatpak remotes`, `flatpak list`, `flatpak remote-info flathub <APP_ID>`. Les mises à jour Flatpak sont manuelles (`flatpak update` ou `./control.sh update flatpak`) : aucun timer automatique, c'est normal.

**Validation d'une application en échec.** Relever la ligne `Applications : RPM` ou `Applications : Flatpak` : elle indique l'identifiant manquant et le manifeste à comparer. Si un doctor échoue, relancer la commande `./diagnostics/...` indiquée **sans `--quiet`** pour lire le détail, puis vérifier l'installation et la provenance. Ne pas remplacer un paquet manquant par une source non validée.

**Recherche firmware incertaine.** Si `./control.sh update firmware` affiche `WARN` et renvoie `rc=20`, lire le message exact de `fwupdmgr` puis vérifier sa disponibilité et ses métadonnées avant de réessayer. Le firmware n'est ni déclaré à jour ni flashé automatiquement. Cette consultation ne doit pas provoquer une nouvelle transaction RPM déjà appliquée ([périmètre des mises à jour](UPDATE_COVERAGE.md)).

**Codecs ou accélération vidéo.** `./diagnostics/media-doctor`, `vainfo`, `ffmpeg -decoders | grep -Ei 'h264|hevc|av1|vp9'`. Le pilote média Intel est choisi sur les capacités mesurées : si VA-API expose H.264/HEVC/AV1/VP9, garder le fournisseur courant même si un forum en conseille un autre.

**GNOME, portail ou Flatpak défaillant.** `./diagnostics/gnome-doctor`, `./diagnostics/portal-doctor`, `./diagnostics/applications-doctor`, `echo "$XDG_SESSION_TYPE"` (attendu `wayland`), `systemctl --user status xdg-desktop-portal.service xdg-desktop-portal-gnome.service`. Ne pas basculer sur X11 pour masquer un défaut Wayland ou GPU.

**Dock ou extensions incorrects.** `gnome-extensions list --enabled`, `./control.sh doctor polish`. Le profil attendu est décrit dans [GNOME](GNOME.md).

## GPU, écran et veille

**Arc B580 non détectée ou rendu instable.** Attendu : `8086:e20b` sur le pilote `xe`.

```bash
./diagnostics/kernel-doctor
./diagnostics/firmware-doctor
./diagnostics/graphics-doctor
./diagnostics/arc-compute-doctor
lspci -nnk -d 8086:e20b
journalctl -k -b | grep -Ei 'xe|drm|firmware|AER|PCIe'
```

Ne jamais ajouter `xe.force_probe` ou `i915.force_probe`.

**ReBAR absent.** `lspci -vv -d 8086:e20b | grep -A12 -i 'Resizable BAR'`. Activer *Above 4G Decoding* et *Resizable BAR* dans l'UEFI.

**B580 en x4 au lieu de x8.** `lspci -vv -d 8086:e20b | grep -E 'LnkCap:|LnkSta:'`. Attendu : capacité ≥ PCIe 4.0 et largeur x8 négociée ; une vitesse instantanée basse au repos n'est pas un défaut. Vérifier la carte, le slot CPU principal et l'UEFI avant Linux.

**Blanc grisâtre, image délavée.** Avant de soupçonner `xe`, comparer la plage RGB complète/limitée, la conversion HDR/SDR, l'éclairage nocturne et le profil ICC, un facteur à la fois. `./diagnostics/display-color-audit` donne un inventaire non intrusif ; un mode présent dans sysfs n'est pas forcément actif ([diagnostic des couleurs](DISPLAY_COLOR_DIAGNOSTIC.md)).

**Polices ou affichage dégradés après veille.** Ne pas toucher Fontconfig en premier. `./diagnostics/display-doctor`, puis `./repair.sh display` *(modifie le système)*, qui réapplique 2560×1440/~240 Hz, échelle 1.0, SDR et RGB complet, et seulement sur l'EDID certifié connecté à la B580.

**EDID attendu absent ou plusieurs écrans.** `./diagnostics/display-doctor`, `cat ~/.local/state/fedora-gnome-custom/display-profile.env`, puis `python3 -I scripts/gnome/display-state.py connectors 8086 e20b` : chaque connecteur connecté de la B580 dont l'EDID est valide, avec son SHA-256 ; un EDID vide, tronqué ou à somme de contrôle fausse est signalé sur la sortie d'erreur. Un écran remplacé n'est jamais accepté automatiquement : voir **Remplacement de l'écran certifié** ci-dessous. La baseline exige un seul écran 2560×1440 sur la B580, du premier essai (`snapshot`) jusqu'à `certify` : débrancher les écrans secondaires de la B580 pendant toute cette phase. Ensuite, un second écran ne change plus l'empreinte.

**Remplacement de l'écran certifié.** Il s'agit d'une action volontaire, en trois étapes :

1. Brancher uniquement le nouvel écran sur l'Arc B580, en 2560×1440, puis exécuter `./diagnostics/baseline-doctor reenroll-display`. La commande ne modifie rien : elle affiche le candidat (connecteur, GPU, SHA-256 de son EDID validé) et la commande de confirmation. Elle refuse s'il n'y a pas exactement un écran valide.
2. Après avoir vérifié que c'est bien le nouvel écran, exécuter `./diagnostics/baseline-doctor reenroll-display <sha256>` *(modifie l'état)*. Une empreinte qui ne correspond pas au candidat est refusée. L'écran confirmé est enregistré (`state/hardware/display-reenroll.env`), puis sont supprimés :
   - les preuves matérielles de la baseline (`state/baseline/evidence/*.ok`) ;
   - la certification ;
   - les deux copies du profil (système et `~/.local/state/fedora-gnome-custom/display-profile.env`).

   Une interruption laisse un poste non certifié, jamais un profil mixte.
3. Refaire la qualification complète de la [section 5 du guide](INSTALLATION_GUIDE.md#5-certifier-la-baseline-matérielle), puis `certify`. Jusque-là, seul l'écran confirmé est accepté : l'ancien écran rebranché, ou tout autre écran, rend l'identité indisponible et bloque les preuves et la certification. `certify` lie l'écran confirmé, écrit les deux copies du profil (ou aucune), puis efface l'enregistrement de confirmation. Les cycles de veille de la Gate 3 sont à refaire.

Une preuve antérieure remise en place ne compte pas : elle ne correspond à l'empreinte d'aucun écran accepté.

**Réparation d'affichage refusée.** `Degraded` (code 4) : le meilleur mode 2560×1440 est hors de 240 ± 1 Hz, rien n'est modifié ; vérifier le câble, le port DisplayPort et le réglage 240 Hz de l'écran. `Unavailable` (code 5) : l'écran n'annonce pas 2560×1440. `N/V` dans `display-doctor` : Mutter ou le journal n'ont pas répondu, ce n'est ni un succès ni la preuve d'une panne ; relancer dans la session GNOME. Le résultat des restaurations automatiques est dans `~/.local/state/fedora-gnome-custom/display-repair-watch.log`. Une ligne `reason=suspend rc=75` (ou `rc=124`, `rc=137` selon la version de `timeout`) indique que la capture d'avant veille n'a pas pu se faire dans le délai de logind : verrou de délai refusé ou non confirmé, réparation en cours, ou Mutter trop lent. Aucun instantané n'est alors conservé, et la restauration de la reprise échoue, de façon visible. Un cycle de veille n'est enregistré en Gate 3 (`record-suspend`) qu'avec la restauration automatique vérifiée de ce cycle. Une réparation manuelle `--reset-certified` ne la remplace pas.

**Réveil de veille incorrect.** `./diagnostics/suspend-doctor`, `./diagnostics/usb-resume-doctor`, `cat /sys/power/mem_sleep`, `journalctl -k -b | grep -Ei 'xe|drm|xhci|usb|nvme|AER|PCIe|ACPI'`. Ne forcer `deep`, `s2idle`, ASPM ou APST qu'après reproduction et analyse. Après correction, enregistrer de nouveaux cycles (`./control.sh validate gate3 record-suspend` *(modifie le système)*).

**Redémarrage inexpliqué ou crash.** Conserver les preuves avant tout changement de noyau ou de firmware :

```bash
./scripts/collect-boot-failure.sh
journalctl -b -1 -p warning..alert
journalctl -k -b -1 | grep -Ei 'panic|Oops|watchdog|MCE|EDAC|AER|PCIe|nvme|xe|drm|thermal'
coredumpctl list
```

## Carte mère, CPU, mémoire et stockage

**DMI / BIOS en KO.** `./diagnostics/hardware-components-doctor` et `cat /sys/class/dmi/id/{board_vendor,board_name,bios_version,bios_date}`. Attendu : MSI `MAG B850M MORTAR WIFI` (ou `MS-7E61`), BIOS AMI. Une mise à jour du BIOS change volontairement l'empreinte : refaire la baseline, ne jamais recopier un ancien marqueur.

**AMD P-State ou boost en KO.** `cat /sys/devices/system/cpu/cpufreq/policy0/scaling_driver /sys/devices/system/cpu/amd_pstate/status`. Attendu : `amd-pstate` ou `amd-pstate-epp`, statut `active`, `passive` ou `guided`, boost à 1. Si `acpi-cpufreq` apparaît, vérifier l'UEFI (CPPC) et la ligne de commande du noyau ; pas d'overclocking ni de réglage arbitraire.

**DDR5 retombée en vitesse après un reset du BIOS.** `sudo dmidecode --type 17 | grep -E 'Configured Memory Speed|Speed:'`. Diagnostiquer le changement ; lorsque la vitesse configurée à 6000 MT/s est de nouveau confirmée, refaire le test mémoire à 6000 MT/s et la certification de la baseline.

**Wi-Fi identity lock en KO.** `lspci -Dnnk | grep -A4 -Ei 'Network controller|Wireless'`. Le verrou porte sur le PCI ID et le pilote, pas l'adresse PCI. Ne réenrôler (`./diagnostics/baseline-doctor enroll-wifi` *(modifie le système)*) qu'après avoir compris le changement.

**Ventilateurs ou capteurs (NCT6687D-R).** Seul le pilote Fedora `nct6683`, en lecture seule, est autorisé ; le BIOS garde le contrôle des ventilateurs. `lsmod | grep nct6683`, `sensors`. Si le pilote refuse la carte (`sudo dmesg | grep -i nct6683` signale un *customer ID* non supporté), et seulement dans ce cas : `HARDWARE_NCT6683_FORCE="true"` dans `config/local.conf`, puis `./control.sh install apply` *(modifie le système)*. Retour arrière : remettre `false`, supprimer `/etc/modprobe.d/fedora-gnome-custom-nct6683-force.conf` et recharger le module. `msi_fan_brute_force` et les modules tiers restent refusés. Sans tachymètre vivant, vérifier d'abord les branchements CPU_FAN/PUMP/SYS_FAN et les RPM dans le BIOS.

**T705 négocié en x2 ou sous PCIe 5.0.** `./diagnostics/storage-doctor`, `sudo nvme list`, `lspci -tv`. Attendu : x4 et ≥ 32 GT/s pour chacun. Vérifier le slot M.2, le partage de lignes PCIe et l'UEFI ; ne pas désactiver ASPM ou APST par réflexe.

**SMART T705 en KO.** `sudo nvme smart-log /dev/nvme0 -o json`, puis `journalctl -k -b | grep -Ei 'nvme|PCIe Bus Error|AER'`. Bloquants : `critical_warning` non nul, `media_errors` non nul, réserve sous le seuil, usure anormale, température critique, reset ou erreur I/O, erreur PCIe non corrigée. `num_err_log_entries` seul est historique : le corréler avec le journal courant.

## Noyau

État : `./control.sh kernel status` et `./control.sh kernel doctor`. Politique : [Linux amont](UPSTREAM_LINUX.md).

**Nouveau N installé mais démarrage sur N-1.** `./control.sh kernel install-latest` *(modifie le système)*, puis redémarrer. Pendant une mise à jour offline, `./control.sh update finalize` *(modifie le système)* remet N par défaut et demande un redémarrage si besoin. Aucun noyau n'est supprimé tant que N n'a pas démarré.

**Régression sur N.** `./control.sh kernel rollback` *(modifie le système)* choisit N-1 comme défaut sans supprimer N. Recertifier l'état retenu si la matrice a changé.

**Ni N ni N-1 ne démarrent.** Au démarrage, maintenir **Maj** ou appuyer sur **Échap** pour afficher GRUB (Fedora l'affiche aussi après un démarrage raté), puis choisir l'entrée Fedora sans `vanilla`. Une fois connecté : `./control.sh kernel fallback` *(modifie le système)* en fait le défaut sans rien supprimer. Retour au dernier amont : `./control.sh kernel install-latest` *(modifie le système)*. Retour complet aux paquets Fedora : `./control.sh kernel rollback-fedora` *(modifie le système)*.

**Trop de noyaux installés.** `rpm -q --qf '%{NAME}\t%{VERSION}-%{RELEASE}.%{ARCH}\n' kernel-core | sort -V`. Attendu : au plus deux noyaux amont et un noyau Fedora de secours. `./control.sh kernel prune` *(modifie le système)* retire les versions exactes en trop ; le noyau démarré est protégé : redémarrer sur N puis relancer.

**Transaction DNF offline en attente.** `./control.sh update status`, puis `./control.sh update reboot` *(modifie le système)* et `./control.sh update finalize` *(modifie le système)* après le redémarrage.

**Certification `STALE`.** `./diagnostics/software-matrix-doctor diff` montre ce qui a changé. Lancer les doctors concernés, puis recertifier ; ne jamais recréer les marqueurs.

## Données `/data` et Gaming

Pour toute panne du disque lui-même (montage absent, `fstab`, disque indisponible, erreur EXT4, dégradation, remplacement, restauration, réinstallation), suivre la [procédure de panne de `/data`](DATA_DISK_PREPARATION.md#4-pannes-du-disque-data) : elle distingue les huit situations et dit ce qu'il est interdit de faire. Cette section ne traite que des dossiers, droits et labels.

Contrat : `/data` est l'EXT4 du second T705, avec `Documents`, `Projets`, `ISO`, `Jeux` et `IA/Openclaw` en `0750`, label `user_home_t`, et `libvirt` en `virt_image_t`. `Documents` est aussi le dossier XDG Documents. Le projet ne formate ni ne partitionne jamais ce disque.

**`/data` absent ou mauvais système de fichiers.** `findmnt -n -T /data -o SOURCE,FSTYPE`, `lsblk -f`, `./control.sh doctor data`. Restaurer le montage du disque existant, sans formater. Après une réinstallation : `./diagnostics/baseline-doctor storage-identity`, puis `enroll-data NUMERO_DE_SERIE` *(modifie le système)* ; deux partitions d'un même NVMe sont refusées.

**Dossier absent, propriétaire, mode ou label incorrect.** L'APPLY recrée les dossiers sans supprimer leur contenu. `stat -c '%U:%G %a %n' /data/*` et `ls -Zd /data/*`. Pour les labels, `sudo restorecon -RFv /data/Documents /data/Projets /data/IA/Openclaw /data/ISO /data/Jeux /data/libvirt` *(modifie le système)*. Jamais de `chown -R` aveugle, ni de lien vers `/data/libvirt`.

**XDG Documents incorrect.** `xdg-user-dir DOCUMENTS` doit répondre `/data/Documents`.

**La sauvegarde refuse `/data`.** Elle échoue volontairement si `/data` n'est pas le montage attendu (`./diagnostics/backup-doctor --certify-status`). `ISO` et `Jeux` ne sont pas sauvegardés : une donnée irremplaçable doit être ailleurs.

**Gaming doctor en KO.** `./control.sh doctor gaming`, `rpm -q steam gamemode mangohud goverlay gamescope steam-devices`, `vulkaninfo --summary` (attendu : B580 sur `xe`, Vulkan Mesa Intel). Le profil exige Gaming activé. Pas de Mesa git/COPR ni de noyau gaming pour masquer un `KO`.

**Steam n'utilise pas `/data/Jeux`.** Normal après installation : l'ajouter dans **Paramètres → Stockage** ; le projet ne modifie pas `libraryfolders.vdf`. Ne pas donner à Steam tout `/data`.

**Proton absent ou jeu instable.** Steam télécharge Proton à la demande. Préférer Proton, puis Proton Experimental, Proton-GE en exception par titre. Tester un jeu sans option, puis `gamemoderun %command%`, `mangohud %command%`, les deux ; Gamescope au cas par cas. Un problème d'anti-triche ou de DRM d'un jeu ne prouve pas un défaut du poste. Voir aussi [Gaming](GAMING.md).

## Sauvegarde et restauration

**Le moteur refuse une sauvegarde de VM.** Normal : les exports de VM sont manuels ; `--include-vms` et `BACKUP_VM_DISKS=true` sont refusés.

**Restaurer sans écraser le système.** Commencer par `scripts/backup/restore.sh list` pour relever l'archive correspondant à l'état recherché, puis `scripts/backup/restore.sh verify` pour vérifier le dépôt. En cas de succès, exécuter `scripts/backup/restore.sh restore NOM_ARCHIVE` avec le **nom exact** choisi dans la liste. `latest` n'est pertinent que si la dernière archive contient réellement l'état à récupérer. La restauration va toujours dans un dossier de staging, à inspecter avant toute copie vers `/etc`, `/boot`, `$HOME` ou `/data`. Détails : [sauvegardes](BACKUP_RESTORE.md).

## Journaux et incidents

Les exécutions sont dans `logs/<RUN_ID>/main.log` et `modules.log` (horodatage UTC), les incidents ouverts dans `logs/incidents/<RUN_ID>.json`, les comptes rendus de nettoyage dans `reports/nettoyage-*.json`.

Chaque fiche d'incident propose un titre, une explication en français, une action et un niveau d'incertitude : c'est une **hypothèse**, jamais une preuve de cause, et le journal brut reste la référence. `status: open` protège le journal de la purge. Pour clore, passer `status` à `resolved` et remplir `resolution` avec la cause corrigée et le test qui le prouve. Une erreur qui disparaît après un redémarrage ne clôt rien.

Nettoyage (sessions de plus de **90 jours par défaut**, selon `config/operator-retention.policy` ; incidents ouverts, journaux systemd, `state/`, Borg et preuves de certification jamais touchés). **Commencer par la simulation**, lire les dossiers proposés et vérifier qu'aucune trace nécessaire ne serait supprimée :

```bash
python3 scripts/maintenance/weekly-log-cleanup.py
```

**Seulement après une décision explicite de nettoyer**, lancer séparément l'action qui supprime les sessions éligibles :

```bash
python3 scripts/maintenance/weekly-log-cleanup.py --apply
```

Installation hebdomadaire facultative (lundi 03:00, rattrapage avec `Persistent=true`). Le script installe une unité systemd utilisateur et un lanceur pointant vers le **chemin réel du dépôt**, même si ce dernier a été renommé ou déplacé. **Il n'active pas le timer** :

```bash
./scripts/maintenance/install-weekly-log-cleanup.sh
# Vérifier la simulation avant d'activer le nettoyage automatique.
python3 scripts/maintenance/weekly-log-cleanup.py
systemctl --user enable --now fgc-weekly-log-cleanup.timer
```

Pour vérifier : `systemctl --user list-timers fgc-weekly-log-cleanup.timer`. Pour arrêter : `systemctl --user disable --now fgc-weekly-log-cleanup.timer`. En cas de déplacement ultérieur du dépôt, relancer le script d'installation depuis son nouvel emplacement. Le nettoyage ne s'applique ni au système journalctl ni aux sauvegardes Borg.

## Avant de demander de l'aide

Joindre toujours le commit (`git rev-parse HEAD`), `/etc/os-release`, `uname -a` et la sortie de `./diagnostic.sh`. Selon le domaine, ajouter `./diagnostics/graphics-doctor` et `display-doctor`, `./diagnostics/virtualization-doctor` et `./control.sh kvm guard-check`, ou le rapport de `./scripts/collect-boot-failure.sh`. Relire avant de publier : ni mot de passe, ni clé privée, ni jeton.

## Un contrôle GitHub Actions devient rouge

Trouver la première cause, pas masquer le job final :

1. Ouvrir le workflow rouge pour le **SHA exact**, et l'**étape** précise qui échoue.
2. Lire journaux et artefacts : réseau, dépendance RPM, exception, coredump, état des VM.
3. Distinguer un défaut fonctionnel d'une rupture externe (registre, CDN, miroir), ou d'un test instable : relancer ne suffit pas, il faut trouver la course.
4. Corriger sur une branche, faire passer les contrôles, fusionner, puis vérifier les checks du **push** sur `main` (autre SHA que la PR).

| Symptôme | Cause déjà vue | Réflexe |
|---|---|---|
| `toomanyrequests` à l'initialisation des conteneurs | registre limité | images Fedora depuis `registry.fedoraproject.org` |
| `Cannot download openh264` | dépôt Cisco injoignable depuis le runner | isoler ce dépôt s'il n'est pas requis, sans retirer de paquet requis |
| coredump dans `fedora-gnome-vm / lab` | crash ou blocage GNOME/Mutter | lire GDM, Wayland/XWayland, unités utilisateur, `systemd-coredump` |
| `Tests / contracts` rouge | une dépendance a échoué ou été sautée | corriger le job amont ; `contracts` reste fermé par défaut |

Ne jamais désactiver `journal_health`, retirer une assertion bloquante, ajouter `|| true` ou ignorer un coredump. Voir [CI](CI_VALIDATION.md) et le [laboratoire Fedora/GNOME](FEDORA_GNOME_CI_LAB.md).
