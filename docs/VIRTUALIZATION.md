# Virtualisation — référence KVM et Rocky DevOps

> Mise à jour : 2026-12-16 · Responsable : @mathiasseguincadiche
> Dernière vérification : 2026-12-16 — lot 5 : privilèges libvirt relus contre `modules/virtualization/31_kvm_stack.sh`, `33_kvm_storage_pools.sh`, `diagnostics/kvm-domain-doctor` et `scripts/kvm/create_rocky_devops_vm.sh` ; profil relu contre `config/vm-profiles.conf` et `config/virtualization.conf` — matériel : non vérifié

Pour l'usage quotidien et le dépannage, voir le [démarrage KVM](KVM_QUICKSTART.md). Ce document décrit l'architecture, le profil Rocky DevOps et ce qui est vérifié. Les valeurs exécutables viennent de `config/virtualization.conf` et `config/vm-profiles.conf` ; une contradiction entre ces fichiers, les scripts et ce document est un bug.

## Architecture

```text
Fedora 45 (hôte)
├── KVM / QEMU / libvirt : qemu:///system
│   ├── domaine rocky-devops
│   ├── pool devops-data → /data/libvirt/images
│   └── réseau devops-nat → virbr50 → 192.168.50.0/24
├── second T705, /data EXT4
│   ├── Documents/  Projets/  ISO/  Jeux/  IA/Openclaw/   (utilisateur, 0750, user_home_t)
│   └── libvirt/ images/ iso/ cloud-init/ nvram/ snapshots/ exports/   (virt_image_t)
└── Intel Arc B580 → reste à l'hôte, pilote xe
```

- **Matériel** : AMD-V/SVM, `/dev/kvm` et `kvm_amd` obligatoires sur le PC. Démons libvirt modulaires de Fedora (`virtqemud`, `virtnetworkd`, `virtstoraged`, `virtlogd`, `virtlockd`), `libvirtd` seulement en repli.
- **GPU** : aucun VFIO ni passthrough. Rocky s'administre par console série et SSH, sans affichage ; le contrat 2560×1440/~240 Hz de l'hôte reste prioritaire.
- **Stockage** : le projet ne partitionne ni ne formate jamais le second T705. `/data/ISO` est une bibliothèque utilisateur ; seuls les médias placés dans `/data/libvirt/iso` sont exposés à QEMU. Pool `devops-data`, type `dir`, autostart. Les VM utilisent le profil I/O mesuré par `kvm-io-doctor benchmark` (sur un fichier, jamais sur le disque brut), avec `cache=none` et `discard=unmap`.
- **Réseau** : `devops-nat`, `virbr50`, `192.168.50.0/24`, passerelle `192.168.50.254`, DHCP `192.168.50.100-200`, DNS 9.9.9.9 et 1.1.1.1, NAT IPv4, zone firewalld `libvirt`. hôte↔VM, VM↔VM et VM→Internet autorisés ; VM→LAN et LAN→VM bloqués ; aucun forwarding implicite depuis Internet. Quand la connexion sortante change, le garde réseau passe d'abord en mode d'urgence, puis reconstruit les règles ; si cela échoue, l'état restrictif reste actif. Détails : [réseau KVM](KVM_NETWORK.md).
- **Fichiers** : accès Fedora → Rocky par SFTP/SSH uniquement ; aucun partage hôte↔VM (pas de VirtioFS).

## Profil `rocky-devops`

Un seul invité de référence, déclaratif, jamais créé pendant `install.sh --apply`.

```text
OS                 Rocky Linux 10.3
vCPU               6 (host-passthrough)
RAM                16 Gio
disque             160 Gio qcow2, VirtIO
machine            Q35, UEFI, sans TPM
réseau             VirtIO sur devops-nat
QEMU Guest Agent   oui
VirtIO RNG         oui
balloon            oui
graphique          aucun requis
SSH                clé publique uniquement, root désactivé
utilisateur        mathias (mot de passe saisi à la création, pour console et sudo)
autostart          non
```

