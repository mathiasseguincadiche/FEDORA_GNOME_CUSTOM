# Vision et architecture

> Mise à jour : 2026-12-16 · Responsable : @mathiasseguincadiche
> Dernière vérification : 2026-12-16 — contrôle Secure Boot de la Gate APPLY relu contre `lib/apply_gate.sh` et `install.sh` ; vérification précédente : 2026-12-08 — contrat d'exécution et politique de sauvegarde relus contre les bibliothèques, règle de numérotation relue contre `manifests/module-plan.conf` — matériel : non vérifié

**Comprendre le poste avant d'en modifier la configuration.** Cette page présente le matériel, les composants logiciels et les raisons de leur séparation. Elle sert à répondre à « pourquoi ce choix ? » et à « quel composant en est responsable ? ».

Les opérations suivent le [guide d'installation](INSTALLATION_GUIDE.md) ; leurs critères de réussite figurent dans la [qualification](QUALIFICATION.md). Cette page d'architecture n'est pas une procédure d'installation.

## Pourquoi ce projet

Le projet vise à faire de **Fedora 45 et GNOME 51 le système principal** d'un PC précisément identifié. L'objectif n'est pas seulement de personnaliser le bureau : il faut aussi pouvoir retrouver les réglages, mesurer le comportement de la machine et récupérer les données après un incident.

Pour cela, la configuration est décrite dans le dépôt. Les scripts l'appliquent sous conditions, les diagnostics observent le résultat et les guides expliquent le raisonnement. Ce fonctionnement permet également de pratiquer des méthodes DevOps : versionnement, automatisation, tests, gestion des changements et preuves.

**Golden** veut dire *installation de référence reproductible et vérifiable*, pas « ISO modifiée » ni « certification déjà acquise ». Le profil Fedora 45 est `ready` depuis la promotion du média final ([fiche Fedora 45](FEDORA45_PRIMARY.md)) ; la certification de la machine reste à acquérir.

Quatre piliers d'importance égale ; aucun n'a le droit d'en casser un autre (une optimisation qui rend la machine instable ou impossible à sauvegarder est refusée, une finition qui fige l'écran OLED aussi) :

| Pilier | Ce qu'on veut | Où |
|---|---|---|
| Finition GNOME | dock, bureau avec icônes, tuilage, apps GTK3 harmonisées, soin OLED | [GNOME](GNOME.md), [ADR 0013](adr/0013-ubuntu-grade-gnome-polish.md) |
| Performance | noyau stable le plus récent, réglages mesurés, aucun réglage aveugle | [performance](PERFORMANCE.md), [Linux amont](UPSTREAM_LINUX.md) |
| Fiabilité et sauvegardes | rien sans dry-run, baseline et sauvegarde ; restauration prouvée | [qualification](QUALIFICATION.md), [sauvegardes](BACKUP_RESTORE.md) |
| Outils DevOps | KVM isolé, laboratoire Rocky en VM, terminal et Bash soignés | [KVM](KVM_QUICKSTART.md), [Ptyxis](PTYXIS.md) |

**Un exemple concret.** Changer un réglage GNOME ne consiste pas à cliquer une fois dans Paramètres en espérant le retrouver après réinstallation. Le réglage cible appartient à la configuration du dépôt, un module sait l'appliquer et un diagnostic vérifie ce qui a été obtenu. Si l'application échoue, les journaux et les points de retour permettent d'en rechercher la cause. C'est cette chaîne, plutôt qu'un simple script d'installation, qui rend le projet exploitable.

## Trois couches, trois responsabilités

| Couche | Fichiers et outils | Responsabilité |
|---|---|---|
| **Décrire** | `config/`, `manifests/`, `profiles/` | Définir le poste désiré : versions, paquets, règles et composants attendus. |
| **Agir** | `control.sh`, `install.sh`, `modules/`, `scripts/`, `lib/` | Préparer et exécuter les opérations selon leurs préconditions. `control.sh` oriente ; les moteurs spécialisés réalisent le travail. |
| **Constater** | `diagnostics/`, `tests/`, `.github/workflows/` et preuves sous `state/` | Expliquer ce qui a été vérifié, dans quel environnement et pour quel état du code. |

