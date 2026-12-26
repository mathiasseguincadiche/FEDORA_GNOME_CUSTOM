# Disques Windows externes (NTFS)

> Mise à jour : 2026-12-26 · Responsable : @mathiasseguincadiche
> Dernière vérification : 2026-12-26 — chemin de montage GNOME Files, UDisks2, libmount et RPM relu dans les sources Fedora 45 ; essais en VM jetable avec les noyaux Vanilla Stable 7.4.0 et Fedora 7.3.11 — matériel : non vérifié

Un volume NTFS est monté par le **pilote noyau natif `ntfs`** (Linux 7.1 et suivants), ou il reste démonté. Les pilotes `ntfs3` et NTFS-3G/FUSE sont refusés, même en secours ou en lecture seule. La décision et les options écartées sont dans l'[ADR 0031](adr/0031-native-ntfs-driver-only.md).

## Usage normal

Brancher le disque : GNOME le monte et l'affiche dans Fichiers, comme une clé USB. Rien à configurer. Toujours **éjecter** le disque avant de le débrancher.

Avant de le brancher sous Fedora, le retirer proprement de Windows : « Éjecter le matériel », ou arrêt complet de Windows si le disque lui servait encore :

```text
shutdown /s /f /t 0
```

Un arrêt ordinaire avec le **démarrage rapide** laisse Windows à moitié hiberné : ses volumes sont alors refusés sous Fedora.

## Le disque ne se monte pas

Fichiers affiche seulement « Unknown error when mounting » : UDisks2 ne transmet pas la raison. La raison exacte se lit ainsi, sans rien modifier :

```bash
./control.sh doctor ntfs
journalctl -b -t fgc-ntfs
```

| Raison affichée | Que faire |
|---|---|
| `The native driver only accepts it read-only` | Windows hiberné, démarrage rapide, volume sale ou erreurs. Rebrancher le disque sous Windows, lancer `chkdsk X: /f` si Windows le demande, puis arrêter complètement ou éjecter |
| `provides no native ntfs module` ou `predates the native ntfs driver` | Le noyau démarré n'a pas le pilote. Redémarrer sur un noyau pour lequel `doctor ntfs` affiche `native ntfs module present` |
| `The native driver refused the volume` | Le pilote refuse ce volume (endommagé, ou option de montage inconnue). Vérifier le disque sous Windows |
| `Filesystem type fgc-ntfs-helper-missing not configured in kernel` (dans Fichiers) | L'aide de montage installée n'est plus celle du projet. `doctor ntfs` nomme le fichier ; relancer l'installation ci-dessous |

**À ne jamais faire** pour débloquer un volume : `ntfsfix`, `ntfs-3g`, l'option `remove_hiberfile`, ou un formatage. Un volume refusé n'a pas été écrit ; les données se récupèrent depuis Windows.

## Ce qui est installé

Le module `desktop.external_ntfs` de l'APPLY appelle `scripts/storage/ntfs-native.sh install`, idempotent. Il pose quatre fichiers et ne désinstalle aucun paquet :

| Fichier | Rôle |
|---|---|
| `/usr/bin/mount.ntfs` | Remplace le lien du paquet `ntfs-3g` vers FUSE. Vérifie le noyau et le module, monte avec le pilote natif, puis contrôle le type réellement monté ; sinon démonte et refuse |
| `/etc/udev/rules.d/99-fedora-gnome-custom-ntfs-native.rules` | Volumes NTFS seulement : UDisks2 ne propose que `ntfs`, et aucun pilote si l'aide ci-dessus manque |
| `/etc/modprobe.d/fedora-gnome-custom-ntfs-native.conf` | Refuse le chargement du module `ntfs3` |
| `/etc/rpm/macros.fedora-gnome-custom-ntfs-native` | Une mise à jour de `ntfs-3g` ne peut plus rétablir son lien `mount.ntfs` |

Installer ou réparer seul, sans APPLY *(modifie le système)* :

```bash
sudo bash scripts/storage/ntfs-native.sh install
```

Revenir au comportement de Fedora, NTFS-3G compris *(modifie le système)* :

```bash
sudo bash scripts/storage/ntfs-native.sh remove
```

Les SSD internes ext4 et Btrfs, `/data`, Borg, FAT, exFAT et les autres formats ne sont pas concernés. La règle vise tous les volumes NTFS : un volume NTFS **interne** suit la même politique.

## Limites

- **Taper explicitement `ntfs-3g` ou `mount.ntfs-3g` en root** contourne la politique : le projet ne retire pas le paquet. `doctor ntfs` signale un tel montage en `KO`.
- `sudo mount /dev/… /mnt` sans type échoue volontairement (`unknown filesystem type 'ntfs3'`). Utiliser `sudo mount -t ntfs`.
- Une lecture seule **demandée explicitement** (`-o ro`) reste possible avec le pilote natif, y compris sur un volume hiberné : rien n'y est écrit. Fichiers ne la demande jamais.
- La session Live de Fedora n'est pas modifiée : elle utilise NTFS-3G. Ne pas y ouvrir de disque Windows.
- Une VM qui reçoit le disque par passage USB utilise ses propres pilotes.
- Aucun essai n'a encore été fait sur un vrai disque Windows ni un vrai boîtier USB : voir la [fiche physique](PHYSICAL_QUALIFICATION_CHECKLIST.md#système-installé-gate-3).

## Étape suivante

Symptôme différent : [dépannage](TROUBLESHOOTING.md). Copie de sauvegarde des données : [sauvegardes](BACKUP_RESTORE.md).
