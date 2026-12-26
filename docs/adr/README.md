# Architecture Decision Records

Les ADR documentent les décisions qui structurent la Golden Workstation. Ils expliquent **pourquoi** un choix existe afin d'éviter qu'une future maintenance ne le supprime comme s'il s'agissait d'une simple préférence.

- [0001 — Fedora 44 + GNOME 50 — remplacé par ADR 0018](0001-fedora44-gnome50.md)
- [0002 — Secure Boot OFF et aucun LUKS local](0002-no-secureboot-no-local-luks.md)
- [0003 — Kernel Vanilla candidate/certified — remplacé par ADR 0010](0003-kernel-vanilla-candidate-certified.md)
- [0004 — Btrfs root + EXT4 KVM — remplacé par ADR 0011](0004-btrfs-root-ext4-kvm.md)
- [0005 — Arc B580 réservée au HOST](0005-b580-host-only.md)
- [0006 — Pas de dépôt GPU tiers](0006-fedora-gpu-stack.md)
- [0007 — KVM réseau fail-closed](0007-kvm-network-fail-closed.md)
- [0008 — Aucun flash firmware automatique](0008-no-automatic-firmware-flash.md)
- [0009 — Ancienne validation virtuelle — remplacée par ADR 0019](0009-three-gate-validation.md)
- [0010 — Kernel Vanilla rolling N / N-1](0010-kernel-rolling-n-nminus1.md) — précisé par ADR 0015, 0020 et 0027
- [0011 — Second T705 persistant : données utilisateur + KVM](0011-persistent-second-t705-data-layout.md) — exemple Fedora 44 historique, voir sa note
- [0012 — Canal noyau personnalisé — remplacé par ADR 0015](0012-kernel-channel-cachyos.md)
- [0013 — Finition « Ubuntu-grade » sur GNOME upstream](0013-ubuntu-grade-gnome-polish.md) — installation des extensions précisée par ADR 0028 et 0029
- [0014 — Sauvegardes Borg sans chiffrement](0014-borg-unencrypted-backups.md)
- [0015 — Linux amont officiel stable uniquement](0015-official-upstream-linux.md) — sélection de la version précisée par ADR 0027
- [0016 — Transition Fedora 45 / GNOME 51](0016-fedora45-gnome51-transition.md) — transition close par ADR 0018 et 0023
- [0017 — Accès distant : Tailscale, SSH, Wake-on-LAN, Sunshine en option](0017-remote-access.md)
- [0018 — Installation neuve Fedora 45 / GNOME 51 — complété par ADR 0023](0018-fedora45-primary.md)
- [0019 — Validation native Live USB puis système installé — complété par ADR 0024](0019-native-live-usb-validation.md)
- [0020 — Noyau Fedora de secours à côté de Linux amont N / N-1](0020-fedora-kernel-boot-fallback.md)
- [0021 — Aucune clé privée dans les sauvegardes non chiffrées](0021-no-private-keys-in-unencrypted-backups.md)
- [0022 — oo7 est le seul service de secrets de l'hôte](0022-oo7-single-secret-service.md)
- [0023 — Fedora 44 est retiré du dépôt](0023-remove-fedora44.md)
- [0024 — La preuve Live est liée au contrat Live, pas au commit](0024-live-contract.md)
- [0025 — Un RPM téléchargé directement s'installe par un seul chemin vérifié ; les clés éditeurs sont épinglées — complété par ADR 0026](0025-verified-rpm-supply-chain.md)
- [0026 — Le signataire d'un paquet éditeur est lié à son dépôt ; la clé épinglée est importée en dernier](0026-vendor-signer-binding-and-late-key-import.md)
- [0027 — Le noyau installé est le dernier Vanilla Stable complet disponible, plafonné par kernel.org](0027-newest-available-vanilla-stable.md)
- [0028 — Les RPM qualifiés des extensions GNOME s'installent depuis un cache local vérifié](0028-gnome-extension-rpm-cache.md)
- [0029 — Les archives qualifiées des extensions GNOME s'installent depuis un cache local vérifié](0029-gnome-extension-archive-cache.md)
- [0030 — L'écran certifié est identifié par un EDID validé, et toute récupération d'affichage est relue](0030-certified-display-identity-and-verified-recovery.md)
- [0031 — Un volume NTFS est monté par le pilote noyau natif, ou il ne l'est pas](0031-native-ntfs-driver-only.md)

## Écrire une nouvelle ADR

Une ADR s'écrit pour un choix durable et coûteux à inverser, au moment où il est pris. Les ADR existantes gardent leur forme d'origine ; une nouvelle suit ce plan :

```markdown
# ADR NNNN — La décision, en une phrase

**Statut : proposé | accepté | remplacé par ADR NNNN**

## Contexte
Les faits qui rendent la décision nécessaire.

## Décision
Ce qui est retenu.

## Options écartées
Chaque option sérieuse et la raison de son rejet.

## Conséquences
Ce que la décision apporte, ce qu'elle coûte, et ce qu'elle interdit.
```

Une décision remplacée n'est jamais effacée : son statut devient « remplacé par ADR NNNN », et cette liste le reprend. Quand une décision ultérieure rend une phrase d'une ADR inexacte sans la remplacer entièrement, une « Note de traçabilité » datée est ajoutée à la fin de l'ADR, sans réécrire son texte. Une raison inconnue s'écrit « raison non documentée » ; elle ne se reconstitue pas après coup.
