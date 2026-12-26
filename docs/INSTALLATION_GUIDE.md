# Guide d'installation neuve — Fedora 45 Workstation / GNOME 51

> Mise à jour : 2026-12-26 · Responsable : @mathiasseguincadiche
> Dernière vérification : 2026-12-26 — choix du disque relu contre l'installateur de l'ISO Fedora 45 1.4 (code lu, écran non observé) ; 2026-12-16 : Secure Boot vérifié par la Gate APPLY avant et après la confirmation, relu contre `lib/apply_gate.sh` et `install.sh` ; lot 5 : parcours relu étape par étape contre `install.sh`, `lib/apply_gate.sh`, `lib/validation_gates.sh`, `lib/baseline.sh`, `diagnostics/baseline-doctor`, `diagnostics/final-certification` et `installer/lib/generate-kickstart.sh` (préconditions, privilèges, délais, refus) — matériel : non vérifié

Installer une workstation ne se résume pas à lancer un script. Avant chaque modification, ce projet demande de **vérifier le point de départ**, **prévoir un retour arrière** et **conserver une preuve du résultat**.

Ce guide accompagne l'opérateur sur le **PC physique cible** : image Fedora authentifiée, essai Live USB, décision humaine, installation sur le bon SSD, configuration protégée, puis qualification finale. Il est la référence pour **l'ordre réel des opérations**. Le guide de [qualification](QUALIFICATION.md) détaille, lui, **les critères des preuves**.

**Résultat recherché :** Fedora 45 fonctionne avec la configuration appliquée, les données restent séparées du système et la Gate 3 a réellement qualifié le poste installé. Le statut « Golden runtime-certified » ne peut pas être déduit d'une simple CI verte.

> [!NOTE]
> **Ce qui a été essayé :** la CI teste certains mécanismes dans des VM jetables (média, dry-run, Borg, session GNOME). **Ce qui reste à éprouver :** le parcours complet sur la machine physique. Voir l'[état réel](../README.md#état-réel) et la [fiche de qualification physique](PHYSICAL_QUALIFICATION_CHECKLIST.md).

Pour comprendre pourquoi les contrôles peuvent interdire l'APPLY, lire d'abord les [notions clés](CONCEPTS.md). Les procédures ci-dessous sont destinées à être suivies dans l'ordre ; elles ne constituent pas un catalogue de commandes indépendantes.

## Résumé d'exécution

