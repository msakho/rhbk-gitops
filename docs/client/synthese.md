## 2. Synthèse

### 2.1 Contexte et objectif

Red Hat build of Keycloak (RHBK) 26.6 a été migré d'une VM vers OpenShift, et il est déployé en
GitOps (ArgoCD). Sa base PostgreSQL est restée sur une VM, hors de GitOps.

L'objectif est de passer cette base sur OpenShift, **en GitOps elle aussi** :

- **3 instances** (1 primaire, 2 secondaires), une par nœud, avec **bascule automatique** ;
- chaque écriture confirmée est présente sur le primaire **et** sur au moins un secondaire ;
- une **sauvegarde quotidienne et des journaux en continu** vers un stockage S3 hors du cluster,
  pour restaurer à une date et une heure données ;
- la migration des données de la VM, avec un **retour arrière** possible pendant plusieurs jours.

La démarche a été validée par un POC sur un cluster OpenShift 4.20 de démonstration, avec la même
configuration RHBK et la même organisation GitOps. Le présent document en reprend les résultats et
toutes les commandes, dans l'ordre.

### 2.2 Choix de l'opérateur PostgreSQL

Red Hat ne fournit pas d'opérateur PostgreSQL. Trois opérateurs sont disponibles dans le catalogue
certifié d'OpenShift. Le critère décisif est l'usage **en production sans souscription**, exigé
pour l'instant.