**La documentation n'est pas une quatrième couche d'exécution.** Elle décrit et enseigne le comportement de ces fichiers. Un exemple dans un guide n'est jamais une preuve de réussite sur le PC physique.

## Le matériel cible

| Composant | Modèle | Ce que le projet en fait |
|---|---|---|
| Processeur | AMD Ryzen 7 7700 (8C/16T, 65 W) | amd-pstate, profils d'énergie, contrôle de stabilité |
| Carte mère | MSI MAG B850M Mortar WiFi, BIOS 1.A66 ou plus récent | identité contrôlée ; version du BIOS relevée dans la baseline mais jamais comparée à ce minimum : sa mise à jour revient au propriétaire |
| Mémoire | 48 Go DDR5-6000 CL30 (2 × 24 Go G.Skill) | essai de stabilité à 6000 MT/s (vitesse configurée) pendant la baseline ; 5600 MT/s facultatif en diagnostic |
| GPU | ASRock Intel Arc B580 Challenger 12 Go | pilote `xe` et Mesa de Fedora, réservé à l'hôte |
| Stockage | 2 × Crucial T705 1 To (PCIe 5.0) | système Btrfs sur le premier, `/data` EXT4 persistant sur le second |
| Sauvegarde | Kingston XS1000 USB 3.2 (~1,8 To) | cible Borg externe en ext4 |
| Réseau | Wi-Fi 7 Qualcomm FastConnect 7800, Realtek 5 GbE, Bluetooth Qualcomm | identités et pilotes contrôlés par les doctors |
| Audio, webcam | Realtek ALC4080, Logitech Brio 100 | identités contrôlées par les doctors |
| Écran | ASUS ROG Strix XG27AQDMES, 27" QD-OLED 1440p 240 Hz | 2560×1440 à 240 Hz, reprise après veille, soin OLED |
| Refroidissement | DeepCool LD240 (AIO 240 mm), 3 × Arctic P12 Pro | surveillance ; afficheur LD240 en option manuelle |
| Alimentation, boîtier | Corsair RM650e, ASUS Prime AP201 | — |

La colonne de droite décrit ce que le code contrôle, pas un résultat obtenu : ces contrôles tourneront sur le PC pendant la baseline puis la Gate 3, et leur état est suivi dans l'[état réel](../README.md#état-réel) du projet.

## Décisions du propriétaire

Ces choix sont volontaires. Une maintenance ne les « corrige » pas sans nouvelle décision écrite (ADR) :

- **aucun chiffrement** des disques (ADR 0002) ni des sauvegardes (ADR 0014), avec exclusion des emplacements connus de clés SSH/GnuPG, d'identifiants DevOps et d'états Terraform dans Borg (ADR 0021) ;
- **Secure Boot désactivé** (ADR 0002) ; le projet ne le désactive ni ne gère de clé MOK lui-même ;
- **noyau** : Linux amont officiel stable (ADR 0015), avec un noyau Fedora signé en secours (ADR 0020) ; un retard de publication du noyau ne bloque jamais les autres mises à jour ;
- **laboratoire DevOps** : Rocky Linux 10.3 en VM KVM, créée uniquement à la demande ;
- **pas de nouvelle fonctionnalité avant la Gate 3** : la priorité est la première installation réelle certifiée. On améliore par petites étapes vérifiées, et chaque ajout sert un pilier.

## Ce que contient le dépôt

