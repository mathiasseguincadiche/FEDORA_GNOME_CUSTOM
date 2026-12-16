# Performance du poste

> Mise à jour : 2026-11-09 · Responsable : @mathiasseguincadiche
> Dernière vérification : 2026-11-09 — valeurs et effets des commandes relus contre `config/performance-runtime.policy` et `scripts/performance/` — matériel : non vérifié

## Objectif

Cette couche importe dans Fedora 45 les mécanismes de réactivité utiles d'une workstation orientée performance **sans transformer Fedora en distribution dérivée** et sans toucher aveuglément aux paramètres du noyau, du GPU, du NVMe ou du réseau.

La règle est :

```text
mesurer → activer temporairement → observer → restaurer → certifier
```

Le matériel cible est le Ryzen 7 7700, l'Intel Arc B580 et les deux Crucial T705. Les optimisations restent donc compatibles avec GNOME/Wayland, SELinux, KVM/libvirt et les outils DevOps.

## Noyau officiel Linux amont

Le profil utilise uniquement Kernel Vanilla stable, sans patch ni ordonnanceur personnalisé. La version est la dernière stable disponible dans le COPR, jamais au-dessus de `latest_stable` sur kernel.org ; `@kernel-vanilla/stable` fournit les RPM indépendamment du calendrier Fedora. Le packaging peut prendre du temps : une archive de sources téléchargée n'est pas une installation. Voir [Linux amont](UPSTREAM_LINUX.md) et [ADR 0015](adr/0015-official-upstream-linux.md).

Le canal est fixé par `KERNEL_CHANNEL="vanilla"` dans `config/kernel.conf` ; `./diagnostics/kernel-doctor` contrôle le noyau réellement démarré.

La politique conserve N et N-1 sur le même canal `kernel-core`. Aucun réglage SELinux de chargement de modules n'est ajouté par le changement de noyau.

TuneD, EPP, zram et GameMode restent soumis aux mesures décrites ci-dessous. Les outils sched_ext détectent sa disponibilité dans le noyau réellement démarré ; ils ne prouvent pas que cette fonctionnalité est activée dans tous les RPM amont et n'imposent aucun scheduler au démarrage.

## Politique versionnée

La source de vérité est `config/performance-runtime.policy`.

Valeurs importantes :

- mode normal `balanced` ;
- AMD P-State attendu en mode `active` ;
- EPP attendu `balance_performance` en usage normal et `performance` pour un workload temporaire ;
- TuneD/tuned-ppd reste le pont GNOME/Fedora ;
- `sched_ext` est `auto`, mais **désactivé par défaut** ;
- zram conserve les valeurs par défaut de Fedora ;
- le scheduler NVMe est **benchmark-only** ;
- les ordonnanceurs d'E/S expérimentaux ne sont jamais activés ;
- GameMode applique un mode temporaire par jeu et restaure l'état après le workload.

## Profils CPU et TuneD

État courant :

```bash
./control.sh perf status
```

**Choisir un seul profil** selon le besoin. Pour revenir au mode normal :

```bash
./control.sh perf balanced
```

Autres choix, **alternatifs** et à exécuter séparément : `./control.sh perf performance` pour une charge ponctuelle, ou `./control.sh perf powersave` pour économiser l'énergie. Après chaque bascule, relancer `./control.sh perf status` et vérifier que le profil affiché correspond à celui demandé.

Ces commandes modifient le système et ne s'exécutent que sur le PC physique. Le projet ne désactive ni SMT, ni C-States et n'applique aucun PBO/overclock automatique.

Le profil `performance` n'est pas un mode permanent recommandé : il sert aux compilations, VM ou tests où une politique temporaire agressive est utile. Le mode normal reste `balanced`.

## Jeu : profil temporaire

GameMode reste le mécanisme par jeu. La configuration ne contient aucun overclock GPU et ne remplace ni Mesa ni le pilote `xe`.

Pour lancer une commande avec bascule TuneD et GameMode, puis restauration de l'état initial :

```bash
./scripts/performance/game-performance.sh COMMAND [ARG ...]
```

Pour Steam, `gamemoderun %command%` reste la chaîne simple par titre.

## sched_ext (SCX)

Le projet installe l'outillage Fedora mais ne lance aucun scheduler SCX globalement.

État, en lecture seule :

```bash
./control.sh perf sched-status
```

Essai explicite, borné dans le temps, sur le PC physique uniquement :

```bash
./control.sh perf sched-smoke
```

Le doctor exige notamment `CONFIG_SCHED_CLASS_EXT`, le BTF du noyau et un binaire SCX. Le smoke utilise `timeout`, puis rend la main au scheduler du noyau. Une erreur BPF/BTF ou un échec de chargement est un KO du test, mais `sched_ext_policy=auto` laisse le poste sur l'ordonnanceur standard.

