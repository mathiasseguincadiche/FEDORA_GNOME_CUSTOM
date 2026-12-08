# ADR 0023 — Fedora 44 est retiré du dépôt

**Statut : accepté** — décision du propriétaire du 8 décembre 2026.

## Contexte

Depuis l'[ADR 0018](0018-fedora45-primary.md), Fedora 45 / GNOME 51 est la seule cible d'installation, avec un profil promu le 3 novembre 2026. Le dépôt gardait pourtant un parcours Fedora 44 complet : profil d'extensions GNOME 50 et manifeste Nautilus (`profiles/fedora44/`), verrou et scripts du média d'installation, laboratoire CI manuel et son image Cloud, moteur de mise à niveau 44 → 45 (commande « upgrade » du centre de contrôle), et des branches `HOST_RELEASE=44` dans le code, les tests et les scripts de laboratoire.

Le poste n'a jamais été installé en Fedora 44 : l'installation neuve se fait directement en Fedora 45. Ce parcours n'avait donc plus d'utilisateur, mais il fallait encore le maintenir et le tester.

## Décision

- Fedora 45 est la seule version connue du code : `HOST_RELEASE` n'accepte plus que `45` (`config/schema-enums.tsv`), et les fonctions de `lib/fedora_release.sh` refusent toute autre valeur.
- Sont supprimés, avec leurs tests : le dossier profiles/fedora44, le verrou installer/fedora44-media.lock, les scripts installer/generate-fedora44-kickstart.sh et installer/verify-fedora44-media.sh, l'image .github/fedora44-cloud.lock et le workflow fedora44-legacy-lab.yml, le moteur scripts/maintenance/upgrade-fedora.sh et la page UPGRADE_FEDORA_45.md.
- Les branches réservées à Fedora 44 disparaissent du code (sélection du profil et du manifeste Nautilus, `gvfs-archive`, installation des extensions par manifeste) et des scripts du laboratoire QEMU.
- Les tests qui utilisaient Fedora 44 comme jeu d'essai passent en Fedora 45 ; d'autres vérifient désormais que Fedora 44 est refusé.

## Options écartées

- **Attendre la Gate 3** : garder le parcours 44 comme solution de repli tant que Fedora 45 n'est pas validé sur le matériel. Écarté par le propriétaire : Fedora 44 n'est plus un sujet, et l'historique Git conserve tout (dernier commit qui le contient : `6d309d6`).
- **Généraliser `upgrade` pour Fedora 46** : le moteur était propre au passage 44 → 45 (profils, verrous, contrôles). Le passage à Fedora 46 demandera son propre profil promu et sa propre procédure.

## Conséquences

- Le dépôt, la CI et les tests sont plus légers : un seul profil, un seul média, deux laboratoires QEMU Fedora 45.
- Il n'existe plus de commande de changement de version majeure. Une future mise à niveau vers Fedora 46 sera une décision et un développement à part.
- Les ADR antérieurs et `docs/history/` gardent leur texte d'origine ; ils décrivent des décisions passées.
