# Mémo : base PostgreSQL séparée de Keycloak, comptes et migration

## Le principe

La base PostgreSQL est un **service à part**, indépendant de Keycloak :

- **son propre namespace**, son propre dossier Git et sa propre Application ArgoCD ;
- Keycloak garde les siens, dans un autre namespace ;
- les deux ne sont reliés que par **l'adresse de la base** (`rhbk-db-rw.<namespace de la base>.svc`)
  et par **le compte**, lu dans la même entrée Vault.

On peut ainsi créer, sauvegarder et faire évoluer la base sans toucher à Keycloak.

**Plusieurs instances** pourront être créées de la même façon. La description de la base est commune ;
chaque instance a son dossier de valeurs (overlay), son namespace, son entrée Vault, son emplacement de
sauvegarde S3 et son Application ArgoCD.

## Trois comptes, trois usages

| Compte | À quoi il sert | Où il est | Durée de vie |
|---|---|---|---|
| **Compte de la base** | propriétaire des données ; Keycloak se connecte avec lui | sa **propre entrée Vault**, lue par un ExternalSecret dans le namespace de la base et par un autre dans celui de Keycloak | permanent |
| **Compte de migration** | lire et geler l'ancienne base sur la VM pendant la copie | Secret créé à la main dans le namespace de la base, hors de Git | le temps de la migration |
| **Super-utilisateur `postgres`** | écrire dans la nouvelle base pendant la copie | interne au pod de la base, sans mot de passe | — |

Les deux points à retenir :

1. **Le compte de migration est celui que Keycloak utilise aujourd'hui sur la VM**, pas un autre
   compte ayant des droits. Pendant la copie, la VM passe en lecture seule **pour ce compte**, ce qui
   empêche l'ancien Keycloak d'écrire. Avec un autre compte, l'ancien Keycloak continuerait d'écrire
   et ces écritures seraient perdues.
2. **Le compte de migration n'a aucun droit sur la nouvelle base, et n'en a pas besoin.** Il ne fait
   que lire la VM. L'écriture dans la nouvelle base se fait en super-utilisateur, depuis le pod de
   la base (il suffit du droit `oc exec` dans son namespace). Toutes les données copiées
   appartiennent ensuite au compte de la base.

## Le déroulement

| Quand | Quoi |
|---|---|
| Avant | L'équipe Vault crée l'entrée du compte de la base (utilisateur, mot de passe fort). |
| Avant | Créer la base, vide, avec ses sauvegardes, par sa propre Application ArgoCD ; la vérifier. |
| Avant | Créer le compte de migration et tester l'accès à la VM (`pg_hba.conf`, pare-feu). |
| Avant | Préparer dans Git, **sans le fusionner**, le branchement de Keycloak : son ExternalSecret (même entrée Vault) et l'adresse de la base. |
| Fenêtre | La VM passe en lecture seule ; les données sont copiées et comparées (environ une minute pour une petite base). |
| Fenêtre | Fusionner le branchement de Keycloak et synchroniser ; vérifier la connexion à la console. |
| Si besoin | Retour arrière : rouvrir la VM en écriture et annuler le branchement dans Git. |
| Après | Quelques jours sans incident : supprimer le compte de migration, puis l'ancienne base. |

Le détail des commandes est dans le document, sections 2.8, 6 et 8.
