# ADR 0030 — L'écran certifié est identifié par un EDID validé, et toute récupération d'affichage est relue

**Statut : accepté** — lot 4C du plan de finalisation, décembre 2026. Réutilise le service de surveillance, `display-repair.sh` et `display-state.py` existants ; ne change ni la cible (2560×1440, 240 Hz, échelle 1.0, SDR, RGB complet), ni la tolérance de certification (`DISPLAY_CERT_TOLERANCE_HZ`, ±1 Hz), ni les choix Wayland, `xe` et noyau.

## Contexte

Le plan consolidé demandait de limiter l'empreinte EDID au connecteur certifié, avec un refus explicite s'il est absent ou ambigu, et de sécuriser la surveillance d'affichage. L'examen du code et du vrai Mutter 51.2 (Fedora 45, 16 décembre 2026) a confirmé ces défauts :

- **Identité** : la capture, la recherche du connecteur certifié et la réparation acceptaient tout fichier `edid` non vide. Aucun contrôle de structure : en-tête, blocs, sommes de contrôle, nombre d'extensions, lecture cohérente. Un deuxième B580 identique était pris au hasard de l'ordre sysfs. L'empreinte matérielle contenait l'EDID de **tous** les écrans, sur tous les GPU : brancher un second écran ou un écran sur l'iGPU invalidait la baseline.
- **Diagnostic** : `display-doctor` cherchait la ligne « Current mode » dans `gdctl show --verbose`. Or `--verbose` liste les modes et n'affiche jamais cette ligne dans le vrai `gdctl` de Mutter 51 : résolution et fréquence étaient toujours « KO » sur le vrai poste. Le test utilisait un format inventé. Le bloc du moniteur certifié n'était jamais refermé pour la plage RGB : un `rgb-range full` d'un autre écran, listé après lui, donnait « OK ». Un échec de `drm_info` donnait « OK ».
- **Réparation** : quand le mode exact n'était pas accepté, `--reset-certified` prenait la fréquence la plus proche sans limite. Il pouvait donc appliquer 2560×1440 à 60 Hz de façon persistante, puis écrire un marqueur de réussite. Ce marqueur venait après l'appel à `gdctl`, sans relecture de l'état. Une réparation manuelle pouvait aussi s'exécuter en même temps que la restauration automatique.
- **Surveillance** : la capture d'avant-veille n'avait pas de verrou de délai logind. Elle pouvait donc s'exécuter après la mise en veille, capturer la disposition d'après la reprise, et produire un faux « disposition inchangée » suivi d'un marqueur de réussite. Si un moniteur d'événements s'arrêtait, le service sortait avec le code 0 ; `Restart=on-failure` ne le relançait pas, et la session n'était plus surveillée. À l'inverse, un échec répété relançait le service toutes les 2 s sans fin (la limite systemd par défaut, 5 démarrages en 10 s, n'est pas atteinte). Le journal ne tournait jamais : chaque événement de connecteur y ajoutait un rapport `gdctl` complet. Une rafale d'événements lançait autant de contrôles.

Déjà correctement conçus, et conservés :

