# ADR 0025 — Un RPM téléchargé directement s'installe par un seul chemin vérifié ; les clés éditeurs sont épinglées

**Statut : accepté** — lot 2 du plan consolidé, validé par le propriétaire en décembre 2026.

## Contexte

- Les paquets `rpmfusion-free-release` et `rpmfusion-nonfree-release` s'installaient par `dnf install URL`. DNF5 ne vérifie pas la signature d'un paquet installé depuis la ligne de commande (`localpkg_gpgcheck=0` sur Fedora 45) : l'authenticité reposait sur le seul HTTPS d'un miroir. `mirrors.rpmfusion.org` redirige vers des miroirs tiers imprévisibles.
- Le repli `rpm -i --nodeps` contrôlait la signature après avoir importé la clé dans le trousseau système, et son contrôle par identifiant de clé ne prouvait pas l'empreinte complète.
- Les dépôts VS Code, Brave et Tailscale déclaraient `gpgkey=https://…` : DNF importait au premier usage la clé servie ce jour-là, sans empreinte attendue. Une rotation ou une substitution côté serveur passait inaperçue.
- `RUN_ID` nomme `logs/<RUN_ID>/`, des rapports et `state/preapply-staging/<RUN_ID>`, supprimé par `rm -rf`. Il était repris tel quel de l'environnement ; seule la gestion des incidents le validait, avec une règle plus large.

## Décision

**Installation d'un RPM local vérifié** (`lib/verified_rpm.sh`, `verified_local_rpm_install`), refus par défaut :

1. Un seul téléchargement par tentative, dans un dossier privé `0700` supprimé à chaque sortie : HTTPS uniquement, redirections HTTPS uniquement, TLS 1.2 minimum, taille et durée bornées, URL comparée à une liste exacte, `.curlrc` ignoré. L'URL n'est jamais transmise à DNF ni à rpm.
2. Signature vérifiée par `rpmkeys -Kv` dans un **trousseau isolé** (`--dbpath` temporaire) qui contient exactement la clé épinglée, empreinte complète comprise, avec `_pkgverify_level all`. BAD, NOKEY, NOTTRUSTED, une signature absente ou un autre signataire sont refusés. Des condensats valides ne suffisent jamais.
3. Identité exacte (nom, epoch, version, release éventuelle, architecture) et sceau : SHA-256 du fichier, `SHA256HEADER`, `PAYLOADSHA256` (algorithme SHA-256). Ni MD5 ni `SIGMD5`.
4. **Transaction stockée** : `dnf5 install --store` sans aucun dépôt ni greffon. Le `transaction.json` produit par DNF5 doit contenir une seule entrée : `Install` de la NEVRA attendue, raison `User`, origine ligne de commande. Aucune sortie texte localisée n'est analysée.
5. Seulement ensuite, la clé épinglée entre dans le trousseau système. Le fichier scellé est haché de nouveau, puis la transaction stockée est rejouée (`dnf5 replay`, sans `--ignore-extras` ni `--ignore-installed`) avec `localpkg_gpgcheck=1` : DNF5 revérifie lui-même la signature du fichier qu'il installe.
6. Après installation : l'inventaire RPM (`NEVRA` et `SHA256HEADER`) doit différer de l'inventaire d'avant par la seule ligne attendue, et le paquet installé doit porter les condensats du sceau. Un écart rend le code 14 ; un échec en cours d'exécution, le code 13. Le module échoue et l'incident APPLY ouvert reste ouvert pour revue.
7. Repli `rpm -i --nodeps` : seulement si l'appelant déclare la liste exacte des dépendances tolérées, que DNF5 n'a pas pu résoudre la transaction, que les dépendances du paquet sont exactement cette liste et que chacune est présente. Il passe par `rpm -i --test`, puis par les mêmes contrôles d'inventaire. RPM Fusion le déclare pour son seul cas connu : `/usr/share/dnf5/libdnf.conf.d/` (avec la barre oblique finale) et `system-release(N)`.

