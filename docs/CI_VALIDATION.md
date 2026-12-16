# CI et validation

> Mise à jour : 2026-12-08 · Responsable : @mathiasseguincadiche
> Dernière vérification : 2026-12-08 — déclencheurs release, dépendances CI et contrôle exact main relus ; laboratoires Fedora 45 natif et personnalisé ; bascule des miroirs Fedora lents — matériel : non vérifié

La CI de GitHub vérifie le logiciel : contrats statiques, paquets Fedora 45 réels, sessions GNOME 51 et VM Rocky dans des machines jetables. Elle ne touche jamais le PC et ne le certifie pas : seule la [Gate 3](QUALIFICATION.md) le fait.

**Pour commencer.** Une pull request (PR) propose un changement ; GitHub Actions lance les contrôles associés avant sa fusion. Un *job* est une tâche de ce contrôle, et une *étape* (*step*) est une commande ou une opération à l'intérieur du job. Un indicateur vert signifie seulement que le périmètre de ce contrôle a réussi : il ne prouve ni l'installation sur le vrai SSD, ni le fonctionnement de l'Arc B580.

## Lire un échec sans se tromper de cause

1. Ouvrir l'onglet **Actions**, choisir le run lié au **commit SHA exact** de la PR et repérer le premier job rouge.
2. Ouvrir sa première étape réellement échouée. Conserver le message d'erreur, l'environnement de test et les artefacts utiles : le dernier job rouge n'est pas toujours l'origine du défaut.
3. Identifier s'il s'agit d'une régression du code, d'une hypothèse de test incorrecte ou d'un fournisseur externe indisponible. Un nouveau lancement peut aider au diagnostic, mais ne remplace pas une correction.
4. Corriger la cause dans une branche, rejouer le test concerné et attendre les autres contrôles. Ne jamais désactiver un contrôle bloquant pour obtenir une couleur verte.
5. Après fusion, vérifier les workflows sur le **nouveau commit de `main`** : il diffère du SHA testé sur la PR.

