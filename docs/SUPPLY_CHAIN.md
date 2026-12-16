# Chaîne d'approvisionnement et provenance

> Mise à jour : 2026-12-15 · Responsable : @mathiasseguincadiche
> Dernière vérification : 2026-12-15 — RPM Fusion et clés éditeurs relus contre `lib/verified_rpm.sh`, `lib/vendor_keys.sh`, `config/keys/vendor-keys.tsv` et les sources officielles citées ; sources de provenance et politique Flatpak relues le 2026-12-08 contre `installer/fedora45-media.lock`, les verrous, les moteurs d'installation, `modules/system/04_package_sources.sh`, `modules/gnome/24_gnome_extensions.sh` et `modules/desktop/27_lifecycle.sh` — matériel : non vérifié

Cette page dit d'où vient chaque logiciel installé et comment le projet vérifie qu'il n'a pas été altéré. La liste complète des paquets est dans l'[inventaire logiciel](SOFTWARE_INVENTORY.md).

## Principes

- Préférer les dépôts officiels Fedora et Rocky Linux, puis les dépôts signés des éditeurs.
- Jamais de `curl | bash` ni de `wget | sh`.
- Épingler par version et par empreinte (SHA-256 ou signature) tout binaire téléchargé directement. Changer une version impose de changer son empreinte dans le même commit.
- Épingler les GitHub Actions par SHA de commit.
- Distinguer l'**intégrité** (le fichier correspond à l'empreinte attendue) de la **provenance** (l'empreinte vient bien de la source de confiance, par exemple par une signature).
- Rejouer chaque semaine les contrôles qui dépendent de services externes, pour voir une rupture sans attendre un commit ([CI](CI_VALIDATION.md)).

Les verrous sont des constantes vérifiées, pas des options de `config/local.conf`. La version du projet se lit dans [`VERSION`](../VERSION).

## Média d'installation Fedora 45

`installer/fedora45-media.lock` fixe le média : `Fedora-Workstation-Live-45-1.4.x86_64.iso`, son SHA-256, le fichier `CHECKSUM` qui le liste et l'empreinte de la clé Fedora 45 (`4F50 A611 4CD5 C697 6A7F 1179 655A 4B02 F577 861E`). `installer/verify-fedora-media.sh` vérifie la signature du `CHECKSUM` avec `gpgv`, puis l'empreinte de l'ISO. La procédure est dans le [guide d'installation](INSTALLATION_GUIDE.md).

## Noyau Linux amont

Le noyau vient du COPR `@kernel-vanilla/stable` (`config/kernel.conf`). Le projet retient le dernier ensemble stable complet du COPR, jamais au-dessus de la stable annoncée par kernel.org, avec un plancher (`KERNEL_MIN_VERSION`) ; les RC, snapshots et versions non finales sont refusés, et chaque paquet obligatoire est vérifié par son NEVRA exact ([ADR 0027](adr/0027-newest-available-vanilla-stable.md)). Un noyau Fedora signé reste installé en secours. Le COPR est un dépôt communautaire signé par COPR. Voir [Linux amont](UPSTREAM_LINUX.md).

## Extensions GNOME

