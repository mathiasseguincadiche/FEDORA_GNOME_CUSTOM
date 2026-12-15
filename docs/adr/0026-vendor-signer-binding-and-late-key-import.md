# ADR 0026 — Le signataire d'un paquet éditeur est lié à son dépôt ; la clé épinglée est importée en dernier

**Statut : accepté** — complète l'[ADR 0025](0025-verified-rpm-supply-chain.md), à la suite de la contre-expertise du lot 2 (constats R-01 et R-02), décembre 2026.

## Contexte

- **R-01.** `verified_local_rpm_install` vérifiait la clé épinglée dans un trousseau isolé, mais `rpmkeys --import` relisait ensuite le fichier d'origine : un fichier remplacé entre les deux aurait été importé sans contrôle. L'import précédait aussi `rpm -i --test` (repli), la lecture de l'inventaire et le dernier contrôle du sceau. Un échec de ces étapes laissait la clé dans le trousseau système, alors que le code 12 annonce un refus avant toute modification de ce trousseau.
- **R-02.** Les fichiers `.repo` désignent une clé locale épinglée (`gpgkey=file://…`). Sous Fedora 45 (rpm 6.1.0, dnf5 5.4.6), l'expérience a donné deux résultats :
  - **Clé absente du trousseau.** Avec un dépôt de fixture qui désigne la clé A et un paquet signé par une clé B, DNF importe A puis refuse le paquet (« Import of the key didn't help, wrong key? »).
  - **Clé B déjà dans le trousseau système**, pour n'importe quelle raison : **DNF installe le paquet**. Le trousseau de rpm est global : `gpgkey=` n'indique que la clé à importer en cas de `NOKEY` ; il ne lie pas le dépôt à son signataire.

  La surveillance des signataires en CI ne garantit pas que le paquet choisi pendant l'APPLY est celui qu'elle a vu.

## Décision

**Clé épinglée (R-01)**

1. La clé est lue une seule fois, dans une **copie privée scellée** (SHA-256) du dossier de travail. Seule cette copie est vérifiée et importée ; le sceau est contrôlé juste avant l'import.
2. Tout ce qui ne modifie pas le système passe **avant** l'import :
   - `rpm -i --test` du repli, au niveau `digest` : la signature est déjà prouvée dans le trousseau isolé ;
   - l'inventaire RPM ;
   - l'instantané du trousseau système ;
   - les sceaux du paquet et de la clé.

   Un refus à ce stade est le code 12, et le trousseau est intact.
3. L'import passe par une seule porte, `vrpm_key_gate`.
   - La copie n'est importée que si une empreinte épinglée manque.
   - Les clés déjà présentes ne sont ni réimportées ni retirées.
   - Le trousseau doit ensuite avoir gagné exactement les empreintes manquantes, sans en perdre aucune.
4. Un refus après l'import porte un **nouveau code, 15** : clé ajoutée au trousseau, ou import qui a pu le modifier, sans aucun paquet installé. Le message le dit, et la clé est conservée : aucun retour arrière qui risquerait de retirer une clé dont le système dépend. Si la clé était déjà présente, le même refus reste au code 12.
5. L'inventaire de paquets exclut les en-têtes `gpg-pubkey`, que le trousseau suit à part. Le trousseau doit rester identique pendant l'exécution, sinon c'est le code 14.
6. `install-vendor-repo.sh` applique le même principe : il prend d'abord la copie, la vérifie, installe cette copie, puis contrôle que le fichier installé lui est identique, octet par octet.

**Paquets éditeurs (R-02)** : `verified_vendor_rpm_install`, via `scripts/packages/install-vendor-package.sh DÉPÔT PAQUET`, pour la première installation de VS Code, Brave et Tailscale.

1. DNF5 résout l'installation et **télécharge tous les artefacts** (`dnf5 install --store`). Rien n'est installé et le trousseau n'est pas touché, ce qui a été vérifié.
2. `transaction.json` est lu de façon structurée et ne doit contenir que des installations neuves :
   - exactement un paquet demandé (`User`), venant du dépôt attendu et portant le nom attendu ;
   - les autres paquets en dépendance (`Dependency`) ;
   - toute suppression, mise à niveau, rétrogradation, réinstallation, tout remplacement ou dépendance faible est refusé.
3. Chaque artefact doit correspondre à son entrée : NEVRA lue dans l'en-tête. Chaque artefact d'un dépôt éditeur doit :
   - venir du dépôt demandé ; une dépendance tirée d'un autre dépôt éditeur est refusée ;
   - être signé par une clé de **l'ensemble approuvé de ce dépôt** (les trois clés de Brave, par exemple), vérifié dans un trousseau isolé qui ne contient que cet ensemble.

   Une autre clé, même déjà approuvée dans le trousseau système, donne `NOKEY` et un refus.
4. Chaque artefact est scellé. La même porte de clé s'applique, puis la transaction stockée est **rejouée sans aucun dépôt** (`dnf5 replay`) : ce sont exactement les fichiers vérifiés qui sont installés.
5. Après installation, l'inventaire doit avoir gagné exactement les en-têtes (`SHA256HEADER`) des artefacts de la transaction, sans rien perdre. Le paquet demandé doit porter les condensats de l'artefact vérifié.
6. Un paquet déjà installé n'est pas touché.
7. Après installation, le trousseau système ne doit perdre aucune clé. Il ne peut gagner que les clés **déclarées et qualifiées** dans `config/keys/vendor-scriptlet-keys.tsv` pour ce dépôt et pour un paquet de la transaction vérifiée, sinon c'est le code 14. Les clés tolérées sont journalisées.

**Clés ajoutées par un paquet éditeur lui-même.** Le préflight Fedora 45 a montré que le paquet officiel `brave-keyring`, dépendance de `brave-browser` signée par une clé Brave approuvée, lance en tâche de fond (`timeout 10m`, asynchrone) `brave-key-updater`. Ce script importe dans le trousseau système toutes les clés `/etc/pki/rpm-gpg/RPM-GPG-KEY-brave*` : les trois clés Release déjà approuvées, et les trois clés des canaux Beta et Nightly (`56F49901AB19BAF099A95A76C3DE1DD4F661CDCB`, `8C1F16AB24DF8F75C1CF56595929A141E0E87F1F`, `B721E073B7EF8E56ACC6B23ECBC67D2399225CCF`). Il retire aussi les anciennes clés `gpg-pubkey-c2d4e821-*`. Ces trois empreintes ont été recoupées le 2026-12-15 sur https://brave.com/signing-keys/, section « Linux Package Repositories - Beta and Nightly Channels ».

Décision : ces trois clés, et elles seules, sont tolérées après l'installation de `brave-keyring` depuis le dépôt `brave-browser`. Elles élargissent la confiance du trousseau **global**, exactement comme le faisait une installation DNF ordinaire de Brave avant cette PR ; elles n'entrent pas dans l'ensemble approuvé du dépôt `brave-browser`, et l'installation initiale vérifiée continue de refuser un paquet signé par elles. Toute autre clé ajoutée, ou toute clé retirée, reste une divergence.

## Options écartées

- **Restreindre DNF avec `--repo`** : cela fixe l'origine, pas le signataire.
- **Vérifier en amont un paquet de référence, puis laisser DNF en choisir un** : DNF peut sélectionner un autre artefact, d'une autre version ou d'un autre dépôt.
- **Un trousseau rpm propre à chaque dépôt pour l'installation** : rpm n'en connaît qu'un. Le trousseau isolé ne sert qu'à vérifier ; l'installation rejoue des fichiers déjà vérifiés.
- **Refuser Brave tant que `brave-keyring` modifie le trousseau** : le paquet officiel de Brave ne s'installerait plus du tout par ce chemin.
- **Installer `brave-browser` sans `brave-keyring`** (`--exclude`) : c'est une dépendance déclarée ; la contourner changerait la transaction choisie par l'éditeur.
- **Tolérer toute clé ajoutée par un paquet éditeur** : le contrôle du trousseau n'aurait plus d'objet.
- **Retirer la clé après un échec tardif** : le retrait d'une clé peut casser d'autres dépôts. Le code 15 le signale à l'opérateur.

## Conséquences

- La première installation d'un paquet éditeur installe un artefact choisi par DNF, venant du dépôt attendu et signé par une clé approuvée pour ce dépôt. Les dépendances venant des dépôts Fedora sont vérifiées par DNF contre le trousseau système, comme toute installation ordinaire. Elles sont aussi scellées et comptées dans l'inventaire.
- **Limite résiduelle : les mises à jour ordinaires** (`dnf upgrade`, mises à jour automatiques) suivent le chemin DNF normal. Un paquet signé par n'importe quelle clé du trousseau système y serait accepté. Lier le signataire à chaque mise à jour demanderait un greffon DNF ou un remplacement du cycle de mise à jour : c'est hors du périmètre du lot 2. Cette limite est consignée dans le guide de la chaîne d'approvisionnement. La surveillance hebdomadaire des signataires la réduit sans la supprimer.
- **Limite : le script de `brave-keyring` est asynchrone.** Le contrôle final voit ce qu'il a déjà fait ; il peut encore importer ses clés, ou retirer les anciennes clés `c2d4e821`, jusqu'à dix minutes après. Ce qui arrive après le contrôle n'est pas vérifié. Après l'installation, le trousseau global fait confiance aux clés Beta et Nightly de Brave, comme avant cette PR.
- Les paquets venant des dépôts Fedora ou RPM Fusion ne sont pas liés à un signataire par ce mécanisme.
- Les appelants arrêtent sans réessayer sur 13, 14 et 15.
- Tests sur Fedora 45 réel :
  - `tests/test_verified_rpm_f45_behavior.sh`, section « key copy, key gate and error classification » ;
  - `tests/test_vendor_keys_f45_behavior.sh`, avec la preuve expérimentale de R-02 et les refus ;
  - contrat statique : `tests/test_vendor_keys_contract.sh` ;
  - installation réelle des trois paquets officiels dans le préflight Fedora 45.