Sur l'hôte de 8 cœurs / 16 threads et 48 Gio, il reste environ 32 Gio avant la consommation du système et des applications. Rocky 10 exige un CPU x86-64-v3 : `host-passthrough` expose les capacités du Ryzen 7 7700 ; un modèle CPU générique sans AVX2 l'empêcherait de démarrer. Le noyau de l'invité est celui de Rocky (EL10) ; le suivi Linux amont N/N-1 ne concerne que l'hôte.

## Image source authentifiée

Préparer dans le même dossier, depuis la [release officielle Rocky 10.3](https://dl.rockylinux.org/pub/rocky/10/images/x86_64/) :

```text
Rocky-10-GenericCloud-Base-10.3-20261112.0.x86_64.qcow2
CHECKSUM
CHECKSUM.asc
```

Le miroir officiel fournit les fichiers `<nom-image>.CHECKSUM` et `<nom-image>.CHECKSUM.asc` : télécharger ceux de cette image précise et les renommer localement `CHECKSUM` et `CHECKSUM.asc` (sans modifier leurs octets). Le laboratoire utilise `profiles/rocky10/cloud-image.lock` et effectue ce même téléchargement.

`scripts/kvm/verify_rocky_cloud_image.sh` récupère la clé Rocky 10, compare son empreinte à la valeur épinglée (`FC226859C0860BF0DDB95B085B106C736FEDFC85`, [page officielle des clés](https://rockylinux.org/resources/gpg-key-info)), vérifie la signature de `CHECKSUM`, exige une seule ligne SHA-256 pour l'image choisie, puis vérifie l'image. Les alias `latest`, les autres variantes et versions sont refusés : une image n'est jamais acceptée sur son seul nom. `create_rocky_devops_vm.sh` fait ce contrôle avant `qemu-img convert`.

Le mot de passe demandé à la création n'est jamais affiché ni stocké : seul son hash SHA-512 (`openssl passwd -6`) entre dans le seed cloud-init, avec `ssh_pwauth: false`. Le compte garde un sudo authentifié ; aucun sudo sans mot de passe n'est provisionné.

## Provisionnement

```text
image authentifiée → create_rocky_devops_vm.sh → cloud-init (utilisateur, clé SSH)
   → /usr/local/sbin/devops-bootstrap.sh → stack DevOps → /usr/local/sbin/devops-verify.sh
```

Le seed embarque le bootstrap et le verify **exacts** du checkout qui crée la VM. Stack installée :

- Git/Git LFS, `gh`, `glab` ; Docker CE, Compose, Buildx, containerd ;
- kubectl v1.37.x, Helm v4.3.0, kind v0.33.0, Minikube v1.38.1 (driver Docker), K9s v0.51.0, kubectx/kubens v0.11.0, yq v4.53.3 ;
- Terraform, Ansible, AWS CLI v2, Azure CLI ;
- Node.js ≥ 22, OpenJDK 21, Maven, Python 3, pip, venv, pipx ;
- SSH, QEMU Guest Agent, rsync, ShellCheck, jq, ripgrep, tmux, outils réseau.

Provenance : dépôts RPM signés pour Rocky/EPEL 10/CRB, Docker, GitHub CLI, HashiCorp, Microsoft et `pkgs.k8s.io`, sur le canal EL10 natif sans repli EL8/EL9 ; archives versionnées avec SHA-256 pour Helm, kind, Minikube, yq, K9s et kubectx (version et empreinte contrôlées) ; AWS CLI avec signature détachée vérifiée. Aucun `curl | bash`, SELinux Enforcing. Aucun identifiant GitHub/GitLab/AWS/Azure n'est embarqué : ils se saisissent à la main. Voir la [provenance des logiciels](SUPPLY_CHAIN.md).

**Noyau de l'invité.** L'image Cloud Base a un noyau minimal ; le bootstrap installe le noyau Rocky complet avant Docker. Si le noyau par défaut diffère du noyau chargé, le bootstrap sort en 75 sans marqueur de réussite et `fgc-devops-bootstrap.service` redémarre l'invité puis reprend. Un noyau qui ne démarre pas bloque la reprise au lieu de boucler. `cloud-init status` seul ne prouve donc rien : vérifier `systemctl status fgc-devops-bootstrap.service`, `/var/log/devops-bootstrap.log`, puis `devops-verify.sh`.

**Marqueur de provisioning.** `/var/lib/fedora-gnome-custom/rocky-devops-bootstrap.env` est écrit atomiquement à la fin. `devops-verify-bootstrap-marker.py` exige tous ses champs, refuse doublons, clés inattendues et dates invalides, et recoupe Rocky 10.3, la version Kubernetes, kind et Minikube avec le contrat. Le fichier n'est jamais exécuté ni sourcé ; binaires, services et réseau Docker sont vérifiés à part.

## Réseau Docker

Docker 29 stable utilise son backend iptables, qui charge `nft_compat` et `ip_set`. Le noyau EL10 signale ces modules par « Warning: Unmaintained driver is detected » en priorité critique. Le laboratoire garde ces notices et les marque `kernel_compatibility=WARNING` ; seules les quatre notices exactes (origine noyau, priorité 2) sont acceptées, tout autre message, erreur critique ou coredump bloque. Le backend nftables natif reste [expérimental selon Docker](https://docs.docker.com/engine/network/firewall-nftables/) et n'est pas activé ([notes RHEL 10.2, référence historique](https://docs.redhat.com/en/documentation/red_hat_enterprise_linux/10/html-single/10.2_release_notes/index)).

### Qualification réseau Docker

Un bridge interne, la résolution DNS d'un alias et une requête HTTP entre deux conteneurs, plus un port publié sur 127.0.0.1 seulement. Les ressources jetables sont étiquetées et supprimées même en cas d'erreur ; aucun réseau applicatif existant n'est touché.

```bash
docker pull busybox:1.37.0
image_id="$(docker image inspect --format '{{.Id}}' busybox:1.37.0)"
/usr/local/sbin/devops-verify-docker-network.sh "$image_id"
```

Le script n'utilise que le socket Docker local avec `--pull=never` et journalise l'ID et les RepoDigests utilisés. Il ne valide ni Swarm, ni les CNI Kubernetes, ni le débit physique. Un test réussi ne rend pas les modules EL10 maintenus.

## Privilèges libvirt

Cette section décrit **les autorisations réellement installées par le projet** et leur portée. Elle n'en propose aucune modification.

### Ce que le projet change

| Mécanisme | Ce que fait le projet | Source |
| --- | --- | --- |
| Groupes | l'APPLY ajoute l'opérateur aux groupes `libvirt` et `kvm` (`sudo usermod -aG`), seulement s'il n'en est pas déjà membre | `modules/virtualization/31_kvm_stack.sh`, `KVM_OPERATOR_GROUPS` dans `config/virtualization.conf` |
| Polkit | **aucune règle ajoutée** pour libvirt. L'accès sans mot de passe aux membres de `libvirt` vient de la règle livrée par le paquet libvirt de Fedora (`/usr/share/polkit-1/rules.d/50-libvirt.rules`) | grep du dépôt : seules les options d'accès distant posent une règle polkit, pour l'extinction ([accès distant](REMOTE_ACCESS.md)) |
| Démons | activation des sockets modulaires `virtqemud`, `virtnetworkd`, `virtstoraged`, `virtlogd`, `virtlockd` ; `libvirtd.socket` seulement en repli | `31_kvm_stack.sh` |
| Configuration QEMU | **inchangée** : `/etc/libvirt/qemu.conf` garde les réglages Fedora | aucune référence dans le dépôt |
| Stockage | `/data/libvirt` et ses sous-dossiers créés `root:root` en `0755`, règle SELinux persistante `virt_image_t` sur `/data/libvirt(/.*)?` (`semanage fcontext`), puis `restorecon -R` ; pool `devops-data` sur `/data/libvirt/images` | `modules/virtualization/33_kvm_storage_pools.sh` |
| Réseau | réseau `devops-nat` isolé, zone firewalld `libvirt`, garde nftables fail-closed | [réseau KVM](KVM_NETWORK.md) |

### Portée réelle : `libvirt` équivaut à un accès administrateur

Être membre du groupe `libvirt` donne un **accès complet à `qemu:///system`, sans mot de passe** : créer, modifier, démarrer et supprimer n'importe quel domaine, réseau ou pool. Cette autorisation est **équivalente à un accès root sur l'hôte** : un domaine défini par un membre du groupe peut recevoir un disque de l'hôte, un fichier système ou un périphérique, et libvirt agit pour lui avec ses propres privilèges. La documentation de libvirt le décrit ainsi ; le projet ne le restreint pas.

Conséquences :

- un programme exécuté sous le compte de bureau, ou une session de ce compte compromise, peut obtenir les droits root **sans demander de mot de passe**, par libvirt. Ne pas ajouter d'autre compte au groupe `libvirt` ;
- le groupe `kvm` donne l'accès à `/dev/kvm`, utile aux sessions `qemu:///session` ; il n'élargit pas l'accès à `qemu:///system` ;
- `sudo` reste demandé pour les opérations du projet qui ne passent pas par libvirt (paquets, `semanage`, création des dossiers).

### Prise en compte après l'APPLY

Un groupe ajouté par `usermod` ne s'applique qu'aux **nouvelles sessions** : le postcontrôle de l'APPLY l'annonce (`a logout/login may be required`). Après le redémarrage de la [section 9 du guide d'installation](INSTALLATION_GUIDE.md#9-redémarrer-sur-linux-amont-n), vérifier :

```bash
id -nG                                   # doit contenir libvirt et kvm
virsh --connect qemu:///system list --all   # sans sudo ; doit répondre sans erreur
```

`kvm-domain-doctor` exige cet accès direct (« direct qemu:///system access works without sudo fallback ») ; en cas d'échec, fermer la session GNOME et se reconnecter, sans modifier les groupes ni les règles polkit.

### Privilèges de l'utilisateur et des processus QEMU

Ce sont deux identités distinctes. L'**utilisateur** pilote libvirt par son socket. Les **processus QEMU** des domaines de `qemu:///system` sont lancés par `virtqemud` avec l'identité prévue par Fedora, le compte système `qemu`, et sont confinés par SELinux (sVirt) : chaque VM reçoit le type `svirt_t` et une catégorie MCS propre, et ne peut lire que les fichiers étiquetés pour elle. Un processus QEMU compromis n'obtient donc ni les droits de l'utilisateur, ni l'accès aux disques des autres VM. Vérifier en lecture seule :

```bash
ps -eZ | grep qemu                       # contexte svirt_t:s0:cNNN,cMMM par VM démarrée
ls -Zd /data/libvirt /data/libvirt/images  # virt_image_t
```

### Disques des VM sous `/data/libvirt`

- **Contexte SELinux.** La règle `virt_image_t` persiste dans la politique locale ; libvirt réétiquette ensuite chaque disque utilisé avec le contexte propre à sa VM. Un fichier copié à la main peut garder un mauvais contexte : `sudo restorecon -Rv /data/libvirt` le corrige *(modifie les labels)*. Ne jamais désactiver SELinux ni utiliser `chcon` à la main.
- **Droits.** Les dossiers sont `root:root` en `0755` ; les disques créés par `create-rocky` le sont par `sudo qemu-img`. Ne pas élargir les droits (`chmod 777`, `chown -R` vers l'utilisateur) : libvirt gère lui-même l'accès de QEMU.
- **Séparation.** `/data/ISO` n'est pas exposé à QEMU : seuls les médias copiés dans `/data/libvirt/iso` le sont ([ADR 0011](adr/0011-persistent-second-t705-data-layout.md)). `/data/libvirt` est hors Borg : exporter les VM selon la [procédure libvirt](KVM_EXPORT_RESTORE.md).

### Protections réseau

`devops-nat` (`virbr50`, `192.168.50.0/24`) donne aux VM l'accès à l'hôte, entre elles et à Internet par NAT ; l'accès des VM au LAN et du LAN vers les VM est bloqué par un garde nftables qui passe en mode d'urgence restrictif à chaque changement de connexion sortante ([ADR 0007](adr/0007-kvm-network-fail-closed.md), [réseau KVM](KVM_NETWORK.md)). Ce garde protège le réseau, pas l'hôte : il ne réduit pas les droits de l'utilisateur sur libvirt.

## Ce qui est vérifié

| Où | Quoi |
|---|---|
| `diagnostics/virtualization-doctor` | KVM, libvirt, outils CLI, stockage, SELinux, OVMF, swtpm, réseau et isolation |
| `diagnostics/kvm-domain-doctor` | XML Rocky conforme au profil ci-dessus, aucun `hostdev` |
| `devops-verify.sh` (dans l'invité) | stack, services, `PasswordAuthentication no` effectif |
| `scripts/kvm/runtime_certification.sh` | domaine, Guest Agent, XML VirtIO/RNG/balloon, IP, SSH, stack, DNS/HTTPS, garde réseau et isolement LAN |
| CI « Rocky Linux 10.3 real VM pretest » | image authentifiée, bootstrap exact, smoke tests, reboot, sauvegarde Borg de qcow2/NVRAM/seed, restauration et redémarrage isolé (`restrict=on`) |

Une preuve complète LAN → VM demande un second appareil du LAN ([réseau KVM](KVM_NETWORK.md)). La CI ne certifie aucun périphérique physique ; la qualification Rocky précède la [Gate 3](QUALIFICATION.md).

## Exports des VM

Les exports sont **manuels** et déclenchés par le propriétaire. La [procédure libvirt](KVM_EXPORT_RESTORE.md) documente l'arrêt, le recensement des membres, le disque autonome ou sa chaîne de dépendances, le XML, l'UEFI/NVRAM, les empreintes, et la reprise isolée. Ni Borg ni le centre de contrôle ne copient les disques QCOW2 ou le XML libvirt. `/data/Documents`, `/data/Projets` et `/data/IA/Openclaw` sont dans Borg ; `/data/ISO` et `/data/Jeux` non.

## Interdictions

- formater ou partitionner automatiquement le second T705, supprimer automatiquement une racine `/data`, `chmod 777` ;
- désactiver SELinux ou firewalld ;
- bridge physique automatique, VFIO/passthrough de la B580, IPv6 KVM sans isolation dual-stack certifiée ;
- créer une VM pendant `install.sh --apply`, télécharger un média OS automatiquement, autostart d'un invité ;
- mot de passe invité dans Git, interface réseau codée en dur, partage VirtioFS automatique.

## Venir d'une ancienne VM Ubuntu

Il n'y a pas de conversion en place. Garder l'ancienne VM arrêtée avec son XML, ses disques et sa NVRAM ; ne pas renommer un disque Ubuntu en Rocky (le nouveau nom de domaine évite l'écrasement). Transférer les données applicatives par SSH/SFTP, jamais `/etc`, `/usr` ou la base de paquets ; vérifier UID/GID et propriétaires des volumes ; recréer environnements Python, images et clusters avec leurs outils. Retirer toute clé `UBUNTU_SERVER_*` de `config/local.conf` (le validateur la refuse). Si une IP est réutilisée, ne mettre à jour que l'entrée `known_hosts` de cette VM, après comparaison de la nouvelle clé. Certifier Rocky avant de retirer l'ancienne VM.
