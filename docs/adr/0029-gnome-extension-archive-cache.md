# ADR 0029 — Les archives qualifiées des extensions GNOME s'installent depuis un cache local vérifié

**Statut : accepté** — lot 4B du plan de finalisation, décembre 2026. Suit les conventions de l'[ADR 0028](0028-gnome-extension-rpm-cache.md) et réutilise le téléchargement strict de l'[ADR 0025](0025-verified-rpm-supply-chain.md).

## Contexte

Quatre extensions viennent d'archives ZIP verrouillées dans `profiles/fedora45/gnome-extensions.lock` : Gtk4 DING v148 (revue GNOME Extensions 78597), Show Desktop Button v63 (77273), Vitals v86 (76696) et Tiling Assistant v56 (release GitHub `v56`). Avant ce lot, `install-pinned-extension.sh` téléchargeait l'archive **pendant l'APPLY**, vérifiait son SHA-256 et son `metadata.json`, puis lançait `gnome-extensions install --force`. Défauts constatés :

- le dry-run ne vérifiait pas que l'archive était encore disponible : un retrait amont ou une panne réseau arrêtait l'APPLY au milieu, après d'autres modifications ;
- aucune preuve que l'arborescence installée était l'archive : le marqueur `.fedora-gnome-custom-source` faisait foi, alors qu'il ne prouve rien ;
- la structure du ZIP (liens, `..`, doublons, taille) n'était pas contrôlée avant `gnome-extensions` ;
- la `version` de `metadata.json` n'était pas comparée au verrou (seuls UUID et GNOME 51 l'étaient) ;
- un échec après `gnome-extensions install --force` (métadonnées, schéma, gestionnaire DING) laissait en place une extension déjà remplacée et non prouvée, sans retour à la précédente ;
- `FGC_EXTENSION_ARTIFACT_CACHE` était consommé directement à l'installation ;
- la CI et le laboratoire installaient ces archives par des chemins dupliqués (`curl` puis `unzip`, ou un installeur propre au laboratoire), pas par l'installateur de production.

Faits relevés sous Fedora 45 réel (GNOME Shell 51.2) le 16 décembre 2026 : les quatre archives officielles ont le SHA-256 du verrou ; leur `metadata.json` porte exactement la version du verrou et déclare GNOME 51 ; elles ne contiennent ni lien, ni doublon, ni chemin dangereux, ni `gschemas.compiled`. `gnome-extensions install` décompresse d'abord dans un dossier temporaire, refuse une extension existante sans `--force`, laisse l'extension existante intacte si l'archive est illisible, remplace toute l'arborescence avec `--force` et compile lui-même les schémas. L'API GNOME Extensions déclare v148, v63 et v86 approuvées pour GNOME 51. Aucune de ces sources ne signe ses ZIP.

## Décision

1. **Ancre de confiance : le SHA-256 du verrou.** C'est la seule preuve cryptographique. Les contrôles de structure, de métadonnées, de schéma et le gestionnaire DING sont de la défense en profondeur. La confiance dans la source (revue approuvée, asset exact du tag) se vérifie à la qualification par `release-readiness.py`, jamais à l'installation. Aucune signature n'est simulée.
2. **Cache local** `state/artifacts/gnome-extensions/<sha256>.zip`, au compte de bureau (dossier `0700`, fichiers `0600`), adressé par contenu, ignoré par Git, épargné par la rétention.
3. **Un seul chemin d'opérateur** : `./control.sh artifacts fetch` remplit les caches RPM et archives ; `./control.sh artifacts check` les vérifie hors ligne. Le remplissage télécharge l'URL exacte du verrou (HTTPS strict, une tentative, taille bornée), vérifie, puis publie de façon atomique. `FGC_EXTENSION_ARTIFACT_CACHE` devient une source hors ligne de ce remplissage, vérifiée de la même façon, jamais lue à l'installation.
4. **Aucune confiance dans le cache** : vérification complète au précontrôle (dry-run), à la Gate APPLY avant puis juste après la confirmation (avant tout module, preuve du dry-run conservée en cas de refus), et à la consommation sur une copie privée. L'installation ne télécharge jamais.
5. **Vérificateur unique** `scripts/gnome/verify-extension-archive.py` (bibliothèque standard Python) : SHA-256, structure ZIP sûre et bornée, métadonnées, schéma ; mode `installed` qui compare l'arborescence installée octet pour octet à l'archive (seuls `schemas/gschemas.compiled` et le marqueur peuvent s'ajouter). Gtk4 DING garde en plus son vérificateur dédié.
6. **Installation pour l'utilisateur, réversible** : refus en root ; aucune réinstallation si l'arborescence est déjà exacte (un schéma compilé absent ou altéré est seulement recompilé depuis les sources qualifiées) ; copie de récupération de l'extension existante hors du dossier temporaire, `gnome-extensions install --force` (conservé : c'est l'outil officiel, et il laisse l'existant intact si l'archive est illisible), preuve exacte, schéma compilé identique à la compilation stricte des sources qualifiées, marqueur écrit de façon atomique ; restauration vérifiée de l'extension précédente en cas d'échec ou d'interruption gérable, copie conservée et signalée si la restauration échoue.
7. **CI et laboratoire sur le chemin de production** : le préflight Fedora 45, le prétest GNOME 51 et le laboratoire QEMU (profil promu) remplissent le cache par `--fetch`, puis installent chaque extension, pour un utilisateur non root, avec l'installateur de production ; aucune extension préinstallée n'est acceptée. L'installeur de qualification du laboratoire ne sert plus qu'à un profil `pending`.

## Options écartées

- **Versionner les ZIP dans Git** : binaires dans l'historique, contraire à la règle du dépôt.
- **Garder le téléchargement à l'APPLY** : dépendance réseau au milieu d'une exécution, aucune preuve au dry-run.
- **Extraire nous-mêmes l'archive au lieu de `gnome-extensions install`** : duplication de l'outil officiel ; le contrôle d'arborescence après installation donne la même garantie.
- **Vérifier l'API GNOME Extensions à l'installation** : ajouterait une dépendance réseau et ne prouve rien de plus que le SHA-256 déjà qualifié.
- **Gestionnaire d'artefacts générique** : disproportionné pour quatre fichiers ; le cache suit les conventions du cache RPM et réutilise `lib/verified_rpm.sh`.

## Conséquences

- Le dry-run prouve que l'APPLY dispose des archives exactes ; un retrait amont après le remplissage ne bloque plus le poste.
- L'extension installée est prouvée identique à l'archive qualifiée au postcontrôle, indépendamment du marqueur.
- Un poste neuf demande `./control.sh artifacts fetch` avant le premier dry-run (déjà le cas pour les RPM).
- Changer de version reste une requalification par PR (verrou, `extensions_lock_sha256` du profil, laboratoire GNOME 51) ; aucune version plus récente n'est acceptée automatiquement.
- Contrat Live ([ADR 0024](0024-live-contract.md)) : les fichiers opérationnels modifiés ou ajoutés en font partie, son empreinte change donc et une preuve Live antérieure doit être refaite. Aucune observation matérielle, aucun paramètre Live ni aucun fichier du contrôle Live n'est modifié, et `lib/live_contract.exclude` reste inchangé. Le cache (`state/`, non versionné) n'en fait pas partie.
- Contre-expertise : le schéma compilé est vérifié contre une compilation stricte des sources qualifiées et réparé seul s'il manque ou diffère ; la copie de récupération est conservée hors du dossier temporaire jusqu'à une installation vérifiée ou une restauration prouvée, y compris après une interruption gérable.