Cette prudence est volontaire : Fedora 45 a connu en septembre 2026 un problème BTF empêchant le chargement de schedulers `sched_ext` sur certains noyaux (Bugzilla #2514913). Le projet teste donc **le noyau réellement démarré** au lieu de supposer la compatibilité.

## ZRAM

Le projet installe `zram-generator-defaults` et observe Fedora ; il ne fixe ni taille, ni algorithme, ni `vm.swappiness` global.

```bash
./control.sh perf zram
```

Une absence de `/dev/zram` immédiatement après une première installation peut demander un reboot ; elle reste visible comme avertissement et sera recontrôlée par le doctor.

## NVMe T705

Aucun scheduler NVMe n'est imposé par défaut.

```bash
./control.sh perf nvme
```

`perf nvme` sert d'abord à consulter l'état. Pour une **mesure volontaire et distincte**, exécuter `./control.sh perf nvme-benchmark` après avoir vérifié le montage `/data` et les préconditions du script.

Le benchmark, qui modifie temporairement l'ordonnanceur, est réservé au second T705 monté sur `/data`, utilise un fichier scratch, compare uniquement `none` et `mq-deadline` lorsqu'ils sont disponibles, puis restaure toujours le scheduler initial via `trap`.

Le script refuse un modèle autre que `CT1000T705SSD3` et n'effectue aucune écriture brute sur le block device.

## Frametime

Pour l'écran 240 Hz, la moyenne FPS ne suffit pas. Le doctor sait analyser un CSV MangoHud :

```bash
./control.sh perf frametime /chemin/mangohud.csv
```

Il produit les percentiles de frametime p50/p95/p99/p99.9 et leur FPS équivalent. Ces mesures servent aux comparaisons A/B : Fedora par défaut, profil `balanced`, profil `performance` et, éventuellement, SCX après un essai réussi.

## Surveillance de l'affichage

La surveillance d'affichage (`fedora-gnome-display-watch.service`, session utilisateur) n'interroge rien périodiquement : elle attend des signaux D-Bus de logind et de Mutter et des événements udev DRM. Une rafale d'événements produit un seul contrôle en lecture, au plus 10 secondes après le premier. Hors de ces événements, elle ne consomme ni CPU ni GPU. Son journal est plafonné à 512 Kio, et un arrêt anormal est relancé au plus cinq fois en cinq minutes.

## Ce que vérifie la certification

La performance fait partie du contrat Gate 3, mais la certification ne transforme pas les expérimentations en réglages permanents.

```bash
./diagnostics/performance-doctor --certify
```

Ce mode exige notamment :

- politique `performance-runtime.policy` valide ;
- AMD P-State présent lorsque `require_amd_pstate=true`, avec mode `active`, boost CPU et EPP réellement exposé sur la cible Golden ;
- TuneD **et tuned-ppd** actifs, avec retour sur le profil correspondant à `mode_default=balanced` et EPP cohérent ;
- zram Fedora réellement instancié et actif comme swap ;
- SCX fail-safe selon `sched_ext_policy` ;
- politique NVMe toujours `benchmark-only` ;
- GameMode disponible lorsque le profil de jeu est actif.

Une divergence EPP visible par rapport au profil TuneD est signalée pour diagnostic ; elle n'est pas masquée par une écriture forcée dans sysfs. Le smoke SCX et le benchmark NVMe restent des opérations explicites : ils ne sont pas déclenchés automatiquement par la certification.

Le fichier `config/performance-runtime.policy` entre dans `effective_config_sha256`. Toute modification de cette politique invalide donc les preuves liées à l'ancienne configuration. Le bundle Golden embarque aussi une copie exacte de cette politique et son SHA-256.

## Interdictions

Cette couche ne doit pas introduire :

- `sysctl -w` global de performance ;
- `nohz_full` ;
- désactivation globale ASPM/APST ;
- ADIOS/BORE/BMQ imposé ;
- noyau Cachy, Zen ou Liquorix ;
- Mesa git/COPR ou `force_probe` ;
- overclock GPU via GameMode ;
- recompilation globale Fedora en `znver4`.

Les optimisations CPU spécifiques peuvent être utilisées dans des workloads ou builds dédiés, jamais comme macro globale du système Fedora.

## Mesures reproductibles après qualification

Après un certificat Gate 3 valide, mesurer un workload identique au moins cinq fois avec la même version des sources et les mêmes données :

```bash
./scripts/performance/measure-workload.sh balanced 5 -- /chemin/absolu/workload-reproductible.sh
```

Le wrapper ne change aucun profil : il conserve commit, empreintes configuration et runtime, noyau, commande exacte, sorties brutes, durées et dispersion dans `reports/`. Une commande en échec ne produit jamais une mesure PASS. Le PASS signifie uniquement que toutes les répétitions ont réussi.

Pour chaque comparaison A/B, conserver BIOS, fréquence RAM, version Mesa, résolution, données, protocole de cache et charge d'arrière-plan identiques. Changer un seul paramètre, alterner A/B pour limiter les effets de chauffe et requalifier si l'identité certifiée change. Comparer médiane **et dispersion** ; un écart inférieur à la variabilité ne prouve pas un gain. Pour le gaming, ajouter les p95/p99/p99.9 des frametimes, les températures et la consommation. Une mesure de durée de compilation ne prouve pas une baisse de latence GNOME.

Aucun gain de performance du noyau Linux amont n'est acquis sans ces mesures. Les tests CI de ce dépôt ne comparent pas les performances de la machine cible.
