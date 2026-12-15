# Fedora 45 / GNOME 51 — vérifier le PC depuis le Live USB

> Mise à jour : 2026-12-08 · Responsable : @mathiasseguincadiche
> Dernière vérification : 2026-12-08 — audit de finalisation : parcours relu contre `diagnostics/live-preflight.sh` (mode d'écran mesuré, outils `lspci`/`lsusb`) et `scripts/validation/export-proof.sh` — matériel : non vérifié

Ce contrôle se fait directement sur le PC prévu pour l'installation neuve. Il vérifie le démarrage et les fonctions utilisables depuis **Try Fedora**, avant de toucher aux SSD. La CI Linux teste le code séparément ; aucune VM n'est à préparer pour suivre ce parcours.

Un résultat Live réussi signifie **compatibilité de préinstallation observée** (`PREINSTALL_ONLY`). Il ne signifie pas « Fedora installé et certifié ». La configuration personnalisée, les services installés, les sauvegardes et Rocky Linux seront qualifiés après l'installation. Le profil Fedora 45 est promu (`ready`) par l'authentification du média final signé et des composants stables ; le contrôle Live ne modifie jamais ce profil.

**La décision appartient au propriétaire du PC.** Même si le script produit `GO`, **ne pas lancer l'installation avant d'avoir exporté les résultats, examiné les éventuelles réserves et obtenu son accord explicite**. Cette revue humaine est une étape du parcours, pas une nouvelle commande ni une modification de la Gate 2.

## Résumé d'exécution

Le contrôle s'étale du Live USB jusqu'au système installé : ce résumé dit où en est l'essai d'un coup d'œil. Reprendre à la première case non cochée :

- [ ] Média Fedora 45 final authentifié, session `Try Fedora` démarrée (section 1)
- [ ] Support d'export repéré, hors des SSD internes (section 1)
- [ ] Dépôt détaché au commit audité, SHA noté (section 2)
- [ ] Observations lancées, questions répondues (section 4)
- [ ] Décision calculée (`GO`, `NO-GO` ou `A_VERIFIER`) comprise ; JSON et SHA-256 exportés si `GO`, TSV et inventaire privé conservés dans tous les cas (sections 4 et 5)
- [ ] Compte rendu relu, réserves examinées et **autorisation humaine d'installer** obtenue (section 6)
- [ ] Après installation : import au même commit, `./control.sh validate status` vérifié (section 7)

Ce résumé ne remplace pas les critères : un point complémentaire `NOT_TESTED` reste visible dans le rapport, même avec un `GO`.

## 1. Préparer le média et le compte rendu

Utiliser le média officiel **Fedora 45 Workstation final**, avec son CHECKSUM signé vérifié, selon le [guide d'installation](INSTALLATION_GUIDE.md). Une Beta ou une RC ne constitue pas le média final du projet. Démarrer ce média puis choisir **Try Fedora**, sans lancer l'installation.

Prévoir aussi un **support externe accessible en écriture** pour conserver le compte rendu. Le HOME du Live est temporaire et disparaît au redémarrage ; la clé de démarrage peut être en lecture seule. Le support de transfert ne doit pas être l'un des SSD internes à installer ou à préserver. Une clé USB en exFAT ou FAT convient : la session Live peut y écrire directement. Sur un support **ext4 fraîchement formaté**, la racine appartient à root et l'utilisateur Live ne peut pas y créer de dossier ; préférer alors une autre clé.

Ouvrir les paramètres GNOME, connecter le réseau et préparer les périphériques à essayer. Dans **Paramètres → Écrans**, régler l'écran sur **2560 × 1440 à 240 Hz** avant de lancer les observations : la session Live peut démarrer à une fréquence plus basse, et le mode actif est mesuré tel quel (un autre mode donne `FAIL`, donc `NO-GO`, jusqu'à correction et nouvel essai). Utiliser un terminal de la session graphique, en utilisateur ordinaire.

## 2. Utiliser le commit audité

Git et Python 3 sont nécessaires pour le dépôt et son rapport. Vérifier leur présence avec `command -v git python3`. Si Git manque, l'installer dans la session Live avec `sudo dnf install git`, puis reprendre ci-dessous. De même, si `command -v lspci lsusb` n'affiche pas les deux outils, installer `sudo dnf install pciutils usbutils` : sans `lspci`, la liaison de la B580 au pilote `xe` reste `NOT_TESTED` et la décision `A_VERIFIER`. Cette installation reste dans l'environnement temporaire du Live ; le contrôleur ne l'effectue jamais lui-même.

```bash
git clone https://github.com/mathiasseguincadiche/FEDORA_GNOME_CUSTOM.git
cd FEDORA_GNOME_CUSTOM
git switch --detach SHA_DU_COMMIT_AUDITE
git rev-parse HEAD
./control.sh validate live plan
```

Remplacer `SHA_DU_COMMIT_AUDITE` par le commit réellement retenu après revue et CI sur `main` : la [procédure de sélection du SHA](INSTALLATION_GUIDE.md#choisir-et-conserver-le-commit-audité) explique où trouver les contrôles et comment éviter de confondre une PR verte avec le commit fusionné. Conserver ce SHA : le système installé utilisera **le même commit**, avec les mêmes paramètres Live et les mêmes identités matérielles ([section 7](#7-après-linstallation-de-fedora)). Ne pas modifier les fichiers versionnés pendant les essais, ni masquer une modification avec `git update-index --assume-unchanged` ou `--skip-worktree` (la preuve est alors refusée), et ne pas créer `config/local.conf` dans la copie Live : la création de la preuve est alors refusée, comme en présence des variables de test `HARDWARE_SYSFS_ROOT`, `DRM_SYSFS_ROOT` ou `FEDORA_OS_RELEASE_FILE`. Si le dépôt a été préparé avant le démarrage Live, vérifier de la même manière le SHA et la propreté de cette copie.

## 3. Les 16 points observés

Le catalogue affiché par `plan` fait foi. Il distingue les observations automatiques, les essais humains et les points non essayés.

| Point | Niveau | Ce qui est réellement vérifié |
| --- | --- | --- |
| Session | Requis | Fedora 45, GNOME Shell 51 réellement démarré, Wayland, exécution native |
| Intel Arc B580 | Requis | Carte `8086:e20b` réellement liée au pilote `xe` |
| Stockage | Requis | Deux Crucial T705 NVMe du modèle prévu par le profil et deux numéros de série distincts ; inventaire sans écriture |
| Mode de l'écran | Requis | Mode actif 2560 × 1440 à 240 Hz, lu automatiquement ou confirmé dans Paramètres → Écrans |
| Image affichée | Requis | Observation humaine : blancs lisibles, mouvements, absence d'artefacts ou d'écran noir |
| Internet | Requis | Accès HTTPS réellement réussi, automatiquement ou confirmé après un essai |
| Ethernet | Complémentaire | Requête HTTPS par l'interface Ethernet connectée |
| Wi-Fi | Complémentaire | Requête HTTPS par l'interface Wi-Fi connectée |
| Périphériques audio | Complémentaire | Inventaire PipeWire des sorties et entrées |
| Sortie audio | Complémentaire | Son gauche/droite entendu sur la sortie choisie |
| Microphone | Complémentaire | Réaction du niveau d'entrée à la voix et au silence |
| Contrôleur Bluetooth | Complémentaire | Inventaire des contrôleurs BlueZ |
| Usage Bluetooth | Complémentaire | Connexion et utilisation effective d'un périphérique |
| Périphériques USB | Complémentaire | Inventaire USB ; la présence d'un appareil ne prouve pas son fonctionnement |
| Usage USB | Complémentaire | Utilisation des périphériques prévus, sans ouvrir les SSD internes |
| Veille/reprise | Complémentaire | Un cycle lancé manuellement, retour observé et traces noyau correspondantes |

Les points complémentaires permettent de distinguer un périphérique non essayé d'un échec. Ils ne sont jamais déclarés réussis par déduction à partir d'un simple inventaire. Aucun débit Wi-Fi/5GbE, benchmark, stress test, certification colorimétrique ou performance GPU n'est affirmé par ces observations.

## 4. Lancer les observations

```bash
./control.sh validate live run
./control.sh validate live status
```

Répondre aux questions depuis le terminal : **o** pour un essai réussi, **n** pour un défaut constaté, **?** pour un point non essayé. Pour la veille, utiliser le menu GNOME au moment indiqué ; le script ne met pas le PC en veille automatiquement. Une réponse positive sans trace noyau de reprise reste non vérifiée.

Le rapport TSV est enregistré dans `state/validation/live-preflight.tsv`, y compris lorsque la décision n'est pas `GO`. Les statuts sont :

- `PASS` : l'observation décrite a réussi ;
- `FAIL` : un défaut a été constaté ;
- `NOT_TESTED` : la preuve manque ou l'essai n'a pas été effectué.

La décision est recalculée à partir des résultats :

| Décision | Conditions | Suite |
| --- | --- | --- |
| `GO` | Les six points requis sont `PASS`, aucun des 16 points n'est `FAIL` | Exporter le compte rendu, le faire examiner, puis attendre l'accord d'installation |
| `NO-GO` | Au moins un `FAIL`, même sur un point complémentaire | Comprendre et corriger le défaut, puis refaire les observations |
| `A_VERIFIER` | Aucun `FAIL`, mais un point requis reste `NOT_TESTED` | Effectuer le contrôle requis manquant et relancer |

Un `GO` peut conserver des points complémentaires `NOT_TESTED`. La commande publique annonce `GO` après création du JSON portable `state/validation/outbox/live-COMMIT.json`. Si les observations réussissent mais que la preuve ne peut pas être produite, le verdict reste `A_VERIFIER`. `validate live status` affiche la dernière décision dans `live_decision` et signale la disponibilité d'une preuve vérifiée dans `live_usb`.

## 5. Exporter avant le redémarrage

Adapter ce chemin au support externe réellement monté et accessible en écriture. **Vérifier dans Fichiers qu'il ne désigne aucun des deux T705** avant de créer un dossier ou d'y écrire :

```bash
SUPPORT="/run/media/$USER/SUPPORT_FGC/preinstallation"
# Lecture seule : la cible doit dépendre d'un support externe monté, pas de / ou /data.
findmnt -T "$(dirname "$SUPPORT")"
```

**Point d'arrêt :** examiner la sortie de `findmnt` et le support dans Fichiers. Si la cible dépend de `/`, de `/data` ou d'un SSD interne au lieu du support externe attendu, **ne pas lancer l'export ni les copies ci-dessous**.

Seulement si la décision est `GO` **et** le support vérifié :

```bash
./control.sh validate export live "$SUPPORT"
```

L'export crée un nouveau dossier `live-COMMIT-IDENTIFIANT` par export. Garder ensemble le JSON, son fichier `.sha256` et le `live-preflight.tsv` de la même tentative. Vérifier leur présence sur le support et conserver le SHA du commit. Si l'export signale une erreur, reprendre l'export et utiliser le nouveau dossier complet. Après un nouvel essai, relire sa décision avant de choisir un dossier à transmettre. Les dossiers déjà copiés conservent le résultat de leur tentative d'origine. Pour l'import, passer le JSON en argument et laisser le `.sha256` à côté, avec son nom d'origine.

**Pour les trois décisions (`GO`, `NO-GO`, `A_VERIFIER`)**, conserver aussi les observations et les identités permettant de distinguer les disques. Une fois le support externe vérifié dans Fichiers :

```bash
# Écrit uniquement sur le support externe que vous venez de vérifier.
mkdir -p -- "$SUPPORT"
(umask 077; cp -- state/validation/live-preflight.tsv "$SUPPORT/live-preflight-$(date -u +%Y%m%dT%H%M%SZ).tsv")
(umask 077; lsblk -e7 -o NAME,TYPE,MODEL,SERIAL,SIZE,FSTYPE,MOUNTPOINTS > "$SUPPORT/inventaire-disques-live.txt")
```

La copie datée du TSV conserve les défauts de **chaque tentative**, même quand **aucun JSON n'est produit**. L'inventaire privé contient les numéros de série **en clair** et les noms de périphérique constatés **dans cette session Live seulement**. Noter séparément quel numéro de série est réservé au système et lequel doit conserver `/data`, après vérification physique. Ne jamais déduire ce choix de l'ordre `nvme0n1`/`nvme1n1` ; si les rôles restent ambigus, **arrêter avant l'installateur**.

Le JSON de `GO` contient une **empreinte SHA-256 des identités matérielles**, mais **pas les numéros de série en clair**. Il permet de vérifier que le PC correspond à la preuve à l'import ; il ne remplace pas l'inventaire privé nécessaire au choix du disque.

Les identités physiques du PC sont utilisées pour reconnaître la machine après installation. Ce compte rendu contient donc des informations de matériel ; le conserver personnellement et le relire avant un partage public.

## 6. Décider avant toute installation

**Pourquoi cette pause ?** Le contrôle automatique vérifie des critères précis, mais il ne décide ni de l'effacement d'un disque ni de l'acceptation d'un risque. Les points complémentaires `NOT_TESTED` peuvent être acceptables ou nécessiter un nouvel essai selon les usages attendus du PC. C'est donc le bon moment pour examiner les preuves *avant* toute opération difficile à annuler.

1. **Conserver les résultats.** En cas de `GO`, vérifier la présence du JSON et de son `.sha256` sur le support externe. Dans **tous les cas**, conserver le TSV, l'inventaire privé des deux SSD et le SHA du commit ; un `NO-GO` ou `A_VERIFIER` ne fournit pas de JSON importable.
2. **Transmettre un compte rendu pour analyse.** Indiquer le commit testé, la décision calculée, les six critères obligatoires, les points complémentaires en `NOT_TESTED`, les `FAIL` éventuels et les symptômes observés. La commande `./control.sh validate live status` résume l'état courant ; le TSV contient le détail des observations.
3. **Examiner les réserves.** Un `FAIL` impose un `NO-GO` ; un point obligatoire non testé impose `A_VERIFIER`. Même avec un `GO`, les points complémentaires manquants restent des incertitudes à examiner. Une analyse assistée peut recommander une décision ; elle ne remplace pas l'essai physique ni la décision du propriétaire.
4. **Prendre une décision explicite.** **GO humain** : le propriétaire confirme qu'il accepte de poursuivre vers l'installation sur le T705 système. **NO-GO humain** : on s'arrête, on diagnostique et on recommence les essais nécessaires. Ne jamais déduire cet accord du seul résultat `GO` du script.

> [!CAUTION]
> **Sans accord explicite, l'étape suivante est interdite.** L'installation graphique de Fedora peut effacer le SSD choisi. La Gate 2 n'exécute pas l'installateur, ne formate aucun SSD et ne certifie aucun service du futur système installé.

Le JSON Live contient une empreinte matérielle ; l'inventaire séparé, lui, contient les numéros de série en clair. **Ne publier ni inventaire privé ni identifiants sensibles** dans une issue GitHub publique. Préparer un résumé expurgé pour un échange public et conserver le JSON original pour l'import au même commit.

## 7. Après l'installation de Fedora

Redémarrer sur le SSD, cloner le dépôt au **même SHA audité**, puis importer le fichier sauvegardé. Le [guide d'installation](INSTALLATION_GUIDE.md#premier-démarrage-sur-le-ssd) donne la séquence complète :

```bash
./control.sh validate import /chemin/du/dossier-exporte/live-SHA_DU_COMMIT_AUDITE.json
./control.sh validate status
```

L'import vérifie les octets du JSON contre le `.sha256` d'origine, puis les résultats, le contrat Live, les paramètres Live, le plan des modules et les identités physiques. Le noyau Live peut différer du noyau installé ; cela ne transforme pas le contrôle Live en preuve du noyau installé.

La preuve (schéma 3) n'est pas liée au SHA du commit, qu'elle note seulement pour information, mais à son **contrat Live** : l'empreinte de tous les fichiers versionnés du commit, chemin, mode et contenu, sauf la documentation, les tests, les workflows et les fichiers d'accueil listés dans [`lib/live_contract.exclude`](../lib/live_contract.exclude). Un commit ultérieur qui ne modifie que ces fichiers reste couvert par la preuve ; tout autre changement (scripts, bibliothèques, configuration versionnée, manifestes, liste d'exclusion elle-même) demande un nouveau contrôle Live. Les **paramètres Live** sont les réglages effectifs lus pendant ce contrôle, `config/local.conf` compris : `EXPECTED_NVME_MODEL`, `EXPECTED_NVME_COUNT` et `HOST_RELEASE`. Un `config/local.conf` du système installé qui les modifie rend la preuve invalide ; des réglages de sauvegarde n'ont pas d'effet sur elle. Le dry-run, la sauvegarde pré-APPLY et l'APPLY restent liés au commit exact. Une preuve de schéma 2, une preuve d'un autre matériel ou un contrat Live différent demande un nouveau compte rendu Live correspondant.

Poursuivre ensuite le [guide d'installation](INSTALLATION_GUIDE.md#le-parcours), qui fait foi pour l'ordre des étapes suivantes.

Le contrôle Live ne sélectionne pas le SSD à effacer et ne valide pas sa santé. Voir deux T705 ne suffit pas : identifier séparément le SSD système et le SSD `/data` par leurs numéros de série. Le script ne lance ni installation, ni formatage, ni montage des SSD, ni modification de firmware, ni installation de paquets.

Pour une première importation et l'APPLY initial, la preuve Live doit dater de sept jours au maximum. `LIVE_PROOF_MAX_AGE_DAYS` peut seulement réduire ce délai (entier de 1 à 7, à définir de façon identique lors de l'import et de l'APPLY) ; toute autre valeur est refusée. Les dates futures sont refusées. Ce délai ne périme pas à lui seul un certificat Golden déjà enregistré. L'identité Live inclut aussi la version et la date du BIOS ainsi que la classe de mémoire (arrondie à 4 Gio pour tolérer les réservations du noyau). Refaire les essais après une modification du BIOS ou de la mémoire, y compris les réglages de fréquence que cette classe ne détecte pas.
