# Linux amont officiel stable

> Mise à jour : 2026-12-16 · Responsable : @mathiasseguincadiche
> Dernière vérification : 2026-12-16 — contrôle Secure Boot de la Gate APPLY relu contre `lib/apply_gate.sh` et `install.sh` ; sélection relue contre le flux kernel.org (7.3.9) et le COPR réel ; installation exacte, N/N-1, secours Fedora et purge exécutés avec DNF5 réel sous Fedora 45 (dépôts de test) ; installation, sélection GRUB et retour à N-1 relus contre `config/kernel.conf` et `lib/kernel_lifecycle.sh` ; lot 5 : résumé du cycle relu contre `lib/kernel_lifecycle.sh` (paquets obligatoires et facultatifs, manifeste de la cible) — matériel : non vérifié

Le projet retire le noyau personnalisé et suit uniquement Linux publié par kernel.org, sans patch de distribution. Le canal de paquets est `@kernel-vanilla/stable` ; sa dépendance `@kernel-vanilla/fedora` contient également des noyaux amont sans patch. Ce nom ne désigne pas le noyau Fedora modifié. Les canaux mainline, stable-rc et next sont exclus.

## Version et provenance

En bref : **le projet installe le dernier noyau Vanilla Stable disponible, conserve les possibilités de récupération et évite les blocages inutiles** ([ADR 0027](adr/0027-newest-available-vanilla-stable.md)).

À chaque installation ou préparation d'une mise à jour, le projet lit [le flux officiel](https://www.kernel.org/releases.json) puis l'inventaire des dépôts autorisés (`@kernel-vanilla/stable` et sa dépendance `@kernel-vanilla/fedora` ; jamais mainline). Il retient la version la plus récente qui remplit toutes ces conditions :