| Critère | Crunchy Postgres for Kubernetes | EDB Postgres for Kubernetes | CloudNativePG |
|---|---|---|---|
| Production sans souscription | **Non**, sauf structure de moins de 50 personnes ; installation pour un client interdite ([conditions](https://www.crunchydata.com/developers/terms-of-use)) | **Non** : essai de 30 jours, puis la bascule automatique s'arrête ([licence](https://www.enterprisedb.com/docs/postgres_for_kubernetes/latest/license_keys/)) | **Oui**, licence Apache 2.0 |
| Support | Crunchy Data (racheté par Snowflake en 2025) | EDB | communautaire ; support payant possible auprès de [prestataires](https://cloudnative-pg.io/support/), dont EDB |
| Architectures (catalogue) | amd64 | amd64, arm64 | amd64, arm64 |
| Réversibilité | — | — | passage vers EDB simple : même base de code |

**Décision : CloudNativePG.** C'est le seul des trois utilisable en production sans souscription,
sans limite de durée ni de taille. Le choix reste réversible : un support payant, ou EDB, pourra
être pris plus tard sans refaire l'architecture.

### 2.3 Architecture cible

- **Opérateur CloudNativePG** (catalogue certifié) et **plugin de sauvegarde Barman Cloud**,
  installés par ArgoCD comme les autres composants de la plateforme.
- **Base `rhbk-db`** dans **son propre namespace**, séparé de celui de Keycloak, avec son propre
  dossier Git et sa propre Application ArgoCD (section 2.8) : 3 instances sur 3 nœuds différents,
  stockage bloc, PostgreSQL 18 (supporté par RHBK 26.6, comme les versions 14 à 17).
- **Réplication synchrone** : une écriture n'est confirmée qu'une fois présente sur au moins un
  secondaire.
- **Keycloak** se connecte au Service `rhbk-db-rw.<namespace de la base>.svc`, qui suit toujours le
  primaire : après une bascule, rien n'est à reconfigurer. Keycloak passe à 2 pods, avec un pool de 20 connexions et des
  délais d'expiration courts pour se reconnecter vite.
- **Sauvegardes** vers un bucket S3 hors du cluster : complète chaque jour, journaux en continu,
  conservation 7 jours (à faire valider).

### 2.4 Résultats du POC

| Test | Écritures confirmées perdues | Base indisponible | Keycloak indisponible |
|---|---|---|---|
| Suppression brutale du pod primaire | 0 | 28 s | 28 s |
| Redémarrage brutal du nœud du primaire | 0 | 1 min 41 | 90 s, puis 12 s au retour du nœud |
| Restauration à une date donnée (base de 12 Mo) | — | 64 à 74 s pour la copie, 100 s pour une base complète à 3 instances | — |
| Migration depuis une base dans un pod (12 Mo) | 0 | 55 s de coupure, bascule de Keycloak comprise | 55 s |
| Migration depuis une base sur VM (simulée, 12 Mo) | 0 | lecture seule pendant 9 s (17 s pour tout le script) | non mesuré |

Ces durées viennent d'un cluster de démonstration dont tous les nœuds sont dans la même zone, et la
perte d'un nœud n'a été mesurée qu'une fois. **Elles sont à refaire sur la plateforme cible**
(section 10). La migration depuis une VM a été simulée par une base PostgreSQL 15 placée hors du
namespace de Keycloak et jointe seulement par le réseau. La
copie a aussi été testée en local de PostgreSQL 13 vers 18.

### 2.5 Risques et points d'attention

| Risque | Conséquence | Mesure |
|---|---|---|
| Pas de support éditeur sur la base | En cas d'incident, l'équipe d'exploitation est seule | Former l'équipe aux sections 10 à 12 ; faire les tests de la section 10 avant la production ; garder l'option d'un support payant |
| Droits du plugin de sauvegarde (communautaire) | Son manifeste officiel lui permet de lire et créer des Secrets, des Roles et des RoleBindings dans **tous** les namespaces du cluster | Droits limités aux namespaces des bases (section 5, testé) ; l'opérateur garde des droits sur les Secrets de tout le cluster : validation par l'équipe sécurité |
| Mise à jour de l'opérateur | Pendant le POC, une mise à jour automatique (1.30.2 vers 1.31.0) a arrêté les sauvegardes sans alerte | Approbation `Manual` des mises à jour ; après chacune, vérifier l'archivage et refaire une sauvegarde (section 11) |
| Image PostgreSQL communautaire (Debian) | Les correctifs de sécurité dépendent du projet | Suivre les nouvelles images, les copier dans Quay, mettre à jour (section 11) |
| Cluster sans accès à Internet | Une image copiée sans son empreinte n'est pas trouvée | Copier les images comme à la section 3.3 ; le parcours complet en mode déconnecté n'a pas été testé |
| Migration depuis la VM | Les connexions à Keycloak échouent pendant la copie ; le `pg_hba.conf` ou le pare-feu de la VM peuvent refuser le pod de migration | Fenêtre de maintenance ; tester l'accès avec le compte de migration avant (section 8.1) ; retour arrière prêt (section 9) |
| Accès des DBA et de leurs outils aux données | Données sensibles (comptes, empreintes des mots de passe) lisibles hors de Keycloak ; base joignable hors du cluster si un accès permanent est ouvert | Compte en lecture seule, sur les secondaires ; page pgAdmin limitée aux adresses des DBA, un compte par personne (section 14) ; accès validé par l'équipe sécurité (section 11) |
| Perte des deux secondaires | Les écritures attendent, plutôt que de risquer une perte de données | Choix assumé ; surveiller l'état de la base |
| Seulement 3 workers | Après la perte définitive d'un nœud, la 3e instance reste en attente | Un 4e worker est recommandé |
| Sauvegardes dans le cluster | Perdues avec le cluster | Bucket S3 **hors** du cluster |
| Pas encore d'alertes | Une panne de sauvegarde peut passer inaperçue | Alertes à mettre en place avant la production |
| Montée de version de RHBK | Le délai de 15 s peut couper une longue migration de schéma | Augmenter `socketTimeout` avant la montée de version (section 8.3) |

### 2.6 L'image Keycloak ne change pas

L'image Keycloak n'a **pas besoin d'être reconstruite**. Son Containerfile ne fixe qu'une
option de base de données au moment de la construction, `KC_DB=postgres`, et la nouvelle base est
toujours PostgreSQL. Le serveur, le pool de connexions et les paramètres de connexion se règlent à
l'exécution, dans la ressource Keycloak (section 8.3).

### 2.7 À préparer avant la mise en œuvre

1. **Plateforme** : version d'OpenShift, architecture des nœuds, nombre de workers et de zones.
2. **Stockage** : la StorageClass **bloc** à utiliser (jamais CephFS ni NFS).
3. **Sauvegardes** : un bucket S3 dédié, hors du cluster, et ses clés dans Vault ; la durée de conservation.
4. **Images** : copie des images dans Quay (section 3.3).
5. **Sécurité** : validation des droits de l'opérateur et du plugin de sauvegarde (section 5).
6. **GitOps** : emplacement des fichiers de la base (dépôt ou dossier dédié) et de Keycloak, namespace
   de la base, projets ArgoCD et leurs droits (sections 6 et 13).
7. **Compte de la nouvelle base** : une entrée Vault dédiée, avec un utilisateur et un mot de passe
   (section 6.1).
8. **Base actuelle** : nom de la VM, port, nom de la base ; le compte que Keycloak y utilise, pour le
   compte de migration (section 8.1) ; règles du `pg_hba.conf` et du pare-feu de la VM.
9. **Planning** : une répétition complète en préproduction, puis une fenêtre de maintenance pour la
   migration.

### 2.8 Organisation retenue : la base séparée de Keycloak

**La base est un service à part.** Elle a son propre namespace, son propre dossier Git et sa propre
Application ArgoCD. Keycloak a les siens. On crée et on fait évoluer la base sans toucher à
Keycloak.

**Plusieurs instances sont prévues.** La description de la base est commune ; chaque instance ajoute
son propre dossier de valeurs, son namespace, son compte dans Vault, son emplacement de sauvegarde S3
et son Application ArgoCD (section 6.8). L'opérateur et le plugin de sauvegarde sont
partagés par les instances d'un cluster.

**Les mêmes fichiers servent à plusieurs clusters.** Le plugin a une partie commune et un petit dossier
par cluster, avec la liste des namespaces de ses bases (section 5).

**Chaque usage a son compte :**

| Compte | Rôle | Durée de vie |
|---|---|---|
| **Compte de la base** | propriétaire des données ; Keycloak se connecte avec lui | permanent, dans **sa propre entrée Vault** |
| **Compte de migration** | lire et geler l'ancienne base sur la VM pendant la copie | temporaire : créé avant la migration, supprimé une fois la migration validée |
| **Super-utilisateur `postgres`** | écrire dans la nouvelle base pendant la copie | interne au pod de la base, sans mot de passe |

- Le **compte de la base** est déclaré par un ExternalSecret à remplir (chemin et clés Vault), sans
  dépendre d'un ExternalSecret existant. Keycloak lit **la même entrée Vault** avec son propre
  ExternalSecret, dans son namespace : c'est le seul lien entre les deux, avec l'adresse de la base.
- Le **compte de migration** est le compte que Keycloak utilise aujourd'hui sur la VM, et pas un
  autre : pendant la copie, l'ancienne base est mise en lecture seule **pour ce compte**, ce qui
  empêche l'ancien Keycloak d'écrire. Avec un autre compte, ses écritures pendant la copie seraient
  perdues.
- Le **compte de migration n'a besoin d'aucun droit sur la nouvelle base** : la copie y écrit en
  super-utilisateur, depuis le pod de la base, et attribue toutes les données au compte de la
  base.

**Déroulement :**

1. Créer la base, vide, avec son compte et ses sauvegardes (section 6), puis la vérifier
   (section 7).
2. Avant la fenêtre : créer le compte de migration et tester l'accès à la VM ; préparer le
   branchement de Keycloak dans Git, sans le fusionner (section 8).
3. Pendant la fenêtre : la VM passe en lecture seule, les données sont copiées et comparées, puis
   Keycloak est branché sur la nouvelle base (section 8).
4. Retour arrière possible : rouvrir la VM en écriture et annuler le branchement (section 9).
5. Après plusieurs jours sans incident : supprimer le compte de migration, puis l'ancienne base.