Exemple : si `contracts` est rouge parce qu'un laboratoire GNOME a échoué, ouvrir les journaux du laboratoire, pas seulement ceux de `contracts`. Ce dernier résume l'état de ses dépendances ; il ne répare pas leurs erreurs. Le [runbook de dépannage CI](TROUBLESHOOTING.md#un-contrôle-github-actions-devient-rouge) donne les symptômes connus et les premiers contrôles.

## Ce que chaque preuve démontre

| Contrôle | Ce qui est démontré | Ce qui ne l'est pas |
|---|---|---|
| Contrats et gardes | cohérence du code, politiques, sources, refus attendus | santé du vrai PC |
| Conteneurs Fedora 45 | les paquets des manifests se résolvent et s'installent | comportement à l'écran, matériel |
| Laboratoire GNOME natif | GNOME 51 Wayland, redémarrage, Borg, restauration, reconstruction | les six extensions, le matériel |
| Laboratoire GNOME à six extensions | session avec les six extensions actives, redémarrage, restauration | installation depuis l'ISO Workstation, matériel |
| VM Rocky Linux | installation, bootstrap DevOps, redémarrage, restauration Borg | KVM de l'hôte réel |
| Gate 3 | essais sur le PC, liés au commit et à la configuration | validité automatique des versions suivantes |

## De la pull request à la release

<picture>
  <source media="(min-width: 1600px)" srcset="assets/diagrams/ci-fusion-release.svg">
  <img src="assets/diagrams/ci-fusion-release-mobile.svg" alt="Schéma de CI : sept jobs Tests, contracts et cinq autres contrôles, fusion conditionnelle, push main, publication contrôlée.">
</picture>

Le workflow `Tests` lance sept jobs de contrôle, et le job `contracts` exige leurs sept succès. La fusion dans `main` exige six contextes : `contracts`, `shellcheck`, `guards`, `packages`, `packages-and-integration` et `nautilus-ptyxis`. Le ruleset de `main` impose aussi une branche à jour avant fusion, et interdit la suppression et la réécriture de l'historique. Après la fusion, les workflows tournent à nouveau sur le commit de `main`.

**La release n'est pas déclenchée par chaque push** : `release.yml` ne s'exécute que si `.github/release-manifest.env` change sur `main`. Une maintenance du workflow ou du résolveur seul ne doit pas tenter de republier une ancienne RC sur un nouveau SHA. La publication d'une nouvelle RC reste une décision explicite dans le manifeste. Lorsqu'il se déclenche, il ne publie la préversion que si **huit workflows distincts** ont réussi sur **ce même commit** de `main` (liste exacte dans `scripts/ci/check-release-gate.py`) :

1. `tests.yml` — contrats et laboratoires.
2. `shell-quality.yml` — qualité des scripts shell.
3. `non-regression.yml` — gardes et invariants.
4. `fedora-package-preflight.yml` — résolution des paquets.
5. `fedora-host-pretest.yml` — intégration de l'hôte.
6. `desktop-integration-pretest.yml` — intégration Nautilus et Ptyxis.
7. `fedora-installer-audit.yml` — audit de l'installateur.
8. `security-scanning.yml` — contrôles de sécurité.

**Schémas :** [version mobile (lecture à 300 px)](assets/diagrams/ci-fusion-release-mobile.svg) · [version large](assets/diagrams/ci-fusion-release.svg). Sources éditables : [mobile `.drawio`](assets/diagrams/ci-fusion-release-mobile.drawio) · [large `.drawio`](assets/diagrams/ci-fusion-release.drawio).

**Dépendances GitHub Actions.** Les actions externes sont épinglées sur des SHA de commits vérifiés, et non sur des tags mobiles : checkout [v7.0.1](https://github.com/actions/checkout/releases/tag/v7.0.1), upload-artifact [v7.0.2](https://github.com/actions/upload-artifact/releases/tag/v7.0.2), CodeQL [v4.39.6](https://github.com/github/codeql-action/releases/tag/v4.39.6), Gitleaks [v3.0.0](https://github.com/gitleaks/gitleaks-action/releases/tag/v3.0.0). Toutes utilisent Node.js 24. Pour une mise à jour future, vérifier le tag, son commit, les notes de migration et le runtime sur le dépôt officiel ; modifier les workflows et la liste approuvée de `tests/test_ci_maturity_contract.sh` dans la même PR. Ne pas fusionner une mise à jour automatique qui contourne cette revue. Dependabot (`.github/dependabot.yml`) propose chaque lundi les mises à jour des GitHub Actions, dans quatre PR ouvertes au maximum. Les sous-actions CodeQL (`init`, `analyze`) sont regroupées dans une seule proposition pour conserver exactement la même version. Les propositions ne sont ni approuvées ni fusionnées automatiquement : le contrôle des SHA approuvés reste bloquant jusqu'à la revue humaine et la mise à jour cohérente du contrat CI.

**Une PR verte ne prouve pas que `main` est vert.** Les workflows de PR testent le commit proposé (`github.event.pull_request.head.sha`) ; GitHub valide ensuite le commit de fusion, qui est un autre SHA. Après une fusion, filtrer la page Actions sur `main` et vérifier les huit workflows requis pour ce SHA. Avec GitHub CLI authentifié et Python 3, utiliser aussi `bash scripts/development/check-main-ci.sh` : cette commande en lecture seule réutilise le contrôle de release sur le SHA exact de `main`, refuse les résultats de PR ou de commits précédents et vérifie que `main` n'a pas avancé pendant le contrôle. Code retour 0 : huit workflows réussis ; 3 : contrôle en attente ou branche avancée ; 1 : contrôle échoué ou erreur API. Ce contrôle n'est pas une qualification matérielle.

**`contracts` est rouge si une seule dépendance n'a pas réussi.** Il tourne même après un échec (`if: always()`) et refuse une dépendance échouée, annulée ou sautée : sur GitHub, un job sauté pourrait sinon satisfaire un contexte obligatoire. Un `contracts` rouge se corrige dans le job amont.

**Exception : une PR qui ne change que la documentation.** Le job `changes` classe les fichiers modifiés (`.github/scripts/docs-only-change.py`). Si tous sont en Markdown ou sous `docs/`, les trois VM sont sautées : les deux laboratoires GNOME et la VM Rocky, qui ne lisent aucun de ces fichiers. `contracts` n'accepte ce saut que pour ces trois jobs, seulement si `changes` a réussi et a conclu à une PR de documentation ; tous les autres jobs, dont les tests de documentation de `logic-contracts`, doivent réussir. Le push sur `main` exécute toujours les trois VM, et `release.yml` exige ce run. Cette optimisation réduit les travaux de VM sur les PR documentaires, **sans garantir une durée de CI** : consulter le run courant pour le temps effectivement observé.

**Un nouveau push dans une PR annule sa tentative précédente** (`concurrency`, `cancel-in-progress`). Les workflows de validation déclenchés par un push sur `main` conservent leurs exécutions précédentes, même si un nouveau commit arrive : ces résultats sont nécessaires pour distinguer la validation de chaque SHA après fusion. Cette règle couvre aussi le laboratoire Rocky réutilisé par `Tests`. Les workflows purement planifiés ou lancés manuellement ont leurs propres règles de concurrence.

## Fiches des contextes obligatoires

Chaque fiche donne le fichier, ce que le job vérifie, ce qu'il ne prouve pas, et où regarder s'il échoue.

### `contracts` et les sept jobs de `Tests`

Fichier : `.github/workflows/tests.yml`. Déclenché par chaque PR et chaque push sur `main`. Le job `changes`, quelques secondes, ne fait que classer les fichiers modifiés.

| Job | Vérifie | Ne prouve pas | Si rouge |
|---|---|---|---|
| `logic-contracts` | plus de cent tests de contrat et de comportement (`tests/`), dont la sonde Docker sur le runner | ce qui demande Fedora, une VM ou le PC | ouvrir la première étape en échec : elle nomme le test ; le rejouer en local, par exemple `bash tests/test_structure.sh` |
| `installer-audit` | le catalogue des modules dans un conteneur Fedora 45, sans certifier ce conteneur ; refuse les blocages inattendus | un APPLY réel | lire le blocage listé par `scripts/ci/check-installer-audit.py`, puis l'artefact `installer-audit-<run_id>` |
| `borg-fedora` | sauvegarde et restauration Borg réelles, certification de sauvegarde, avertissements quotidiens, aller-retour `IA/Openclaw` | le disque externe du PC | l'étape en échec nomme le test ; le rejouer sur une machine où `borg` est installé |
| `upstream-kernel / rpm` | transaction DNF5 des RPM exacts du dernier noyau Vanilla Stable complet disponible dans le COPR, jamais au-dessus de kernel.org, avec verrou DNF5 ; l'écart avec kernel.org (`lag`) est publié | le démarrage réel | lire `resolution.log` et `target.env` dans l'artefact `upstream-linux-rpm-<run_id>` : ils nomment la cible, la stable kernel.org et les paquets manquants |
| `fedora-gnome-vm / lab` | laboratoire GNOME natif ([fiche](FEDORA_GNOME_CI_LAB.md)) | les six extensions, le matériel | `report.json` de l'artefact indique l'exercice en échec ; les journaux du démarrage concerné disent pourquoi ([rapports](FEDORA_GNOME_CI_LAB.md#rapports)) |
| `fedora45-gnome-vm / lab` | laboratoire à six extensions ([fiche](FEDORA_GNOME_CI_LAB.md)) | l'installation depuis l'ISO, le matériel | idem, plus l'état `ACTIVE` de chaque extension dans le rapport |
| `rocky-devops-vm` | vraie VM Rocky 10.3 : image authentifiée, bootstrap exact, redémarrage, restauration Borg à froid | le KVM et le réseau de l'hôte réel | artefact `fedora-gnome-custom-rocky-vm-pretest-<run_id>` : journal du bootstrap et inventaire ; distinguer panne d'un dépôt externe et défaut du bootstrap |
| `contracts` | que chaque job ci-dessus a réussi (seule exception : les VM sautées sur une PR de documentation) | rien par lui-même | corriger le job amont qu'il nomme ; `contracts` n'a jamais de défaut propre |

Pour `upstream-kernel / rpm`, la CI applique la même sélection que le poste ([ADR 0027](adr/0027-newest-available-vanilla-stable.md)) : le dernier ensemble stable complet du COPR, plafonné par kernel.org. Un COPR en retard d'une version n'est plus un état à part : la cible disponible est installée et l'écart est rapporté. La CI échoue si kernel.org est injoignable, si aucun ensemble complet n'est vérifiable ou si un téléchargement échoue après les tentatives. Le job `rpm-supply-chain` rejoue la sélection, l'installation exacte, N/N-1, le secours Fedora et la purge avec DNF5 réel sous Fedora 45, sur des dépôts de test (`tests/test_kernel_selection_f45_behavior.sh`).

Le même job rejoue le cache des RPM d'extensions GNOME ([ADR 0028](adr/0028-gnome-extension-rpm-cache.md)) avec DNF5 réel et des paquets de test (`tests/test_gnome_rpm_cache_f45_behavior.sh`) : téléchargement de la NEVRA exacte, secours HTTPS, contrôle hors ligne, fichier corrompu, mauvaise clé, mauvaise identité, substitution après validation, cache partiel, dépendance absente, mise à jour de dépendance refusée, installation exacte et compatibilité GNOME 51. Ces paquets de test prouvent les refus, pas l'authenticité des paquets officiels. Le préflight Fedora 45 télécharge chaque semaine les vrais fichiers du verrou depuis les miroirs Fedora et les vérifie (`--fetch`, puis `--cache-check`).

L'identification de l'écran certifié et la récupération d'affichage ([ADR 0030](adr/0030-certified-display-identity-and-verified-recovery.md)) ont deux tests. `tests/test_display_recovery_behavior.sh` (`logic-contracts`) couvre : EDID réalistes valides, vides, tronqués ou à somme de contrôle fausse ; arborescences sysfs avec B580 et iGPU, carte renumérotée, deux candidats, deux B580 ; classes de mode ; plage RGB d'un autre écran ; restauration, topologie changée, mode disparu ; indisponibilité de Mutter ; réparation, diagnostic et surveillance. `tests/test_display_recovery_f45_behavior.sh` (préflight Fedora 45) rejoue l'état, les modes, la restauration, la réparation et la surveillance contre un vrai Mutter 51 sans écran (moniteurs virtuels) ; il ne prouve rien de l'écran physique. Le laboratoire GNOME 51 valide en plus l'EDID fourni par le vrai noyau (écran QEMU) et l'état de Mutter sur le pilote DRM virtio-gpu.

`logic-contracts` démarre sans attendre les laboratoires : une régression de code apparaît en quelques minutes.

### `shellcheck`

Fichier : `.github/workflows/shell-quality.yml`. Vérifie `bash -n` puis ShellCheck sur tous les scripts suivis. Les exemptions globales sont limitées, pour ne pas masquer les variables inutilisées ou les fautes de nom. En cas d'échec, l'artefact du job contient la sortie complète.

### `guards`

Fichier : `.github/workflows/non-regression.yml`. Vérifie les invariants d'architecture :

- la barrière de la machine réelle reste fermée dans Git ;
- isolation de l'exécution : une VM ou un conteneur n'est jamais pris pour le PC ; séparation du Live USB et du système installé ;
- Wayland comme contrat, sans `force_probe`, passthrough GPU ni partage VirtioFS de l'hôte ;
- garde réseau KVM, refus de purger le pare-feu, aucun formatage dans les modules ;
- invité Rocky : pas de SSH par mot de passe ni de sudo sans mot de passe, AWS CLI vérifié par sa signature, Kubernetes limité à `v1.37` ;
- Kickstart épinglé, sauvegarde fermée par défaut, absence de secret évident dans le dépôt.

**Si rouge :** l'étape en échec nomme l'invariant ; chercher dans le diff l'élément qu'elle interdit. Une garde ne s'assouplit pas pour faire passer un changement : le changement s'adapte, ou une décision écrite (ADR) modifie la règle.

### `packages`

Fichier : `.github/workflows/fedora-package-preflight.yml`. Dans un conteneur Fedora 45 :

- résout tous les manifests ;
- vérifie les dépôts éditeurs (VS Code, Brave), les identifiants Flathub et les remplacements multimédia ;
- rejoue le cache des archives d'extensions (`tests/test_gnome_extension_cache_f45_behavior.sh`, `gnome-extensions` réel, utilisateur non root) avec des archives de test : chemins absolus, `..`, doublons, liens, entrées chiffrées, CRC, tailles, mauvais UUID, version, GNOME ou schéma, SHA-256 différent du verrou, cache non privé, lien ou corrompu, installation en root, fichier modifié ou ajouté malgré le marqueur, substitution du cache pendant l'installation, échec avec restauration, aucun téléchargement hors du remplissage ; ces archives prouvent les refus, pas l'authenticité des archives officielles ;
- remplit le cache des quatre archives officielles du verrou (`--fetch`, `--cache-check`), puis installe chacune par l'installateur de production, pour un utilisateur non root et sans extension préinstallée : l'étape échoue si l'installation n'est pas réelle, si un second passage n'est pas sans effet ou si l'arborescence installée n'est pas exactement l'archive (`--verify-installed`) ;
- remplit le cache des RPM d'extensions qualifiés (`--fetch`, `--cache-check`), puis les installe par le chemin de production sur une base à jour où seul `gnome-shell` est préinstallé : l'étape échoue si une extension était déjà installée, si les deux paquets ne sont pas réellement installés depuis le cache, ou si un second passage n'est pas sans effet.

Il tourne aussi chaque dimanche, pour détecter une rupture externe sans attendre un commit.

**Si rouge :** distinguer un paquet réellement absent des dépôts Fedora 45 (corriger le manifeste) d'une indisponibilité passagère d'un dépôt ou de Flathub (relancer le job une fois le service rétabli).

### `packages-and-integration`

Fichier : `.github/workflows/fedora-host-pretest.yml`. Installe réellement le contrat de l'hôte dans un conteneur Fedora 45, puis valide, avec un utilisateur normal :

- le centre de contrôle, Bash et le dock ;
- les réglages GNOME 51, dont Vitals, après installation des quatre archives par l'installateur de production depuis le cache vérifié ;
- RPM Fusion, les dépôts éditeurs signés et Flathub ;
- l'artefact LD240 épinglé, sans matériel ;
- les liaisons de capture du portail.

Hebdomadaire lui aussi. Il ne remplace ni le Live USB ni une vraie session GNOME.

**Si rouge :** l'étape en échec désigne le domaine (centre de contrôle, Bash, dock, GNOME, dépôts) ; le test correspondant de `tests/` se rejoue en local.

### `nautilus-ptyxis`

Fichier : `.github/workflows/desktop-integration-pretest.yml`. Installe GNOME, Nautilus et le catalogue GTK4, puis vérifie les paquets, l'extension File Roller pour Nautilus, les schémas GSettings, l'énumération GVfs par D-Bus, LocalSearch, et les commandes et fichiers `.desktop` de Nautilus et Ptyxis. Il ne mesure pas le démarrage à froid graphique, réservé à la Gate 3.

**Si rouge :** un paquet ou un schéma GSettings absent vient en général d'un changement de Fedora ; vérifier le manifeste `manifests/packages-nautilus.txt` ou le catalogue GTK4.

## Workflows non obligatoires

Ces workflows ne sont pas des contextes obligatoires. Un échec reste à corriger, mais ne bloque pas la fusion par lui-même.

| Workflow | Déclenchement | Vérifie |
|---|---|---|
| `fedora-gaming-pretest.yml` | push, PR, hebdomadaire | Steam depuis le dépôt `rpmfusion-nonfree-steam` sans lancer l'interface, Vulkan et Mesa x86_64 et i686, GameMode, MangoHud, GOverlay, Gamescope, aucun dépôt GPU tiers |
| `fedora-appimage-pretest.yml` | push, PR, hebdomadaire | FUSE 2 et 3, extraction des AppImage de type 1 et 2 sans les exécuter, Gear Lever sur Flathub |
| `resource-monitor-fedora-pretest.yml` | push, PR | réglages Vitals revus pour GNOME 51 |
| `live-preflight.yml` | PR et push sur les fichiers du Live | sonde Live en lecture seule, audit couleur sans écriture, refus hors Live |
| `fedora-installer-audit.yml` | push sur `main`, manuel | même audit que le job `installer-audit`, qui le couvre sur les PR ; exigé par `release.yml` |
| `fedora45-package-preflight.yml` | PR, hebdomadaire | toutes les résolutions Fedora 45, espace utilisateur Intel Arc (Vulkan, VA-API), transaction du noyau amont |
| `release-readiness.yml` | PR sur les profils, hebdomadaire | état réel des dépôts Fedora et des verrous candidats ; l'activation de RPM Fusion, des deux COPR et le rafraîchissement des métadonnées y tolèrent l'échec (`\|\| true`), car ce workflow fait un état des lieux, sans rien valider |
| `external-links.yml` | hebdomadaire, manuel | les liens externes de tous les fichiers Markdown (`scripts/ci/check-external-links.py`) : une page disparue (404, 410) ou un nom introuvable échoue ; un refus anti-robot (401, 403, 429) ou une erreur serveur n'est qu'un avertissement |
| `fedora45-gnome-preview.yml` | PR, hebdomadaire, manuel | laboratoire GNOME natif, hors qualification des six extensions et du matériel |
| `weekly-log-retention.yml` | push, PR | purge prudente des journaux (`scripts/maintenance/weekly-log-cleanup.py`) |
| `security-scanning.yml` | push, PR, hebdomadaire | CodeQL pour Python, Gitleaks sur chaque commit de la PR |
| `release.yml` | push sur `main` modifiant le manifeste de release | publication de la préversion, seulement si les huit workflows requis sont verts sur ce commit |

## Fournisseurs externes

Une partie des échecs vient d'un service tiers. La CI échoue alors franchement plutôt que de transformer une panne réseau en réussite :

- **Images** : toutes les images Fedora viennent de `registry.fedoraproject.org`. `tests/test_ci_maturity_contract.sh` interdit le retour d'ECR Public, qui avait renvoyé `toomanyrequests`. La seule image tirée d'un registre public est busybox, pour la sonde Docker, avec plusieurs miroirs ; l'image sans shell est construite localement (`FROM scratch`).
- **Flathub** : `scripts/ci/ensure-flathub.sh` ajoute le dépôt officiel avec des tentatives bornées, et échoue s'il reste injoignable. Aucun `--no-gpg-verify`. Chaque application est ensuite vérifiée par `flatpak remote-info`.
- **RPM Fusion** : `scripts/ci/enable-rpmfusion.sh` essaie `mirrors.rpmfusion.org` puis `download1.rpmfusion.org`. Chaque tentative passe par `scripts/packages/install-rpmfusion-release.sh`, partagé avec le module de production, qui vérifie la signature des paquets officiels par les clés épinglées avant de les installer ([provenance](SUPPLY_CHAIN.md#dépôts-rpm-fusion)). Un échec en cours d'installation ou un écart d'inventaire (codes 13 et 14) arrête l'amorçage sans nouvelle tentative. `tests/test_rpmfusion_ci_bootstrap_contract.sh` interdit le retour à une URL unique.
- **Dépôts éditeurs** : le préflight Fedora 45 installe les dépôts VS Code, Brave et Tailscale par `scripts/packages/install-vendor-repo.sh`, puis `scripts/ci/check-vendor-signers.sh` compare la clé publiée et le signataire du paquet le plus récent aux empreintes approuvées. Le même préflight installe ensuite réellement `tailscale`, `code` et `brave-browser` par `scripts/packages/install-vendor-package.sh` : chaque artefact choisi par DNF est vérifié contre les clés approuvées de son dépôt avant d'être installé. Une rotation échoue jusqu'à la [requalification de la clé](SUPPLY_CHAIN.md#requalifier-une-clé-éditeur).
- **Miroirs Fedora** : le 8 décembre 2026, un miroir lent a gardé un seul paquet pendant 15 minutes et le job du noyau a dépassé sa limite. Chaque job Fedora commence maintenant par l'étape « Fail over slow Fedora mirrors » : sous 100 Kio/s pendant 30 s, DNF abandonne le miroir et passe au suivant (`minrate` dans `/etc/dnf/libdnf5.conf.d/`). L'étape échoue si DNF n'a pas chargé le réglage ; le laboratoire QEMU applique le même réglage dans la VM. `tests/test_ci_maturity_contract.sh` vérifie que tous les jobs ont la même étape, en premier.
- **OpenH264** : le dépôt Cisco est désactivé pendant certaines transactions de la CI, quand aucun paquet du contrat n'en dépend. Le poste de production garde ses fonctions multimédia.

Pour diagnostiquer un échec, suivre le [runbook CI](TROUBLESHOOTING.md#un-contrôle-github-actions-devient-rouge) : lire l'étape qui échoue, distinguer un défaut d'une panne externe. Ne jamais masquer l'échec avec `|| true` ni désactiver `journal_health`.

## La documentation est testée

`tests/test_docs_integrity.py` bloque :

- un lien local cassé, une ancre Markdown absente (y compris les titres accentués ou répétés), un guide inaccessible depuis le README ;
- un guide courant sans titre principal unique, un saut dans les niveaux de titres, ou un bloc de code sans langage ou sans fermeture ;
- une commande `./control.sh` que le code ne connaît pas ;
- un chemin du dépôt cité qui n'existe pas ;
- un guide sans bloc de métadonnées ;
- un bloc Mermaid, un schéma sans sa paire `.drawio` / `.svg`, ou une paire qui diffère de ce que produit `tools/diagrams/build.py` (`tests/test_diagram_sources.py`) ;
- un inventaire logiciel différent des manifests.

`tests/test_docs_integrity_behavior.py` exerce les règles sur des copies jetables du dépôt : notamment un lien valide, des ancres absentes, des titres répétés et un faux titre dans un bloc de code. Les conventions sont dans le [guide du contributeur](../CONTRIBUTING.md#écrire-la-documentation). La validation des ancres concerne les liens Markdown locaux, pas les URL externes ni un rendu visuel sur le PC.

## Ce qui reste à prouver sur le PC

La CI ne peut pas vérifier :

- l'Arc B580 sur `xe` : rendu Vulkan, Level Zero, OpenCL, VRR, lancement d'un jeu Steam ;
- l'écran à 240 Hz, la veille et la reprise ;
- les deux T705, le firmware, l'état réel de Secure Boot ;
- le rendu de DING et l'action Show Desktop dans une vraie session ;
- le démarrage à froid de Nautilus, les périphériques MTP, AFC et GPhoto ;
- l'isolement du LAN par le garde KVM, le passage Ethernet ↔ Wi-Fi, l'accès à une VM depuis un autre hôte.

Ces preuves appartiennent à la [qualification](QUALIFICATION.md).
