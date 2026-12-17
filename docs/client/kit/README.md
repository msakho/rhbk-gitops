# PostgreSQL en haute disponibilité pour RHBK : scripts et fichiers GitOps

Accompagne le document « deploiement postgresql en HA-Openshift-rhbk » (même version que ce
dossier). Les numéros de section sont ceux du document.

## Contenu

| Dossier | Rôle |
|---|---|
| `tools/ha-db/` | scripts appelés par le document, lancés depuis un poste, depuis le dossier qui contient `tools/` |
| `gitops/depot-operateurs/` | opérateur CloudNativePG et plugin de sauvegarde, à mettre dans le dépôt Git des opérateurs (sections 4 et 5) |
| `gitops/depot-base-de-donnees/` | la base, **séparée de Keycloak** : `base/database`, commun à toutes les instances, et un overlay par instance ; à mettre dans le dépôt (ou le dossier) dédié à la base, avec sa propre Application ArgoCD (section 6) |
| `gitops/depot-pgadmin/` | facultatif : pgAdmin, pour que les DBA consultent la base depuis un navigateur (section 14) |
| `gitops/depot-keycloak/` | le branchement de Keycloak sur la nouvelle base, à ajouter à l'overlay de Keycloak le jour de la migration (section 8.3) |

Les noms `depot-operateurs`, `depot-base-de-donnees`, `depot-pgadmin`, `depot-keycloak` et `CHANGEME_ENV` sont
génériques : les adapter à l'organisation des dépôts existants.

## Scripts (`tools/ha-db/`)

| Fichier | Section |
|---|---|
| `env.example.sh` : à copier en `env.sh` et à compléter, puis `source tools/ha-db/env.sh` dans chaque terminal | 3.2 |
| `images.txt`, `mirror-images.sh` : images à copier dans Quay | 3.3 |
| `migrate.sh` : copie des données de la VM vers la nouvelle base | 8.2 |
| `old-db.sh` : état de l'ancienne base (et test du compte de migration), retour en écriture | 8.1, 8.4, 9 |
| `test-restore.sh` | 10.1 |
| `test-failover.sh` | 10.2, 10.3 |
| `old-db.lib.sh`, `report.py` : utilisés par les scripts ci-dessus | — |

## Valeurs à remplacer

Elles commencent toutes par `CHANGEME` :

```bash
grep -rn CHANGEME gitops
```

<!-- prefilled -->

Les `CHANGEME` de `depot-base-de-donnees/base/database/cluster.yaml`, de `depot-pgadmin/base/` et de
`cnpg-barman-plugin/base/kustomization.yaml` **restent en place** : chaque overlay les remplace par un
patch. Ne pas faire de « rechercher-remplacer » sur tout le dossier.