- version numérique finale de provenance Vanilla (`X.Y.Z-N.vanilla.fc45.x86_64`, numéro de build commençant par 1 à 9) : les RC, linux-next, snapshots (`0.0.next…`, `0.rc…`) et noyaux personnalisés sont refusés, même avec une numérotation trompeuse ;
- **jamais au-dessus** de la `latest_stable` de kernel.org (l'encodage RPM `X.Y.0` vaut `X.Y`) ;
- au moins `KERNEL_MIN_VERSION` ;
- **ensemble complet** : `kernel`, `kernel-core`, `kernel-modules`, `kernel-modules-core` et `kernel-modules-extra` présents avec exactement la même version-release. Un nombre de paquets ne suffit pas : chaque nom est vérifié.

Si le COPR a une version de retard (kernel.org X.Y.10, COPR X.Y.9), X.Y.9 est installé et le message l'indique : « kernel.org stable X.Y.10 is not available yet … newest available stable: X.Y.9 ». La prochaine mise à jour sélectionnera X.Y.10 dès sa publication. Si la version la plus récente est incomplète, le projet retient le dernier ensemble complet et nomme les paquets manquants. Une nouvelle série (7.4 après 7.3) est sélectionnée de la même façon, dès que kernel.org l'annonce stable.

Le projet ne **rétrograde jamais** automatiquement : si la cible n'est pas plus récente que le N installé, rien n'est réinstallé et les paquets du noyau sont exclus de la transaction.

`./control.sh kernel status` affiche la version stable courante et celle qui est installée ; `./diagnostics/kernel-doctor` signale un retard du COPR ou une version plus récente disponible. `KERNEL_MIN_VERSION` (`config/kernel.conf`) est un plancher de sécurité, pas une version figée : il refuse une branche abandonnée par kernel.org et il est relevé à la main quand une branche arrive en fin de vie (7.3.8 depuis le 8 décembre 2026, la branche 7.2 n'étant plus maintenue). Le rapport hebdomadaire `release-readiness.py --latest` rappelle la stable du moment, la version disponible et l'écart éventuel.

### Le cycle en résumé

| Question | Réponse du projet | Où le vérifier |
| --- | --- | --- |
| Quelle version ? | la plus récente version Vanilla Stable **complète** disponible dans les dépôts autorisés, jamais au-dessus de la `latest_stable` de kernel.org, jamais une RC, un snapshot ou un noyau personnalisé, au moins `KERNEL_MIN_VERSION` | `./control.sh kernel status`, `./control.sh kernel probe-latest` |
| Quels paquets ? | cinq paquets **obligatoires** de même version-release : `kernel`, `kernel-core`, `kernel-modules`, `kernel-modules-core`, `kernel-modules-extra` | message de sélection, `kernel-doctor` |
| Et les autres ? | `perf` et `python3-perf` sont **facultatifs** : ajoutés seulement s'ils existent avec exactement la même release, jamais exigés | `lib/kernel_lifecycle.sh` (`kernel_channel_optional_packages`) |
| Qu'est-ce que le manifeste de la cible ? | la liste exacte des NEVRA retenus : un par paquet obligatoire, plus les facultatifs de la même release. Tout NEVRA absent, ambigu ou d'une autre release rend l'ensemble incomplet | message « this APPLY installs exactly … » |
| Que se passe-t-il avant l'installation ? | sélection en lecture seule au dry-run, à la Gate APPLY avant puis après la confirmation, et à chaque mise à jour ; Secure Boot doit être désactivé | [cible validée et APPLY](#cible-validée-et-apply) |
| Et pendant une mise à jour hors ligne ? | la transaction préparée par DNF5 est relue avant le redémarrage : elle doit contenir chaque paquet de la cible, sinon elle est refaite **sans** le noyau | [dépôts indisponibles](#dépôts-indisponibles) |
| Ensemble incomplet ? | le dernier ensemble complet est retenu et les paquets manquants sont nommés | message de sélection |
| Noyau indisponible ? | mise à jour système : **seul le noyau est reporté** (`kernel_deferred=true`), les autres mises à jour, sécurité comprise, s'appliquent ; APPLY et `install-latest` : arrêt sans rien modifier | `./control.sh update status` |
| Version plus ancienne que N ? | jamais de rétrogradation automatique : les paquets du noyau sont exclus de la transaction | `kernel-doctor` |
| Ce qui est conservé | N (défaut GRUB), N-1 et un noyau Fedora signé de secours, jamais par défaut ; `installonly_limit=4` | [N et N-1](#n-et-n-1), `kernel-doctor` |
| Diagnostiquer, revenir en arrière | `./control.sh kernel status`, `./diagnostics/kernel-doctor` ; retour à N-1 par `./control.sh kernel rollback` ; secours Fedora par `./control.sh kernel fallback` ; sortie complète du suivi amont par `./control.sh kernel rollback-fedora` | [centre de contrôle](CONTROL_CENTER.md), [dépannage](TROUBLESHOOTING.md#noyau) |

Ces règles décrivent la politique existante ([ADR 0015](adr/0015-official-upstream-linux.md), [0020](adr/0020-fedora-kernel-boot-fallback.md), [0027](adr/0027-newest-available-vanilla-stable.md)) ; elles n'en ajoutent aucune.

### Cible validée et APPLY

L'APPLY sélectionne la cible avant la confirmation et l'affiche (« this APPLY installs exactly … »). Après la confirmation et avant toute modification, il refait la sélection : une cible différente arrête l'APPLY sans rien changer (il suffit de le relancer pour examiner la nouvelle cible). Le module noyau revérifie ensuite que **cette** cible ne dépasse toujours pas la stable de kernel.org et que chacun de ses paquets est toujours disponible, puis installe exactement ces NEVRA et contrôle par `rpm -q` ceux réellement installés. Aucune autre version n'est choisie en silence pendant l'APPLY : un paquet disparu entre-temps arrête l'étape noyau.

Pour une installation **explicite** du dernier noyau, commencer par vérifier l'état et les préconditions de l'hôte. La commande `install-latest` installe directement des RPM et modifie la sélection GRUB : ce n'est pas une simulation et ses gardes d'installation doivent être satisfaits.

```bash
./control.sh kernel status
./control.sh kernel install-latest
```

**Seulement si l'installation réussit**, relire `./control.sh kernel status` et vérifier que le nouveau noyau est installé et sélectionné par défaut. Enregistrer le travail ouvert et organiser ensuite le redémarrage :

```bash
sudo reboot
```

Après avoir démarré sur le noyau visé, vérifier `uname -r`, `./control.sh kernel status` et `./diagnostics/kernel-doctor`. En cas de refus, conserver le noyau actuel et lire les logs ; **ne pas redémarrer en supposant que l'installation a réussi**.

Les RPM sont empaquetés par les mainteneurs Kernel Vanilla : kernel.org ne distribue pas de binaires. Leur cadence est indépendante des noyaux Fedora, mais la compilation et la publication COPR peuvent retarder leur disponibilité de quelques heures à quelques jours. Fin 2026, la branche Fedora 45 de `@kernel-vanilla/stable` est vide : les RPM viennent de sa dépendance `@kernel-vanilla/fedora`, mêmes mainteneurs, mêmes signatures.

### Dépôts indisponibles

Si kernel.org est injoignable, ou si aucun ensemble stable complet ne peut être vérifié dans les dépôts autorisés, le noyau en cours est conservé :

- lors d'une **mise à jour système**, seul le noyau est reporté : il est exclu de la transaction DNF, le noyau en cours reste N, et toutes les autres mises à jour, sécurité comprise, sont appliquées. La transaction hors ligne préparée par DNF5 est relue avant le redémarrage : elle doit contenir chaque paquet de la cible (action `Install`, ou `Upgrade` pour `kernel` et pour `perf` déjà installé ; `perf` absent du système n'est pas exigé). Si un paquet manque, ou si aucune transaction n'a été préparée alors qu'un nouveau noyau était retenu, la transaction est annulée puis préparée de nouveau sans le noyau. L'état enregistre `kernel_deferred=true`, le bilan final l'indique, et relancer la mise à jour plus tard installe le noyau. Pour bloquer toute la mise à jour dans ce cas, régler `KERNEL_DEFER_WHEN_UNAVAILABLE="false"` ;
- une installation explicite (`./control.sh kernel install-latest`) et l'APPLY s'arrêtent, avec le même message, sans rien modifier.

Les contrôles de signature et d'intégrité ne sont jamais assouplis dans ces cas.

## Récupérer les sources dès leur publication

```bash
bash scripts/kernel/download-upstream-stable.sh --output /chemin/absolu/linux-stable-sources
```

Le répertoire doit être nouveau. Le script récupère la dernière archive amont et sa signature détachée, puis vérifie la signature sur le tar décompressé avec les empreintes publiées de Greg Kroah-Hartman et Linus Torvalds. Il conserve le résultat de signature et le SHA256.

**Ce téléchargement ne compile ni n'installe le noyau.** Le chemin installé et testé par le projet reste celui des RPM Vanilla. Compiler immédiatement depuis les sources sans attendre les RPM demanderait un autre parcours de packaging, de signature et de rétention ; il n'est pas déclaré qualifié ici.

## Transaction RPM

Le moteur conserve un bloc DNF5 versionlock pour les cinq paquets du noyau amont exact. Il le renouvelle à chaque nouveau N ; les règles administrateur sur d'autres paquets sont conservées. Une règle externe qui couvre les mêmes paquets bloque le changement plutôt que d'être supprimée. Les mises à jour complètes et la migration contrôlent aussi le hash du verrou avant le reboot, pour que la transaction reste liée au noyau préparé.

Le retour aux RPM Fedora retire uniquement ce bloc géré. Un administrateur qui passe par DNF directement doit tenir compte du verrou ; utiliser les commandes du projet pour renouveler le noyau selon kernel.org.

## N et N-1

N désigne la dernière stable effectivement installée et le défaut GRUB. N-1 est la version installée immédiatement précédente, conservée pour revenir au démarrage antérieur. Si une version intermédiaire n'a jamais été installée, elle n'est pas reconstituée artificiellement. N et N-1 ne comptent que les noyaux amont ; un noyau Fedora signé est conservé à part comme secours ([ADR 0020](adr/0020-fedora-kernel-boot-fallback.md)).

Pour revenir à N-1, vérifier d'abord qu'il existe, puis demander explicitement sa sélection comme prochain noyau de démarrage :

```bash
./control.sh kernel status
./control.sh kernel rollback
./control.sh kernel status
```

**Seulement si `rollback` réussit** et si N-1 est bien sélectionné par défaut, enregistrer le travail puis redémarrer avec `sudo reboot`. Après le démarrage, confirmer `uname -r` et relancer `./diagnostics/kernel-doctor` ; ne pas effacer le noyau N pendant le dépannage.

`./control.sh kernel prune` est une **opération distincte de maintenance**, à décider après avoir retrouvé un démarrage stable et vérifié les versions conservées. Ce n'est pas l'étape automatique d'un rollback : la purge refuse de supprimer le noyau courant et peut demander de redémarrer sur N avant de ramener la rétention à sa cible.

Le projet conserve au maximum deux versions amont et le noyau Fedora de secours. La purge désigne les versions exactes à retirer et ne touche jamais le noyau démarré ; si cela laisse plus de deux versions amont, le contrôle échoue et demande de démarrer sur N avant de relancer la purge. `installonly_limit=4` laisse la place au nouveau N pendant son installation : avec la valeur Fedora par défaut (3), DNF retirerait le noyau Fedora de secours, le plus ancien, au moment d'installer N (vérifié avec DNF5 sous Fedora 45).

Secure Boot actif ou indéterminé bloque l'installation d'un noyau amont et le retour à N-1. Pendant l'APPLY initial, la Gate APPLY le vérifie en lecture seule avant la confirmation puis juste après, avant tout module ; le module `system.kernel` et le moteur d'installation gardent leur propre contrôle. Le passage au noyau Fedora signé (`kernel fallback`, `kernel rollback-fedora`) reste permis, car c'est le seul qui démarre quand Secure Boot est actif. Le projet ne modifie ni l'UEFI ni la confiance MOK automatiquement. SELinux reste Enforcing, sans le réglage de chargement de modules auparavant associé au noyau personnalisé.

La commande `./control.sh kernel rollback-fedora` est une récupération explicite vers les paquets Fedora ; elle sort du suivi amont. Requalifier les performances, l'Arc B580, la veille et les VM après tout changement du noyau utilisé.

Référence : [Kernel Vanilla Repositories, Fedora Project](https://fedoraproject.org/wiki/Kernel_Vanilla_Repositories), [signatures kernel.org](https://www.kernel.org/signature.html).