| Élément | Rôle | Exemple |
|---|---|---|
| `config/`, `manifests/`, `profiles/` | le résultat voulu (le plan de la maison) | `config/kernel.conf`, `manifests/module-plan.conf` |
| `config/local.conf` | les choix propres au PC, non versionnés | `REAL_MACHINE_APPROVED=true` |
| `control.sh` | la façade de l'opérateur ; aucune logique métier | `./control.sh status` |
| `install.sh`, `lib/` | l'orchestration du dry-run et de l'APPLY, les verrous | `lib/apply_gate.sh` |
| `modules/` | les étapes spécialisées : precheck, plan, apply, postcheck | `modules/gnome/` |
| `scripts/` | les opérations ciblées : noyau, KVM, sauvegarde, mise à jour | `scripts/maintenance/update-system.sh` |
| `diagnostics/` | les doctors : lire le système, jamais transformer un échec en succès | `./control.sh doctor all` |
| `installer/` | vérification du média, Kickstart sur un disque explicite | `installer/verify-fedora-media.sh` |
| `tests/`, `.github/workflows/` | contrats, tests de comportement, laboratoires CI | `tests/test_docs_integrity.py` |
| `state/`, `logs/` (locaux) | preuves, états et journaux d'exécution ; cache des RPM d'extensions qualifiés (`state/artifacts/gnome-rpms/`, [ADR 0028](adr/0028-gnome-extension-rpm-cache.md)) et des archives d'extensions qualifiées (`state/artifacts/gnome-extensions/`, compte de bureau, [ADR 0029](adr/0029-gnome-extension-archive-cache.md)) | preuve liée au commit courant ; chaque RPM et chaque archive du cache est revérifié avant usage |

`install.sh` exécute les modules dans l'ordre de `manifests/module-plan.conf` ; il n'existe aucun raccourci « tout forcer ».

**Le numéro d'un fichier de module ne fixe pas l'ordre d'exécution.** Il sert seulement à trier les fichiers à l'intérieur d'un dossier de `modules/`. Deux dossiers peuvent donc utiliser le même numéro, par exemple `modules/gnome/25_display_repair.sh` et `modules/desktop/25_persistent_data.sh`. L'ordre réel et les dépendances entre modules viennent uniquement de `manifests/module-plan.conf`, où chaque ligne indique le module qui doit réussir avant.

## Le système obtenu

<picture>
  <source media="(min-width: 1600px)" srcset="assets/diagrams/architecture-poste.svg">
  <img src="assets/diagrams/architecture-poste-mobile.svg" alt="Schéma du poste : PC Fedora 45, quatre usages, SSD système distinct du SSD de données /data, sauvegarde Borg externe.">
</picture>

Le PC exécute Fedora 45 Workstation pour quatre usages : GNOME 51, le travail DevOps avec KVM, le jeu vidéo et le noyau Linux amont avec secours Fedora. Le premier T705 reçoit Fedora en Btrfs ; après sa réinstallation, les scripts rejouent le profil du dépôt. Le second T705 conserve `/data` en ext4. Sur ce second disque, Documents, Projets et IA sont couverts par Borg ; ISO et Jeux sont exclus par défaut, et les disques des VM s'exportent manuellement. Le [guide de sauvegarde](BACKUP_RESTORE.md) décrit les autres dossiers personnels et réglages protégés.

**Schémas :** [version mobile (lecture à 300 px)](assets/diagrams/architecture-poste-mobile.svg) · [version large](assets/diagrams/architecture-poste.svg). Sources éditables : [mobile `.drawio`](assets/diagrams/architecture-poste-mobile.drawio) · [large `.drawio`](assets/diagrams/architecture-poste.drawio).

**Deux SSD ne font pas deux sauvegardes.** Le T705 système se reconstruit depuis le dépôt. Le T705 `/data` survit à une réinstallation et n'est jamais formaté par le projet. Il ne protège pas contre sa propre panne, un effacement ou une compromission : c'est le rôle de Borg, sur un support externe non chiffré à ranger comme un document sensible. `ISO` et `Jeux` sont hors Borg par défaut ; les VM s'exportent à la main.

**La B580 reste à l'hôte** (bureau, Vulkan, Steam) : jamais de VFIO vers une VM. **GNOME n'est pas « une extension »** : les six extensions remplissent des fonctions précises ([GNOME](GNOME.md)).

## Contrat d'exécution

