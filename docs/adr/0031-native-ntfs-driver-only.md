# ADR 0031 — Un volume NTFS est monté par le pilote noyau natif, ou il ne l'est pas

**Statut : accepté** — demande du propriétaire, 26 décembre 2026. Ne change ni les SSD internes, ni `/data`, ni Borg, ni les autres formats, ni la session Live.

## Contexte

Le propriétaire n'accepte pour ses disques Windows externes que le pilote `ntfs` introduit avec Linux 7.1. `ntfs3` et NTFS-3G/FUSE sont refusés, même en secours ou en lecture seule.

Les sources des paquets Fedora 45 et des essais en VM jetable montrent le chemin réel :

- un clic dans Fichiers et le montage automatique de GNOME Shell passent tous deux par GVfs, puis UDisks2, libblockdev et libmount ;
- UDisks2 est corrigé par Fedora avec `ntfs_drivers=ntfs,ntfs3`, mais libmount exécute `/usr/bin/mount.ntfs` avant le noyau. Ce fichier est un lien du paquet `ntfs-3g` : le nom `ntfs` désigne donc **FUSE**. Observé : `fuseblk`, y compris avec `ntfs_drivers=ntfs` seul et avec `mount -t ntfs` ;
- sans cette aide, le pilote natif monte par défaut avec `errors=continue` : un volume laissé sale par Windows est ouvert en écriture, et son indicateur est **effacé** au démontage. Observé ;
- avant Linux 7.1, le nom `ntfs` a désigné d'autres pilotes : le nom seul ne prouve rien.

Les noyaux Fedora 7.2.11 (média) et 7.3.11 (secours) et Vanilla Stable 7.4.0 fournissent tous `kernel/fs/ntfs/ntfs.ko`.

## Décision

`/usr/bin/mount.ntfs` devient une aide gérée par le projet, seul passage de tout montage NTFS : UDisks2, `mount` et `fstab`.

1. **Avant** : noyau 7.1 ou plus, module `ntfs` fourni par ce noyau dans son propre arbre, chargé et enregistré.
2. **Montage** : `mount -i -t ntfs`, sans aucune aide, avec `errors=remount-ro` imposé. Une option contraire est refusée.
3. **Après** : type réel lu dans la table des montages. Autre chose que `ntfs`, ou une lecture seule imposée par le pilote (Windows hiberné, volume sale) : démontage et refus.
4. **Refus** : volume démonté, raison dans le journal (`fgc-ntfs`) et dans `./control.sh doctor ntfs`. Aucune seconde tentative.

Trois protections l'entourent. La règle udev est fermée par défaut : UDisks2 reçoit un pilote inexistant tant que l'aide installée n'est pas celle du projet. `modprobe.d` refuse `ntfs3`. La macro RPM `_netsharedpath`, limitée à ce seul chemin, empêche une mise à jour de `ntfs-3g` de rétablir son lien.

## Options écartées

- **`ntfs_drivers=ntfs` dans `/etc/udisks2`** : n'écarte pas NTFS-3G, et change la configuration de tous les formats.
- **Désinstaller `ntfs-3g`** : retrait global, annulé par toute dépendance future ; laisse `errors=continue` et n'offre ni contrôle du type monté ni diagnostic.
- **Détourner par `PATH` ou `/usr/local`** : libmount cherche dans des chemins fixes.
- **Remplacer le lien sans macro RPM** : la mise à jour suivante de `ntfs-3g` rétablit FUSE en silence. Observé.
- **Accepter la lecture seule imposée par le pilote** : l'utilisateur croirait le disque utilisable ; le contrat demande un volume démonté.
- **Réparer (`ntfsfix`) ou forcer** : contourne les protections de Windows.

## Conséquences

- Un disque Windows mal éjecté est refusé jusqu'à son passage sous Windows : c'est voulu.
- Fichiers n'affiche qu'une erreur générique ; la raison est dans le doctor.
- `root` peut encore lancer `ntfs-3g` explicitement ; le doctor le signale.
- `rpm -V ntfs-3g` reste propre, car RPM considère ce chemin comme partagé.
- L'empreinte du contrat Live change ([ADR 0024](0024-live-contract.md)) : une preuve Live antérieure doit être refaite. Aucune exclusion n'est ajoutée.
- Les laboratoires CI prouvent le montage automatique et sur demande avec des images jetables. Un vrai disque Windows et un vrai boîtier restent à valider physiquement.
