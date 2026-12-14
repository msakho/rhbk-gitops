# PostgreSQL en haute disponibilité pour RHBK : scripts et fichiers GitOps

Accompagne le document « deploiement postgresql en HA-Openshift-rhbk » (même version que cette
archive). Les numéros de section sont ceux du document.

## Contenu

| Dossier | Rôle |
|---|---|
| `tools/ha-db/` | scripts appelés par le document, lancés depuis un poste, depuis le dossier qui contient `tools/` |
| `gitops/depot-operateurs/` | opérateur CloudNativePG et plugin de sauvegarde, à mettre dans le dépôt Git des opérateurs (sections 4 et 5) |
| `gitops/depot-keycloak/` | la base (`base/database`) et les fichiers de l'overlay de l'environnement, à mettre dans le dépôt Git de Keycloak (sections 6 et 8.2) |

Les noms `depot-operateurs`, `depot-keycloak` et `CHANGEME_ENV` sont génériques : les adapter à
l'organisation des dépôts existants.

## Scripts (`tools/ha-db/`)

| Fichier | Section |
|---|---|
| `env.example.sh` : à copier en `env.sh` et à compléter, puis `source tools/ha-db/env.sh` dans chaque terminal | 3.2 |
| `images.txt`, `mirror-images.sh` : images à copier dans Artifactory | 3.3 |
| `db-account.sh` : compte de la nouvelle base, depuis Vault, et vérification | 6.1, 6.6 |
| `migrate.sh` : copie des données de la VM vers la nouvelle base | 8.1 |
| `old-db.sh` : état de l'ancienne base, retour en écriture | 8.3, 9 |
| `test-restore.sh` | 10.1 |
| `test-failover.sh` | 10.2, 10.3 |
| `old-db.lib.sh`, `report.py` : utilisés par les scripts ci-dessus | — |

## Valeurs à remplacer

Elles commencent toutes par `CHANGEME` :

```bash
grep -rn CHANGEME gitops
```

| Valeur | Fichier | Section |
|---|---|---|
| `CHANGEME_OPERATORS_REPO_URL`, `CHANGEME_ARGOCD_PROJECT` (et `path` si besoin) | `depot-operateurs/argocd/applications/*.yaml` | 4, 5, 13 |
| `CHANGEME_CATALOG` (valeur de `CATALOG` dans `env.sh`) | `depot-operateurs/operators/cnpg/subscription.yaml` | 3.3, 4 |
| `CHANGEME_NAMESPACE` (namespace de la base, `NS`) | `depot-operateurs/operators/cnpg-barman-plugin/` (`kustomization.yaml`, `rolebindings.yaml`) | 5 |
| `CHANGEME_SECRET_STORE`, `CHANGEME_VAULT_*` (clés du bucket dans Vault) | `depot-keycloak/overlays/CHANGEME_ENV/s3-credentials-externalsecret.yaml` | 6.2 |
| `CHANGEME_S3_URL`, `CHANGEME_S3_BUCKET` | `depot-keycloak/overlays/CHANGEME_ENV/database-backup.yaml` | 6.3 |
| `CHANGEME_DBNAME`, `CHANGEME_DBUSER` (base et compte actuels de Keycloak) | `depot-keycloak/base/database/cluster.yaml` | 6.4 |
| `CHANGEME_BLOCK_STORAGECLASS` (stockage bloc) | `depot-keycloak/base/database/cluster.yaml` | 6.4 |
| `CHANGEME_ENV` (nom du dossier) | l'overlay de l'environnement | 6 |

## Points d'attention

- **Compte de la base** : pas de fichier fourni. `tools/ha-db/db-account.sh vault` écrit
  `rhbk-db-app.yaml` à partir du Secret de base de données de Keycloak (section 6.1).
- **Plugin** : `manifest.yaml` est le manifeste officiel v0.16.0, à ne pas modifier. Les
  correctifs sont dans `kustomization.yaml`. Les images y sont fixées par empreinte, comme dans
  `images.txt`.
- **Opérateur** : version 1.30.2 (`startingCSV`, celle des images de `images.txt`), mises à jour en
  approbation `Manual`. L'installation doit être approuvée une fois (section 4).
- **Bascule de Keycloak** : `patch-keycloak-db.yaml` ne s'ajoute à l'overlay qu'à la section 8.2,
  dans un changement préparé à l'avance. Voir `kustomization-example.yaml`.
- **Noms des ressources** : `rhbk-db` et `rhbk-db-backup`, comme dans `env.example.sh`. Les changer
  dans les fichiers et dans `env.sh` à la fois.