- `./diagnostic.sh` et les modes d'**observation** des doctors n'appliquent pas de correction au système. Ils peuvent cependant écrire des journaux ou rapports. Certains modes **explicitement actifs** réalisent des essais : par exemple, `diagnostics/nautilus-vm-live-doctor --certify` écrit, relit et supprime un fichier canari SFTP et peut actualiser un signet ; les opérations `snapshot` et `run-memory-test` de `diagnostics/baseline-doctor` constituent aussi des actions distinctes. Consulter la [qualification](QUALIFICATION.md) et l'aide du doctor concerné avant toute certification : ne pas assimiler « diagnostic » à « absence totale d'écriture ».
- `./install.sh --dry-run` exécute precheck, plan, apply et postcheck avec toutes les mutations neutralisées, et révoque la preuve précédente avant le catalogue. Une nouvelle preuve n'est écrite qu'après le rapport réussi et la vérification de l'identité de départ et de fin (commit, configuration effective, plan de modules, empreinte matérielle). `--collect-all` ne délivre aucune autorisation d'APPLY. Hors du PC physique, il peut s'arrêter sur une preuve matérielle indisponible : ce refus n'autorise jamais l'APPLY.
- `./install.sh --apply` exige : Fedora 45 installé et démarré sur le PC physique (jamais une VM, WSL, un conteneur, la CI ni la session Live) ; un profil `ready` ; `REAL_MACHINE_APPROVED=true` dans `config/local.conf` ; un terminal interactif ; un dépôt Git propre ; la preuve Gate 2 importée, datant de sept jours au plus et valide pour le contrat Live, les paramètres Live effectifs, le plan de modules et l'identité matérielle du PC ([ADR 0024](adr/0024-live-contract.md)) ; un dry-run réussi au même état, lié comme la sauvegarde pré-APPLY au commit exact ; une baseline valide pour l'empreinte courante ; une sauvegarde pré-APPLY récente, vérifiée et liée au même état ; Secure Boot désactivé, quand le canal noyau amont est actif ; la phrase exacte `APPLY FEDORA 45 WORKSTATION`. Après la confirmation, avant l'incident et le premier module, il revérifie l'identité, les preuves, Secure Boot, la cible noyau et le cache des extensions.
- Le Live USB observe le matériel sans installer de paquet ni toucher aux SSD ; sa preuve est exportée puis importée sur le système installé. L'APPLY contrôle le JSON importé et son empreinte avant confirmation.
- Après confirmation et avant le premier module, le moteur crée un registre d'incident persistant par utilisateur, conserve la référence du point Borg initial et consomme le dry-run. Une interruption bloque le nouvel APPLY et la nouvelle sauvegarde pré-APPLY jusqu'à revue explicite. Voir [le dépannage](TROUBLESHOOTING.md#apply-commencé-puis-interrompu).

**Interdits, sans exception** : formatage ou partitionnement automatique ; `force_probe` GPU ou dépôt Mesa expérimental ; désactivation de SELinux ou firewalld ; changement automatique de C-State, ASPM, APST ou mode de veille (`pcie_aspm=off`, `mem_sleep_default`…) ; VFIO de la B580 ; contournement de la barrière du système installé.

## Chaîne de confiance

```text
Fedora 45 neuve + preuve Gate 2 importée → baseline matérielle → dry-run → sauvegarde Borg + restauration canari
  → APPLY protégé → redémarrage sur Linux amont N → doctors (matériel, bureau, KVM, sauvegarde)
  → 5 cycles de veille → certification → matrice logicielle de référence
```

La baseline (avant l'APPLY) et la certification (après) sont séparées : un défaut que l'APPLY doit corriger ne doit pas empêcher d'installer son correctif. Remédiation : **mesurer → reproduire → corriger → recertifier**. Cette chaîne explique l'ordre des preuves ; l'ordre opérationnel exact fait foi dans le [guide d'installation](INSTALLATION_GUIDE.md#le-parcours), et ce que démontre chaque preuve dans la [qualification](QUALIFICATION.md).

Trois niveaux à ne jamais confondre (expliqués pas à pas dans les [notions clés](CONCEPTS.md)) :

| Statut | Ce qu'il veut dire |
|---|---|
| CI verte | le commit testé passe les contrôles automatisés ; rien n'est installé ni prouvé sur le PC |
| Live `PREINSTALL_ONLY` | observations sur le PC avant installation |
| Golden runtime-certified | Gate 3 réussie et encore valide pour le matériel, le code et la configuration ; une évolution peut la rendre `STALE`, et l'on requalifie au lieu de réécrire un marqueur |

## Invariants par domaine

- **Noyau** : Linux amont stable depuis `@kernel-vanilla/stable`, dernier ensemble stable complet disponible, plafonné par kernel.org (ADR 0027), plancher dans `config/kernel.conf`, RC et versions expérimentales refusées, aucune rétrogradation. N est le défaut, N-1 le retour arrière, un noyau Fedora signé le secours. Voir [Linux amont](UPSTREAM_LINUX.md).
- **Stockage** : root et `/data` sur deux NVMe physiques distincts. L'APPLY crée `Documents`, `Projets`, `ISO`, `Jeux`, `IA/Openclaw` et `libvirt` sans supprimer leur contenu (`0750`, `user_home_t` ; `virt_image_t` pour libvirt). XDG Documents pointe vers `/data/Documents`, sans lien symbolique bricolé dans le HOME. Aucun test n'écrit sur un disque brut.
- **GPU** : `8086:e20b` sur `xe` ; le projet valide noyau, firmware, Mesa, Vulkan, VA-API et calcul au lieu de forcer quoi que ce soit.
- **Affichage** : 2560×1440 à ~240 Hz, échelle 1.0, SDR, RGB complet. Un texte dégradé après veille est d'abord un problème DRM/KMS/Mutter, pas Fontconfig. Le service de surveillance de l'affichage capture la disposition avant la veille et ne la rétablit que si les mêmes écrans et modes existent (échelle, position, écran principal, HDR et plage RGB conservés ; aucune écriture si rien ne change). Les options `DISPLAY_REPAIR_ON_*` contrôlent ces services ; `~/.local/libexec/fedora-gnome-display-repair --reset-certified` réimpose le profil et refuse plusieurs écrans. L'écran certifié est identifié par un EDID structurellement validé, retrouvé sur la B580 quel que soit le numéro de carte ou le port ; certification, réparation et diagnostic utilisent le même module (`scripts/gnome/display-state.py`) et lisent l'état de Mutter par D-Bus. La réparation n'applique qu'un mode exact ou dans la tolérance de certification, puis relit l'état avant d'écrire son marqueur. La surveillance prend un verrou de délai logind pour capturer la disposition avant la veille, regroupe les rafales d'événements et plafonne son journal ([ADR 0030](adr/0030-certified-display-identity-and-verified-recovery.md)).
- **Nautilus** : démarrage à froid mesuré de `nautilus --new-window` jusqu'à l'apparition de `org.gnome.Nautilus` sur D-Bus ; cible 1200 ms, limite 2000 ms. Le préchauffage du login touche Portal/GIO mais ne lance jamais Nautilus.
- **Performance** : P-State/EPP observé, TuneD/tuned-ppd, zram aux valeurs Fedora, GameMode par jeu, sched_ext jamais imposé sans essai, T705 en `benchmark-only`, frametimes comparés. Le mode certifiable reste `balanced` ([performance](PERFORMANCE.md)).
- **KVM** : `qemu:///system`, pool sur `/data/libvirt/images`, réseau `devops-nat` IPv4 seulement, garde réseau fermé par défaut, image Rocky authentifiée avant création du disque ([virtualisation](VIRTUALIZATION.md), [réseau KVM](KVM_NETWORK.md)).
- **Sauvegarde** : dépôt Borg non chiffré refusant un dépôt chiffré, cible externe, sauvegarde pré-APPLY liée à l'état, `borg check --verify-data`, restauration canari, restauration toujours en staging. Les disques QCOW2, le XML libvirt et la NVRAM ne sont jamais sauvegardés automatiquement.

La 1.0 se justifiera par une installation complète sur le PC et une période d'usage réel stable, pas par l'ajout de fonctionnalités.
