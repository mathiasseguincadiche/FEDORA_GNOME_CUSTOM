# ADR 0028 — Les RPM qualifiés des extensions GNOME s'installent depuis un cache local vérifié

**Statut : accepté** — lot 4 du plan de finalisation, décembre 2026. Réutilise le moteur de l'[ADR 0025](0025-verified-rpm-supply-chain.md) et le principe de rejeu de l'[ADR 0026](0026-vendor-signer-binding-and-late-key-import.md).

## Contexte

Dash to Dock (`110-1.fc45`) et AppIndicator (`66-1.fc45`) sont installés à la version exacte de `profiles/fedora45/gnome-rpms.json`. Fedora retire une mise à jour de ses miroirs dès qu'une version plus récente est publiée : le 15 décembre 2026, le dépôt `releases` publiait encore `105-2` et `64-2`, et seul `updates` publiait les versions qualifiées.

Jusqu'ici, le dry-run et la Gate APPLY vérifiaient par `repoquery` que ces versions étaient encore publiées, puis le module installait par `dnf install NOM-VERSION` depuis les dépôts. Trois faiblesses :

- un retrait de Fedora bloquait le dry-run ou l'APPLY sans recours, alors que le fichier signé existe encore sur Koji ;
- entre la vérification et l'installation, DNF résolvait de nouveau et téléchargeait : ce qui était installé n'était pas prouvé identique à ce qui avait été vérifié ;
- DNF accepte un paquet signé par n'importe quelle clé du trousseau système (constat R-02 du lot 2).

Faits relevés sous Fedora 45 réel (rpm 6.1, dnf5 5.4.6) : les deux RPM sont signés par la clé primaire Fedora 45 (`4F50 A611 … F577 861E`) ; la copie signée de Koji (`data/signed/f577861e/`) est identique, octet pour octet, au fichier des miroirs ; leurs dépendances (`gnome-shell-extension-common`, `libdbusmenu-gtk3`, `libappindicator-gtk3`, `gnome-shell`) viennent de `fedora` et `updates`, déjà installées sur une Workstation GNOME 51.

## Décision

1. **Verrou enrichi (schéma 2)** : NEVRA, epoch, architecture, SHA-256 du fichier signé, `SHA256HEADER`, `PAYLOADSHA256`, empreinte de la clé Fedora 45 (égale à celle du profil) et URL HTTPS de secours vers la copie signée de Koji.
2. **Cache local** `state/artifacts/gnome-rpms/<sha256>.rpm` (dossier `0700`, fichiers `0600`), adressé par contenu. Le remplir est une commande explicite, `./control.sh artifacts fetch` : NEVRA exacte depuis `fedora`/`updates`, sinon l'URL de secours ; stockage atomique seulement après vérification complète. Aucun binaire RPM n'entre dans Git.
3. **Aucune confiance dans le cache** : le dry-run, la Gate APPLY (avant puis juste après la confirmation, avant tout module) et l'installation revérifient chaque fichier (SHA-256, identité, condensats, signature dans un trousseau isolé ne contenant que la clé Fedora 45). L'installation vérifie une copie privée, pas le fichier du cache.
4. **Une transaction exacte** : `dnf5 install --store` avec les fichiers vérifiés et les dépendances de `fedora`/`updates`, relue par `vrpm_list_stored_transaction` étendu d'un mode local (les paquets demandés viennent exactement des fichiers vérifiés, les dépendances d'un dépôt) ; chaque dépendance doit être signée par la clé Fedora 45 ; installations nouvelles uniquement ; rejeu sans dépôt ; inventaire et condensats contrôlés après installation.
5. **Pas de remplacement** : une version installée identique au verrou est acceptée telle quelle ; toute autre version installée est refusée. Le cache ne choisit jamais une version plus récente.
6. **Blur my Shell** : sans version qualifiée dans le verrou, `ENABLE_BLUR_MY_SHELL=true` est refusé par le validateur et le précontrôle ; son installation non versionnée est supprimée.
7. Le mode `--lab-testing` (VM QEMU seulement, `updates-testing`) et `--stable-check` (promotion du profil) sont conservés. Pour un profil promu, le laboratoire GNOME et le préflight Fedora 45 suivent le chemin de production (`--fetch`, puis installation depuis le cache) ; `--lab-testing` ne sert qu'à qualifier des candidats d'un profil `pending`.

## Options écartées

- **Garder la vérification `repoquery` seule** : ne résout ni le retrait des miroirs ni la résolution entre vérification et installation.
- **Versionner les RPM dans Git** : binaires dans l'historique, contraire à la règle du dépôt.
- **Mettre aussi les dépendances en cache** : il faudrait figer une partie de GNOME Shell, alors qu'elles sont déjà installées sur la cible et signées par la même clé. Gestionnaire d'artefacts disproportionné.
- **`verified_local_rpm_install` tel quel** : il refuse toute dépendance à télécharger ; le repli `--nodeps` serait un affaiblissement.
- **Verrouiller ces paquets contre les mises à jour système (versionlock)** : change le cycle de mise à jour ordinaire, hors du périmètre du lot.
- **Cache d'archives GNOME Extensions, EDID et surveillance d'affichage** : listés au lot 4 du plan consolidé, reportés par décision du propriétaire à une PR distincte avant la Live.

## Conséquences

- Le dry-run et l'APPLY ne dépendent plus de la présence des versions qualifiées sur les miroirs ; une seule commande réseau, explicite, prépare le poste.
- Les fichiers installés sont prouvés identiques aux fichiers qualifiés au moment de l'installation.
- Les dépendances restent résolues à l'APPLY : une dépendance absente des miroirs ou qui exigerait la mise à jour d'un paquet installé arrête ce module avant modification.
- Les mises à jour système ordinaires peuvent installer plus tard une version plus récente : un nouvel APPLY la refuse tant que le verrou n'est pas requalifié (même résultat qu'avant ce lot, désormais signalé dès le dry-run).
- Changer de version demande une PR sur le verrou, une qualification GNOME 51 en VM et un nouveau `gnome_rpms_lock_sha256` dans le profil promu.
