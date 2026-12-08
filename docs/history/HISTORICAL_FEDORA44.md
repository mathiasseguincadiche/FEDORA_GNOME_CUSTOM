# Fedora 44 / GNOME 50 : historique

La référence d'installation est [Fedora 45 / GNOME 51](../FEDORA45_PRIMARY.md). Le parcours Fedora 44 a été **retiré du dépôt le 8 décembre 2026** ([ADR 0023](../adr/0023-remove-fedora44.md)) : profil `profiles/fedora44/`, verrou et scripts du média, laboratoire CI manuel, mise à niveau 44 → 45 (`./control.sh upgrade`) et branches `HOST_RELEASE=44`.

Le dernier état qui le contient est le commit `6d309d6` (fusion de la PR #253). Pour le consulter :

```bash
git show 6d309d6:docs/UPGRADE_FEDORA_45.md
git ls-tree -r --name-only 6d309d6 -- profiles/fedora44 installer
```

Les documents dans `history/` et les ADR antérieurs gardent leurs versions d'origine. Une ancienne preuve GNOME 50 ne certifie pas GNOME 51.