| Valeur | Fichier | Section |
|---|---|---|
| `CHANGEME_OPERATORS_REPO_URL`, `CHANGEME_ARGOCD_PROJECT` (et `path` si besoin) | `depot-operateurs/argocd/applications/*.yaml` | 4, 5, 13 |
| `CHANGEME_CATALOG` (valeur de `CATALOG` dans `env.sh`) | `depot-operateurs/operators/cnpg/subscription.yaml` | 3.3, 4 |
| `CHANGEME_CLUSTER` (nom du cluster) | nom du dossier `depot-operateurs/operators/cnpg-barman-plugin/overlays/CHANGEME_CLUSTER`, et `path` de `depot-operateurs/argocd/applications/cnpg-barman-plugin.yaml` | 5 |
| `CHANGEME_NAMESPACE` (namespace de la base, `NS`) | `depot-operateurs/operators/cnpg-barman-plugin/overlays/CHANGEME_CLUSTER/` (`kustomization.yaml`, `rolebindings.yaml`) ; `depot-base-de-donnees/overlays/CHANGEME_INSTANCE/kustomization.yaml` ; `depot-base-de-donnees/argocd/rhbk-db-CHANGEME_INSTANCE.yaml` | 5, 6.6 |
| `CHANGEME_SECRET_STORE`, `CHANGEME_VAULT_PATH_DB`, `CHANGEME_VAULT_KEY_DB_*` (compte de la base dans Vault) | `depot-base-de-donnees/overlays/CHANGEME_INSTANCE/rhbk-db-app.yaml` ; les **mêmes** valeurs dans `depot-keycloak/overlays/CHANGEME_ENV/keycloak-db-externalsecret.yaml` | 6.1, 8.3 |
| `CHANGEME_SECRET_STORE`, `CHANGEME_VAULT_PATH_S3`, `CHANGEME_VAULT_KEY_*` (clés du bucket dans Vault) | `depot-base-de-donnees/overlays/CHANGEME_INSTANCE/s3-credentials-externalsecret.yaml` | 6.2 |
| `CHANGEME_S3_URL`, `CHANGEME_S3_BUCKET` | `depot-base-de-donnees/overlays/CHANGEME_INSTANCE/database-backup.yaml` | 6.3 |
| `CHANGEME_DBNAME`, `CHANGEME_DBUSER` (nom de la base, utilisateur du compte de la base) | `depot-base-de-donnees/overlays/CHANGEME_INSTANCE/kustomization.yaml` (patch) | 6.4 |
| `CHANGEME_BLOCK_STORAGECLASS` (stockage bloc, deux fois) | `depot-base-de-donnees/overlays/CHANGEME_INSTANCE/kustomization.yaml` (patch) | 6.4 |
| `CHANGEME_DATABASE_REPO_URL`, `CHANGEME_ARGOCD_PROJECT` | `depot-base-de-donnees/argocd/rhbk-db-CHANGEME_INSTANCE.yaml` (exemple d'Application) | 6.6, 13 |
| `CHANGEME_DATABASE_NAMESPACE`, `CHANGEME_DBNAME` | `depot-keycloak/overlays/CHANGEME_ENV/patch-keycloak-db.yaml` | 8.3 |
| `CHANGEME_KEYCLOAK_NAMESPACE` | `depot-base-de-donnees/overlays/CHANGEME_INSTANCE/networkpolicy-allow-keycloak.yaml` (si besoin) | 8.3 |
| `CHANGEME_SECRET_STORE`, `CHANGEME_VAULT_PATH_DBA`, `CHANGEME_VAULT_KEY_DBA_*` (compte de lecture des DBA dans Vault) | `depot-base-de-donnees/overlays/CHANGEME_INSTANCE/dba-account-externalsecret.yaml` (facultatif) | 11 |
| `CHANGEME_DBA_USER` (utilisateur de ce compte) | `depot-base-de-donnees/overlays/CHANGEME_INSTANCE/patch-dba-account.yaml` (facultatif) | 11 |
| `CHANGEME_ALLOWED_IP` (adresses autorisées) | `depot-base-de-donnees/overlays/CHANGEME_INSTANCE/patch-dba-external-service.yaml` (facultatif) | 11 |
| `CHANGEME_PGADMIN_NAMESPACE`, `CHANGEME_REGISTRY` (valeur de `REG`), `CHANGEME_ADMIN_EMAIL`, `CHANGEME_PGADMIN_HOST`, `CHANGEME_DBA_NETWORKS`, `CHANGEME_BLOCK_STORAGECLASS` | `depot-pgadmin/overlays/CHANGEME_INSTANCE/kustomization.yaml` (facultatif) | 14.2 |
| `CHANGEME_DBNAME`, `CHANGEME_DBA_USER` | `depot-pgadmin/overlays/CHANGEME_INSTANCE/servers.json` (facultatif) | 14.2 |
| `CHANGEME_VAULT_PATH_PGADMIN`, `CHANGEME_VAULT_KEY_PGADMIN_PASSWORD` | `depot-pgadmin/overlays/CHANGEME_INSTANCE/pgadmin-admin-externalsecret.yaml` (facultatif) | 14.2 |
| `CHANGEME_LDAP_*`, `CHANGEME_VAULT_*_LDAP*` | `depot-pgadmin/overlays/CHANGEME_INSTANCE/ldap.yaml`, `patch-ldap.yaml` (facultatif) | 14.5 |
| `CHANGEME_INSTANCE` (nom court de l'instance : minuscules, chiffres, tirets) | nom du dossier de l'overlay de la base, nom de l'ObjectStore et de son Secret, dossier dans le bucket S3, nom de l'Application | 6 |
| `CHANGEME_ENV` (nom du dossier) | l'overlay de Keycloak | 8.3 |

## Points d'attention

- **Comptes** : la base a son propre compte, dans sa propre entrée Vault (`rhbk-db-app.yaml`).
  Keycloak lit la même entrée avec son propre ExternalSecret (`keycloak-db-externalsecret.yaml`).
  Le compte de migration (section 8.1) est un Secret temporaire, créé à la main avant la migration
  et supprimé ensuite : c'est le compte que Keycloak utilise aujourd'hui sur la VM.
- **Plugin** : `manifest.yaml` est le manifeste officiel v0.16.0, à ne pas modifier. Les
  correctifs sont dans `base/kustomization.yaml`, commun à tous les clusters ; les namespaces des bases
  sont dans l'overlay de chaque cluster. Les images sont fixées par empreinte, comme dans
  `images.txt`.
- **Opérateur** : version 1.30.2 (`startingCSV`, celle des images de `images.txt`), mises à jour en
  approbation `Manual`. L'installation doit être approuvée une fois (section 4).
- **Branchement de Keycloak** : les fichiers de `depot-keycloak/` ne s'ajoutent à l'overlay de
  Keycloak qu'à la section 8.3, dans un changement préparé à l'avance. Voir
  `kustomization-example.yaml`. Pour un Keycloak déployé pour la première fois, mettre ces valeurs
  directement dans sa ressource Keycloak.
- **Accès des DBA** (facultatif, section 11) : `dba-account-externalsecret.yaml` et
  `patch-dba-account.yaml` créent un compte en lecture seule ; `patch-dba-external-service.yaml` ouvre
  les secondaires à des outils hors du cluster. Ils sont en commentaire dans `kustomization.yaml`.
- **Plusieurs instances** : un namespace, un overlay, une entrée Vault, un dossier S3 et une
  Application par instance (section 6.8). `base/database` est partagé : le modifier change toutes
  les instances.
- **Noms des ressources** : `rhbk-db` est le même dans toutes les instances, chacune dans son
  namespace. L'ObjectStore et le Secret du bucket portent le nom de l'instance. `env.sh` doit
  contenir les mêmes noms (`DB`, `STORE`, `S3_SECRET`).
