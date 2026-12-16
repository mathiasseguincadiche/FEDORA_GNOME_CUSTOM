# ADR 0016 — Profils de transition Fedora 45 / GNOME 51

> Sélection active précisée par [ADR 0018](0018-fedora45-primary.md) : configuration et CI principales Fedora 45, promotion toujours contrôlée.

Statut : accepté ; profil Fedora 45 promu le 3 novembre 2026 (média final 1.4). Précise ADR 0001.

Chaque release associe OS, major GNOME, média signé, archives d'extensions et preuves CI. Fedora 44/GNOME 50 reste actif jusqu'à la promotion d'un profil Fedora 45 final vérifié. Un conteneur Beta ou un candidat d'extension ne devient pas une certification de production.

Les guards utilisent la release sélectionnée, le major GNOME attendu et le verrou propre au profil. Les profils et médias sont inclus dans l'empreinte des preuves. Le parcours majeur est séparé des mises à jour courantes : plan, sauvegarde Borg complète avec VM arrêtées, préparation DNF5, reboot explicite, finalisation du boot réel et requalification.

La récupération du noyau N-1 n'est pas un downgrade de l'OS. La reconstruction et la reprise des VM doivent être testées isolément avant qualification physique. Voir UPGRADE_FEDORA_45.md, retiré avec Fedora 44 ([ADR 0023](0023-remove-fedora44.md)).

Addendum 0.22.1 : trois extensions n'ayant pas de build GNOME 51, le verrou Fedora 45 les remplace par des extensions revues (Gtk4 DING, Show Desktop Button, Vitals). Les préfixes du verrou restent des noms de rôle ; le validateur n'autorise que l'identité d'origine ou son remplaçant, avec UUID et schéma cohérents. Cela ne promeut pas le profil : le média final et la qualification sur session GNOME 51 réelle restent requis.

## Note de traçabilité (lot 5, décembre 2026)

Note ajoutée sans modifier la décision ci-dessus, pour signaler ce qui a changé depuis. La période de transition décrite ici est close : l'[ADR 0018](0018-fedora45-primary.md) a fait de Fedora 45 la seule cible d'installation neuve, et l'[ADR 0023](0023-remove-fedora44.md) a retiré Fedora 44 du dépôt. Les phrases qui présentent Fedora 44 / GNOME 50 comme profil actif sont historiques. Les règles de promotion (média signé, composants stables, preuves CI) restent en vigueur.
