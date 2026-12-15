# WorkNest Lyon

Prototype de réservation de salles de réunion pour le coworking WorkNest (site pilote de Lyon), réalisé pour la certification DataBird « Product Builder IA ». Cas fictif : toutes les données sont fictives.

Le membre voit les créneaux libres, réserve ou annule sans risque de doublon et suit son solde d'heures ; l'équipe obtient le montant du mois de chaque membre et de chaque contrat sans le reconstituer à la main.

Application publiée : https://worknest-lyon.lovable.app

## Pourquoi ce dépôt

Ce dépôt garantit la réversibilité du produit : il contient ce qu'il faut pour reconstruire la base, ses règles et ses automatisations sur de nouveaux comptes, sans dépendre des comptes du porteur de projet.

## Architecture

| Brique | Rôle |
| --- | --- |
| Supabase (PostgreSQL, Paris) | Seule source de vérité : 6 tables, règles métier en fonctions SQL, sécurité ligne par ligne (RLS), authentification |
| Lovable | Interface web (3 écrans) ; ne stocke aucune donnée ; code versionné dans un dépôt séparé (voir plus bas) |
| n8n | 5 workflows : notifications (F1 à F3), rappel de quota (F4), tri des emails par IA (F5), purges RGPD (F7), alertes (F8) |
| Gmail | Boîte du site : réception des demandes, envoi des emails |
| Gemini | Classement des emails reçus, sur un texte pseudonymisé |

Principe : la base décide, l'application affiche, n8n prévient.

## Contenu

| Dossier | Contenu |
| --- | --- |
| `supabase/migrations/` | 28 migrations SQL, dans leur ordre d'application (01 à 26, avec 13b, 17b et 24b) : tables, contraintes, règles RLS, fonctions, déclencheurs. Copie des migrations appliquées au projet (empreintes SHA-256 vérifiées le 09/12/2026 pour 01 à 22, empreintes MD5 vérifiées le 14/12/2026 pour 23, 24, 24b et 25, et le 15/12/2026 pour 26), à quelques anonymisations près : l'adresse de l'instance n8n est remplacée par `VOTRE-INSTANCE` dans les migrations 03, 04, 05 et 09, et le prénom du porteur de projet par « porteur de projet » dans trois commentaires (14, 15, 24b) |
| `supabase/functions/inviter-membre/` | Fonction serveur d'invitation des membres (version 3) |
| `n8n/` | Les 5 workflows n8n exportés en JSON (F1 à F3, F4, F5, F7, F8) : version publiée au 10/12/2026, sauf F5, mis à jour sur la version publiée au 14/12/2026 (plusieurs questions par email, lien Réserver, réponse de disponibilité précise : règles H50 à H53) |

### À savoir sur les workflows n8n

- **Aucun secret** : un export n8n ne contient que le nom et l'identifiant interne de chaque identifiant (credential), jamais sa valeur. À l'import, il faut recréer les 4 identifiants : « WorkNest – Supabase (service) », « WorkNest – Webhook Supabase », « Gmail account », « Google Gemini(PaLM) Api account ».
- **Adresses remplacées** : les adresses de test du porteur de projet ont été remplacées par des adresses fictives en `@worknest-exemple.invalid` (domaine réservé, aucun email possible). À l'import, remplacer `salome@…` par l'adresse de la boîte du site et `anaelle@…` par celle de la fondatrice.
- **À adapter** : l'adresse du projet Supabase dans les nœuds HTTP Request, et les identifiants des libellés Gmail (`Label_30`, `Label_32`, `Label_33`), propres à chaque boîte.

## Code de l'interface

Le code de l'interface Lovable (TanStack Router, Tailwind, shadcn, tests vitest) est dans un second dépôt, **privé** : `nathanaelkreiss/worknest-lyon-6ca82206`. Lovable le synchronise dans les deux sens sur la branche `main` depuis le 14/12/2026 ; toute modification de l'interface passe par Lovable, rien n'est poussé directement sur ce dépôt. Il contient le fichier `.env` avec la seule clé publique Supabase (déjà visible dans le navigateur) ; la clé de service est un secret de Lovable, lue côté serveur, absente du code (contrôle du 14/12/2026). Accès sur demande, présentation en partage d'écran lors de la soutenance.

## Ce qui n'est pas dans ce dépôt

- **Aucun secret** : clés d'API, mots de passe, secret du webhook et code d'inscription restent dans les outils qui les utilisent (Vault de Supabase, identifiants n8n). Ils sont à recréer.
- **La migration 02 (données fictives initiales)** : elle contient des adresses de test du porteur de projet. Elle ne crée aucune structure ; la base se reconstruit sans elle, d'où le saut de numéro entre 01 et 03.
- **Les données** : le jeu de démonstration (200 membres fictifs) et les données de test sont dans la base, pas dans les migrations.

## Reconstruire le produit

1. Créer un projet Supabase en région UE.
2. Appliquer les migrations de `supabase/migrations/` dans l'ordre des noms de fichiers.
3. Créer deux secrets dans le Vault : `n8n_webhook_secret` (en-tête du webhook) et `code_examinateur` (code d'inscription).
4. Authentification : confirmation de l'email obligatoire ; mot de passe de 12 caractères minimum avec minuscule, majuscule, chiffre et symbole ; serveur d'envoi (SMTP) et modèles d'email en français.
5. Créer une clé secrète dédiée à n8n ; déployer la fonction `inviter-membre`.
6. Créer la boîte du site et ses libellés Gmail (Boite du site, Envoyé par n8n, Alertes n8n).
7. Importer les workflows de `n8n/` ; recréer les identifiants (Supabase, en-tête du webhook, Gmail, Gemini) ; remplacer l'adresse du webhook dans la fonction `notifier_reservation_confirmee` par celle de la nouvelle instance ; publier le workflow d'alertes (F8) en premier.
8. Remixer le projet Lovable (ou partir du dépôt de l'interface), le relier au nouveau projet avec la clé publique et déclarer son adresse dans les réglages d'authentification.
9. Rejouer les tests de référence de la recette : doublon refusé, email de confirmation, droits par rôle, calcul des montants, alerte en cas d'erreur, webhook protégé.

Le détail (règles H1 à H55, flux, tests, risques) est dans la documentation technique du projet.

## Conventions

Base en français, minuscules, sans accent, mots séparés par `_`. Dates stockées en UTC, affichées à l'heure de Paris. Aucune suppression depuis l'application : une réservation change de statut ; seules les purges RGPD suppriment des données.
