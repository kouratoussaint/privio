# ADR-068 — Console : tous les droits sur les comptes et les groupes

**Statut** : accepté (lot 5.11, décisions A1, B1, C1, D1, E2 du 02/12/2026).

## Contexte
Le propriétaire veut contrôler depuis la console tout ce qui concerne les comptes et les
groupes, sans jamais lire les messages des personnes.

## Comptes (A1)
- **Modifier le profil** : nom affiché et description (la description peut être effacée).
- **Limiter** un compte : « pas de médias » (vocaux, photos, vidéos, documents, GIF,
  autocollants) et/ou « pas de création de groupe », pour 1, 7 ou 30 jours ou sans fin ;
  levée à tout moment. Appliqué côté serveur par des déclencheurs (`ACCOUNT_RESTRICTED`),
  l'application affiche « Votre compte est limité… ».
- **Effacer tous ses messages** (hors traces système) : nombre de messages effacés affiché.
- **Supprimer le compte** : saisie de « SUPPRIMER », profil, messages et compte de
  connexion supprimés ; le journal garde l'identifiant court.
- Réinitialisation en deux étapes et déconnexion : inchangées (déjà présentes).
- Pas d'effacement d'une seule discussion à deux : seulement tous les messages d'un compte.

## Groupes (B1)
- **Membres et rôles** (sans numéro de téléphone) : nommer ou retirer administrateur,
  retirer du groupe, **transférer la propriété** ; si le propriétaire est retiré, le plus
  ancien administrateur (sinon le plus ancien membre) devient propriétaire.
- **Renommer**, modifier la **description**, **retirer la photo**.
- **Réglages** : qui écrit, qui modifie les infos, « Effacer après lecture » (non, 30 s,
  5 min, 1 h) ; impossible sur un groupe fermé.
- **Vider les messages** sans les lire : trace « Messages effacés par Privio ».
- Les traces dans le groupe sont signées « Privio » (aucun nom d'administrateur).

## Lecture (C1)
La console ne montre jamais le contenu d'un message (sauf copies signalées, inchangé).

## Rôles et journal (D1)
- Propriétaire seul : supprimer un compte, effacer les messages (compte ou groupe),
  transférer la propriété d'un groupe.
- Propriétaire et modérateurs : le reste.
- Motif obligatoire (3 à 500 caractères) et entrée au journal pour chaque action ; les
  comptes administrateurs sont protégés.

## Annonces (E2)
Pas de notification diffusée à tous dans ce lot.

## Mise en œuvre
Migration `20261202000100_console_tous_droits.sql` (fonctions `console_*`, table
`private.account_restrictions`, déclencheurs), test pgTAP `50_console_tous_droits`,
écran `console_rights.dart`. Note de version volontairement courte : « Amélioration de la
console ».

## Complément 5.11-b (03/12/2026, décision C)
Retour de téléphone : le bouton « Enregistrer » paraissait bloqué (grisé tant que le motif
manquait, sans le dire). Désormais, dans toutes les fenêtres de décision de la console
(comptes, groupes, signalements) : le motif est **en haut**, intitulé « Motif obligatoire »,
avec « Jamais montré · n/3 minimum » ; le bouton reste **actif** et, s'il manque le motif, le
nom ou « SUPPRIMER », il montre le champ en rouge, y fait défiler et y place le curseur.
Champ commun : `console_note.dart`. Aucune règle ne change côté serveur.
