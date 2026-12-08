# ADR 0022 — oo7 est le seul service de secrets de l'hôte

**Statut : accepté** — décision du propriétaire du 8 décembre 2026.

## Contexte

Fedora 45 remplace GNOME Keyring par oo7 comme fournisseur du service de secrets (`org.freedesktop.secrets`) sur tous ses bureaux ([changement Fedora](https://fedoraproject.org/wiki/Changes/oo7_Secrets_Service_Provider)). Une installation neuve utilise `oo7-daemon` et ne contient plus `gnome-keyring` ; la mise à niveau depuis Fedora 44 remplace de même GNOME Keyring par `oo7-daemon`, `oo7-portal` et `pam_oo7`.

Le projet réinstallait pourtant `gnome-keyring` et `gnome-keyring-pam`, et `desktop-integration-doctor` les exigeait. Les deux démons réclament le même nom sur le bus de session : le propriétaire dépendait alors de l'ordre de démarrage, et le déverrouillage à l'ouverture de session comme les mots de passe des applications (Brave, VS Code, Slack, Bitwarden) devenaient imprévisibles.

## Décision

- oo7 est l'unique service de secrets : `manifests/packages-desktop-integration.txt` demande `oo7-daemon`, `pam_oo7` et `oo7-portal`, plus `libsecret` et Seahorse.
- La transaction du module `desktop.integration` exclut `gnome-keyring` et `gnome-keyring-pam`, pour qu'aucune dépendance faible ne les réintroduise. Le module active l'unité utilisateur `oo7-daemon.service`.
- Si GNOME Keyring est déjà installé, le précontrôle du module refuse de continuer, dès le dry-run. Le projet ne le retire jamais lui-même : sa suppression peut entraîner celle d'autres paquets, que l'opérateur doit examiner.
- `desktop-integration-doctor` exige les paquets oo7, l'absence de GNOME Keyring et, dans une session GNOME, que `org.freedesktop.secrets` appartienne à `oo7-daemon`.

## Options écartées

- **Garder GNOME Keyring et désactiver oo7** : s'écarte du choix de Fedora, demande de masquer une unité livrée par la distribution et laisse le projet seul à maintenir ce chemin.
- **Laisser les deux installés** : c'est le défaut corrigé ici ; le propriétaire du bus n'est pas déterministe.

## Conséquences

- Les nouveaux secrets sont stockés par oo7 dans `~/.local/share/keyrings/` (sous-dossier `v1/`), toujours exclu des archives Borg ([ADR 0021](0021-no-private-keys-in-unencrypted-backups.md)).
- Le déverrouillage à l'ouverture de session dépend de `pam_oo7` et de la configuration PAM livrée par Fedora : il se vérifie pendant la Gate 3, pas en CI.
- Une installation où GNOME Keyring a été ajouté à la main bloque le dry-run jusqu'à sa revue et sa suppression explicite.
