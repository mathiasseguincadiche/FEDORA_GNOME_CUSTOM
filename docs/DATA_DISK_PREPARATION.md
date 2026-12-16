# Préparer ou réutiliser le disque de données `/data`

> Mise à jour : 2026-12-16 · Responsable : @mathiasseguincadiche
> Dernière vérification : 2026-12-16 — lot 5 : procédure de panne ajoutée, relue contre `lib/persistent_data.sh`, `lib/persistent_data_identity.py`, `lib/baseline.sh`, `diagnostics/storage-doctor` et les exclusions de `lib/backup_runtime.sh` ; opérations de partitionnement, montage et réparation **non exécutées** — matériel : non vérifié

**Objectif :** rendre le second Crucial T705 disponible en EXT4 sous `/data`, sans toucher au disque système ni détruire un disque déjà utilisé. Le [guide d'installation](INSTALLATION_GUIDE.md#4-préparer-le-second-t705-pour-data) fixe le moment où exécuter cette procédure : **après l'installation de Fedora sur le T705 système, avant la baseline et l'APPLY**.

Cette opération est **manuelle** : le dépôt n'efface et ne partitionne jamais ce SSD. Le contrôle final du projet exige deux SSD NVMe physiques de modèle `CT1000T705SSD3`, l'un pour `/`, l'autre pour `/data`, avec des numéros de série distincts. Les noms `/dev/nvme0n1` et `/dev/nvme1n1` ne sont **pas** des identités stables.

## À décider avant toute écriture

| Situation constatée | Parcours | Écriture sur le disque de données |
| --- | --- | --- |
| Second T705 déjà rempli, données à conserver | [Réutiliser l'EXT4 existant](#a--réutiliser-un-disque-contenant-des-données) | **Aucun formatage ni repartitionnement** |
| Second T705 neuf, vide et dédié au projet | [Préparer un disque neuf](#b--préparer-un-disque-neuf) | **Destructif**, seulement après identification et autorisation explicites |
| État inconnu, autre modèle, plusieurs partitions ambiguës, RAID/LUKS/LVM inattendu | **Arrêt** | Aucune ; clarifier le stockage avant de continuer |

**Prérequis :** Fedora 45 déjà démarré depuis le T705 système, terminal avec `lsblk`, `findmnt`, `blkid`, `cfdisk`, `mkfs.ext4` et `sudo`, accès administrateur, numéros de série physiques connus. Prévoir une sauvegarde indépendante et **restaurable** de tout contenu à conserver. Un disque déclaré neuf par erreur peut contenir des données irremplaçables.

## 1. Identifier les deux SSD sans modifier leur contenu

Depuis le Fedora **installé**, avant toute modification :

```bash
# Voir modèles, numéros de série, tailles et montages.
lsblk -e7 -o NAME,TYPE,MODEL,SERIAL,SIZE,FSTYPE,UUID,MOUNTPOINTS
findmnt -no SOURCE,TARGET,FSTYPE,UUID /

# Examiner les noms persistants réellement présents sur ce PC.
ls -l /dev/disk/by-id/
```

Noter sur papier ou dans un inventaire privé : numéro de série du SSD qui porte `/`, numéro de série du second T705 et état de ses partitions. Comparer avec `inventaire-disques-live.txt`, conservé **hors des SSD internes** pendant la [Gate 2](FEDORA45_LIVE_PREFLIGHT.md#5-exporter-avant-le-redémarrage). Le JSON Live conserve une **empreinte** des identités, pas les séries en clair. Les noms `/dev/nvme…` peuvent changer : comparer les **numéros de série**, pas leur ordre. **Arrêt immédiat** si les séries ne sont pas distinctes et connues, si un disque affiche des données non sauvegardées ou si les chemins ne sont pas univoques.

Dans les commandes ci-dessous, `CHEMIN_BY_ID_DU_T705_DATA` et `CHEMIN_BY_ID_DE_SA_PARTITION_EXT4` sont des **repères à remplacer** après lecture de `ls -l /dev/disk/by-id/` ; ils ne sont jamais à exécuter tels quels. Un disque et une partition n'ont pas le même chemin.

## A — Réutiliser un disque contenant des données

1. **Ne lancer ni `cfdisk`, ni `mkfs.ext4` sur ce disque.** Vérifier la partition EXT4 et son UUID avec `lsblk -f`, sans copier des fichiers avant le montage.
2. Confirmer que l'UUID appartient à la **partition du second T705** et non à `/`. Si le système de fichiers est inconnu ou inaccessible, arrêter et traiter sa récupération séparément.
3. Passer à la [déclaration persistante du montage](#2-déclarer-et-vérifier-le-montage-data). Conserver l'UUID existant.

## B — Préparer un disque neuf

> [!CAUTION]
> **Point de non-retour :** créer une table de partitions ou exécuter `mkfs.ext4` efface les structures de stockage du disque choisi. La commande agit immédiatement ; une erreur ne peut pas être réparée par la sauvegarde pré-APPLY du projet, qui n'existe pas encore. Ne continuer que si le propriétaire confirme avoir identifié le SSD **neuf, vide, distinct de `/`**, et accepte son effacement.

### Contrôle du disque sélectionné

```bash
# Choisir la VRAIE entrée stable du second T705 après l'inventaire.
DATA_DISK="/dev/disk/by-id/CHEMIN_BY_ID_DU_T705_DATA"
readlink -e -- "$DATA_DISK"     # doit pointer vers le second SSD, jamais celui de /
lsblk -o NAME,TYPE,MODEL,SERIAL,SIZE,FSTYPE,MOUNTPOINTS "$DATA_DISK"
```

**Arrêt :** un numéro de série inattendu, un montage actif, des partitions contenant des données, ou une correspondance incertaine interdit la suite. Recommencer l'inventaire plutôt que deviner un `/dev/nvme…`.

### Partitionnement interactif, puis formatage explicite

```bash
# INTERACTIF et DESTRUCTIF après confirmation humaine :
sudo cfdisk "$DATA_DISK"
```

Pour un disque **réellement neuf** : choisir une table **GPT**, créer **une seule partition Linux** occupant l'espace destiné à `/data`, relire **l'identité du disque et le résumé de la table**, puis confirmer `Write` uniquement après accord. Quitter sans écrire si un détail diffère. **Aucune commande du dépôt ne réalise cette opération à votre place.**

Recontrôler les chemins présents après l'écriture :

```bash
lsblk -o NAME,TYPE,MODEL,SERIAL,SIZE,FSTYPE,MOUNTPOINTS "$DATA_DISK"
ls -l /dev/disk/by-id/

# Choisir la partition stable nouvellement créée, PAS le disque entier.
DATA_PART="/dev/disk/by-id/CHEMIN_BY_ID_DE_SA_PARTITION_EXT4"
readlink -e -- "$DATA_PART"
lsblk -o NAME,TYPE,MODEL,SERIAL,SIZE,FSTYPE,MOUNTPOINTS "$DATA_PART"

# Lire la chaîne partition → disque parent (sans aucune écriture).
# La ligne TYPE=disk doit désigner le T705 /data approuvé, jamais le SSD de /.
lsblk --inverse --paths -o NAME,TYPE,MODEL,SERIAL,SIZE,FSTYPE,MOUNTPOINTS "$(readlink -e -- "$DATA_PART")"
```

**Dernier arrêt :** relever la ligne `TYPE=disk` du dernier résultat et comparer son **numéro de série** avec celui du T705 `/data` inventorié, distinct de celui de `/`. Vérifier que `DATA_PART` est la seule partition neuve prévue et qu'elle n'est pas montée. **Si la chaîne ne révèle pas un parent unique ou si le numéro de série diffère, ne pas formater.** Lorsque ces contrôles et l'accord d'effacement sont confirmés :

```bash
# DESTRUCTIF : formate uniquement la partition DATA_PART vérifiée.
sudo mkfs.ext4 -L FGC_DATA "$DATA_PART"

# Résultat attendu : TYPE=ext4, UUID valide sur cette partition.
sudo blkid "$DATA_PART"
```

Le formatage ne monte pas automatiquement la partition et n'enrôle pas le SSD. Si `mkfs.ext4` signale des données existantes, des erreurs d'E/S ou une cible inattendue, **arrêter** : ne pas forcer.

## 2. Déclarer et vérifier le montage `/data`

Pour **les deux parcours**, relever l'UUID de la partition EXT4 sélectionnée (`sudo blkid`), et le comparer à `lsblk -f`. Il doit être distinct de celui de `/`.

```bash
sudo install -d -m 0755 /data  # point de montage ; ne crée pas de données utilisateur
sudo cp -a --backup=numbered /etc/fstab /etc/fstab.avant-fgc-data  # conserve les copies précédentes
```

**Avant de modifier `/etc/fstab`**, contrôler les entrées déjà présentes et le répertoire qui sera masqué par le montage :

```bash
# Une sortie pour /data indique une entrée existante : ne pas en ajouter une seconde.
sudo grep -nE '^[[:space:]]*[^#[:space:]]+[[:space:]]+/data[[:space:]]' /etc/fstab
# Le répertoire doit être vide avant le premier montage ; ne jamais masquer des fichiers.
sudo ls -A /data
```

Une sortie vide de `grep` signifie qu'aucune entrée active `/data` n'a été trouvée (code de retour `1`, normal dans ce cas). Une sortie vide de `ls -A` signifie que le répertoire est vide. Si `/data` contient déjà des fichiers non montés ou si plusieurs entrées actives ciblent `/data`, **arrêter et clarifier**. Si une ligne `/data` existe déjà, la vérifier et la corriger au besoin au lieu d'en ajouter une deuxième. Sinon, ouvrir le fichier :

```bash
sudoedit /etc/fstab
```

Ajouter **une seule ligne si elle est absente**, en remplaçant `UUID_EXT4_DU_T705_DATA` par l'UUID **réel** de la partition :

```fstab
UUID=UUID_EXT4_DU_T705_DATA /data ext4 defaults 0 2
```

Avant de monter, vérifier que `/etc/fstab` ne comporte **aucune autre entrée** pour `/data`, que le chemin `/data` ne contient pas déjà des fichiers créés sur le SSD système et que l'UUID désigne bien le second T705. Ne jamais monter par-dessus un répertoire dont les données doivent être conservées. Une erreur dans `/etc/fstab` peut empêcher un démarrage normal : corriger à partir de la copie de sécurité si nécessaire.

```bash
sudo findmnt --verify --verbose  # vérifie les entrées fstab sans monter
sudo mount /data                 # prend la nouvelle entrée /etc/fstab
findmnt -no SOURCE,TARGET,FSTYPE,UUID /data
lsblk -f
./diagnostics/baseline-doctor storage-identity
```

**Réussite :** `findmnt` indique une cible `/data` dédiée, de type `ext4`, distincte du SSD de `/` ; `storage-identity` retrouve les deux T705 attendus. Si un contrôle échoue, **ne pas enrôler** le disque et ne pas lancer l'APPLY. Après correction et confirmation du montage persistant, redémarrer lors d'un créneau maîtrisé et répéter `findmnt` ; ne pas considérer un montage manuel temporaire comme suffisant.

## 3. Enrôler le disque et reprendre l'installation

Reprendre le numéro de série exact du second T705 retourné par `storage-identity` :

```bash
./diagnostics/baseline-doctor enroll-data NUMERO_DE_SERIE_DU_T705_DATA
./diagnostics/baseline-doctor storage-identity
```

L'enrôlement est une écriture **de l'identité approuvée**, pas un formatage. Il lie le SSD, son système de fichiers et l'UUID au matériel attendu. Le code vérifie que le numéro de série saisi correspond **au `/data` effectivement monté** : un numéro erroné est refusé. Une relance sur la **même identité physique** remplace le fichier d'identité par les mêmes valeurs, sans partitionner ni formater. En revanche, **ne pas utiliser un nouvel enrôlement pour contourner une différence de disque** : s'arrêter et reprendre l'inventaire et l'approbation humaine avant toute nouvelle identité.

Revenir à la [section 4 du guide d'installation](INSTALLATION_GUIDE.md#4-préparer-le-second-t705-pour-data), puis continuer sur la baseline et le dry-run. **Les sous-dossiers `/data/Documents`, `/data/Projets`, `/data/libvirt`, etc. seront créés ou normalisés par l'APPLY** ; ne pas conclure à un échec de `data-storage-doctor` avant cette phase s'ils n'existent pas encore.

## 4. Pannes du disque `/data`

Cette section est **la procédure de référence** pour une panne de `/data` ; le [dépannage](TROUBLESHOOTING.md#données-data-et-gaming), les [sauvegardes](BACKUP_RESTORE.md) et la [reprise isolée](ISOLATED_RECOVERY_RUNBOOK.md) y renvoient. Elle commence toujours par des contrôles **en lecture seule**, et n'autorise une écriture qu'une fois la cause établie.

### Ce que le code vérifie, et ce qu'une panne bloque

`/data` est accepté seulement s'il est monté en **EXT4, en lecture-écriture**, sur un seul NVMe du modèle attendu, distinct du disque de `/`, et si cette identité (modèle, numéro de série, WWN et UUID des systèmes de fichiers de `/` et de `/data`) est **exactement** celle enregistrée par `enroll-data` (`lib/persistent_data_identity.py`). Tant que ce n'est pas le cas, le projet refuse d'écrire sur `/data` :

- les sauvegardes quotidienne et complète échouent volontairement, au lieu d'archiver un emplacement inattendu ;
- la baseline devient invalide (son empreinte contient l'identité de `/data`), ce qui bloque l'APPLY et la certification Gate 3, et rend un certificat existant `STALE` ;
- `data-storage-doctor`, `gaming-doctor` et le banc NVMe signalent l'échec.

Si `/data` revient **à l'identique** (même disque, mêmes UUID), ces preuves redeviennent valides d'elles-mêmes. Si l'identité change, elles doivent être refaites : voir la dernière colonne du tableau.

### Contrôles communs, en lecture seule

À lancer d'abord dans tous les cas, et à **conserver** (copier la sortie dans un fichier hors de `/data`) avant toute correction :

```bash
findmnt -T /data -o SOURCE,TARGET,FSTYPE,OPTIONS,UUID   # /data est-il monté, en ext4, en rw ?
lsblk -e7 -o NAME,TYPE,MODEL,SERIAL,SIZE,FSTYPE,UUID,MOUNTPOINTS
./diagnostics/baseline-doctor storage-identity          # identités des deux T705, sans rien écrire
./control.sh doctor data                                 # contrat de /data, dossiers, droits, labels
./diagnostics/storage-doctor                             # SMART, lien PCIe x4, journal NVMe
sudo journalctl -k -b --no-pager | grep -Ei 'nvme|ext4|I/O error' | tail -n 50
```

**Interdits dans tous les cas :** formater ou repartitionner `/data` ; lancer `enroll-data` pour faire disparaître une différence d'identité ; monter un autre disque sur `/data` ; `chmod 777`, `chown -R` aveugle ou désactivation de SELinux ; éditer un marqueur de preuve ; lancer l'APPLY, une sauvegarde ou un essai NVMe tant que la cause n'est pas établie.

### Les huit situations

| Situation | Symptômes | Premier diagnostic | Récupération autorisée quand | Contrôle après | Effet sur les preuves |
| --- | --- | --- | --- | --- | --- |
| 1. Montage absent | `findmnt -T /data` montre `/` ; dossiers vides ou absents ; sauvegarde refusée | contrôles communs ; `sudo findmnt --verify` | la partition attendue est visible dans `lsblk`, avec son UUID enregistré : `sudo mount /data` | `findmnt`, `storage-identity`, `./control.sh doctor data` sans `KO` | redeviennent valides si l'identité est inchangée |
| 2. Erreur de configuration du montage | démarrage en mode d'urgence, `findmnt --verify` en erreur, UUID ou option erronés dans `/etc/fstab` | `sudo findmnt --verify --verbose` ; comparer `/etc/fstab` aux copies `/etc/fstab.avant-fgc-data*` | la ligne fautive est identifiée : corriger **cette seule ligne** avec `sudoedit /etc/fstab` (ou restaurer la copie correspondant au dernier état valide, après comparaison) | `findmnt --verify` sans erreur, puis redémarrage maîtrisé et `findmnt -T /data` | redeviennent valides si l'identité est inchangée |
| 3. Disque temporairement indisponible | un seul T705 dans `lsblk`, `storage-doctor` en `KO` d'inventaire, NVMe absent après une intervention matérielle ou une mise à jour de l'UEFI | contrôles communs ; inventaire NVMe de l'UEFI | PC **éteint et débranché** : vérifier la carte, le connecteur M.2 et le dissipateur, sans changer d'emplacement par hasard ; redémarrer | le disque réapparaît avec le **même numéro de série** ; situation 1 si besoin | redeviennent valides si l'identité est inchangée |
| 4. Erreur de système de fichiers | messages `EXT4-fs error`, montage refusé ou remonté en lecture seule (`ro` dans `findmnt`) | contrôles communs, puis, VM arrêtées et `/data` démonté (`sudo umount /data`), `sudo e2fsck -fn /dev/disk/by-id/PARTITION_DATA` (`-n` : examen sans aucune réparation) | les données irremplaçables **absentes de Borg** sont copiées ou le disque est imagé sur un autre support ; alors seulement `sudo e2fsck -f` interactif, en lisant chaque question | `e2fsck -fn` sans erreur, montage `rw`, contrôle des fichiers importants | inchangées si l'UUID n'a pas changé ; ne jamais régénérer l'UUID (`tune2fs -U`) |
| 5. Dégradation matérielle | `storage-doctor` en `KO` SMART ou PCIe, erreurs `nvme … I/O error` ou `reset controller` répétées | contrôles communs ; `sudo smartctl -a /dev/nvmeN` (lecture seule) | **aucune réparation logicielle** : limiter les écritures, copier en priorité ce qui n'est pas dans Borg vers un autre support, puis préparer le remplacement (situation 6) | — | l'APPLY et la Gate 3 restent bloqués tant que le disque est en `KO` |
| 6. Remplacement physique | nouveau numéro de série dans `storage-identity` ; `validate` refuse l'identité | contrôles communs ; inventaire privé des numéros de série | le propriétaire a **décidé** du remplacement : préparer le nouveau disque selon le [parcours B](#b--préparer-un-disque-neuf) (destructif, sur le seul disque neuf), le monter ([section 2](#2-déclarer-et-vérifier-le-montage-data)), puis l'enrôler ([section 3](#3-enrôler-le-disque-et-reprendre-linstallation)) | `storage-identity`, `./control.sh doctor data`, puis restauration (situation 7) | **toutes refaites** : baseline complète, dry-run, sauvegarde pré-APPLY si un APPLY est prévu, puis Gate 3 |
| 7. Restauration depuis une sauvegarde | dossiers à reconstituer après la situation 4, 5 ou 6 | `scripts/backup/restore.sh list` puis `verify` | `verify` réussit : restaurer en staging ([restaurer](BACKUP_RESTORE.md#restaurer)), inspecter, puis copier à la main vers `/data/Documents`, `/data/Projets` ou `/data/IA/Openclaw` ; `sudo restorecon -RFv` sur les seuls dossiers copiés | `./control.sh doctor data` sans `KO` ; fichiers importants relus | aucune, si `/data` est déjà enrôlé et monté |
| 8. Réinstallation du système, `/data` conservé | Fedora réinstallée sur le T705 système ; le disque `/data` est intact | `lsblk -f` : l'EXT4 du second T705 et son UUID d'origine | reprendre le [guide d'installation](INSTALLATION_GUIDE.md) : déclaration du montage par l'UUID **existant** ([parcours A](#a--réutiliser-un-disque-contenant-des-données)), puis `enroll-data` | `storage-identity`, puis la suite du guide | **toutes refaites** : l'UUID de `/` change, et l'état local du projet repart de zéro |

### Ce que Borg ne peut pas rendre

Borg ne sauvegarde que `/data/Documents`, `/data/Projets` et `/data/IA/Openclaw` ([ce qui est sauvegardé](BACKUP_RESTORE.md#ce-qui-est-sauvegardé)). Ne jamais compter sur lui pour :

- `/data/ISO` et `/data/Jeux`, exclus volontairement ;
- `/data/libvirt` : disques, XML et NVRAM des VM, à exporter à part selon la [procédure libvirt](KVM_EXPORT_RESTORE.md) ;
- les dossiers `.ssh`, `.gnupg`, les fichiers `.env`, les identifiants DevOps et les états Terraform, **même rangés sous `/data/Projets`** ([ADR 0021](adr/0021-no-private-keys-in-unencrypted-backups.md)) ;
- tout ce qui a été créé ou modifié après la dernière archive réussie.

Pour ces éléments, seule une copie séparée faite par le propriétaire permet une récupération. Un disque effacé ou physiquement détruit sans telle copie relève d'une récupération de données spécialisée, hors du projet.

## Échec pendant la préparation, retour arrière et limites

| Symptôme | Conduite sûre |
| --- | --- |
| Mauvaise série / parent physique incertain | Aucun formatage, montage ou enrôlement ; reprendre l'inventaire |
| Partition non vide ou fichiers inattendus | Arrêt ; préserver le contenu et décider explicitement de sa récupération |
| Erreur de syntaxe fstab | Examiner les copies `/etc/fstab.avant-fgc-data*` et restaurer **celle dont le contenu correspond au dernier état valide**, après comparaison ; ne pas choisir arbitrairement la première ou la plus récente. Relancer `findmnt --verify` ; ne pas masquer l'erreur par un montage sur `/` |
| `/data` monte sur le mauvais SSD ou n'est pas EXT4 | Arrêt ; ne pas exécuter `install.sh --apply` ; corriger montage et identité |
| Disque formaté par erreur | **Ne plus écrire sur le disque** ; escalader vers une récupération de données spécialisée. Le projet ne possède pas de commande de restauration du contenu effacé |

**Portée de cette documentation :** commandes relues contre le contrat de stockage, **pas éprouvées sur le matériel de production**. Une procédure d'installation n'est certifiée qu'après une exécution physique autorisée et des preuves de qualification Gate 3 conservées.
