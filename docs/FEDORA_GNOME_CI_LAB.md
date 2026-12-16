# Laboratoire Fedora/GNOME de la CI

> Mise à jour : 2026-12-08 · Responsable : @mathiasseguincadiche
> Dernière vérification : 2026-12-08 — schéma responsive relu et contrats CI antérieurs conservés ; périmètre des laboratoires QEMU Fedora 45 ; essais physiques non rejoués — matériel : non vérifié

Le laboratoire démarre une vraie session GNOME 51 dans une VM QEMU, sur un runner GitHub jetable. Il redémarre, sauvegarde, restaure puis reconstruit cette VM. Rien ne s'exécute sur le PC de l'opérateur, et aucun runner n'est à installer chez lui.

Les deux variantes sont des dépendances du job `contracts` ([CI](CI_VALIDATION.md)) : un échec bloque la fusion et la publication.

## Les deux laboratoires

| Job | Extensions | Ce qu'il prouve | Ce qu'il ne prouve pas |
|---|---|---|---|
| `fedora-gnome-vm / lab` | aucune (mode `native`) | GNOME 51 Wayland, redémarrage, sauvegarde, restauration, reconstruction | les six extensions, le matériel |
| `fedora45-gnome-vm / lab` | les six (mode `curated`) | session avec les six extensions actives, archives épinglées, RPM Fedora exacts, redémarrage, restauration | installation depuis l'ISO Workstation, tests visuels humains, matériel |

Le laboratoire natif isole les défauts de GNOME lui-même ; son succès ne remplace pas celui du laboratoire à six extensions. Aucun des deux ne modifie `profiles/fedora45/profile.json` ni le média de production.

<picture>
  <source media="(min-width: 1600px)" srcset="assets/diagrams/laboratoire-gnome.svg">
  <img src="assets/diagrams/laboratoire-gnome-mobile.svg" alt="Schéma du laboratoire GNOME : sept étapes d'essai de VM, sauvegarde, restauration, reconstruction et rapport sur runner jetable.">
</picture>

Sur le runner, une VM Fedora 45 démarre depuis l'image Cloud finale vérifiée. Le dépôt est installé, la session GNOME 51 contrôlée, et des données témoin doivent survivre à un redémarrage. La VM est ensuite arrêtée et sauvegardée à froid par Borg ; l'original est supprimé et la copie restaurée doit redémarrer. Enfin, une image neuve est reconstruite et redémarrée, et le rapport conserve preuves et journaux. Un plantage, à n'importe quelle étape, fait échouer le laboratoire.

**Schémas :** [version mobile (lecture à 300 px)](assets/diagrams/laboratoire-gnome-mobile.svg) · [version large](assets/diagrams/laboratoire-gnome.svg). Sources éditables : [mobile `.drawio`](assets/diagrams/laboratoire-gnome-mobile.drawio) · [large `.drawio`](assets/diagrams/laboratoire-gnome.drawio).

## Image et machine virtuelle

Les deux laboratoires partent de l'image finale `Fedora-Cloud-Base-Generic-45-1.4.x86_64.qcow2`, définie dans `.github/fedora45-preview-media.json`. `.github/scripts/fedora45-preview-media.py` vérifie la signature de son `CHECKSUM` par la clé Fedora 45 et son SHA-256, épinglé indépendamment. Cette image de laboratoire ne remplace jamais le média Workstation de production.

La VM utilise l'UEFI OVMF, un TPM logiciel (swtpm) et un GPU virtio. Elle tourne avec KVM quand le runner l'expose, sinon en émulation TCG ; l'accélération utilisée est enregistrée. GitHub indique que la virtualisation imbriquée fonctionne sans être officiellement prise en charge ([runners hébergés](https://docs.github.com/en/actions/concepts/runners/github-hosted-runners)).

Le disque de la VM est limité à 10 Gio, et sa taille maximale plus 2 Gio de réserve doit tenir sur le runner avant chaque création. Les disques intermédiaires sont supprimés dès qu'ils ne servent plus, pour ne pas cumuler plusieurs générations.

