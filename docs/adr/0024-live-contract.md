# ADR 0024 — La preuve Live est liée au contrat Live, pas au commit

**Statut : accepté** — plan consolidé validé par le propriétaire en décembre 2026. Complète l'[ADR 0019](0019-native-live-usb-validation.md).

## Contexte

Depuis l'[ADR 0019](0019-native-live-usb-validation.md), la preuve Live (schéma 2) est liée au SHA exact du commit. Tout commit ultérieur, y compris une correction de documentation ou de test, oblige à redémarrer sur la clé Live et à refaire les seize observations, alors que rien de ce qui a été observé n'a changé. Inversement, ce lien ne couvrait pas tout ce qui influence le contrôle Live : un `config/local.conf` du système installé pouvait changer le modèle de SSD attendu sans invalider la preuve, et des variables de test (`HARDWARE_SYSFS_ROOT`, `DRM_SYSFS_ROOT`, `FEDORA_OS_RELEASE_FILE`) pouvaient détourner les lectures du matériel.

## Décision

- La preuve passe au **schéma 3**. Les preuves de schéma 2 sont refusées avec un message qui demande une nouvelle qualification Live.
- Elle est liée au **contrat Live** : l'empreinte SHA-256 de `git ls-tree -r --full-tree HEAD` (mode, type, objet, chemin), triée, sans les chemins listés dans [`lib/live_contract.exclude`](../../lib/live_contract.exclude). La liste est fermée par défaut : tout nouveau fichier en fait partie, la liste elle-même aussi. Elle exclut seulement `.github/`, `docs/`, `tests/` et les fichiers d'accueil (`CHANGELOG.md`, `CONTRIBUTING.md`, `LICENSE`, `README.md`, `SECURITY.md`) ; l'élargir demande une revue et la mise à jour du test qui la fige.
- Elle est liée aux **paramètres Live** : la valeur effective, `config/local.conf` compris, des réglages lus pendant le contrôle Live (`EXPECTED_NVME_COUNT`, `EXPECTED_NVME_MODEL`, `HOST_RELEASE`). Ils sont recalculés à chaque vérification.
- Elle reste liée au plan de modules et à l'identité matérielle. Le SHA du commit est conservé à titre informatif.
- La copie doit être propre au sens strict : aucune modification ni fichier non suivi (`git status` sans moniteur fsmonitor), aucune entrée `assume-unchanged` ou `skip-worktree`, et chaque fichier inclus doit avoir sur disque le contenu de son objet dans HEAD. Les indicateurs de l'index ne peuvent donc pas masquer un écart entre le code exécuté et le contrat.
- La création de la preuve est refusée si `config/local.conf` existe, si l'une des variables de test citées ou une variable Git de redirection (`GIT_DIR`, `GIT_WORK_TREE`, etc.) est définie, et si le contrat ou les paramètres ont changé pendant les observations. La vérification est refusée sous les mêmes variables.
- À l'import et à l'APPLY, la preuve doit dater de sept jours au plus ; `LIVE_PROOF_MAX_AGE_DAYS` peut seulement réduire ce délai.
- Le dry-run, la sauvegarde pré-APPLY, la baseline et la Gate 3 gardent leur lien au commit exact : seul le contrôle Live, qui demande un redémarrage sur clé, devient réutilisable.

## Options écartées

- **Garder le lien au commit** : sûr, mais chaque correction de documentation impose une nouvelle séance Live, ce qui pousse à éviter les corrections pendant le parcours.
- **Liste des fichiers inclus** (au lieu des exclus) : un nouveau script oublié dans la liste ne serait pas couvert. La liste des exclusions échoue dans le sens sûr.
- **Empreinte de toute la configuration effective** : un réglage de sauvegarde, sans rapport avec le contrôle Live, invaliderait la preuve. Seuls les réglages lus sur le chemin Live sont liés ; un test vérifie que la liste correspond exactement à ce que ce chemin lit.

## Conséquences

- Un commit qui ne modifie que la documentation, les tests ou les workflows conserve la preuve Live ; il exige toujours un nouveau dry-run et une nouvelle sauvegarde, liés à son SHA.
- Toute autre modification versionnée, y compris de `lib/live_contract.exclude`, demande un nouveau contrôle Live.
- Aucun fichier exclu n'est lu, chargé ni exécuté par un fichier inclus ; un test le vérifie, ainsi qu'une exécution du contrôle Live sans les fichiers exclus, et aucun lien symbolique inclus ne peut pointer vers eux.
- Les preuves Live existantes (schéma 2) doivent être refaites une fois.
