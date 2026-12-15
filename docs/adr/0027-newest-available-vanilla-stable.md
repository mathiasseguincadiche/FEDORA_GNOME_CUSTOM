# ADR 0027 — Le noyau installé est le dernier Vanilla Stable complet disponible, plafonné par kernel.org

**Statut : accepté** — précise l'[ADR 0015](0015-official-upstream-linux.md) (sélection de la version), décision du propriétaire pour le lot 3, décembre 2026.

## Contexte

L'ADR 0015 exigeait que le RPM corresponde exactement à `latest_stable` de kernel.org. Le COPR Kernel Vanilla publie pourtant ses RPM quelques heures à quelques jours après kernel.org. Pendant ce délai :

- l'APPLY d'une nouvelle installation s'arrêtait à l'étape noyau ;
- une mise à jour système reportait le noyau, alors qu'une stable plus récente que le N installé était peut-être disponible ;
- la CI distinguait un état `DEFERRED`, vert sur GitHub mais sans transaction RPM.

Le 15 décembre 2026, l'inventaire réel montrait aussi que la branche Fedora 45 de `@kernel-vanilla/stable` est vide : les RPM 7.3.8 et 7.3.9 sont publiés dans sa dépendance `@kernel-vanilla/fedora`, et `next` y publie des snapshots `7.4.0-0.0.next.….vanilla.fc45`.

Une autre faiblesse touchait l'APPLY : la version était résolue au début, puis de nouveau dans le module noyau, sans lien entre les deux. Une publication entre-temps aurait pu installer une version que l'opérateur n'avait pas vue.

## Décision

**Le projet installe le dernier noyau Vanilla Stable disponible, conserve les possibilités de récupération et évite les blocages inutiles.**

1. **Sélection unique.** La cible est la version la plus récente de `kernel-core`, dans les dépôts `@kernel-vanilla/stable` et `@kernel-vanilla/fedora` (jamais mainline), qui remplit toutes les conditions suivantes :
   - release finale Vanilla `X.Y[.Z]-N.vanilla.fcNN.x86_64`, avec N commençant par 1 à 9 (les pré-versions Fedora `0.rc…` et `0.0.next…` sont exclues, quelle que soit leur numérotation) ;
   - au plus la `latest_stable` de kernel.org (`X.Y.0` vaut `X.Y`) ;
   - au moins `KERNEL_MIN_VERSION` ;
   - ensemble complet : `kernel`, `kernel-core`, `kernel-modules`, `kernel-modules-core` et `kernel-modules-extra` présents avec exactement la même VR. Le contrôle porte sur chaque nom, jamais sur un nombre de paquets. Si la version la plus récente est incomplète, la suivante complète est retenue et les paquets manquants sont nommés.

   Un écart avec kernel.org est rapporté (« not available yet … the next update selects X.Y.10 »), sans être une erreur. Il n'existe aucune tolérance configurable.

2. **Manifeste canonique.** La transaction porte exactement les NEVRA de la cible : un par paquet obligatoire, plus `perf` et `python3-perf` de la même release s'ils existent. Après l'installation, `rpm -q` vérifie chaque NEVRA.

3. **APPLY sans resélection silencieuse.**
   - Le gate sélectionne la cible et l'affiche avant la confirmation.
   - Après la confirmation, la sélection est refaite : une cible différente arrête l'APPLY avant toute modification.
   - La cible validée est transmise au module noyau (`KERNEL_APPLY_TARGET`). Il revérifie le plafond kernel.org et la présence de chacun de ses paquets, puis l'installe exactement. `install-latest TARGET` applique les mêmes contrôles.
   - Un APPLY réel sans cible validée est refusé.

4. **Jamais de rétrogradation.** Une cible qui n'est pas strictement plus récente que le N installé ne déclenche aucune installation ; une mise à jour système exclut alors les paquets du noyau de sa transaction.

5. **Indisponibilité.** Si kernel.org est injoignable ou si aucun ensemble complet n'est vérifiable, le noyau en cours est conservé et seul le noyau est reporté (`kernel_deferred=true`) ; les autres mises à jour sont appliquées. La transaction hors ligne préparée est relue dans `transaction.json`, au format vérifié sous Fedora 45 (DNF5 5.4.6) : NEVRA sans epoch quand il vaut 0 ; action `Install` pour les paquets installonly, `Upgrade` pour `kernel` et pour `perf` déjà installé ; `perf` non installé n'est jamais ajouté par `upgrade --offline` et n'est donc pas exigé. Si un paquet manque, ou si aucune transaction n'a été préparée alors qu'une nouvelle cible était retenue, la transaction est annulée et préparée de nouveau sans le noyau. Une installation explicite ou un APPLY s'arrêtent sans rien modifier.

6. **Inchangés.**
   - Rétention N / N-1 et noyau Fedora signé de secours (ADR 0020) ; `installonly_limit=4`. Avec la valeur Fedora par défaut (3), DNF5 retire le noyau de secours lors de l'installation de N : cela a été observé sous Fedora 45.
   - Le noyau démarré n'est jamais retiré.
   - Décisions Secure Boot, signatures RPM et verrou DNF5.

## Options écartées

- **Tolérance configurable (« jusqu'à K versions de retard »)** : un réglage de plus, sans gain. Le plafond kernel.org et le refus des versions non finales suffisent à écarter un noyau expérimental.
- **Garder l'exigence exacte** : elle bloque une nouvelle installation pendant chaque délai de publication, pour aucun gain de sécurité. La version disponible est aussi stable, signée et d'origine Vanilla.
- **Choisir le RPM le plus récent sans plafond** : un build `next` ou mal numéroté pourrait passer pour une stable.
- **Compter les paquets** : un ensemble de cinq paquets dont un appartient à une autre version passerait le contrôle.
- **État `DEFERRED` en CI** : supprimé. La CI installe la même cible que le poste et publie l'écart (`lag`).

## Conséquences

- Une installation neuve n'est plus bloquée par un retard de publication du COPR ; la stable suivante arrive à la mise à jour suivante.
- Le dry-run, le doctor, `kernel status`, `release-readiness.py` et la CI montrent la version kernel.org, la cible et l'écart éventuel.
- Le test `tests/test_kernel_selection_f45_behavior.sh` exécute la sélection, l'installation exacte, N/N-1, le secours Fedora, la protection du noyau démarré et la purge avec DNF5 réel sous Fedora 45, sur des dépôts de test.
- Limites :
  - kernel.org injoignable reporte toujours le noyau ;
  - une pré-version publiée avec une release numérique finale et la même version que la stable serait acceptée, comme avant ;
  - le démarrage réel n'est prouvé que sur le PC.