SELinux reste en mode Enforcing et firewalld actif dans la VM. L'ouverture de session automatique et l'absence de mise en veille sont propres à cette image jetable.

## Démarrage et redémarrage

GNOME 51 est installé sur l'image Cloud puis lancé par GDM, en vraie session Wayland. Avant chaque arrêt, le laboratoire :

1. attend que GNOME retire lui-même son marqueur de protection d'initialisation (environ une minute), sans jamais le supprimer ;
2. revérifie la session, les réglages persistants et les extensions actives ;
3. ferme la session par `gnome-session-quit --logout --no-prompt`, puis arrête GDM. Le rapport exige `session_shutdown=gnome-logout`.

Pour redémarrer, le runner écoute le moniteur QMP de QEMU et attend l'événement `RESET` émis par l'invité avant de retenter SSH ([événements QEMU](https://www.qemu.org/docs/master/interop/qemu-qmp-ref.html#event-reset)). Il ne force aucune remise à zéro, et l'identifiant de démarrage doit changer. Interroger SSH pendant l'arrêt provoquait des refus PAM critiques.

Le journal persistant permet de refuser un plantage ou une erreur critique du démarrage précédent, y compris pendant l'arrêt. La dernière VM, qui ne redémarre pas, est contrôlée juste après l'arrêt de GDM.

**Cas non qualifiés.** Le laboratoire ne couvre ni un redémarrage pendant la première minute d'initialisation, ni un `systemctl reboot` lancé avec le bureau ouvert. Ce second chemin a produit des délais d'arrêt de GNOME Shell et un SIGABRT ; le contrôle du démarrage précédent les a rendus bloquants. Il reste à qualifier sur le PC. Aucun délai de GNOME ni contrôle des coredumps n'est affaibli pour faire réussir ce parcours.

## Extensions

Dash to Dock et AppIndicator sont installés depuis les RPM Fedora, aux versions exactes de `profiles/fedora45/gnome-rpms.json` (110-1.fc45 et 66-1.fc45). Le profil étant promu, le laboratoire suit le chemin de production : `install-fedora45-rpm-extensions.sh --fetch` remplit le cache vérifié, puis l'installateur sans option installe ces fichiers ; il échoue si une extension était déjà installée ou si les deux paquets ne sont pas réellement installés depuis le cache. Pour un profil `pending` seulement, `--lab-testing` qualifie les candidats en ajoutant `updates-testing` à cette transaction, dans la VM uniquement ; ce dépôt n'est jamais activé globalement ni sur le PC.

Gtk4 DING, Show Desktop Button, Vitals et Tiling Assistant suivent de même le chemin de production ([ADR 0029](adr/0029-gnome-extension-archive-cache.md)) : les archives que l'hôte a téléchargées et vérifiées ne servent que de source hors ligne (`FGC_EXTENSION_ARTIFACT_CACHE=/opt/fgc-lab/extensions`) à `install-pinned-extension.sh --fetch`, lancé par l'utilisateur `lab`, qui les revérifie dans son cache privé ; chaque extension est ensuite réellement installée depuis ce cache (l'étape échoue si elle était déjà présente), un second passage doit être sans effet et `--verify-installed` prouve l'arborescence exacte. Pour un profil `pending` seulement, `.github/scripts/fedora45-ci-install-extension.sh` qualifie les candidats dans la VM.

Gtk4 DING, Show Desktop Button, Vitals et Tiling Assistant sont installés par l'installateur de production, à partir des archives et empreintes du verrou. Le runner télécharge les archives en TLS strict, les vérifie et les transfère dans la VM ; l'installateur revérifie leur empreinte et leurs métadonnées.

Le laboratoire exige les six rôles `ACTIVE` et `enabled`, des métadonnées déclarant GNOME 51 et la provenance des quatre archives. Aucune tolérance aux extensions incompatibles n'est activée : un paquet incompatible est un échec, jamais un report.

### Correctif d'arrêt de Gtk4 DING

La v145 nécessitait un correctif local de fermeture. Les deux essais QEMU de la v148 amont (45351762196 et 45495888501) ont réussi avec les six extensions actives, les réglages du bureau, les déconnexions, redémarrages et restaurations. La v148 est donc retenue sans patch. Le script `scripts/gnome/verify-ding-source.py` vérifie l'archive et l'empreinte du gestionnaire amont ; son empreinte est inscrite dans le profil (`ding_verifier_sha256`). Le laboratoire standard exerce la même vérification et les réglages du bureau. L'ancien correctif v145 reste uniquement une référence historique pour l'analyse statique. La Gate 3 matérielle reste à effectuer.

## Exercices et critères

| Exercice | Résultat exigé |
|---|---|
| Média | signature de la clé Fedora 45 et paire nom / SHA-256 exacte |
| Démarrage | Fedora 45, SSH, cloud-init terminé, identifiant de démarrage enregistré |
| GNOME | GDM, GNOME Shell 51, session Wayland active, bus du Shell, extensions actives, processus Nautilus, Ptyxis et portail |
| Affichage | EDID de l'écran QEMU lu par le noyau et validé par `display-state.py`, connecteur unique du GPU virtio, état Mutter (mode courant, écran principal), capture puis restauration sans écriture. L'écran QEMU ne prouve rien de l'OLED physique |
| Redémarrage | nouvel identifiant de démarrage ; GNOME, données et TPM persistants |
| Fichiers Borg | moteur du projet, dépôt non chiffré, archive exacte vérifiée |
| Archive de la VM à froid | QEMU et swtpm arrêtés avant capture ; disque autonome, NVRAM et TPM inclus ; vérification intégrale par Borg |
| VM restaurée | démarrage depuis les fichiers extraits, GNOME, données, témoin TPM identique, réseau isolé |
| Fedora reconstruit | image neuve, GNOME réinstallé, données absentes avant extraction puis restaurées en staging et comparées |

La VM restaurée tourne sur un réseau QEMU `restrict=on`, avec un seul port SSH sur 127.0.0.1 ; toute connexion sortante réussie fait échouer le test ([réseau QEMU](https://www.qemu.org/docs/master/system/invocation.html)). L'original est supprimé avant le démarrage de la copie : cela ne concerne que les données de test de la CI.

## Rapports

L'artefact du job (`fedora-gnome-boot-recovery-<run_id>` ou `fedora45-gnome51-six-extensions-<run_id>`) est conservé 14 jours. Il contient :

- `report.json` : commit testé, étapes, quatre identifiants de démarrage, archive, empreintes du disque et de la NVRAM, isolement, méthode de fermeture de session ;
- consoles QEMU, sorties d'installation et de restauration, vérification du média ;
- journaux complets de chaque démarrage, unités en échec, inventaire des paquets.

Bloquent le test : un plantage enregistré par systemd-coredump, un message de priorité critique, une unité en échec, une lecture de journal impossible, une étape manquante, un redémarrage qui garde le même identifiant. Les clés SSH, disques et dépôts Borg ne sont jamais publiés.

## Portée des preuves

Le rapport porte `scope=fedora-gnome-qemu-pretest` et n'écrit aucun fichier de certification. Restent à prouver ailleurs :

- le Live USB et l'usage du système installé ;
- la Gate 3 et le matériel (Ryzen, B580, T705, écran) ;
- l'APPLY de production et le démarrage du noyau Linux amont, le laboratoire gardant le noyau de l'image Cloud ;
- l'installateur Anaconda et le Kickstart du média Workstation ;
- la restauration de tous les paquets, jeux et services du poste, et celle de la VM Rocky de production.

Le [runbook de reprise isolée](ISOLATED_RECOVERY_RUNBOOK.md) et la [qualification](QUALIFICATION.md) définissent ces essais, sur le même commit. L'articulation entre VM et machine physique est dans l'[architecture](ARCHITECTURE.md).