Cette liste sert de **journal de progression** si l'installation est interrompue. Relire d'abord la [règle d'arrêt](#règle-darrêt), puis reprendre à la première case non cochée en consultant la section complète :

- [ ] Média Fedora 45 authentifié (section 1)
- [ ] Contrôle Live `GO`, compte rendu exporté puis examiné (section 2)
- [ ] **GO humain explicite** avant toute installation sur SSD (section 2)
- [ ] Fedora installée sur le T705 système, graphiquement ou par Kickstart, preuve importée au même commit (section 2)
- [ ] Outils et `config/local.conf` prêts, second T705 monté sur `/data` et enrôlé (sections 3 et 4)
- [ ] Baseline certifiée (section 5)
- [ ] Artefacts GNOME en cache, dry-run final, sauvegarde pré-APPLY vérifiée (sections 6 et 7)
- [ ] APPLY terminé, redémarrage sur Linux amont N (sections 8 et 9)
- [ ] Premier login GNOME contrôlé (section 10)
- [ ] Gate 3 `PASS`, état certifié vérifié (sections 11 et 12)

Ce résumé ne remplace ni les prérequis ni les validations : il rend l'état d'une exécution visible sans relire le guide. **Si un APPLY a déjà commencé puis échoué, ne pas simplement reprendre à la case non cochée** : suivre d'abord le [diagnostic d'un APPLY partiel](TROUBLESHOOTING.md#installation-et-apply).

## Avant de commencer

### Préconditions

Avant toute modification du PC, réunir :

- le matériel cible, décrit dans l'[architecture](ARCHITECTURE.md#le-matériel-cible) ;
- l'ISO Fedora 45 Workstation finale et son CHECKSUM signé ;
- le dépôt sur un commit audité, dont la CI est verte ;
- le numéro de série de chacun des deux T705 : l'un recevra le système, l'autre `/data` ;
- si un SSD contient des données à conserver, une copie sur un support externe avec au moins un fichier important relu depuis cette copie ;
- un support Borg externe en ext4, non chiffré, pour la sauvegarde pré-APPLY ;
- un second support externe, accessible en écriture, pour la preuve Live ;
- Secure Boot désactivé dans l'UEFI.

Le profil Fedora 45 est `ready` : son média et ses composants sont promus ([fiche Fedora 45](FEDORA45_PRIMARY.md)). Cette promotion ne remplace aucun des contrôles ci-dessous.

### Choisir et conserver le commit audité

**Pourquoi :** une PR verte ne valide pas automatiquement le commit finalement présent sur `main`. Les preuves Live, le dry-run et l'APPLY doivent correspondre à **un même commit immuable**, même si de nouveaux changements sont fusionnés pendant la préparation du PC.

1. Sur GitHub, ouvrir les [exécutions Actions de `main`](https://github.com/mathiasseguincadiche/FEDORA_GNOME_CUSTOM/actions?query=branch%3Amain). Choisir une exécution **terminée avec succès** du workflow `Tests`, puis contrôler les autres vérifications requises pour **ce même commit** selon le [guide CI](CI_VALIDATION.md). Ne pas se fier uniquement aux résultats de la PR avant fusion.
2. Relever le **SHA complet** affiché pour ce commit, ainsi que le lien de l'exécution consultée. Noter ces deux informations avec les preuves de la future installation. Si un contrôle est rouge, en attente ou absent, **arrêter le parcours** et attendre son diagnostic ou son exécution.
3. Après chaque clonage du dépôt (en Live et sur Fedora installé), remplacer `SHA_DU_COMMIT_AUDITE` par ce SHA, puis vérifier le résultat :

   ```bash
   git switch --detach SHA_DU_COMMIT_AUDITE  # fixe la version choisie, sans suivre les prochains commits de main
   git rev-parse HEAD                        # doit afficher exactement le SHA noté
   git status --short                       # ne doit afficher aucune modification versionnée
   ```

**Réussite :** le SHA local est identique au commit dont les contrôles de `main` ont été vérifiés. Si `main` avance ensuite, **ne pas changer de SHA au milieu du parcours** : une nouvelle version imposerait de revoir les validations et les preuves liées au commit.

### Le parcours

| Phase | Sections | Résultat attendu |
| --- | --- | --- |
| Préinstaller | 1 et 2 | Média authentifié, observations Live `GO`, preuve exportée **et accord humain** |
| Installer Fedora | 2 | Fedora sur le T705 système, preuve Live importée au même commit |
| Préparer la configuration | 3 à 5 | Outils, `config/local.conf`, `/data` et baseline certifiée |
| Appliquer | 6 à 9 | Artefacts GNOME en cache, dry-run final, sauvegarde vérifiée, APPLY, redémarrage sur Linux amont N |
| Qualifier | 10 à 12 | Premier login, Gate 3 PASS, état certifié vérifié |

L'exploitation courante (mises à jour, sauvegardes quotidiennes, récupération) est décrite [après ce guide](#après-la-certification).

### Chaque étape en un coup d'œil

Le tableau ci-dessous suit l'ordre imposé par le code : chaque ligne suppose les précédentes réussies. **Obligatoire** : sans elle, une gate ultérieure refuse. **Conditionnelle** : seulement dans la situation indiquée. **Facultative** : utile, jamais exigée par une gate.

| Étape | Statut | Où, avec quels privilèges | Preuve produite ou contrôle attendu | Arrêt si |
| --- | --- | --- | --- | --- |
| CI du commit retenu | Obligatoire | Navigateur, GitHub Actions de `main` | SHA complet noté, tous les contrôles verts | un contrôle rouge, en attente ou absent |
| 1. Vérification du média | Obligatoire | Toute machine Linux, utilisateur ordinaire | `Fedora 45 media PASS` | toute autre sortie |
| 2. Contrôle Live | Obligatoire | PC cible, session **Try Fedora**, utilisateur Live (`sudo` seulement pour installer `git`, `pciutils`, `usbutils`) | décision `GO`, JSON et `.sha256` exportés sur un support externe | `NO-GO`, `A_VERIFIER`, export impossible |
| 2. Accord humain | Obligatoire | Propriétaire du PC | décision écrite, avant tout effacement | accord absent |
| 2. Installation graphique | Obligatoire, **ou** Kickstart | PC cible, installateur Fedora | Fedora démarre sur le T705 système | doute sur le disque choisi |
| 2. Kickstart | Alternative avancée | Génération dans le Live, installation depuis le média netinstall | idem, plus clone au SHA incorporé | voir l'[option Kickstart](#option-avancée--kickstart) |
| 2. Import de la preuve Live | Obligatoire | Fedora installée, compte de bureau | `validate status` : `live_usb=PASS` | import refusé |
| 3. Outils et `config/local.conf` | Obligatoire | Fedora installée, compte de bureau (`sudo dnf`) | `rpm -q smartmontools` répond | échec d'installation des paquets |
| 4. `/data` | Obligatoire | Fedora installée, `sudo` pour `fstab`, `mount` et, sur un disque neuf seulement, le formatage | `storage-identity` et `enroll-data` réussissent | séries ambiguës, disque inattendu |
| 5. Baseline | Obligatoire | PC physique, compte de bureau (`sudo` pour charger `nct6683` et pour les essais) | `baseline-doctor certify` réussit | tout essai en échec |
| 6. Artefacts GNOME | Obligatoire | Compte de bureau, **pas** `sudo`, réseau | `./control.sh artifacts check` réussit | artefact introuvable ou retiré en amont |
| 6. Dry-run | Obligatoire | Compte de bureau | `PREFLIGHT PASS` | un module en échec |
| 7. Sauvegarde pré-APPLY | Obligatoire | Compte de bureau, support externe branché | marqueur `state/preapply-backup.ok` confirmé | contrôle Borg ou restauration canari en échec |
| 8. APPLY | Obligatoire | PC physique, terminal interactif, compte de bureau (`sudo` demandé par les modules) | `REAL APPLY COMPLETED` | un refus de la gate, un module en échec |
| 9. Redémarrage et contrôles de l'hôte | Obligatoire | PC physique | doctors en lecture seule sans `KO` | N ne démarre pas |
| 10. Premier login GNOME | Obligatoire | Session GNOME Wayland réelle | `nautilus-coldstart-doctor` et `gnome-doctor` réussissent | échec d'un des deux |
| 11. Gate 3 | Obligatoire | PC physique, session GNOME, périphériques réels | `validate gate3 certify` réussit | tout contrôle en échec |
| 11. Rocky DevOps et KVM | Obligatoire tant que `ENABLE_KVM=true` (valeur par défaut) | Compte de bureau membre de `libvirt` | `kvm-domain-doctor` et `runtime_certification.sh` réussissent | réseau ou stockage KVM non conforme |
| 11. AV1, Sunshine, afficheur LD240 | Facultatives | Voir leurs guides | aucune gate ne les exige | — |
| 12. Golden Release | Automatique | Produite par `validate gate3 certify` | bundle sous `state/releases/` | capture refusée |

**Trois délais comptent :**

- **sept jours** au plus entre la création de la preuve Live et l'APPLY initial (`LIVE_PROOF_MAX_AGE_DAYS` peut seulement réduire ce délai). La baseline dure environ une heure et demie de charges RAM/CPU, plus les essais NVMe : planifier Live, installation, baseline et APPLY dans la même semaine, ou refaire le contrôle Live ;
- **24 heures** par défaut entre la sauvegarde pré-APPLY et l'APPLY (`BACKUP_MAX_AGE_HOURS`) ;
- **5 minutes** entre la reprise d'un cycle de veille et son enregistrement Gate 3 (le journal de reprise peut avoir 10 minutes au plus).

**Privilèges.** Toutes les commandes du dépôt se lancent depuis le **compte de bureau**, jamais avec `sudo ./…` ni depuis un shell root : elles demandent elles-mêmes `sudo` pour les seules opérations qui l'exigent. Les installateurs d'extensions GNOME refusent d'ailleurs root.

### Règle d'arrêt

Le parcours échoue fermé : **ne pas continuer** quand une précondition, un doctor ou un contrôle échoue. Corriger la cause, puis relancer le contrôle concerné. En particulier, l'APPLY est hors de question si :

- le média n'est pas authentifié ou le profil n'est pas `ready` ;
- `/data` ne désigne pas, sans ambiguïté, le second T705 ;
- la preuve Gate 2 importée est absente, altérée ou périmée ;
- la baseline n'est pas certifiée, ou le dry-run est périmé ;
- un incident APPLY antérieur reste ouvert ;
- la sauvegarde pré-APPLY n'est plus vérifiable ;
- Secure Boot est actif ou indéterminé ;
- le dépôt Git contient des modifications.

La section [En cas d'échec](#en-cas-déchec) liste les refus les plus probables et leur correction.

### Points de non-retour

> [!CAUTION]
> Trois étapes, quatre avec le parcours Kickstart, changent l'état du PC d'une façon qu'un simple retour en arrière ne défait pas. Avant chacune, confirmer ce qui est indiqué :

| Étape | Ce qui devient irréversible | À confirmer avant |
| --- | --- | --- |
| Section 2, confirmation de l'installateur Fedora | le T705 choisi est effacé | nom `nvmeXn1` affiché relié au numéro de série par `lsblk` dans la même session ; preuve Live exportée hors des deux T705 |
| Section 2, parcours Kickstart : **démarrage du média netinstall avec `inst.ks=`** | le T705 incorporé est effacé **sans nouvelle question** ; la phrase tapée à la génération n'efface rien, elle autorise seulement l'écriture du fichier | fichier Kickstart relu ; numéro de série incorporé ; preuve Live exportée |
| Section 4, formatage d'un second T705 **neuf** | tout contenu de ce disque est perdu | numéro de série ; le disque ne contient aucune donnée à garder |
| Section 8, `./install.sh --apply` | le système converge vers le dépôt ; revenir en arrière demande une restauration manuelle | sauvegarde pré-APPLY vérifiée et support branché |

---

## 1. Vérifier le média Fedora 45

**But :** prouver que l'ISO à écrire sur la clé USB est bien le média final promu, signé par Fedora.

**Où :** une machine Linux disposant du dépôt, de `gpg` (pour convertir la clé), de `gpgv` (pour vérifier la signature), de `python3` et de `sha256sum`, avant d'écrire la clé. Les deux commandes GnuPG ont des rôles distincts : posséder `gpgv` seul ne suffit pas à exécuter l'exemple ci-dessous.

Le verrou `installer/fedora45-media.lock` fixe le média attendu : `Fedora-Workstation-Live-45-1.4.x86_64.iso`, SHA-256 `68338c6bfe4f0d64151f2e47efe9f44a8855ad05b460e56b844fb3fa2c9a3beb`. Le vérificateur demande un trousseau contenant la clé Fedora 45. Sur une Fedora, il se prépare à partir du paquet `fedora-gpg-keys` ; ailleurs, la clé publique est sur la [page sécurité de Fedora](https://fedoraproject.org/security/).

Depuis la racine du dépôt, préparer un trousseau **temporaire hors du clone**. Le chemin de la clé ci-dessous est celui du paquet Fedora ; sur une autre distribution, importer uniquement la clé obtenue depuis la source officielle et en vérifier l'empreinte.

```bash
# Préparation locale : ce répertoire temporaire ne sera jamais suivi par Git.
MEDIA_KEY_DIR="$(mktemp -d)"
gpg --dearmor -o "$MEDIA_KEY_DIR/fedora45.gpg" \
  /usr/share/pki/rpm-gpg/RPM-GPG-KEY-fedora-45-primary

installer/verify-fedora-media.sh --release 45 \
  --iso /chemin/Fedora-Workstation-Live-45-1.4.x86_64.iso \
  --checksum /chemin/Fedora-Workstation-45-1.4-x86_64-CHECKSUM \
  --keyring "$MEDIA_KEY_DIR/fedora45.gpg"
```

Après avoir **constaté et noté le résultat**, nettoyer uniquement les éléments créés pour ce contrôle (et uniquement si `MEDIA_KEY_DIR` contient toujours le chemin retourné par `mktemp`) :

```bash
rm -- "$MEDIA_KEY_DIR/fedora45.gpg"
rmdir -- "$MEDIA_KEY_DIR"  # refuse de supprimer un répertoire non vide
```

Le fichier de clé publique ne constitue pas une preuve à conserver ; préserver plutôt le journal du vérificateur et le SHA du commit.

Le vérificateur contrôle le nom des deux fichiers, le SHA-256 de l'ISO, la signature du CHECKSUM, l'empreinte de la clé qui l'a signé (`4F50A611…F577861E`, épinglée dans le verrou) et la ligne qui lie l'ISO à son hash. Il ne modifie rien.

**Réussite :** la sortie se termine par `Fedora 45 media PASS: Fedora-Workstation-Live-45-1.4.x86_64.iso`. Toute autre sortie arrête le parcours : ne pas écrire cette ISO sur la clé.

## 2. Contrôler le PC en Live, puis installer Fedora

### Observer le PC depuis « Try Fedora »

Démarrer la clé, choisir **Try Fedora** et ne pas lancer l'installateur. Le [contrôle Live](FEDORA45_LIVE_PREFLIGHT.md) fait foi pour cette étape : préparation du dépôt au commit audité, 16 points observés, réponses attendues et décision. En résumé :

```bash
git rev-parse HEAD                  # doit afficher le commit audité
./control.sh validate live plan     # affiche les 16 points, sans rien exécuter
./control.sh validate live run      # observations et questions
./control.sh validate export live /chemin/du/support-externe/preinstallation
```

**Réussite :** décision `GO` (les six points requis en `PASS`, aucun point en `FAIL`), puis le JSON et son fichier SHA-256 présents sur le support externe. Le HOME du Live disparaît au redémarrage : exporter avant de quitter. Ne pas utiliser l'un des deux T705 comme support de transfert.

> [!IMPORTANT]
> **Arrêt obligatoire avant l'installation.** Un `GO` calculé par le script n'est pas une autorisation de formater le SSD. Relire le compte rendu, les éventuels points `NOT_TESTED` et les symptômes observés, puis obtenir une décision explicite du propriétaire du PC. Le [guide Live USB, section « Décider avant toute installation »](FEDORA45_LIVE_PREFLIGHT.md#6-décider-avant-toute-installation) détaille ce passage de relais. Si l'accord manque, **ne pas continuer**.

### Choisir le mode d'installation

Les deux modes installent la même base : Fedora 45 Workstation sur le T705 système, Btrfs sans LUKS, second T705 intact. Ils ne se mélangent pas : choisir l'un **avant** d'ouvrir l'installateur, puis suivre ses seules étapes jusqu'au [premier démarrage](#premier-démarrage-sur-le-ssd), où les deux parcours se rejoignent.

| | Installation graphique (**parcours principal**) | Kickstart (**option avancée**) |
| --- | --- | --- |
| Média | l'ISO Workstation vérifiée à la section 1, déjà démarrée pour le Live | l'ISO **Everything netinstall** de Fedora 45, en plus ; Anaconda refuse un Kickstart depuis une image Live |
| Choix du disque | à l'écran, par l'opérateur | incorporé au fichier par son identité `/dev/disk/by-id/nvme-…`, revérifié par son numéro de série avant le partitionnement |
| Effacement | à la confirmation de l'installateur | **dès le démarrage** avec `inst.ks=`, sans autre question |
| Compte utilisateur, langue, clavier, fuseau | saisis à l'écran | fixés à la génération : utilisateur `mathias` par défaut, `fr_FR.UTF-8`, clavier `fr`, fuseau `America/Martinique` |
| Dépôt et `config/local.conf` | à cloner au premier démarrage, fichier à créer | dépôt déjà cloné au SHA incorporé, `config/local.conf` déjà créé avec `HOST_RELEASE="45"` seulement |
| Outils de la baseline | installés à la section 3 | déjà présents (`manifests/packages-baseline.txt` dans la liste des paquets) |
| Ce qui reste à faire ensuite | sections 2 (import) à 12 | **exactement les mêmes** : import de la preuve, `/data`, baseline, dry-run, sauvegarde, APPLY, Gate 3 |

Dans les deux cas, l'installation de Fedora **ne lance jamais `install.sh`**, ne monte pas `/data`, ne touche pas à Secure Boot et ne produit aucune preuve. Le Kickstart **n'est pas une certification** : il ne remplace ni le contrôle Live, ni la baseline, ni la sauvegarde, ni la Gate 3. En cas de doute, choisir l'installation graphique.

### Installer Fedora sur le T705 système

*Parcours principal. Pour le Kickstart, aller directement à l'[option avancée](#option-avancée--kickstart).*

Si l'un des SSD contient des données à conserver, vérifier leur copie sur un support externe avant d'ouvrir l'installateur. La sauvegarde Borg pré-APPLY intervient après cette installation.

Lancer l'installateur depuis la session Live.

Avant d'ouvrir l'installateur, retrouver dans l'[inventaire privé enregistré depuis le Live](FEDORA45_LIVE_PREFLIGHT.md#5-exporter-avant-le-redémarrage) les **deux numéros de série** et le rôle prévu pour chacun. Dans **la même session Live**, vérifier la correspondance avec les périphériques effectivement présents :

```bash
# Lecture seule : les deux T705 ont le même modèle, pas le même numéro de série.
lsblk -e7 -o NAME,TYPE,MODEL,SERIAL,SIZE,FSTYPE,MOUNTPOINTS
ls -l /dev/disk/by-id/
```

**L'installateur graphique n'affiche pas le numéro de série.** D'après le code de l'ISO Fedora 45, il montre le modèle, identique pour les deux T705, suivi du nom de session : `CT1000T705SSD3 (nvmeXn1)`. Le lien entre ce nom et le numéro de série vient donc uniquement de la commande ci-dessus :

1. Dans la sortie de `lsblk`, trouver la ligne `TYPE=disk` dont `SERIAL` est le numéro de série approuvé pour le système. Noter son `NAME`, par exemple `nvmeXn1`, et celui du T705 `/data`.
2. Laisser ce terminal ouvert. **Ne pas redémarrer** et ne brancher ou débrancher aucun disque : un nom `nvmeXn1` n'est valable que dans cette session et peut désigner l'autre T705 après un redémarrage. Après toute interruption, relancer `lsblk` et refaire la correspondance.

Si le nom affiché ne permet pas de désigner **sans ambiguïté** le T705 système, **quitter l'installateur sans confirmer l'effacement** et demander une vérification complémentaire. Ne jamais choisir par ordre d'affichage, par modèle ou d'après un nom noté lors d'une autre session.

Dans l'installateur :

1. Cocher uniquement le disque dont le nom entre parenthèses est celui relevé pour le **numéro de série approuvé**. Vérifier que le second T705 `/data` n'est pas coché.
2. Choisir une installation Btrfs, sans LUKS, conformément à l'[ADR 0002](adr/0002-no-secureboot-no-local-luks.md).
3. Ne pas toucher au second T705, réservé à `/data` : le dépôt ne le partitionne ni ne le formate jamais.
4. Avant de confirmer, relancer la commande `lsblk` et comparer le nom du disque montré dans le récapitulatif avec le numéro de série du T705 système. En cas de doute, s'arrêter.

L'installation graphique ne lance pas `install.sh` : la configuration du projet commence au premier démarrage. Pour une installation automatisée, voir l'[option Kickstart](#option-avancée--kickstart).

### Premier démarrage sur le SSD

Retirer la clé, démarrer sur le T705 système et ouvrir la session GNOME.

**Après une installation graphique**, installer Git s'il manque (`sudo dnf install git`), puis reprendre **le même commit** que celui du Live :

```bash
git clone https://github.com/mathiasseguincadiche/FEDORA_GNOME_CUSTOM.git
cd FEDORA_GNOME_CUSTOM
git switch --detach SHA_DU_COMMIT_AUDITE
```

**Après un Kickstart**, le dépôt est déjà cloné dans `~/FEDORA_GNOME_CUSTOM`, détaché sur le SHA incorporé. Ne pas le recloner : vérifier seulement qu'il s'agit du commit audité, et que `config/local.conf` (créé par le Kickstart, ignoré par Git) est présent :

```bash
cd ~/FEDORA_GNOME_CUSTOM
git rev-parse HEAD        # doit afficher exactement le SHA noté
git status --short        # ne doit rien afficher
cat config/local.conf     # HOST_RELEASE="45", rien d'autre
```

Dans les deux cas, importer ensuite la preuve Live :

```bash
./control.sh validate import /chemin/du/dossier-exporte/live-SHA_DU_COMMIT_AUDITE.json
./control.sh validate status
```

Le JSON doit rester à côté du fichier `.sha256` produit lors de l'export. L'import vérifie l'empreinte d'origine, le contrat Live, les paramètres Live (`config/local.conf` compris), le plan de modules et les identités physiques du PC. Il accepte un noyau installé différent du noyau Live et publie le JSON avec son empreinte SHA-256 locale. L'APPLY revalide obligatoirement les deux et les identités courantes avant de demander la confirmation. Une importation incomplète est refusée ; relancer `validate import`. Cette empreinte contrôle l'intégrité des octets, pas une signature indépendante de la preuve.

**Réussite :** `validate status` montre la preuve Live importée pour ce PC et ce commit. Une preuve dont le contrat Live diffère (code ou configuration versionnés modifiés depuis le Live), aux paramètres Live différents ou d'un autre PC est refusée : refaire alors le contrôle Live au bon commit. Un commit qui ne change que la documentation ou les tests conserve la preuve ; voir le [contrôle Live](FEDORA45_LIVE_PREFLIGHT.md#7-après-linstallation-de-fedora).

## 3. Préparer les outils et la configuration locale

**But :** installer les outils de mesure et écrire les choix propres au PC, sans encore autoriser l'APPLY.

```bash
./control.sh install prepare-tools
```

Cette commande installe les paquets de `manifests/packages-baseline.txt`, dont `smartmontools`, sans rien mesurer ni certifier.

**Réussite :** la commande s'achève sans erreur. Vérifier en lecture seule que l'un des outils attendus est installé : `rpm -q smartmontools` doit afficher sa version. Si la préparation échoue, ne pas poursuivre vers la baseline.

Après un Kickstart, ces paquets sont déjà installés : la commande se termine sans rien changer, ce qui reste un contrôle utile.

Créer ensuite `config/local.conf`, fichier local non versionné, à partir de l'exemple. **Après un Kickstart, le fichier existe déjà** : la première ligne ci-dessous ne le remplace pas, et il faut alors **ajouter** les réglages manquants au lieu de copier l'exemple.

```bash
test -e config/local.conf || cp config/local.conf.example config/local.conf
"${EDITOR:-nano}" config/local.conf
```

Dans ce fichier :

- garder `HOST_RELEASE="45"` ;
- garder ou ajouter `REAL_MACHINE_APPROVED="false"` jusqu'à la section 6 ;
- renseigner ou ajouter `BACKUP_REPOSITORY`, le chemin du dépôt Borg sur le support externe (l'exemple propose `/run/media/$USER/XS1000/Backup-Fedora/borg`).

Ne pas y définir `EXPECTED_NVME_MODEL`, `EXPECTED_NVME_COUNT` ni une autre valeur de `HOST_RELEASE` : ce sont les **paramètres Live**, et une valeur différente de celle du Live rendrait la preuve importée invalide. La configuration effective comprend les fichiers versionnés **et** `config/local.conf` : toute retouche ultérieure périme le dry-run.

## 4. Préparer le second T705 pour `/data`

**But :** monter le second T705 sur `/data` et l'enregistrer comme disque de données, sans jamais le formater par le projet.

Ce disque conserve les documents, projets, ISO, jeux et disques de VM lors d'une réinstallation du système. **S'il contient déjà des données, ne pas le reformater.** S'il est neuf, la création d'un système de fichiers est une opération manuelle et destructive, distincte de l'APPLY. Les étapes vérifiables pour **les deux situations** sont décrites dans la [procédure dédiée au stockage `/data`](DATA_DISK_PREPARATION.md). La suivre **jusqu'à l'enrôlement de la section 3 compris**, puis revenir ici pour les contrôles de lecture :

```bash
findmnt /data                                            # lecture seule
./diagnostics/baseline-doctor storage-identity           # lecture seule : modèles, séries, montages
lsblk -f                                                 # lecture seule
```

**Ne pas réexécuter `enroll-data` ici** : cette opération d'écriture n'a qu'un seul point d'entrée documentaire, la [section 3 de la procédure `/data`](DATA_DISK_PREPARATION.md#3-enrôler-le-disque-et-reprendre-linstallation). Elle enregistre modèles, séries, WWN et UUID. Un changement de disque ou de montage invalide ensuite la baseline et bloque les écritures sur `/data` jusqu'à nouvelle qualification explicite.

L'APPLY créera ou normalisera cette arborescence, **sans supprimer de contenu** :

```text
/data/
├── Documents/      # documents ; le dossier XDG Documents pointe ici
├── Projets/        # projets de travail
├── ISO/            # images ISO, hors sauvegarde automatique
├── Jeux/           # bibliothèque de jeux, hors sauvegarde automatique
├── IA/Openclaw/    # projets IA, sauvegardés par Borg
└── libvirt/        # disques et fichiers des VM, hors Borg
```

**Réussite :** `findmnt` et `lsblk` montrent `/` et `/data` sur deux T705 physiques distincts, et `enroll-data` réussit.

## 5. Certifier la baseline matérielle

**But :** démontrer que le matériel réel correspond au profil avant toute modification. Les critères de chaque essai figurent dans la [qualification](QUALIFICATION.md#3-baseline-matérielle-avant-apply).

**Avant le premier essai :**

- `/data` doit être monté et enrôlé (section 4) : son identité entre dans l'empreinte de chaque preuve, et un montage modifié ensuite les périme toutes ;
- **seul l'écran OLED doit être branché sur l'Arc B580**, du `snapshot` jusqu'à `certify`. Chaque preuve est refusée, sans rien écrire, si l'écran de la B580 est absent, si son EDID est invalide ou si deux écrans candidats sont présents. Un second écran sur l'iGPU de la carte mère n'est pas concerné ([ADR 0030](adr/0030-certified-display-identity-and-verified-recovery.md)) ;
- prévoir environ une heure et demie de charges RAM/CPU, plus les essais NVMe, sans oublier le [délai de sept jours](#chaque-étape-en-un-coup-dœil) de la preuve Live.

Les commandes se lancent depuis le compte de bureau. Elles demandent `sudo` pour charger le pilote Fedora `nct6683` (capteurs de la carte mère), lire la vitesse mémoire avec `dmidecode` et installer `stress-ng`, `dmidecode` ou `fio` s'ils manquent.

Enrôler d'abord les identités, puis tester la mémoire à sa fréquence d'utilisation, 6000 MT/s. Si elle est déjà configurée ainsi, ne rien changer dans l'UEFI :

```bash
./diagnostics/baseline-doctor enroll-wifi
./diagnostics/baseline-doctor enroll-bluetooth
./diagnostics/baseline-doctor list-cooling
# Identifier physiquement la pompe, le ventilateur CPU et le ventilateur boîtier.
./diagnostics/baseline-doctor enroll-cooling fanN fanM fanP
./diagnostics/baseline-doctor snapshot
```

Vérifier ensuite la vitesse configurée, sans modifier l'UEFI :

```bash
sudo dmidecode --type 17 | grep 'Configured Memory Speed'
```

La carte a quatre emplacements pour deux barrettes : les deux emplacements vides affichent `Unknown`, c'est normal, et le projet les ignore. Si l'une des deux barrettes présentes affiche une vitesse différente de 6000 MT/s ou inconnue, arrêter et diagnostiquer. Sinon, terminer :

```bash
./diagnostics/baseline-doctor run-memory-test 6000
./diagnostics/baseline-doctor run-cpu-soak
./diagnostics/baseline-doctor run-nvme-test root
./diagnostics/baseline-doctor run-nvme-test data
./diagnostics/baseline-doctor certify
```

Les essais mémoire et CPU durent environ une heure et demie, d'après les durées par défaut de `diagnostics/baseline-doctor` : 3 600 secondes à 6000 MT/s et 1 800 secondes de charge CPU. S'y ajoutent les essais NVMe. La passe à 5600 MT/s est facultative, réservée au diagnostic. Aucun changement de profil ni redémarrage intermédiaire n'est imposé si la mémoire fonctionne déjà à 6000 MT/s. Le test mémoire, la certification de la baseline et la Gate APPLY vérifient la vitesse configurée ; un résultat absent, ambigu ou différent de 6000 MT/s bloque la qualification de la configuration cible. Les essais NVMe écrivent un fichier temporaire, jamais sur le disque brut.

**Réussite :** `certify` réussit. Le profil d'écran certifié est alors enregistré dans `~/.local/state/fedora-gnome-custom/display-profile.env`, avec une copie système dans `state/hardware/`. Un échec matériel arrête le parcours. Une EDID absente ou invalide, ou un second écran candidat sur la B580, est refusé explicitement, sans preuve écrite ([dépannage](TROUBLESHOOTING.md#gpu-écran-et-veille)). Si l'écran certifié est remplacé plus tard, suivre le paragraphe « Remplacement de l'écran certifié » du [dépannage de l'écran](TROUBLESHOOTING.md#gpu-écran-et-veille) : il retire toutes les preuves matérielles et impose de refaire cette section.

## 6. Préparer les artefacts, puis lancer le dry-run final

**But :** exécuter le plan **sans appliquer de modifications à la configuration cible**, et produire une preuve liée à l'état exact qui sera appliqué. Le dry-run **écrit des journaux et une preuve locale** ; ce n'est pas une commande sans aucune écriture. Le dry-run ne contrôle pas lui-même le marqueur de baseline : c'est la Gate APPLY qui refuse une baseline absente ou périmée. Certifier la baseline d'abord, comme ici, évite de découvrir ce refus au dernier moment.

### 6.1 Remplir le cache des extensions GNOME

L'APPLY n'installe les six extensions qualifiées que depuis un cache local vérifié ; il ne télécharge jamais rien pour elles. Remplir ce cache **une fois**, avec le compte de bureau (pas `sudo`) et le réseau, puis le vérifier hors ligne :

```bash
./control.sh artifacts fetch   # télécharge et vérifie ; seule étape qui utilise le réseau
./control.sh artifacts check   # relit le cache, sans réseau ; ne modifie rien
```

| Artefact | Source | Ce qui est vérifié | Rangement |
| --- | --- | --- | --- |
| Dash to Dock et AppIndicator, RPM Fedora en version exacte | dépôts `fedora` et `updates`, ou Koji si Fedora a déjà publié une version plus récente | signature Fedora 45, nom, version, release et SHA-256 du verrou `profiles/fedora45/gnome-rpms.json` | `state/artifacts/gnome-rpms/` |
| Gtk4 DING, Show Desktop Button, Vitals, Tiling Assistant, archives ZIP | adresse exacte du verrou `profiles/fedora45/gnome-extensions.lock` (GNOME Extensions ou release GitHub) | SHA-256, structure ZIP, UUID, version, compatibilité GNOME 51 | `state/artifacts/gnome-extensions/` |

**Réussite :** les deux commandes se terminent sans erreur. Si `fetch` échoue parce qu'une version n'est plus publiée ou qu'une archive a été retirée ou modifiée en amont, rien n'est modifié et le verrou concerné doit être **requalifié dans le dépôt** : ne jamais le contourner ([chaîne d'approvisionnement](SUPPLY_CHAIN.md#cache-des-rpm-dextensions-gnome)). Blur My Shell n'a aucune version qualifiée : `ENABLE_BLUR_MY_SHELL=true` est refusé.

### 6.2 Fixer la configuration définitive

Dans `config/local.conf` :

```text
HOST_RELEASE="45"
REAL_MACHINE_APPROVED="true"
```

Ce drapeau confirme que ce PC est la machine réelle ; il ne contourne aucun verrou. Ne pas utiliser un lien symbolique pour `config/local.conf`.

Les exigences de dépôt Git propre, de dry-run au même état, de baseline certifiée et de sauvegarde pré-APPLY restent **obligatoires**. Le validateur refuse de les désactiver dans `config/local.conf` (`REQUIRE_CLEAN_GIT`, `REQUIRE_SAME_COMMIT_DRYRUN`, `REQUIRE_HARDWARE_BASELINE_CERTIFIED`, `REQUIRE_PREAPPLY_BACKUP`). Si l'une manque, corriger la cause puis refaire les contrôles ; ne pas essayer de la contourner.

### 6.3 Lancer le dry-run

```bash
./install.sh --dry-run
```

Le dry-run exécute precheck, plan, apply et postcheck avec toutes les mutations neutralisées. Sa preuve est liée au commit, à la configuration effective, au plan de modules et à l'empreinte matérielle. Il vérifie notamment, en lecture seule :

- **le noyau** : il sélectionne le dernier noyau Vanilla Stable complet disponible dans le COPR, jamais au-dessus de la stable de kernel.org. Si le COPR a une version de retard, cette version disponible est retenue et le message l'indique. Le dry-run n'échoue sur `system.kernel` que si kernel.org ou le COPR sont injoignables ou si aucun ensemble complet n'est vérifiable ; rien n'est modifié : relancer plus tard ([Linux amont](UPSTREAM_LINUX.md#version-et-provenance)) ;
- **les extensions GNOME** : le cache de la [section 6.1](#61-remplir-le-cache-des-extensions-gnome), sans réseau. Un fichier absent ou altéré fait échouer `gnome.extensions` : relancer `./control.sh artifacts fetch`, puis le dry-run.

Chaque nouveau dry-run révoque d'abord la preuve précédente du commit courant. Une exécution interrompue, un rapport impossible à publier, un changement d'identité ou un diagnostic `--collect-all` ne peut pas réautoriser l'APPLY. La preuve n'est publiée qu'après le rapport réussi et la comparaison de l'identité de départ et de fin. Un APPLY commencé consomme cette preuve : toute nouvelle tentative exige un nouveau dry-run, sans effacer le point de retour Borg d'origine.

Ne pas modifier le dépôt ni la configuration pendant la confirmation ou l'APPLY : les contrôles d'identité sont répétés aux frontières des phases. Les inventaires RPM NEVRA avant et après APPLY et leurs SHA-256 sont conservés dans `reports/`, associés au rapport par le même identifiant d'exécution. Le manifeste Golden capture séparément l'inventaire lors de la qualification.

**Réussite :** le dry-run se termine par `PREFLIGHT PASS`, sans module en échec. Toute modification ultérieure du commit, de `config/local.conf` ou du matériel impose de le relancer, puis de refaire la sauvegarde.

## 7. Créer la sauvegarde pré-APPLY

**But :** disposer d'une sauvegarde Borg dont l'intégrité est contrôlée et dont **une restauration de vérification** a réussi avant l'APPLY. Cela ne certifie pas à lui seul le retour complet d'un PC physique à son état précédent.

```bash
./prepare-preapply-backup.sh
```

Le script exige un dépôt Git propre et le dry-run du même état. Si Borg ou l'un de ses outils manque, il l'installe d'abord avec `sudo dnf` **(modification de paquets, avant la capture de la sauvegarde)**. Cette installation de dépendances est **distincte de l'APPLY** ; elle est prévue dans le comportement du script et ne constitue pas une simple lecture. Si le dépôt Borg n'existe pas encore sur le support, le script demande la phrase de confirmation définie dans `config/backup.conf` avant de le créer, sans chiffrement ([ADR 0014](adr/0014-borg-unencrypted-backups.md)). Il enchaîne ensuite :

```text
cible externe prouvée (ext4, 20 Gio libres au minimum)
  → archive Borg fgc-preapply-…
  → borg check --verify-data
  → restauration d'un fichier canari
  → contrôle de restauration de config/local.conf, s'il est présent dans l'inventaire
  → marqueur lié au même état que le dry-run
```

**Réussite :** le script se termine en confirmant le marqueur. Le canari et le contrôle de `local.conf` prouvent des **extractions ciblées**, pas une restauration complète de Fedora. Au moment de l'APPLY, le projet rouvre réellement le dépôt Borg et vérifie que l'archive exacte existe toujours : le marqueur seul ne suffit pas. Garder le support externe branché.

**Durée de validité :** le marqueur `state/preapply-backup.ok` reste recevable pendant **24 heures par défaut** après sa création (`BACKUP_MAX_AGE_HOURS` dans `config/backup.conf`). Passé ce délai, l'APPLY refuse de démarrer, même si l'archive Borg existe toujours : avant un premier APPLY, refaire la sauvegarde vérifiée sous l'état courant, après le dry-run requis. **Si un APPLY a déjà partiellement modifié le système, conserver d'abord l'archive antérieure** et suivre le [diagnostic d'incident](TROUBLESHOOTING.md#installation-et-apply) : une nouvelle sauvegarde de l'état partiel ne remplace pas le point de retour d'origine.

## 8. Appliquer la configuration

**But :** appliquer le profil de configuration du dépôt au système préparé. **L'APPLY n'est pas la première modification du PC** : l'installation de Fedora, la préparation des outils, le montage de `/data` et la sauvegarde pré-APPLY peuvent déjà modifier son état. Chacune possède ses préconditions et points d'arrêt dans les sections précédentes.

> [!CAUTION]
> Point de non-retour : la sauvegarde pré-APPLY doit être vérifiée et son support branché ([points de non-retour](#points-de-non-retour)).

```bash
./install.sh --apply
```

L'APPLY vérifie d'abord ses préconditions, **avant toute modification** ; il demande ensuite de taper exactement `APPLY FEDORA 45 WORKSTATION`, puis revérifie les identités, les preuves, Secure Boot, la cible noyau et le cache des extensions. Il refuse, sans rien modifier :

- une exécution hors du PC physique (VM, conteneur, CI, session Live) ;
- `REAL_MACHINE_APPROVED` différent de `true`, ou un terminal non interactif ;
- un dépôt Git modifié ;
- une preuve Gate 2 importée absente, altérée, incomplète, datant de plus de sept jours ou périmée pour le contrat Live, les paramètres Live, le plan ou le matériel ;
- un dry-run absent ou périmé pour le commit, la configuration effective, le plan ou l'empreinte matérielle ;
- une baseline absente ou périmée ;
- une sauvegarde pré-APPLY absente, inaccessible, de plus de 24 heures ou liée à un autre état ;
- Secure Boot actif, indéterminé ou non détectable, avant ou juste après la confirmation (lecture seule par `mokutil --sb-state` ou la variable EFI ; le projet ne modifie jamais l'UEFI) ;
- aucun noyau stable complet vérifiable, ou une cible noyau qui change entre l'affichage et la confirmation (la cible est sélectionnée avant la confirmation, puis de nouveau juste après ; relancer l'APPLY pour examiner la nouvelle cible) ;
- un des deux RPM ou une des quatre archives d'extensions GNOME absents du cache local ou altérés, avant ou juste après la confirmation (vérification en lecture seule, sans réseau) ;
- un incident APPLY antérieur encore ouvert.

Lancer `./install.sh --apply` depuis le **compte de bureau**, jamais avec `sudo` : les modules demandent `sudo` eux-mêmes pour chaque modification, et le module `system.preflight` refuse explicitement root.


Parmi les modules appliqués :

- **Noyau** : le dernier noyau Vanilla Stable disponible (exactement la cible affichée avant la confirmation) devient le défaut GRUB ; le noyau amont précédent est conservé, et un noyau Fedora signé reste disponible en secours (`installonly_limit` réglé en conséquence).
- **Données** : `/data` est contrôlé, l'arborescence de la section 4 est créée avec ses droits et labels SELinux, et XDG Documents pointe vers `/data/Documents`.
- **Extensions GNOME** : sous Wayland, la session ouverte ne charge pas une extension installée pendant l'APPLY. Le projet l'active alors pour la prochaine connexion (avertissement `enabled for the next login` dans le rapport) au lieu d'arrêter l'APPLY. Le redémarrage de la section 9 suffit ; `gnome-doctor` vérifie ensuite à la section 10 qu'elles sont réellement actives.

**Réussite :** l'APPLY se termine sans erreur. Un refus désigne la précondition à corriger ; ne jamais le contourner. Le registre persistant conserve la référence Borg d'origine ; si l'APPLY est interrompu, les nouvelles tentatives et la création d'une autre sauvegarde pré-APPLY sont bloquées jusqu'à la revue explicite décrite dans [le diagnostic d'incident](TROUBLESHOOTING.md#apply-commencé-puis-interrompu).

## 9. Redémarrer sur Linux amont N

```bash
./control.sh kernel status
sudo reboot
```

Après le redémarrage, vérifier le noyau et le socle matériel. Ces doctors sont en lecture seule :

```bash
./control.sh kernel status
./diagnostics/kernel-doctor
./diagnostics/firmware-doctor
./diagnostics/storage-doctor
./diagnostics/data-storage-doctor
./diagnostics/graphics-doctor
./diagnostics/display-doctor
./diagnostics/media-doctor
./diagnostics/arc-compute-doctor
```

`kernel-doctor` contrôle N, N-1, le secours Fedora, le défaut GRUB et `installonly_limit` ; `data-storage-doctor` contrôle le second T705, l'arborescence de `/data`, ses droits et labels, et XDG Documents ; `graphics-doctor` et `arc-compute-doctor` exécutent de vrais essais VA-API et OpenCL sur la B580.

**Réussite :** le système a démarré sur N, le dernier stable installé, et ces doctors réussissent. `./control.sh doctor all` est plus large : certains de ses contrôles (KVM, jeu, accès distant) ne réussissent qu'après la Gate 3. Si N ne démarre pas, voir [En cas d'échec](#en-cas-déchec).

## 10. Contrôler le premier login GNOME

Le démarrage à froid de Nautilus fait partie de la certification et se mesure **avant la première ouverture de Fichiers** :

```bash
./diagnostics/nautilus-coldstart-doctor
./diagnostics/gnome-doctor
```

**Réussite :** les deux doctors réussissent, et le dossier « Documents » de Fichiers pointe vers `/data/Documents`.

Le temps certifiant de `nautilus-coldstart-doctor` concerne la présence sur D-Bus, pas l'instant où la fenêtre est complètement affichée. Pour la fluidité ressentie et les vrais périphériques, utiliser **après ce contrôle** [la procédure fonctionnelle Nautilus](NAUTILUS_VALIDATION.md), avec un nouvel accès à froid pour toute observation manuelle.

## 11. Qualifier le système installé (Gate 3)

La [qualification](QUALIFICATION.md#4-gate-3--système-installé) fait foi pour les commandes et les critères de cette étape. Elle s'exécute sur le PC physique, dans la vraie session GNOME Wayland, avec l'écran et les périphériques du quotidien, depuis le dépôt sans modification locale. Chaque commande `./control.sh validate gate3 …` revérifie la preuve Live importée et la propreté du dépôt.

| Ordre | Étape | Commande principale | Référence |
| --- | --- | --- | --- |
| 1 | Diagnostics de l'hôte | `kernel-doctor`, `driver-doctor`, `application-runtime-doctor`… | [diagnostics de l'hôte](QUALIFICATION.md#diagnostics-de-lhôte) |
| 2 | Preuves physiques : GPU, réseau, audio, affichage | `./control.sh validate gate3 gpu-soak`, `network-lan`, `network-wifi`, `audio-cert`, `display-cert` | [preuves physiques](QUALIFICATION.md#preuves-physiques) |
| 3 | Enrôlement de la sortie audio et de la webcam | `./diagnostics/peripherals-doctor enroll …` | [périphériques](QUALIFICATION.md#périphériques) |
| 4 | Sauvegarde complète certifiée, puis restauration isolée | `./scripts/backup/backup-now.sh`, `./diagnostics/backup-doctor --certify` | [sauvegarde](QUALIFICATION.md#sauvegarde), [reprise isolée](ISOLATED_RECOVERY_RUNBOOK.md) |
| 5 | Rocky DevOps et KVM (si `ENABLE_KVM=true`, valeur par défaut) | `./control.sh kvm create-rocky …`, puis `kvm-domain-doctor` et `runtime_certification.sh` | [démarrage KVM](KVM_QUICKSTART.md), [privilèges libvirt](VIRTUALIZATION.md#privilèges-libvirt) |
| 6 | Bureau GNOME et applications | `gnome-runtime-doctor`, `portal-functional-doctor --interactive --gate3`, `application-usage-doctor --interactive`… | [bureau GNOME](QUALIFICATION.md#bureau-gnome) |
| 7 | Cinq cycles de veille réels, enregistrés un par un, puis matrice UX | `./control.sh validate gate3 record-suspend` après chaque reprise, puis `./scripts/validation/gnome-ux-matrix.sh gate3` | [veille](QUALIFICATION.md#veille-puis-matrice-ux) |
| 8 | Certification finale | `./control.sh validate gate3 certify` | [certification finale](QUALIFICATION.md#certification-finale) |

Consigner chaque résultat dans la [fiche physique](PHYSICAL_QUALIFICATION_CHECKLIST.md). Aucune VM n'est créée par l'APPLY : Rocky se crée explicitement, après les contrôles de l'hôte. Rocky doit exister avant la matrice UX, qui exige un accès SFTP réel vers la VM quand KVM est activé.

**Veille et affichage.** Pour chaque cycle, le service de surveillance de l'écran capture la disposition juste avant la veille, puis la restaure et la relit après la reprise. `record-suspend` n'accepte un cycle que si cette restauration automatique a réussi pour **ce** cycle physique, sur l'écran certifié et dans le démarrage en cours ; une réparation manuelle (`./repair.sh display`) ne compte jamais comme preuve ([ADR 0030](adr/0030-certified-display-identity-and-verified-recovery.md)). Enregistrer le cycle dans les cinq minutes qui suivent la reprise.

**Ce que `certify` exige.** La commande ne rejoue pas les essais longs : elle vérifie que leurs preuves existent et correspondent à l'état courant, puis exécute ses propres contrôles en lecture seule. Elle refuse s'il manque l'un de ces éléments :

- la preuve Live importée et une baseline toujours valide ;
- les doctors de l'hôte, du bureau et des applications sans échec, dont `host-security-policy-doctor` (Secure Boot désactivé, aucun chiffrement de disque local), `kernel-doctor --certify` et `performance-doctor --certify` ;
- la sauvegarde complète certifiée (`backup-doctor --certify`) et les minuteries de la sauvegarde quotidienne actives ;
- les preuves physiques de l'étape 2, le profil de jeu (`gaming-doctor`, que l'APPLY prépare sans action de l'opérateur) et, si KVM est activé, Rocky et sa certification KVM ;
- cinq cycles de veille distincts, la mesure de démarrage à froid de Nautilus de la [section 10](#10-contrôler-le-premier-login-gnome) et la matrice UX.

**Réussite :** `validate gate3 certify` réussit, écrit `state/final/certified.ok` et produit lui-même le bundle Golden de la [section 12](#12-vérifier-létat-certifié) : aucune commande séparée n'est à lancer. Un échec supprime d'abord tout ancien certificat : corriger le contrôle signalé, puis relancer `certify`.

## 12. Vérifier l'état certifié

```bash
./control.sh cert status
./diagnostics/software-matrix-doctor status
./diagnostics/software-matrix-doctor diff
```

La Golden Release est le bundle écrit par `certify` sous `state/releases/` : versions installées, preuves et empreintes du système certifié ([détail](QUALIFICATION.md#5-golden-release)). `diff` montre ce qui a changé depuis la matrice logicielle de référence. À ce stade seulement, et si la Gate 3 a réellement réussi, le poste peut être décrit comme **Golden runtime-certified**. Une évolution ultérieure du noyau, du matériel ou de la configuration peut rendre ce statut `STALE` : on requalifie alors, on ne réécrit jamais un marqueur.

---

## En cas d'échec

Chaque cause ci-dessous reste une hypothèse tant que la vérification indiquée ne l'a pas confirmée.

| Symptôme et cause possible | Premier diagnostic | Correction et nouvelle vérification |
| --- | --- | --- |
| `ISO SHA256 mismatch` ou `Unexpected Fedora signing key` : média corrompu ou non conforme | Comparer la taille et le nom à la [fiche Fedora 45](FEDORA45_PRIMARY.md#média-promu) | Retélécharger l'ISO et le CHECKSUM officiels, puis recommencer la [vérification du média](#1-vérifier-le-média-fedora-45). |
| Live `NO-GO` ou `A_VERIFIER` : échec ou point obligatoire non essayé | `./control.sh validate live status` | Corriger le défaut ou réaliser l'essai manquant, puis relancer `validate live run`. |
| Import Live refusé : autre contrat Live, autres paramètres Live, autre plan ou autre PC | Comparer `git rev-parse HEAD` au SHA conservé, puis relire `config/local.conf` | Revenir au commit du Live, retirer de `config/local.conf` les paramètres Live modifiés ou refaire le contrôle, puis relancer `validate import`. |
| `baseline-doctor certify` échoue : essai manquant, vitesse mémoire différente ou matériel non conforme | Lire le message de `certify` et `./diagnostics/baseline-doctor status` | Refaire l'essai indiqué et relancer `certify` ; un défaut matériel arrête le parcours. |
| APPLY refusé : dry-run périmé après un changement de commit, de configuration ou de matériel | `git status` et historique des modifications locales | Refaire le [dry-run](#63-lancer-le-dry-run), puis la [sauvegarde](#7-créer-la-sauvegarde-pré-apply). |
| APPLY refusé : support Borg absent ou archive introuvable | Vérifier le montage et `./diagnostics/backup-doctor` | Rebrancher le support ou refaire la [sauvegarde vérifiée](#7-créer-la-sauvegarde-pré-apply). |
| APPLY refusé : marqueur pré-APPLY trop ancien (24 h par défaut) | Examiner `state/preapply-backup.ok` et `BACKUP_MAX_AGE_HOURS` | **Avant un premier APPLY**, refaire la sauvegarde sous l'état validé ([section 7](#7-créer-la-sauvegarde-pré-apply)). |
| Dry-run en échec sur `system.kernel`, ou APPLY refusé : « No complete stable … set », « no complete stable kernel can be verified » ou « The kernel target changed during the confirmation » | le message lui-même : il nomme la cible, la stable kernel.org et les paquets manquants | Rien n'a été modifié. Vérifier le réseau, puis relancer le dry-run ou l'APPLY. Un simple retard du COPR n'est pas une erreur : la version disponible est installée. |
| Dry-run en échec au module `system.kernel`, ou APPLY refusé : « Secure Boot is enabled », « Secure Boot state cannot be proven disabled » ou « Secure Boot detection failed » | `mokutil --sb-state` (attendu : `SecureBoot disabled`) | Rien n'a été modifié : l'APPLY vérifie Secure Boot avant la confirmation puis juste après, avant tout module. Désactiver soi-même Secure Boot dans l'UEFI, redémarrer, puis refaire le dry-run et l'APPLY. |
| APPLY commencé puis échoué : Fedora potentiellement modifié en partie | Rapports `reports/run-<identifiant>.json` et journaux `logs/<identifiant>/` | **Ne pas relancer automatiquement** ; diagnostiquer l'état partiel et choisir réparation ou reprise en staging ([procédure](TROUBLESHOOTING.md#installation-et-apply)). Refaire ensuite les contrôles autorisés. |
| Démarrage sur N-1 ou échec du noyau N | `./control.sh kernel status` et journal du boot précédent | `./control.sh kernel rollback` ; si aucun noyau amont ne démarre, choisir Fedora dans GRUB ([dépannage](TROUBLESHOOTING.md)), puis vérifier avec `kernel-doctor`. |

**Retour arrière.** L'APPLY ne supprime aucune donnée de `/data`. Pour revenir à l'état d'avant l'APPLY, restaurer l'archive pré-APPLY en staging, puis remettre les fichiers voulus à la main, selon [sauvegardes et restauration](BACKUP_RESTORE.md). Une réinstallation complète repart de la section 2 et réutilise le second T705 sans le reformater ([situation 8 de la procédure `/data`](DATA_DISK_PREPARATION.md#4-pannes-du-disque-data)). La CI restaure une archive Borg réelle en VM ; le retour arrière après un APPLY sur le PC reste à essayer pendant la qualification.

## Après la certification

| Besoin | Guide |
| --- | --- |
| Mises à jour (`./control.sh update all`, redémarrage hors ligne, finalisation) | [Centre de contrôle](CONTROL_CENTER.md) |
| Noyau : rollback N-1, secours Fedora, retour au dernier stable | [Linux amont](UPSTREAM_LINUX.md) |
| Sauvegarde quotidienne, restauration, reprise après sinistre | [Sauvegardes et restauration](BACKUP_RESTORE.md) |
| Affichage dégradé après veille (`./repair.sh display`), autres symptômes | [Dépannage](TROUBLESHOOTING.md) |
| Machines virtuelles | [KVM au quotidien](KVM_QUICKSTART.md) |

---

## Option avancée — Kickstart

**But :** remplacer l'installation graphique de la section 2 par une installation automatisée, préparée et relue. Ce parcours est **facultatif** ; l'installation graphique reste le parcours principal ([comparaison](#choisir-le-mode-dinstallation)).

**Ce que le Kickstart automatise :** l'effacement du seul T705 désigné, l'installation de Fedora 45 Workstation en Btrfs sans LUKS, le compte utilisateur (membre de `wheel`, compte root verrouillé), SELinux `enforcing`, firewalld actif, `sshd` désactivé, les paquets de `manifests/packages-baseline.txt`, le clone du dépôt au SHA exact et un `config/local.conf` réduit à `HOST_RELEASE="45"`.

**Ce qu'il ne fait pas :** il ne monte ni ne formate le second T705 (il est exclu par `ignoredisk --only-use`), ne touche pas à Secure Boot ni à l'UEFI, n'importe pas la preuve Live, ne lance ni baseline, ni dry-run, ni sauvegarde, ni APPLY, et ne certifie rien.

**Préconditions :**

- le contrôle Live est terminé, sa preuve exportée sur un support externe, et l'accord humain obtenu ;
- la session **Try Fedora** est toujours ouverte, au commit audité, avec `git`, `python3` et `openssl` disponibles ;
- un support externe accessible pour transmettre le fichier à l'installateur, distinct des deux T705 ;
- l'ISO **Fedora 45 Everything netinstall** sur une clé de démarrage, et un accès réseau filaire ou Wi-Fi pendant l'installation (paquets des miroirs Fedora, clone depuis GitHub).

### 1. Générer le fichier dans la session Live

Le générateur doit voir le disque cible : il se lance **sur le PC cible**, dans la session Live, depuis la racine du dépôt.

```bash
ls -l /dev/disk/by-id/nvme-*    # lecture seule : repérer le T705 système par son numéro de série
installer/generate-fedora-kickstart.sh --release 45 \
  --disk /dev/disk/by-id/nvme-IDENTIFIANT_SYSTEME
```

Le fichier `fedora45-golden-workstation.ks` est écrit dans le dossier courant, la copie du dépôt dans la session Live ; le motif `*.ks` l'exclut de Git, la copie reste donc propre. Les options `--username` (défaut `mathias`), `--hostname` (défaut `fedora-gnome-devops`) et `--output` sont facultatives. Ne pas viser directement une clé FAT ou exFAT avec `--output` : le générateur publie le fichier par un lien physique, que ces systèmes de fichiers refusent.

Le générateur refuse un chemin qui n'est pas un disque NVMe entier sous `/dev/disk/by-id/nvme-…`, un numéro de série illisible et un fichier de sortie existant. Il affiche le modèle, le numéro de série, la taille, le SHA du dépôt et le média approuvé, puis demande de taper exactement `EFFACER /dev/disk/by-id/nvme-…` et le mot de passe du futur compte. **Cette phrase n'efface rien** : elle autorise l'écriture d'un fichier qui, lui, effacera le disque au démarrage de l'installation.

**Réussite :** `Generated: …` s'affiche. Ouvrir le fichier et vérifier le SHA (`# Repository SHA:`), le disque (`ignoredisk --only-use=` et `clearpart --drives=`) et le numéro de série du bloc `%pre`. Copier ensuite le fichier sur le support externe vérifié lors de l'[export Live](FEDORA45_LIVE_PREFLIGHT.md#5-exporter-avant-le-redémarrage), avant de quitter la session Live qui l'effacerait :

```bash
(umask 077; cp -- fedora45-golden-workstation.ks "$SUPPORT/")
```

Le fichier contient une empreinte du mot de passe : le garder privé, ne jamais le publier ni le versionner.

### 2. Installer depuis le média netinstall

> [!CAUTION]
> **Point de non-retour.** Démarrer le média netinstall avec `inst.ks=` lance une installation sans question : le T705 incorporé est effacé dès que le contrôle `%pre` a confirmé son numéro de série.

Au menu de démarrage du média netinstall, éditer l'entrée d'installation et ajouter à la ligne du noyau l'emplacement du fichier, par exemple pour une clé étiquetée `SUPPORT_FGC` :

```text
inst.ks=hd:LABEL=SUPPORT_FGC:/preinstallation/fedora45-golden-workstation.ks
```

Adapter l'étiquette et le chemin au support réel ; la syntaxe complète d'`inst.ks` est décrite dans la documentation d'Anaconda. Avant de partitionner, le bloc `%pre` revérifie que l'identité `/dev/disk/by-id/…` existe, désigne un NVMe et porte le numéro de série incorporé : sinon l'installation s'arrête sans toucher aux disques. Le `%post` clone le dépôt au SHA exact et échoue si le commit obtenu diffère.

**Réussite :** le PC redémarre sur Fedora installée. En cas d'arrêt, lire `/tmp/fgc-disk-identity.log` (contrôle du disque) depuis la console de l'installateur, ou `/root/fedora-gnome-custom-kickstart-post.log` sur le système installé (clone du dépôt).

### 3. Reprendre le parcours commun

Reprendre au [premier démarrage](#premier-démarrage-sur-le-ssd) (branche « Après un Kickstart »), puis à la [section 3](#3-préparer-les-outils-et-la-configuration-locale) : conserver le `config/local.conf` créé par le Kickstart et y **ajouter** les réglages demandés. Toutes les étapes suivantes restent obligatoires.

## Étape suivante

Le poste installé se qualifie en Gate 3 : [qualification](QUALIFICATION.md). Pour l'usage courant ensuite, partir du [centre de contrôle](CONTROL_CENTER.md).

Avant l'installation ou le dry-run, sur Fedora 45 avec les outils réseau nécessaires, `./control.sh kernel probe-latest` permet de vérifier sans installation de paquets que le RPM du dernier noyau stable est disponible. Un échec est un point d'arrêt, pas une autorisation de contourner le contrôle. Le cache DNF temporaire peut être utilisé pour la consultation.