- restauration temporaire (méthode 1 d'`ApplyMonitorsConfig`), refusée si la topologie ou le mode sauvegardé change, puis relue ;
- capture consommée avant toute écriture, liée au `boot_id` ;
- événements d'écran et de connecteur réduits à un contrôle, sans rejouer de disposition ;
- verrou entre déclencheurs ;
- refus du profil certifié sur plusieurs écrans ;
- carte DRM retrouvée à chaque fois depuis le périphérique PCI.

Vérifié aussi avec le vrai Mutter : `gdbus monitor` survit à un redémarrage de Mutter.

## Décision

1. **Un seul module d'identification** : `scripts/gnome/display-state.py`, déjà installé avec la réparation. Il est utilisé à l'identique par la réparation, le diagnostic, la certification et l'empreinte. Il vérifie la structure de l'EDID : taille multiple de 128 octets, en-tête, version 1, nombre de blocs annoncé (HF-EEODB compris, comme le noyau), somme de chaque bloc, lecture double identique. Il retrouve le GPU attendu par son identifiant PCI (exactement un) et sa carte DRM, sans jamais l'épingler, puis les connecteurs connectés dont l'EDID est valide. Une lecture vide, tronquée, invalide ou ambiguë est refusée et signalée, jamais hachée. Le SHA-256 de l'EDID reste la preuve d'identité. Un nouvel écran n'est jamais accepté automatiquement. Le même écran est retrouvé si la carte change de numéro ou s'il est branché sur un autre port.
2. **Empreinte matérielle** : la section `[edid]` ne contient plus que l'écran certifié. Avant la capture, c'est l'unique candidat 2560×1440 sur la B580. S'il est absent, invalide ou ambigu, elle vaut `edid=unavailable`, et `baseline_write_evidence` comme `baseline_certify` refusent explicitement d'écrire. Pour un poste à un seul écran, la section garde son format et l'empreinte ne change pas.
3. **État Mutter structuré** : `display-state.py status|plan|verify` lit `GetCurrentState`. Un connecteur donné est repéré par son nom, sans découpe de texte. Mutter brièvement absent : trois essais, puis « non vérifiable » (code 3), jamais une preuve.
4. **Classes de mode** pour `--reset-certified` : *exact*, *conforme à la tolérance* (même `DISPLAY_CERT_TOLERANCE_HZ` que la certification), *dégradé*, *indisponible*. Seules les deux premières s'appliquent. Les autres sortent sans rien modifier (codes 4 et 5). La réparation relit ensuite l'état : mode, échelle, écran principal, mode couleur et plage RGB. Elle n'écrit `result=verified` qu'après cette relecture, et note `rgb_range=unverified` si Mutter ne rapporte pas la plage. Elle prend le verrou de la surveillance, refuse plusieurs écrans d'après la liste de Mutter et n'introduit ni modeline ni override EDID.
5. **Diagnostic** : quatre états, OK, WARN, KO et **N/V** (non vérifiable, bloquant comme KO). Mode et fréquence viennent de l'état Mutter du connecteur certifié, et la plage RGB de ce seul connecteur. Le diagnostic contrôle aussi que la copie du profil utilisée par la réparation désigne le même EDID que la baseline. Il signale un `drm_info` en échec, un journal illisible, un service de surveillance inactif, le dernier marqueur vérifié et le résultat de la dernière restauration après reprise.
6. **Surveillance, sans nouveau démon ni minuterie** :
   - verrou de délai logind (`systemd-inhibit --mode=delay`, borné par `InhibitDelayMaxSec`), pris en dehors des veilles, libéré juste après la capture et repris à la reprise ;
   - une rafale d'événements donne un seul contrôle, après 2 s de calme et au plus 10 s après le premier événement ;
   - la fin d'un moniteur d'événements fait échouer le service, que systemd relance au plus 5 fois en 5 minutes ;
   - le journal est plafonné à 512 Kio.
7. **Capture d'avant veille bornée** (contre-expertise).
   - Le verrou de délai ne compte que si logind le liste (`systemd-inhibit --list`), sinon la capture n'a pas lieu.
   - Le délai de capture vaut `InhibitDelayMaxSec` moins 1,5 s, au plus 3 s, et couvre l'attente du verrou de récupération et la lecture de Mutter. Cette lecture se fait en un seul essai, borné par l'échéance ; les autres opérations gardent leurs trois essais.
   - Une capture trop tardive, impossible ou interrompue ne laisse aucun instantané ; l'ancien est supprimé.
   - Le verrou de délai est relâché dans tous les cas : la mise en veille n'est jamais retenue au-delà du délai.
8. **Preuve de restauration liée au cycle.**
   - `--restore` supprime d'abord le marqueur précédent, puis écrit toujours un marqueur, avec : `result=verified|failed`, `boot_id`, un identifiant unique, la date de l'instantané consommé et la sienne. Un échec, même précoce, ne laisse donc jamais un succès antérieur.
   - `final-certification record-suspend` ne compte un cycle que s'il réunit tous ces points :
     - restauration automatique (`action=restore-preserved-layout`, et non `reset-certified`) vérifiée ;
     - écran certifié ;
     - démarrage courant ;
     - instantané pris pendant ce cycle : après le journal `post` du cycle précédent et avant le journal `pre` de ce cycle (journaux du hook de veille existant), puis restauration postérieure au journal `post` ;
     - identifiant jamais compté pour un autre cycle (enregistré dans la preuve).
   - Le mécanisme de preuve existant (`suspend-<cycle>.ok`) est réutilisé, sans nouveau moteur.
9. **Remplacement explicite de l'écran** : `baseline-doctor reenroll-display <sha256>`.
   - Il exige un seul candidat valide et la confirmation de son SHA-256 par l'utilisateur.
   - Il enregistre l'écran confirmé, puis supprime les preuves matérielles de la baseline, la certification et les deux copies du profil.
   - Jusqu'à `certify`, l'identité, les preuves et la capture n'acceptent que l'écran confirmé, ce qui évite toute boucle entre preuve et certification. L'ancien écran rebranché, ou un autre écran, est refusé. La qualification matérielle complète est obligatoire.
   - La capture publie les deux copies du profil ou aucune.

## Options écartées

- **Analyser la sortie texte de `gdctl`** pour le diagnostic et la réparation : format non contractuel, différent entre `show` et `show --verbose`, et cause des défauts constatés. L'API D-Bus de Mutter est le contrat documenté.
- **Épingler la carte DRM ou le nom du connecteur** : un numéro de carte change entre deux démarrages, et le même écran peut être branché sur un autre port. L'EDID reste l'identité.
- **Garder les EDID de tous les écrans dans l'empreinte** : un second écran invaliderait toute la qualification, sans gain de sécurité. L'écran certifié est le seul qualifié.
- **Appliquer le mode le plus proche quel qu'il soit** : présentait comme conforme un mode refusé par la certification.
- **Une surveillance par interrogation périodique, ou un démon dédié** : plus coûteuse, alors que logind, Mutter et udev émettent déjà les événements.
- **Une modeline, un override EDID ou un paramètre noyau** : interdits par le périmètre et sans défaut démontré qu'ils corrigeraient.

## Conséquences

- La certification, la réparation et le diagnostic désignent le même écran avec le même code. Une preuve ancienne qui ne correspond pas à cet écran ne peut plus passer.
- La réparation manuelle ne peut plus annoncer un succès qu'elle n'a pas relu, ni appliquer un mode hors tolérance.
- Un second écran, ou un écran branché sur l'iGPU, n'invalide plus la baseline. Pour remplacer l'écran certifié, il faut le réenrôler explicitement (`reenroll-display`), puis refaire la baseline complète.
- Le diagnostic, qui ne pouvait pas réussir sur le vrai poste, mesure désormais l'état réel de Mutter.
- Limites :
  - le vrai EDID de l'OLED ASUS, ses 240 Hz, sa plage RGB, la persistance de `monitors.xml`, une vraie veille et une vraie reconnexion ne sont qualifiables que sur le matériel (Gate 3) ;
  - les moniteurs virtuels de Mutter et l'écran QEMU ne prouvent aucune propriété de l'écran physique ;
  - un arrêt brutal pendant la capture reste hors de portée : la capture précédente est alors supprimée, et la restauration échoue avec un marqueur `result=failed` ;
  - un délai de veille logind configuré à moins de 2 s ne laisse pas le temps de capturer : la restauration échoue alors à chaque reprise, de façon visible.
- Contrat Live ([ADR 0024](0024-live-contract.md)) : les fichiers opérationnels modifiés en font partie, son empreinte change donc, et une preuve Live antérieure doit être refaite. Ni observation matérielle Live, ni paramètre Live, ni fichier du contrôle Live (`diagnostics/live-preflight.sh`, `lib/live_preflight_probe.sh`, `lib/live_validation.py`, `lib/validation_gates.sh`) ne change, et `lib/live_contract.exclude` reste inchangé.