**Clés éditeurs épinglées** (`config/keys/vendor-keys.tsv`, `lib/vendor_keys.sh`) : chaque dépôt tiers a une clé versionnée et l'ensemble exact des empreintes approuvées. `scripts/packages/install-vendor-repo.sh` vérifie l'ensemble, installe la clé dans `/etc/pki/rpm-gpg/RPM-GPG-KEY-fgc-*`, puis le fichier `.repo`, qui ne contient que `gpgkey=file://…`. `gpgcheck`, et `repo_gpgcheck` pour Tailscale, sont conservés. Toute différence (rotation, clé ajoutée ou retirée, fichier illisible) échoue en citant le dépôt, l'empreinte attendue, l'empreinte observée et la requalification nécessaire. Le préflight hebdomadaire Fedora 45 compare aussi la clé publiée et le signataire du paquet le plus récent de chaque dépôt.

**`RUN_ID`** (`lib/run_id.sh`) : une seule règle, `^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$` sans `..`, appliquée par `logging_init` avant le premier chemin, par les incidents APPLY et par le lecteur d'audit de la CI. Absent : valeur générée. Défini mais vide : refusé.

## Options écartées

- **`dnf install URL` avec `localpkg_gpgcheck=1`** : DNF5 télécharge alors lui-même, suit les redirections, et vérifie contre le trousseau système entier, Fedora comprise. Ni l'empreinte du signataire ni l'absence de re-téléchargement ne seraient prouvées.
- **Simulation (`--assumeno`) puis nouvelle résolution** : rien ne garantit que la seconde résolution produise la même transaction, et il faudrait analyser du texte localisé. La transaction stockée puis rejouée, sans aucun dépôt, ferme cet écart ; l'inventaire d'après installation constate ce qui a réellement été exécuté.
- **Épingler seulement la clé qui signe aujourd'hui les paquets Brave** : le fichier officiel publie trois clés, recoupées sur brave.com/signing-keys. Épingler l'ensemble publié suit la rotation annoncée par l'éditeur sans l'accepter en silence : toute clé hors de l'ensemble est refusée.
- **`microsoft-2025.asc` pour VS Code** : les paquets du dépôt `yumrepos/vscode` sont signés aujourd'hui par `BC52 8686…` ; la clé 2025 les rend `NOKEY`.
- **`chattr +i` sur le fichier vérifié** : non nécessaire. Le dossier est privé à root, le fichier est haché de nouveau juste avant l'exécution et DNF5 revérifie la signature.

## Conséquences

- Les propriétés prouvées sont : authenticité par la clé épinglée, identité exacte, absence de re-téléchargement, transaction validée sans dépôt ni dépendance extérieure, et résultat constaté après coup. Une transaction RPM ne peut pas être prouvée identique **avant** son exécution : l'écart éventuel est détecté immédiatement après, et signalé par l'incident APPLY.
- Le helper n'installe qu'un paquet absent, sans dépendance à télécharger. Une future utilisation (lot 4) qui aurait besoin de dépendances devra l'étendre explicitement.
- Une rotation de clé d'un éditeur bloque l'installation et le préflight hebdomadaire jusqu'à la requalification de la clé ([chaîne d'approvisionnement](../SUPPLY_CHAIN.md#requalifier-une-clé-éditeur)).
- Les nouveaux fichiers (`lib/verified_rpm.sh`, `lib/vendor_keys.sh`, `lib/run_id.sh`, `config/keys/*`, `scripts/packages/install-vendor-repo.sh`) font partie du contrat Live ([ADR 0024](0024-live-contract.md)) : une preuve Live antérieure doit être refaite.
- Les tests de la CI utilisent des paquets et des clés de fixture générés dans un conteneur Fedora 45 ; ils prouvent les refus du helper, pas l'authenticité d'un paquet officiel. Les paquets officiels sont vérifiés par l'amorçage RPM Fusion et par le préflight des dépôts éditeurs, qui utilisent les clés réelles.