Dash to Dock et AppIndicator viennent des dépôts Fedora, aux versions exactes de `profiles/fedora45/gnome-rpms.json` et depuis un cache local vérifié (section suivante, [ADR 0028](adr/0028-gnome-extension-rpm-cache.md)). Les quatre autres sont des archives ZIP verrouillées par version et SHA-256 dans `config/gnome-extensions.lock`, identique à `profiles/fedora45/gnome-extensions.lock`, et installées depuis un cache local vérifié ([section dédiée](#cache-des-archives-dextensions-gnome), [ADR 0029](adr/0029-gnome-extension-archive-cache.md)) :

| Extension | Source | SHA-256 |
|---|---|---|
| Gtk4 DING v148 | GNOME Extensions, review 78597 | `c695a52a8719209daa2c9e83e510e36618dbe201c357a58d8b2d6d5a5aadfd22` |
| Show Desktop Button v63 | GNOME Extensions, review 77273 | `8602dd3cdfd624b5aa57fddb8352e26561a0365c22f8c0465d731b173865048a` |
| Vitals v86 | GNOME Extensions, review 76696 | `0c7df95d7ad2ab509d9bd892622e8df501f9f719cc079af28b29c936d1d8b97a` |
| Tiling Assistant v56 | release GitHub officielle | `961da0c6b8e5960770e68a06d71205765870435dbe8fe0ccc1ec50d4cc78265a` |

Une archive dont le contenu change derrière la même URL est refusée dès `./control.sh artifacts fetch`, donc bien avant `gnome-extensions install`. Gtk4 DING v148 ne reçoit aucun correctif local : l'archive et son gestionnaire amont sont vérifiés par le script dont l'empreinte est inscrite dans le profil ([laboratoire](FEDORA_GNOME_CI_LAB.md#correctif-darrêt-de-gtk4-ding)).

## Cache des RPM d'extensions GNOME

Fedora retire une mise à jour de ses miroirs dès qu'une version plus récente est publiée. Une version qualifiée de Dash to Dock ou d'AppIndicator peut donc disparaître entre la qualification, le dry-run et l'APPLY. Le projet garde ces deux fichiers RPM exacts dans un cache local ([ADR 0028](adr/0028-gnome-extension-rpm-cache.md)).

**Verrou.** `profiles/fedora45/gnome-rpms.json` (schéma 2) fixe pour chaque paquet : NEVRA, epoch, version, release, architecture, SHA-256 du fichier RPM signé, `SHA256HEADER`, `PAYLOADSHA256`, empreinte de la clé Fedora 45 (la même que `signing_fingerprint` du profil) et une URL HTTPS de secours vers la copie signée de Koji. Le fichier de clé lu est `/usr/share/pki/rpm-gpg/RPM-GPG-KEY-fedora-45-primary`, fourni par `fedora-gpg-keys`. Le verrou est lié au profil promu par son SHA-256 (`gnome_rpms_lock_sha256`).

**Emplacement.** `state/artifacts/gnome-rpms/<sha256>.rpm` dans le dépôt (ignoré par Git, jamais élagué par la rétention), dossier `0700`, fichiers `0600`, au propriétaire qui a lancé le téléchargement. Le nom est le SHA-256 attendu : une autre version ne peut pas prendre la place d'une version qualifiée.

**Remplissage, explicite.** `./control.sh artifacts fetch` est la seule commande qui télécharge. Pour chaque paquet, elle prend la NEVRA exacte dans `fedora` et `updates` (`dnf5 download`, jamais `updates-testing`), sinon l'URL de secours du verrou (HTTPS strict, taille bornée). Le fichier n'est stocké qu'après vérification : SHA-256 égal au verrou, signature de la clé Fedora 45 dans un trousseau isolé (aucune clé importée), identité et condensats d'en-tête et de contenu égaux au verrou. L'écriture est atomique (fichier temporaire puis renommage). Une copie déjà présente et valide est conservée ; une copie invalide est remplacée. La commande n'écrit que dans le cache et dans le cache de métadonnées de DNF.

**Contrôle, en lecture seule.** `./control.sh artifacts check`, le précontrôle du module `gnome.extensions` (donc le dry-run) et la Gate APPLY, juste avant la confirmation puis de nouveau juste après (comme la cible du noyau), refont la même vérification sans réseau ni écriture. Chaque paquet doit être soit installé avec exactement les condensats du verrou, soit présent dans le cache et vérifié. Sinon, ils s'arrêtent avant toute modification et indiquent `./control.sh artifacts fetch`.

**Installation, à l'APPLY.** `scripts/gnome/install-fedora45-rpm-extensions.sh` (root) copie chaque fichier du cache dans un dossier privé et vérifie de nouveau cette copie : un fichier du cache remplacé après le dry-run est refusé. DNF5 prépare **une** transaction (`--store`) avec ces fichiers et les dépendances prises dans `fedora` et `updates`. Elle est relue par le moteur du lot 2 (`vrpm_list_stored_transaction`, mode local) : seulement des installations nouvelles, les deux paquets demandés venant des fichiers vérifiés, chaque dépendance venant de `fedora` ou `updates` et signée par la clé Fedora 45 (une autre clé présente dans le trousseau système est refusée). Chaque artefact est scellé, puis la transaction est rejouée sans aucun dépôt (`dnf5 replay`) : DNF ne peut ni choisir une autre version ni télécharger autre chose. Après installation, l'inventaire RPM doit avoir gagné exactement les en-têtes vérifiés, et `fedora45-rpm-extensions.py --verify` contrôle la version, les condensats installés, l'UUID et la déclaration de GNOME 51 dans `metadata.json`.

Refus, tous avant modification (code 12, ou 11 pour une vérification) : paquet absent du cache, copie corrompue ou signée par une autre clé, autre identité, dépendance introuvable, dépendance qui exigerait une mise à jour d'un paquet installé (mettre le système à jour d'abord), autre version déjà installée (aucune rétrogradation ni remplacement silencieux).

**Ce que le cache garantit.** Les fichiers installés sont exactement ceux qui ont été qualifiés, prouvés par leur signature Fedora 45 et leurs condensats au moment même de l'installation ; le dry-run et l'APPLY ne dépendent plus de la présence de ces versions sur les miroirs ; une version plus récente n'est jamais choisie automatiquement.

**Ce qu'il ne garantit pas.** Les dépendances viennent encore des dépôts au moment de l'APPLY : sur une Fedora Workstation à jour, elles sont déjà installées, mais une dépendance absente des miroirs arrête l'APPLY à ce module (refus propre, rien n'est modifié par cette étape). Le cache ne qualifie pas une version : il ne fait que conserver celle du verrou. Les mises à jour système ordinaires peuvent ensuite installer une version plus récente de ces extensions (chemin DNF normal) ; un nouvel APPLY refuse alors cette version non qualifiée tant que le verrou n'est pas requalifié. Le cache n'est pas inclus dans les preuves Live et ne remplace pas la qualification GNOME 51.

**Requalifier une version.** Une nouvelle version passe par une PR qui modifie le verrou : NEVRA, condensats et URL relevés sur le fichier signé officiel (`rpm -qp --qf '%{SHA256HEADER} %{PAYLOADSHA256}'`, `sha256sum`, `rpmkeys -Kv`), laboratoire GNOME 51 en VM (`--lab-testing`), nouveau `gnome_rpms_lock_sha256` dans le profil, puis `./control.sh artifacts fetch` sur le poste. Aucune version n'est acceptée automatiquement.

**Blur my Shell.** Il n'a pas de version qualifiée dans le verrou : `ENABLE_BLUR_MY_SHELL=true` est refusé par le validateur de configuration et par le précontrôle, au lieu d'installer une version non revue. L'activer demande d'abord une requalification.

## Cache des archives d'extensions GNOME

Les quatre archives du tableau précédent suivent les mêmes conventions que le cache des RPM ([ADR 0029](adr/0029-gnome-extension-archive-cache.md)). Rien n'est accepté parce que présent dans le cache : chaque lecture refait la vérification.

**Ce qui est prouvé, et ce qui ne l'est pas.** Ni GNOME Extensions ni la release GitHub de Tiling Assistant ne signent ces ZIP. La seule preuve cryptographique est le SHA-256 du verrou, relevé à la qualification : il fixe les octets. Le reste est de la défense en profondeur ou de la confiance dans la source :

| Contrôle | Nature | Quand |
|---|---|---|
| SHA-256 égal au verrou | preuve cryptographique des octets | fetch, check, dry-run, Gate APPLY (avant et après la confirmation), installation |
| Structure ZIP sûre : pas de chemin absolu, de `..`, de `\`, de doublon, de lien, d'entrée chiffrée, de fichier qui est aussi un dossier ; CRC valides ; au plus 4 096 entrées, 32 Mio par fichier, 64 Mio au total | défense en profondeur | idem |
| `metadata.json` : UUID, `version` égale à la version du verrou, GNOME Shell 51 déclaré ; schéma GSettings déclaré, présent et défini dans son XML | cohérence du contenu | idem |
| Gtk4 DING : gestionnaire `dingManager.js` amont octet pour octet (script dont l'empreinte est dans le profil) | protection DING conservée | idem, et après installation |
| URL de revue égale au `REVIEW_ID` ; API GNOME Extensions : cette version exacte est approuvée (statut 3) pour GNOME 51 ; Tiling Assistant : asset exact du tag `v<VERSION>` du dépôt `ubuntu/Tiling-Assistant` | confiance dans la source, au moment de la qualification | `release-readiness.py` (outil de développement, CI hebdomadaire), jamais à l'installation |

Faits relevés le 16 décembre 2026 : les quatre archives officielles ont exactement le SHA-256 du verrou ; l'API GNOME Extensions déclare Gtk4 DING v148, Show Desktop Button v63 et Vitals v86 approuvées pour GNOME 51 ; les URL de revue redirigent vers `cdn.extensions.gnome.org` (fichier `<uuid>.v<version>.shell-extension.zip`), en HTTPS de bout en bout.

**Emplacement.** `state/artifacts/gnome-extensions/<sha256>.zip` dans le dépôt (ignoré par Git, jamais élagué par la rétention), dossier `0700`, fichiers `0600`, au **compte de bureau** : les extensions s'installent pour cet utilisateur, jamais pour root. Un fichier qui n'est pas au compte, pas privé, un lien ou un fichier corrompu est refusé.

**Remplissage, explicite.** `./control.sh artifacts fetch` (la même commande que pour les RPM) télécharge l'URL exacte du verrou, une seule tentative, HTTPS strict de bout en bout (redirections comprises, TLS 1.2 minimum, `.curlrc` ignoré), taille bornée. L'archive n'est stockée qu'après vérification complète, par un fichier temporaire du cache puis un renommage atomique : aucun fichier partiel ne porte le nom final. Une copie valide est conservée ; une copie invalide est remplacée. `FGC_EXTENSION_ARTIFACT_CACHE`, s'il désigne un dossier absolu, sert de **source hors ligne** pour ce remplissage (`<PRÉFIXE>.zip`, vérifié exactement de la même façon) ; il n'est jamais lu à l'installation.

**Contrôle, en lecture seule.** `./control.sh artifacts check`, le précontrôle des modules `gnome.extensions`, `gnome.telemetry` et `gnome.polish` (donc le dry-run) et la Gate APPLY, avant la confirmation puis de nouveau juste après, refont la vérification sans réseau ni écriture, pour les seules extensions activées par la configuration. Une archive absente ou altérée arrête tout avant le premier module, conserve la preuve du dry-run et indique `./control.sh artifacts fetch`. Contrairement aux RPM, une extension déjà installée ne dispense pas du cache : l'installation exacte se prouve contre l'archive.

**Installation, à l'APPLY.** `scripts/gnome/install-pinned-extension.sh`, lancé par le compte de bureau (refus en root), copie l'archive du cache dans un dossier privé, revérifie cette copie, et n'installe qu'elle : un remplacement du cache après ce point ne peut pas l'atteindre. Si l'arborescence installée est déjà exactement l'archive, rien n'est réinstallé. Sinon l'extension existante est sauvegardée, `gnome-extensions install --force` installe la copie (cette commande décompresse d'abord dans un dossier temporaire et laisse l'extension existante intacte si l'archive est illisible ; `--force` remplace l'arborescence entière), puis l'arborescence installée est comparée octet pour octet à l'archive. Seuls `schemas/gschemas.compiled` et le marqueur `.fedora-gnome-custom-source` peuvent s'y ajouter ; le schéma compilé installé est celui de la compilation stricte des sources qualifiées (paragraphe « Schémas compilés »). En cas d'échec, l'extension précédente est restaurée puis vérifiée, ou rien ne reste installé s'il n'y en avait pas (paragraphe « Copie de récupération »).

**Le marqueur n'est pas une preuve.** `.fedora-gnome-custom-source` décrit l'origine, mais le postcontrôle (`--verify-installed`) compare toujours l'arborescence à l'archive vérifiée du cache : un fichier modifié ou ajouté est détecté même si le marqueur est intact.

**Schémas compilés.** `schemas/gschemas.compiled` n'est pas dans l'archive : il est produit sur le poste. Le contrôle compile, dans un dossier privé et avec `glib-compile-schemas --strict`, les sources XML extraites de l'archive vérifiée, et exige un fichier installé présent et identique octet pour octet (la compilation est reproductible ; vérifié sous Fedora 45, GLib 2.90.1, pour les quatre archives). Le contrôle n'écrit rien dans l'extension. Si les fichiers de l'extension sont exacts mais que le schéma compilé manque ou diffère, l'installateur remplace seulement ce fichier, de façon atomique, sans réinstaller l'extension ; un schéma valide n'est pas touché. Un fichier spécial (FIFO, périphérique), un lien ou un dossier absent de l'archive dans l'arborescence installée est refusé (une archive qualifiée contient toujours son schéma, exigé dès sa vérification).

**Copie de récupération.** Avant de remplacer une extension, l'installateur la copie dans `~/.local/share/fedora-gnome-custom/extension-backups/<uuid>.XXXXXXXX/previous` (hors du dossier des extensions, que GNOME Shell parcourt, et hors du dossier temporaire supprimé à la sortie). Elle n'est supprimée qu'après une installation vérifiée, ou après une restauration prouvée identique à elle. Une interruption gérable pendant le remplacement (`SIGINT`, `SIGTERM`, `SIGHUP`) déclenche la même restauration vérifiée (code 130). Si la restauration échoue, l'installateur le dit, ne prétend pas avoir restauré, garde la copie et indique son emplacement ; une exécution suivante la signale tant qu'elle existe. Un arrêt brutal (`SIGKILL`, coupure de courant) ne peut pas être traité : la copie reste alors sur le disque.

**Maintenance.**

- *Archive retirée en amont* : le cache continue de servir ; un poste sans cache ne peut plus faire de dry-run ni d'APPLY pour cette extension tant qu'elle n'est pas requalifiée (ou désactivée dans la configuration).
- *Cache perdu* (dépôt recloné, dossier `state/` effacé) : `./control.sh artifacts fetch`, tant que l'URL sert les mêmes octets.
- *Nouvelle version publiée* : rien ne change sur le poste. `release-readiness.py --latest` la signale ; la requalification passe par une PR (nouveau verrou, nouveau `extensions_lock_sha256` du profil, laboratoire GNOME 51 en VM), puis `./control.sh artifacts fetch`. Aucune version n'est acceptée automatiquement.
- *Extension installée différente* (modifiée à la main ou par un autre outil) : le postcontrôle du module le signale ; un nouvel APPLY réinstalle exactement l'archive qualifiée.

**Limites.** La confiance dans GNOME Extensions et GitHub porte sur la qualification initiale, pas sur une signature. Le cache ne qualifie rien : il conserve la version du verrou. L'installation hors ligne d'une machine neuve demande toujours un cache rempli au préalable. La comparaison des schémas compilés suppose la même version de `glib-compile-schemas` que pour la compilation installée : si une mise à jour de GLib changeait ses octets, le postcontrôle le signalerait et l'APPLY suivant les recompilerait depuis les sources qualifiées, sans réinstaller l'extension.

**Effet sur le contrat Live ([ADR 0024](adr/0024-live-contract.md)).** Ce lot modifie des fichiers versionnés inclus dans le contrat (`control.sh`, `install.sh`, `lib/`, `modules/gnome/`, `profiles/fedora45/profile.json`, `scripts/`, dont les nouveaux `lib/gnome_extension_cache.sh` et `scripts/gnome/verify-extension-archive.py`) : **l'empreinte du contrat Live change**, et une preuve Live créée avant ce changement est refusée ; il faut refaire le contrôle Live sur la clé. Ce qui est observé ne change pas : aucune observation matérielle ni aucun paramètre Live (`EXPECTED_NVME_COUNT`, `EXPECTED_NVME_MODEL`, `HOST_RELEASE`) n'est ajouté, retiré ou modifié, et les fichiers du contrôle Live lui-même (`diagnostics/live-preflight.sh`, `lib/live_preflight_probe.sh`, `lib/live_validation.py`, `lib/validation_gates.sh`) ne sont pas modifiés ; `control.sh` ne change que dans sa route `artifacts`. `lib/live_contract.exclude` et les protections du contrat ne sont pas modifiés. Le cache lui-même (`state/`, non versionné) n'entre ni dans le contrat ni dans les preuves Live.

## Installation d'un RPM téléchargé directement

Un RPM qui ne vient pas d'un dépôt configuré passe par un seul chemin, `verified_local_rpm_install` (`lib/verified_rpm.sh`, [ADR 0025](adr/0025-verified-rpm-supply-chain.md)). Tout ce qui n'est pas prouvé est refusé :

1. **Téléchargement** : une seule fois, dans un dossier privé `0700` supprimé à chaque sortie. HTTPS uniquement, redirections HTTPS uniquement, TLS 1.2 minimum, taille et durée bornées, URL égale à l'une des URL approuvées. L'URL n'est jamais transmise à DNF ni à rpm.
2. **Signature** : la clé épinglée est lue une seule fois, dans une copie privée scellée (SHA-256) ; seule cette copie est vérifiée puis importée. `rpmkeys -Kv` dans un trousseau isolé qui contient exactement la clé épinglée (empreinte complète), avec `_pkgverify_level all`. Une signature absente, BAD, NOKEY, NOTTRUSTED ou faite par une autre clé est refusée. Une clé présente dans le trousseau système n'est jamais utilisée. Des condensats valides ne prouvent pas l'authenticité : un paquet non signé a lui aussi des condensats « OK ».
3. **Identité et sceau** : nom, epoch, version, release éventuelle et architecture exacts ; SHA-256 du fichier, `SHA256HEADER` et `PAYLOADSHA256` relevés.
4. **Transaction contrôlée avant exécution** : `dnf5 install --store`, sans aucun dépôt ni greffon. Le `transaction.json` produit par DNF5 doit contenir une seule action, `Install` de la NEVRA attendue. Une installation supplémentaire, une suppression (par exemple par `Obsoletes`), une mise à niveau, une rétrogradation ou une dépendance à télécharger sont refusées sans rien modifier.
5. **Exécution** ([ADR 0026](adr/0026-vendor-signer-binding-and-late-key-import.md)) : tout ce qui ne modifie rien passe d'abord (`rpm -i --test` du repli, inventaire, instantané du trousseau système, sceaux du paquet et de la clé) ; un refus à ce stade est le code 12, trousseau intact. La copie de la clé n'est importée ensuite que si une empreinte épinglée manque : une clé déjà présente n'est ni réimportée ni retirée, et le trousseau doit avoir gagné exactement les empreintes manquantes. Un refus après cet import est le **code 15** : la clé reste dans le trousseau (pas de retour arrière qui risquerait de retirer une clé utile), aucun paquet n'est installé. Le fichier est haché de nouveau, puis la transaction stockée est rejouée (`dnf5 replay`, `localpkg_gpgcheck=1`) : DNF5 refuse un fichier substitué ou un système qui a changé depuis la validation, et revérifie la signature.
6. **Contrôle après installation** : l'inventaire RPM d'après doit différer de celui d'avant par la seule ligne attendue (NEVRA et `SHA256HEADER`), et les condensats installés doivent être ceux du sceau ; le trousseau système ne doit pas changer pendant l'exécution. Un écart échoue (code 14) ; l'incident APPLY ouvert par l'APPLY reste ouvert pour revue.

Prérequis : `curl`, `rpm`, `rpmkeys`, `dnf5`, `python3` (lecture du `transaction.json`) et `sha256sum`, présents sur Fedora Workstation. En CI, les conteneurs Fedora minimaux n'ont pas `python3` : `scripts/ci/enable-rpmfusion.sh` l'installe depuis les dépôts Fedora signés avant d'appeler le helper. Un prérequis absent est refusé (code 2) sans rien modifier.

Limite assumée : aucun outil ne prouve **avant** l'exécution que rpm exécutera exactement la transaction validée. Le rejeu sans dépôt et la comparaison exacte d'après installation réduisent l'écart à une détection immédiate.

## Dépôts RPM Fusion

Le module `system.sources` et la CI installent `rpmfusion-free-release` et `rpmfusion-nonfree-release` par le même script, `scripts/packages/install-rpmfusion-release.sh`, depuis `mirrors.rpmfusion.org` puis `download1.rpmfusion.org`, par le chemin vérifié ci-dessus. `mirrors.rpmfusion.org` redirige vers des miroirs tiers imprévisibles : l'authenticité repose sur la signature, pas sur le serveur.

Une tentative qui n'a rien modifié (téléchargement ou vérification refusés) passe à l'URL officielle suivante ; une transaction refusée s'arrête ; un échec en cours d'installation ou un écart d'inventaire s'arrête sans nouvelle tentative.

Les paquets `45-1` déclaraient la dépendance `/usr/share/dnf5/libdnf.conf.d/`, avec une barre oblique finale, que DNF5 5.4.6 ne sait pas résoudre. Pour ce seul cas déclaré, le helper installe avec `rpm -i --nodeps`, après `rpm -i --test`, si DNF5 n'a pas pu résoudre la transaction, si les dépendances sont exactement ce répertoire et `system-release(N)`, et si les deux sont présents. Les paquets `45-2`, publiés au 15 décembre 2026, dépendent de `libdnf5` et passent par DNF5.

Les clés publiques sont versionnées dans `config/keys/`, avec les empreintes publiées sur [rpmfusion.org/keys](https://rpmfusion.org/keys) (clés 2020, valables pour Fedora 33 à 46) :

| Dépôt | Empreinte |
|---|---|
| free (2020) | `E9A4 91A3 DE24 7814 E7E0 67EA E06F 8ECD D651 FF2E` |
| nonfree (2020) | `79BD B88F 9BBF 7391 0FD4 095B 6A2A F961 9484 3C65` |

Vérifié le 2026-12-15 sur Fedora 45 (rpm 6.1.0, dnf5 5.4.6) : `rpmfusion-free-release-45-2` et `rpmfusion-nonfree-release-45-2`, téléchargés depuis `download1.rpmfusion.org`, sont signés par ces clés et s'installent par la transaction stockée. Tests : `tests/test_verified_rpm_f45_behavior.sh` (vrai rpm et DNF5, paquets et clés de fixture) et `tests/test_rpmfusion_release_behavior.sh` (politique du script).

## Dépôts éditeurs : clés épinglées

VS Code, Brave et Tailscale sont installés depuis le dépôt signé de leur éditeur. Le fichier `.repo` ne télécharge plus la clé : il désigne une clé locale (`gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-fgc-…`). `config/keys/vendor-keys.tsv` donne pour chaque dépôt la clé versionnée et l'ensemble exact des empreintes approuvées. `scripts/packages/install-vendor-repo.sh` vérifie cet ensemble dans un trousseau isolé, installe la clé puis le fichier `.repo` ; DNF importe la clé au premier usage, depuis ce fichier local seulement. `gpgcheck=1` est conservé partout, et `repo_gpgcheck=1` pour Tailscale. Le precheck des modules `applications.professional` et `remote.network` fait la même vérification avant toute modification.

| Dépôt (`repo_id`) | Empreinte(s) approuvée(s) | Source officielle | Recoupement |
|---|---|---|---|
| `code` (VS Code) | `BC528686B50D79E339D3721CEB3E94ADBE1229CF` | `packages.microsoft.com/keys/microsoft.asc` | Listée sur learn.microsoft.com (Linux packages) ; signe `code-1.150.0` du dépôt `yumrepos/vscode`. La clé `microsoft-2025.asc` (`AA86 F75E…`) ne signe pas ce dépôt : `NOKEY`. |
| `brave-browser` | `DBF1A116C220B8C7164F98230686B78420038257`, `47D32A74E9A9E013A4B4926C68D513D36A73CD96`, `B2A3DCA350E67256740DF904DE4EC67BE4B0DCA0` | `brave-browser-rpm-release.s3.brave.com/brave-core.asc` | Les trois clés du canal Release publiées sur brave.com/signing-keys sont identiques ; `DBF1 A116…` signe `brave-browser-1.101.63`. |
| `tailscale-stable` | `2596A99EAAB33821893C0A79458CA832957F5868` | `pkgs.tailscale.com/stable/fedora/repo.gpg` | Même clé servie pour CentOS, Debian et Ubuntu ; elle signe `repomd.xml` et `tailscale-1.106.6`. Tailscale ne publie pas l'empreinte dans sa documentation. |

Qualification du 2026-12-15, sur Fedora 45 (rpm 6.1.0) : téléchargement HTTPS des fichiers officiels (fins de ligne du fichier Brave, servi en CRLF, ramenées à LF dans le dépôt, sans effet sur les clés), empreintes complètes relevées, signature d'en-tête du paquet le plus récent de chaque dépôt vérifiée avec la seule clé épinglée. `tests/test_vendor_keys_contract.sh` recalcule les empreintes avec gpg ; `tests/test_vendor_keys_f45_behavior.sh` prouve les refus.

### Installation initiale d'un paquet éditeur : signataire lié au dépôt

DNF vérifie les signatures avec le trousseau **global** du système : `gpgkey=` désigne seulement la clé à importer en cas de `NOKEY`. Vérifié sous Fedora 45 (rpm 6.1.0, dnf5 5.4.6) : un paquet du dépôt de fixture signé par une autre clé est refusé si cette clé est absente, mais **installé** si elle est déjà dans le trousseau système pour une autre raison. Les modules installent donc VS Code, Brave et Tailscale par `scripts/packages/install-vendor-package.sh DÉPÔT PAQUET` (`verified_vendor_rpm_install`, [ADR 0026](adr/0026-vendor-signer-binding-and-late-key-import.md)) :

1. DNF5 résout l'installation et télécharge tous les artefacts (`dnf5 install --store`), sans rien installer ni toucher au trousseau.
2. Le `transaction.json` ne contient que des installations neuves : le paquet demandé, venant du dépôt attendu, et ses dépendances. Suppression, mise à niveau, remplacement ou dépendance faible sont refusés.
3. Chaque artefact correspond à son entrée (NEVRA lue dans l'en-tête). Chaque artefact d'un dépôt éditeur vient du dépôt demandé et est signé par une clé de l'ensemble approuvé de ce dépôt, vérifié dans un trousseau isolé : une autre clé, même présente dans le trousseau système, est refusée (`NOKEY`).
4. Chaque artefact est scellé, la clé passe par la même porte que ci-dessus, puis la transaction stockée est rejouée **sans aucun dépôt** : ce sont exactement les fichiers vérifiés qui sont installés. L'inventaire doit avoir gagné exactement leurs en-têtes.

5. Après installation, le trousseau système ne perd aucune clé et ne gagne que celles déclarées dans `config/keys/vendor-scriptlet-keys.tsv` pour ce dépôt et un paquet de la transaction ; sinon c'est le code 14.

**Clés ajoutées par `brave-keyring`.** Ce paquet officiel, dépendance de `brave-browser`, lance en tâche de fond un script (`brave-key-updater`, jusqu'à dix minutes) qui importe les clés Brave des canaux Release, Beta et Nightly, et retire les anciennes clés `c2d4e821`. Les trois clés Beta et Nightly (`56F49901…CDCB`, `8C1F16AB…1F1F`, `B721E073…5CCF`, empreintes complètes dans la table) sont donc déclarées, avec leur source officielle (https://brave.com/signing-keys/) et leur date de qualification. Elles élargissent la confiance du trousseau global, comme une installation DNF ordinaire de Brave, mais n'entrent pas dans l'ensemble approuvé du dépôt. Le contrôle ne voit que ce que le script a fait avant la fin de l'installation.

Garanties obtenues, pour cette première installation : origine attendue, identité exacte de l'artefact choisi par DNF, signature par une empreinte approuvée pour cet éditeur, installation de l'artefact vérifié. Les dépendances venant des dépôts Fedora restent vérifiées par DNF avec le trousseau système. Un paquet déjà installé n'est pas touché.

**Limite : les mises à jour ordinaires.** `dnf upgrade` et les mises à jour automatiques suivent le chemin DNF normal : un paquet éditeur signé par n'importe quelle clé du trousseau système y serait accepté. Lier le signataire à chaque mise à jour demanderait un greffon DNF ou un autre cycle de mise à jour, hors du périmètre du lot 2. La surveillance hebdomadaire ci-dessous réduit ce risque sans le supprimer.

Le préflight Fedora 45 installe réellement les trois paquets officiels par ce chemin. `scripts/ci/check-vendor-signers.sh`, chaque semaine, compare la clé publiée par chaque éditeur et le signataire de son paquet le plus récent aux empreintes approuvées. Une différence n'est jamais acceptée automatiquement.

### Requalifier une clé éditeur

Un refus cite le dépôt, l'empreinte attendue, l'empreinte observée et demande une requalification. Avant de modifier `config/keys/` :

1. Obtenir la nouvelle clé depuis la source officielle de l'éditeur, en HTTPS.
2. Relever l'empreinte complète de chaque clé du fichier.
3. La recouper avec une autre publication officielle de l'éditeur (page de documentation, annonce de rotation).
4. Vérifier qu'elle signe réellement un paquet du dépôt utilisé (`scripts/ci/check-vendor-signers.sh`).
5. Mettre à jour dans le même commit le fichier de clé, `config/keys/vendor-keys.tsv` (empreintes et date) et le tableau ci-dessus, avec la source et la date.

## Applications de l'hôte

`manifests/application-provenance.tsv` donne la classe de confiance de chaque application : dépôt Fedora, dépôt éditeur signé (VS Code, Brave) ou Flathub. Une application Flathub publiée par la communauté n'est jamais présentée comme officielle.

Le dépôt Flathub est le dépôt système `flathub`, ajouté depuis le descripteur officiel `https://dl.flathub.org/repo/flathub.flatpakrepo`. Le module `system.sources` l'active aussi explicitement : refuser les « dépôts tiers » au premier démarrage de Fedora laisse un dépôt `flathub` désactivé, que l'ajout conditionnel ne modifie pas. Après l'APPLY, le module exige un seul dépôt `flathub` actif, à l'adresse officielle et avec vérification GPG.

Une entrée classée `community-unverified` n'est installable que si son identifiant figure aussi dans `UNVERIFIED_FLATHUB_ALLOWLIST`. Cette liste fait de l'exception une décision versionnée et testable, et non une simple note. La résolution des identifiants Flathub est contrôlée en CI ; la provenance est revue à chaque release.

## Image Rocky Linux Cloud

La création de `rocky-devops` n'accepte pas une image locale sur son seul nom. L'image est conservée avec sa liste d'empreintes signée :

```text
Rocky-10-GenericCloud-Base-10.3-20261112.0.x86_64.qcow2
CHECKSUM
CHECKSUM.asc
```

Les deux fichiers de contrôle sont publiés sous les noms `<nom-image>.CHECKSUM` et `<nom-image>.CHECKSUM.asc` ; les renommer localement sans modifier leur contenu.

`scripts/kvm/verify_rocky_cloud_image.sh` :

1. part de l'empreinte de la clé Rocky Linux épinglée dans le script ;
2. importe une clé locale fournie explicitement, ou la télécharge en HTTPS depuis dl.rockylinux.org ;
3. vérifie que l'empreinte importée est exactement celle attendue ;
4. vérifie la signature de `CHECKSUM` par la clé de production Rocky 10 (une sous-clé de signature valide est acceptée) ;
5. exige une seule ligne associant le nom versionné à un SHA-256, et compare l'image.

`scripts/kvm/create_rocky_devops_vm.sh` exige `--cloud-image /chemin/image.qcow2` et appelle ce contrôle avant de créer le moindre disque. `CHECKSUM` et `CHECKSUM.asc` doivent accompagner l'image ; `--sha256sums` et `--signature` permettent d'indiquer d'autres chemins. Cette vérification ne peut pas être désactivée. Le laboratoire Rocky de la CI utilise lui aussi une liste signée.

## Outils de la VM Rocky DevOps

- `kubectl` vient de `pkgs.k8s.io`, limité à la branche `v1.37` ; les correctifs de cette branche sont acceptés.
- kind, Minikube, Helm, yq, K9s, kubectx et kubens ont une version et un SHA-256 versionnés dans `guest/rocky-devops/bootstrap-devops.sh`. L'empreinte n'est jamais lue à côté du binaire : un serveur qui changerait à la fois le binaire et son empreinte serait refusé. Le choix de l'archive officielle conserve un couple version/empreinte vérifié.
- AWS CLI v2 est téléchargé avec sa signature détachée, vérifiée par la clé AWS dont l'empreinte est versionnée.

Les versions sont dans l'[inventaire](SOFTWARE_INVENTORY.md#23-outils-hors-paquets-versions-épinglées).

## Accès distant (optionnel)

Rien n'est installé sans `REMOTE_ENABLE="true"`.

- **Tailscale** : dépôt éditeur `pkgs.tailscale.com`, défini dans `config/repos/tailscale.repo`. Les métadonnées et les paquets sont vérifiés (`repo_gpgcheck=1` et `gpgcheck=1`) par la clé épinglée (voir [Dépôts éditeurs](#dépôts-éditeurs--clés-épinglées)).
- **Sunshine** : COPR `lizardbyte/stable` du projet amont, seulement avec `REMOTE_SUNSHINE_ENABLE="true"`. Même classe de confiance que le COPR du noyau ; la valeur est contrainte par `config/schema-enums.tsv`.
- Aucun port exposé à Internet.

## Mises à jour

- RPM Fedora : téléchargement automatique autorisé ; installation et redémarrage automatiques interdits.
- Flatpak : mise à jour volontaire avec `./control.sh update flatpak` (ou `flatpak update` directement). Le projet ne crée aucun timer de mise à jour Flatpak. **GNOME Logiciels reste un catalogue d'installation mais ses fonctions de mise à jour sont verrouillées**, pour éviter une voie parallèle. Voir la [politique de maintenance](DESKTOP_LIFECYCLE.md#gnome-logiciels).

## Ce que la CI apporte

Les prétests de paquets, d'intégration de l'hôte et de la VM Rocky sont rejoués chaque semaine. Ils détectent la disparition d'un dépôt, un changement de clé ou de signature, un identifiant Flathub disparu, une release externe incompatible et une rupture du bootstrap.

La CI complète la provenance ; elle ne remplace ni la qualification du matériel ni la responsabilité de l'opérateur sur les médias qu'il fournit lui-même.
