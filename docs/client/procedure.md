## 3. Avant de commencer

### 3.1 Prérequis

| Prérequis | Vérification |
|---|---|
| Droits d'administrateur du cluster | `oc auth can-i '*' '*'` répond `yes` |
| 3 workers au moins, 4 de préférence | `oc get nodes` |
| Architecture amd64 ou arm64 | commande ci-dessous |
| Stockage **bloc** (Ceph RBD, vSphere CSI, EBS…), jamais CephFS ni NFS | `oc get storageclass` |
| cert-manager (pour le plugin) | `oc get csv -A \| grep cert-manager` |
| Un bucket S3 dédié, **hors du cluster**, et ses clés | — |
| Accès à `ghcr.io` et au catalogue certifié, **ou** les images dans Quay | section 3.3 |
| RHBK en place ou à déployer, dans **son propre namespace** ; base actuelle dans un pod **ou sur une VM** | `oc get keycloak -A` |
| Base sur VM : joignable depuis le namespace de la nouvelle base et, dans `pg_hba.conf` et le pare-feu, ouverte au compte de Keycloak depuis **tous** les workers | section 8.1 |
| GitOps : accès en écriture au dépôt des opérateurs, à celui de la base et à celui de Keycloak | — |
| ArgoCD : un projet qui autorise les ressources de la section 13 | `oc get appproject -n openshift-gitops` |
| External Secrets Operator et accès à Vault ; une **entrée Vault pour le compte de la nouvelle base** | `oc get clustersecretstore` |
| `oc`, `python3` et `curl` sur le poste | — |

```bash
oc get nodes -o 'custom-columns=NOM:.metadata.name,ARCH:.status.nodeInfo.architecture,ZONE:.metadata.labels.topology\.kubernetes\.io/zone'
```

```bash
oc get packagemanifest cloudnative-pg -n openshift-marketplace -o jsonpath='{.status.catalogSource}{" "}{.status.defaultChannel}{"\n"}'
```

Attendu : `certified-operators stable-v1`. Ne pas confondre avec `cloud-native-postgresql`, la
version d'EDB, qui demande une licence.

PostgreSQL 14 à 18 sont [supportés avec RHBK 26.6](https://access.redhat.com/articles/7033107) ;
ce guide utilise la 18.

### 3.2 Variables

À adapter dans `env.sh` (aucun secret dans ce fichier) :

```bash
cp tools/ha-db/env.example.sh tools/ha-db/env.sh
```

`NS` est le namespace de la **nouvelle base**, `KC_NS` celui de **Keycloak** : ils sont différents
(section 6). `DBUSER` est l'utilisateur du **compte de la base**, celui de son entrée Vault (6.1).

Où est la base actuelle, et avec quel compte Keycloak s'y connecte. Commande à lancer là où
Keycloak tourne aujourd'hui (adapter le namespace) :

```bash
oc get keycloak -n rhbk -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.db}{"\n"}{end}'
```

- `host` est un Service du cluster (ex. `postgres-db`) : renseigner `OLD` et `OLD_NS`, et laisser
  `OLDHOST` vide.
- `host` est une VM : renseigner `OLDHOST` (et `OLDPORT`, `OLDDBNAME` si besoin). `DBNAME` est le nom
  de la nouvelle base, le même que sur la VM sauf raison contraire. `OLD_SECRET` est le Secret du
  compte de migration, créé à la section 8.1 : garder les valeurs du fichier.

Puis, **dans chaque terminal** :

```bash
source tools/ha-db/env.sh
```

### 3.3 Cluster sans accès à Internet : images à copier dans Quay

À faire **avant** la section 4. Sur un cluster qui accède à Internet, passer directement à la
section 4 : les manifestes sont les mêmes dans les deux cas, seul un miroir redirige les
téléchargements vers Quay.

#### Les images

Toutes existent en amd64 et arm64. Les empreintes (`sha256`) sont figées : ce sont celles du POC,
et celles des fichiers du dossier fourni.

| # | Image à récupérer | Version | Chemin dans Quay (après `$REG/`) | Rôle |
|---|---|---|---|---|
| 1 | `ghcr.io/cloudnative-pg/cloudnative-pg` | 1.30.2 | `cloudnative-pg/cloudnative-pg` | opérateur, et démarrage de chaque instance |
| 2 | `ghcr.io/cloudnative-pg/postgresql` | `18.7-202612070809-standard-trixie` | `cloudnative-pg/postgresql` | PostgreSQL, et sonde des tests |
| 3 | `ghcr.io/cloudnative-pg/plugin-barman-cloud` | v0.16.0 | `cloudnative-pg/plugin-barman-cloud` | plugin de sauvegarde |
| 4 | `ghcr.io/cloudnative-pg/plugin-barman-cloud-sidecar` | v0.16.0 | `cloudnative-pg/plugin-barman-cloud-sidecar` | sauvegarde, dans chaque pod de base |
| 5 | `registry.connect.redhat.com/enterprisedb/cloudnative-pg` | paquet OLM 1.30.2 | `enterprisedb/cloudnative-pg` | description de l'opérateur pour OpenShift |
| 6 | `registry.redhat.io/redhat/certified-operator-index` | `v4.20` : **prendre la version d'OpenShift de {client}** | `redhat/certified-operator-index` | catalogue, **si** {client} n'en a pas déjà une copie |

| # | Empreinte |
|---|---|
| 1 | `sha256:874a94c80994dda2fb16e5144c695829afbb77a0e381b573ea71626050b6e0f0` |
| 2 | `sha256:1c9eaa2c2ac01df8deb789cd992f50d5814fa5b47e97e9ee83849638bd62c93f` |
| 3 | `sha256:6404a416718bd7aad943c67a25a7bb20d0558b43edfeab0bf167f013ca435882` |
| 4 | `sha256:c669259e20ed1e11fad821f735c396c19d929985aa05b9544b13ecc8b5a386d0` |
| 5 | `sha256:3a36205a7a6c99d94c788718f95615c523fb7bf347a14d328573e1e1f671525b` |

Pour la 1, l'étiquette publique `1.30.2` désigne une **autre** variante : la récupérer par son
empreinte. Les images 1 à 5 sont listées dans `tools/ha-db/images.txt`.

À récupérer aussi, ce n'est pas une image : le
[manifeste du plugin](https://github.com/cloudnative-pg/plugin-barman-cloud/releases/download/v0.16.0/manifest.yaml).

Non compris dans cette liste : RHBK et cert-manager, supposés déjà installés, et l'image Keycloak.

#### Ce que Quay doit permettre

À transmettre à l'équipe qui l'administre. Dans `env.sh`, `REG` est l'hôte de Quay seul, sans
chemin (ex. `quay.example.com`) : les images arrivent dans les organisations ci-dessous.

- les **organisations** `cloudnative-pg`, `enterprisedb` et, si le catalogue doit être copié,
  `redhat`. Quay crée les dépôts à la première copie, pas les organisations ;
- un **compte robot en écriture** sur ces organisations, pour la copie (`podman login` ci-dessous) ;
- un **compte robot en lecture** dans le pull secret du cluster : les dépôts créés par une copie
  sont privés ;
- **garder les empreintes** : copier l'image multi-architecture entière, comme le fait
  `mirror-images.sh`. Une copie d'une seule architecture (`docker pull` puis `docker push`) change
  l'empreinte, et l'image devient introuvable pour OpenShift.

Pour tout ranger sous une seule organisation (ex. `REG=quay.example.com/redhat`), les chemins
deviennent imbriqués (`redhat/cloudnative-pg/postgresql`) : Quay doit alors accepter les noms de
dépôt imbriqués, à vérifier avec son administrateur.

**`REG` ne se termine jamais par `/cloudnative-pg` ni par `/enterprisedb`** : les scripts et le
miroir ajoutent eux-mêmes ces chemins. Avec `REG=…/redhat/cloudnative-pg`, les images seraient
cherchées dans `…/redhat/cloudnative-pg/cloudnative-pg/postgresql`, qui n'existe pas. Le contrôle
`mirror-images.sh check` (ci-dessous) répond `OK` pour les 5 images seulement avec la bonne valeur :
c'est celle-là qu'il faut garder dans `env.sh` pour créer le miroir.

#### Copier les images

Compte Red Hat nécessaire pour `registry.redhat.io` et `registry.connect.redhat.com`. Les mots de
passe sont demandés, sans s'afficher :

```bash
export REGISTRY_AUTH=$HOME/rhbk-registry-auth.json
```

```bash
podman login --authfile "$REGISTRY_AUTH" registry.connect.redhat.com && podman login --authfile "$REGISTRY_AUTH" registry.redhat.io && podman login --authfile "$REGISTRY_AUTH" "${REG%%/*}"
```

**Si un poste accède à la fois à Internet et à Quay** :

```bash
tools/ha-db/mirror-images.sh copy "$REG"
```

**Sinon**, en deux temps. Sur un poste relié à Internet :

```bash
tools/ha-db/mirror-images.sh save images-rhbk
```

Transférer le dossier `images-rhbk`, puis, sur un poste du réseau interne :

```bash
tools/ha-db/mirror-images.sh load images-rhbk "$REG"
```

Dans les deux cas, contrôler (attendu : `OK` pour les 5 images) :

```bash
tools/ha-db/mirror-images.sh check "$REG"
```

#### Le catalogue d'opérateurs

{client} en a peut-être déjà une copie. La commande suivante indique le catalogue qui contient
CloudNativePG :

```bash
oc get packagemanifest cloudnative-pg -n openshift-marketplace -o jsonpath='{.status.catalogSource}{"\n"}'
```

- **Elle répond un nom** : le mettre dans `CATALOG` (`env.sh`). C'est tout.
- **`NotFound`** : copier le catalogue (image 6), avec la version d'OpenShift de {client} :

```bash
OCP=v$(oc get clusterversion version -o jsonpath='{.status.desired.version}' | cut -d. -f1,2); oc image mirror -a "$REGISTRY_AUTH" --keep-manifest-list=true --filter-by-os='.*' "registry.redhat.io/redhat/certified-operator-index:$OCP=$REG/redhat/certified-operator-index:$OCP"
```

Le déclarer, puis mettre `CATALOG=certified-operators-interne` dans `env.sh` :

```bash
oc apply -f - <<E
apiVersion: operators.coreos.com/v1alpha1
kind: CatalogSource
metadata:
  name: certified-operators-interne
  namespace: openshift-marketplace
spec:
  sourceType: grpc
  image: $REG/redhat/certified-operator-index:$OCP
  displayName: Certified operators (interne)
  grpcPodConfig:
    securityContextConfig: restricted
E
```

Les copies finies, supprimer le fichier d'identifiants :

```bash
rm "$REGISTRY_AUTH"
```

#### Rediriger OpenShift vers Quay

D'abord, regarder ce qui existe : il existe peut-être déjà un miroir chez {client} pour ces deux registres.

```bash
oc get imagedigestmirrorset,imagetagmirrorset,imagecontentsourcepolicy
```

Sinon, le créer :

```bash
oc apply -f - <<E
apiVersion: config.openshift.io/v1
kind: ImageDigestMirrorSet
metadata:
  name: cloudnative-pg
spec:
  imageDigestMirrors:
    - source: ghcr.io/cloudnative-pg
      mirrors:
        - $REG/cloudnative-pg
    - source: registry.connect.redhat.com/enterprisedb
      mirrors:
        - $REG/enterprisedb
E
```

> **À faire valider par l'administrateur du cluster** : c'est un réglage de tous les nœuds. La
> création d'un `ImageDigestMirrorSet` ne doit pas les redémarrer, mais le **modifier ou le
> supprimer** peut le faire. Ce guide n'utilise pas d'`ImageTagMirrorSet`, dont la création
> redémarre les nœuds : toutes les images sont donc désignées par empreinte.

Attendre que les nœuds l'aient pris en compte : `UPDATED` à `True`, `UPDATING` à `False`, sur
chaque ligne. Les nœuds sont traités un par un : compter 5 à 10 minutes par nœud lors d'une
modification. Ne pas faire le test ci-dessous avant la fin.

```bash
oc get machineconfigpool
```

Vérifier les chemins du miroir. Attendu : `$REG/cloudnative-pg` et `$REG/enterprisedb`, avec la
valeur de `REG` validée par `mirror-images.sh check` :

```bash
oc get imagedigestmirrorset cloudnative-pg -o jsonpath='{range .spec.imageDigestMirrors[*]}{.source}{" -> "}{.mirrors}{"\n"}{end}'
```

Un chemin faux se corrige en relançant la commande `oc apply` ci-dessus avec la bonne valeur de
`REG` (les nœuds sont alors de nouveau mis à jour).

#### Vérifier l'accès

Le cluster doit connaître Quay. Cette commande n'affiche que les **noms** des registres, et
celui de Quay doit y figurer (inutile si la lecture est anonyme) :

```bash
oc get secret pull-secret -n openshift-config -o jsonpath='{.data.\.dockerconfigjson}' | base64 -d | python3 -c 'import json,sys; print(*json.load(sys.stdin)["auths"], sep="\n")'
```

Si Quay a un certificat d'une autorité privée, elle doit être déclarée :

```bash
oc get image.config.openshift.io cluster -o jsonpath='{.spec.additionalTrustedCA}{"\n"}'
```

Test réel, sur un nœud (il télécharge l'image PostgreSQL, comme le fera la base) :

```bash
oc run test-image -n "$NS" --image="$PGIMAGE" --restart=Never --command -- postgres --version; oc wait --for=jsonpath='{.status.phase}'=Succeeded pod/test-image -n "$NS" --timeout=180s && oc logs test-image -n "$NS"
```

Attendu : `postgres (PostgreSQL) 18.7`. En cas d'échec (délai dépassé), la raison est dans les événements du pod (accès refusé, image
introuvable, certificat) :

```bash
oc get pod test-image -n "$NS"; oc describe pod test-image -n "$NS" | sed -n '/^Events:/,$p'
```

Dans tous les cas, supprimer le pod ensuite :

```bash
oc delete pod test-image -n "$NS"
```

Le CatalogSource et l'ImageDigestMirrorSet sont des réglages du cluster : s'ils sont gérés en
GitOps par l'équipe de la plateforme, les ajouter à son dépôt plutôt que de les créer avec `oc apply`.
Le manifeste du plugin est déjà dans le dossier fourni (section 5) : rien à télécharger.

---

## 4. Installer l'opérateur

Tout passe par Git et ArgoCD. Les fichiers sont fournis dans le dossier fourni, dossier `gitops/` (voir son
`README.md`). Les valeurs à remplacer commencent par `CHANGEME` ; le namespace de la base et le nom de
l'instance sont déjà remplis si le dossier a été préparé pour elle. Trois emplacements sont concernés,
à adapter à l'organisation existante : le **dépôt des opérateurs** (sections 4 et 5), celui de la
**base** (section 6) et celui de **Keycloak** (section 8.3). Les droits nécessaires dans ArgoCD sont
décrits en section 13.

1. Copier `gitops/depot-operateurs/operators/cnpg/` dans le dépôt des opérateurs. Dans
   `subscription.yaml`, remplacer `CHANGEME_CATALOG` par la valeur de `CATALOG` (section 3.3).
2. Copier `gitops/depot-operateurs/argocd/applications/cnpg-operator.yaml` là où sont déclarées les
   autres Applications ArgoCD, et y renseigner `CHANGEME_OPERATORS_REPO_URL`,
   `CHANGEME_ARGOCD_PROJECT` et, si besoin, `path`.
3. Pousser, puis synchroniser l'Application `cnpg-operator` dans ArgoCD.

Ce que ces fichiers installent :

| Fichier | Contenu |
|---|---|
| `namespace.yaml` | namespace `cnpg-system` |
| `operatorgroup.yaml` | l'opérateur surveille tous les namespaces |
| `subscription.yaml` | opérateur `cloudnative-pg`, canal `stable-v1`, version `1.30.2` (`startingCSV`, celle des images de la section 3.3), mises à jour en approbation `Manual` |

`Manual` : une mise à jour de l'opérateur redémarre les instances une par une, avec une courte
bascule. On choisit donc quand elle a lieu. L'installation elle-même doit être approuvée, une fois,
en dehors de Git :

```bash
oc get installplan -n cnpg-system
```

```bash
oc get installplan -n cnpg-system -o name | xargs -I{} oc patch {} -n cnpg-system --type merge -p '{"spec":{"approved":true}}'
```

Vérifier, après une minute :

```bash
oc get csv,pods -n cnpg-system
```

Attendu : `cloudnative-pg.v1.30.2` en `Succeeded` et le pod `cnpg-controller-manager` en `Running`.

---

## 5. Installer le plugin de sauvegarde

1. Copier `gitops/depot-operateurs/operators/cnpg-barman-plugin/` dans le dépôt des opérateurs.
2. Renommer `overlays/CHANGEME_CLUSTER/` avec le nom du cluster. Dans ses deux fichiers,
   `kustomization.yaml` (`WATCH_NAMESPACE`) et `rolebindings.yaml`, le namespace doit être celui de
   la base (`NS`), qui doit déjà exister sur le cluster.
3. Copier `gitops/depot-operateurs/argocd/applications/cnpg-barman-plugin.yaml`, et le renseigner
   comme celui de l'opérateur. `path` désigne l'**overlay du cluster**.
4. Pousser, puis synchroniser l'Application `cnpg-barman-plugin`, **après** `cnpg-operator`.

| Dossier | Contenu |
|---|---|
| `base/` | le plugin, **identique pour tous les clusters** : rien à y remplir |
| `overlays/<cluster>/` | les namespaces des bases de **ce** cluster |

Un autre cluster reprend les mêmes fichiers : copier l'overlay sous son nom, y mettre ses namespaces,
et faire pointer son Application dessus.

Le plugin lui-même s'exécute dans `cnpg-system`, à côté de l'opérateur, et non dans le namespace de la
base. `base/` contient son manifeste officiel (`manifest.yaml`, version 0.16.0), à ne pas modifier, et
les correctifs :

| Correctif | Pourquoi |
|---|---|
| Retrait de l'UID fixe | refusé par OpenShift, qui attribue l'UID lui-même |
| Images désignées par leur empreinte | le miroir d'OpenShift ne redirige vers Quay que les images désignées ainsi |
| `WATCH_NAMESPACE` et `rolebindings.yaml` (valeurs dans l'overlay) | **droits limités aux namespaces des bases** |
| Suppression de la ClusterRoleBinding `plugin-barman-cloud-binding` | le manifeste officiel donne au plugin des droits sur les Secrets, Roles et RoleBindings de **tous** les namespaces du cluster |

Plusieurs bases dans des namespaces différents : dans l'overlay du cluster, les lister dans
`WATCH_NAMESPACE`, séparés par des virgules sans espace, et ajouter un RoleBinding par namespace dans
`rolebindings.yaml`. Ne pas supprimer `WATCH_NAMESPACE` : le plugin surveillerait tous les namespaces et
aurait besoin de droits sur les Secrets de tout le cluster. Un namespace absent
de l'un ou de l'autre ne peut pas être sauvegardé.

Vérifier :

```bash
oc rollout status deploy/barman-cloud -n cnpg-system && oc get certificate -n cnpg-system
```

Attendu : déploiement terminé, 2 certificats `True`. Puis les droits : `yes` pour le namespace de
la base, `no` ailleurs.

```bash
for n in "$NS" openshift-config; do echo "$n: $(oc auth can-i list secrets -n "$n" --as=system:serviceaccount:cnpg-system:plugin-barman-cloud)"; done
```

`yes` partout : le plugin avait été installé avant, sans limitation, et sa liaison est restée.
La supprimer :

```bash
oc delete clusterrolebinding plugin-barman-cloud-binding --ignore-not-found
```

### Plugin déjà installé avec l'ancienne organisation (jusqu'à la V1.5)

Les fichiers étaient alors directement dans `cnpg-barman-plugin/`. Passer à `base/` et `overlays/` dans
cet ordre, pour que l'Application ne pointe jamais sur un dossier vide :

1. Ajouter `base/` et `overlays/<cluster>/`, **sans supprimer** les anciens fichiers. Pousser.
2. Dans l'Application du plugin, changer `path` pour l'overlay du cluster.
3. Actualiser (*Refresh*) et regarder les différences : au plus le Deployment `barman-cloud`, et
   **aucune suppression**. Sinon, ne pas synchroniser.
4. Synchroniser, sans l'option `Prune`, puis refaire les vérifications ci-dessus.
5. Supprimer les trois anciens fichiers à la racine de `cnpg-barman-plugin/` (`kustomization.yaml`,
   `manifest.yaml`, `rolebindings.yaml`) et pousser. L'Application doit rester `Synced`.

---

## 6. Créer la base

La base est **séparée de Keycloak** : son propre namespace (`NS`), son propre dossier Git et sa
propre Application ArgoCD. Keycloak, dans son namespace (`KC_NS`), n'y est relié qu'au moment de la
section 8.3, par l'adresse de la base et par le compte. D'autres instances se créent plus tard de la
même façon (section 6.8).

Les fichiers de cette section sont dans `gitops/depot-base-de-donnees/` :

| Dossier | Contenu |
|---|---|
| `base/database/` | la base et sa sauvegarde quotidienne, **communes à toutes les instances** : rien à y remplir |
| `overlays/{instance}/` | les valeurs d'**une** instance : toutes les valeurs à remplir sont ici |

Les `CHANGEME` de `base/database/cluster.yaml` **restent en place** : l'overlay de chaque instance les
remplace par un patch. Ne pas faire de « rechercher-remplacer » sur tout le dossier.

Ces fichiers vont dans le dépôt Git choisi pour la base, un dépôt dédié ou un dossier à part
d'un dépôt existant, **pas dans l'overlay de Keycloak** : le champ `namespace:` de cet overlay
placerait la base dans le namespace de Keycloak.

La base actuelle n'est pas touchée avant la section 8, et Keycloak continue de l'utiliser. Les
sauvegardes sont activées **dès la création** : les ajouter plus tard redémarre le primaire sans
bascule (3 min 26 de coupure mesurées pendant le POC).

Les noms des ressources dans les fichiers sont ceux de `env.example.sh` : `rhbk-db` (`DB`), le même
pour toutes les instances, et `rhbk-db-backup-{instance}` (`STORE`, `S3_SECRET`), propre à
l'instance. Vérifier que `env.sh` contient bien ces noms :

```bash
echo "$NS | $DB | $STORE | $S3_SECRET"
```

### 6.1 Compte de la base

La base a **son propre compte**, dans sa propre entrée Vault : elle ne dépend d'aucun ExternalSecret
existant. Keycloak lira la même entrée, avec son propre ExternalSecret, à la section 8.3.

1. L'équipe Vault crée l'entrée : un utilisateur (`DBUSER` dans `env.sh`) et un mot de passe fort.
2. Dans `overlays/{instance}/rhbk-db-app.yaml`, renseigner :

| Valeur | Quoi |
|---|---|
| `CHANGEME_SECRET_STORE` | le ClusterSecretStore qui accède à cette entrée (`oc get clustersecretstore`) |
| `CHANGEME_VAULT_PATH_DB` | le chemin de l'entrée dans Vault |
| `CHANGEME_VAULT_KEY_DB_USER`, `CHANGEME_VAULT_KEY_DB_PASSWORD` | les noms des deux clés à ce chemin |

Ces valeurs indiquent seulement **où** lire le compte : le mot de passe reste dans Vault, il n'est
jamais écrit dans ce fichier. L'ExternalSecret crée le Secret `rhbk-db-app`, au format attendu par
CloudNativePG. CloudNativePG crée l'utilisateur avec ce mot de passe, propriétaire de la
base.

### 6.2 Bucket S3 (à adapter en fonction des contraintes {client})

Un bucket dédié aux sauvegardes des bases, **hors du cluster**, avec un dossier par instance (6.3),
ou un bucket par instance. Ses clés sont rangées dans Vault, par l'équipe qui l'administre. Dans
`overlays/{instance}/s3-credentials-externalsecret.yaml`, renseigner :

| Valeur | Quoi |
|---|---|
| `CHANGEME_SECRET_STORE` | le ClusterSecretStore (le même qu'en 6.1, en général) |
| `CHANGEME_VAULT_PATH_S3` | le chemin des clés dans Vault |
| `CHANGEME_VAULT_KEY_ACCESS_KEY`, `CHANGEME_VAULT_KEY_SECRET_KEY` | les noms des deux clés à ce chemin |

L'ExternalSecret crée le Secret `rhbk-db-backup-{instance}`, avec les clés `AWS_ACCESS_KEY_ID` et
`AWS_SECRET_ACCESS_KEY`.

### 6.3 Réglages de sauvegarde

Dans `overlays/{instance}/database-backup.yaml` (ressource ObjectStore `rhbk-db-backup-{instance}`),
renseigner `CHANGEME_S3_BUCKET` et `CHANGEME_S3_URL`. `retentionPolicy` est la durée de conservation des sauvegardes, à faire valider
(7 jours dans le fichier).

Les sauvegardes vont dans le dossier `{instance}/` du bucket (`destinationPath`). **Deux instances ne
doivent jamais partager le même chemin** : l'archivage de la seconde serait refusé.

**Si le S3 a un certificat d'une autorité privée** : ajouter à l'overlay un Secret `s3-ca` contenant
ce certificat d'autorité sous la clé `ca.crt` (il n'est pas secret et peut être dans Git), et
décommenter le bloc `endpointCA` du fichier.

### 6.4 La base

La base est décrite dans `base/database/cluster.yaml`, commun à toutes les instances. Ses valeurs se
renseignent dans le bloc `patches` de `overlays/{instance}/kustomization.yaml` :

| Valeur | Quoi |
|---|---|
| `CHANGEME_DBNAME` | le nom de la base (`DBNAME`), le même que l'actuelle sauf raison contraire |
| `CHANGEME_DBUSER` | l'utilisateur du compte de la base (`DBUSER`), **le même que dans Vault** (6.1) |
| `CHANGEME_BLOCK_STORAGECLASS` | la StorageClass **bloc** (`SC`), deux fois |

Le nom de l'ObjectStore (`barmanObjectName`) y est déjà : `rhbk-db-backup-{instance}`. Il doit rester
identique au `metadata.name` de `database-backup.yaml`.

Les autres réglages sont dans `cluster.yaml`. Les modifier à cet endroit change **toutes** les
instances ; pour une seule, ajouter une opération au patch de son overlay. Par exemple, pour la taille
du volume de données :

```yaml
      - op: replace
        path: /spec/storage/size
        value: 20Gi
```

Ces réglages :

| Réglage | Effet |
|---|---|
| `instances: 3` | 1 primaire et 2 secondaires (leur rôle : section 11, « Les 3 pods et leurs Services ») |
| `podAntiAffinityType: required` | jamais deux instances sur le même nœud. Sur plusieurs zones, remplacer `topologyKey` par `topology.kubernetes.io/zone` (il faut alors 3 zones) |
| `synchronous` | une écriture n'est confirmée qu'une fois présente sur le primaire **et** sur au moins un secondaire |
| `smartShutdownTimeout: 10` | Keycloak garde ses connexions ouvertes : inutile d'attendre les 180 s par défaut à l'arrêt d'une instance |
| `localeProvider: builtin` | langue intégrée à PostgreSQL, indépendante du système de l'image, gère les accents |
| `imageName` | PostgreSQL 18.7, par empreinte (identique à `PGIMAGE`) |
| `storage`, `walStorage` | 5 Go de données, 2 Go de journaux : **à ajuster au volume réel de la base** |
| `resources` | processeur et mémoire de chaque pod : valeurs et modification en section 11, « Processeur et mémoire » |
| `Prune=false,Delete=false` | ArgoCD ne supprime jamais la base, même si le fichier ou l'Application est retiré |

### 6.5 Sauvegarde quotidienne

`base/database/scheduledbackup.yaml` : une sauvegarde complète chaque nuit à 02:00 UTC, plus une
dès la création. Rien à renseigner.

### 6.6 L'overlay et l'Application de la base

Dans `overlays/{instance}/kustomization.yaml`, le champ `namespace:` est le namespace de la base
(`NS`). C'est aussi celui que le plugin est autorisé à gérer (`WATCH_NAMESPACE`, section 5) ; le plugin,
lui, reste dans `cnpg-system`. Adapter le chemin `../../base/database` si besoin.

L'Application ArgoCD de la base pointe sur ce dossier, avec le namespace de la base comme
destination et l'option `SkipDryRunOnMissingResource=true`. `argocd/rhbk-db-{instance}.yaml` en est un
exemple ; la créer comme les autres Applications. Son projet ArgoCD doit autoriser les types de la
section 13.

### 6.7 Pousser et synchroniser

Contrôler le rendu de l'overlay avant de pousser, depuis le dossier qui contient `overlays/`. D'abord,
il ne doit rester aucune valeur à remplir. Attendu : aucune ligne.

```bash
oc kustomize overlays/{instance} | grep CHANGEME
```

Puis la validation par le cluster. Attendu : `OK`.

```bash
oc kustomize overlays/{instance} | oc apply --server-side --force-conflicts --dry-run=server --field-manager=argocd-controller -f - >/dev/null && echo OK
```

Pousser. Avant de synchroniser, les différences de l'Application dans ArgoCD doivent montrer **cinq
nouvelles ressources** : les ExternalSecrets `rhbk-db-app` et `rhbk-db-backup-{instance}`, l'ObjectStore
`rhbk-db-backup-{instance}`, le Cluster `rhbk-db` et le ScheduledBackup `rhbk-db-daily`.

Synchroniser. ArgoCD crée les ressources dans l'ordre : les deux ExternalSecrets et l'ObjectStore,
puis la base, puis la sauvegarde quotidienne.

```bash
oc wait --for=condition=Ready "cluster.postgresql.cnpg.io/$DB" -n "$NS" --timeout=600s
```

Deux à trois minutes. Puis vérifier le compte (le mot de passe n'est pas affiché). Attendu : la
valeur de `DBUSER`.

```bash
oc get secret "$DB-app" -n "$NS" -o jsonpath='{.data.username}' | base64 -d; echo
```

Rien ne s'affiche, ou la base reste en attente : l'ExternalSecret ne lit pas Vault. La raison est
dans ses conditions :

```bash
oc get externalsecret "$DB-app" -n "$NS" -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.message}{"\n"}{end}'
```

### 6.8 Plus tard : ajouter une autre instance

Chaque instance a son namespace, et n'a rien en commun avec les autres que `base/database`, l'opérateur
et le plugin.

1. **Plugin** (section 5) : créer le nouveau namespace. Puis, dans l'overlay du cluster, l'ajouter à
   `WATCH_NAMESPACE`, après une virgule, avec un RoleBinding dans `rolebindings.yaml`. Pousser et synchroniser. Sans cela, la nouvelle base ne peut
   pas être sauvegardée.
2. **Vault** : une nouvelle entrée pour son compte (6.1).
3. **Git** : copier `overlays/{instance}/` sous le nom de la nouvelle instance, et y remplacer partout
   `{instance}` par ce nom (ObjectStore, Secret, dossier S3), ainsi que le namespace, le chemin Vault
   et les valeurs du patch. Contrôler qu'il ne reste rien de l'ancienne instance. Attendu : aucune
   ligne.

   ```bash
   grep -rn "{instance}" overlays/<nouvelle-instance>
   ```

4. **ArgoCD** : une Application par instance, sur ce nouveau dossier (6.6), puis les sections 6.7 et 7.
5. **`env.sh`** : en garder un par instance, par exemple `env-<nouvelle-instance>.sh`, avec ses
   valeurs. Charger celui de l'instance concernée avant toute commande.

---

## 7. Vérifier la base

```bash
oc get cluster.postgresql.cnpg.io "$DB" -n "$NS"; oc get pods -n "$NS" -l "cnpg.io/cluster=$DB" -o wide
```

Attendu : `Cluster in healthy state`, 3 pods `2/2` sur 3 nœuds différents.

```bash
P=$(oc get cluster.postgresql.cnpg.io "$DB" -n "$NS" -o jsonpath='{.status.currentPrimary}'); oc exec -n "$NS" "$P" -c postgres -- psql -U postgres -Atc "select application_name, state, sync_state from pg_stat_replication"
```

Attendu : 2 lignes `streaming|quorum`.

```bash
oc get cluster.postgresql.cnpg.io "$DB" -n "$NS" -o jsonpath='{.status.conditions[?(@.type=="ContinuousArchiving")].status}{"\n"}'
```

Attendu : `True` (les journaux arrivent bien dans le bucket).

```bash
oc get backup.postgresql.cnpg.io -n "$NS"
```

Attendu : une sauvegarde `completed`. **Ne pas migrer tant que ces 4 points ne sont pas bons.**

---

## 8. Migrer les données et brancher Keycloak

**Coupure : environ une minute** pour une petite base (55 s mesurées pour 12 Mo). Le temps de copie
augmente avec la taille. À faire dans une fenêtre de maintenance.

**Avant la fenêtre** :

- créer le compte de migration (8.1) et vérifier qu'il accède à la base actuelle ;
- préparer le branchement de Keycloak (8.3) dans une branche (ou une demande de fusion) du dépôt de
  Keycloak, **sans le fusionner** : après la copie, l'ancienne base est en lecture seule, et
  Keycloak ne peut plus authentifier personne tant que le branchement n'est pas fait.

Trois comptes interviennent, chacun pour un seul usage :

| Compte | Usage | D'où il vient |
|---|---|---|
| Compte de la base (`rhbk-db-app`) | propriétaire des données, utilisé par Keycloak | son entrée Vault (6.1) |
| Compte de migration (`old-db-account`) | **lire et geler** la base actuelle, le temps de la migration | le compte que Keycloak utilise aujourd'hui (8.1) |
| Super-utilisateur `postgres` | écrire dans la nouvelle base pendant la copie | local au pod de la base, sans mot de passe : il suffit du droit `oc exec` dans le namespace de la base |

### 8.1 Compte de migration (base actuelle sur VM)

Le script de copie joint la VM depuis un pod temporaire du namespace de la base. Il lui faut, dans
ce namespace, un Secret avec **le compte que Keycloak utilise aujourd'hui** sur la base actuelle.
Ce doit être ce compte, et pas un autre compte qui aurait des droits sur la base : le script gèle la
base en passant **ce compte** en lecture seule et en fermant **ses** sessions. Avec un autre compte,
l'ancien Keycloak continuerait d'écrire pendant la copie, et ces écritures seraient perdues.

Ce Secret est temporaire, hors de Git : il est supprimé une fois la migration validée (section 9).
L'utilisateur et le mot de passe sont demandés, sans s'afficher :

```bash
read -rp 'Utilisateur actuel de Keycloak : ' U; read -rsp 'Mot de passe (non affiché) : ' P; echo; oc create secret generic "$OLD_SECRET" -n "$NS" --from-literal=username="$U" --from-file=password=<(printf %s "$P"); unset P
```

Vérifier l'accès, bien avant la fenêtre (ne modifie rien). Attendu : `read-only for Keycloak: no`.

```bash
tools/ha-db/old-db.sh status
```

`no pg_hba.conf entry` ou délai dépassé : la VM refuse les connexions venant de ce cluster ou de ce
namespace. Faire ouvrir le `pg_hba.conf` et le pare-feu de la VM pour **tous** les workers du
cluster (le pod temporaire peut être placé sur n'importe lequel).

Base actuelle dans un pod du cluster : pas de compte de migration. Le script passe par `oc exec`
dans ce pod (`OLD`, namespace `OLD_NS`) ; renseigner `OLDUSER` si le compte de Keycloak n'est pas
`DBUSER`.

### 8.2 Copier les données

```bash
tools/ha-db/migrate.sh
```

Le script :

1. refuse de continuer si la nouvelle base n'est pas vide ;
2. passe l'ancienne base **en lecture seule** pour le compte de Keycloak, pour qu'aucune écriture ne
   soit oubliée ;
3. copie les données et garde une copie dans `~/rhbk-db-backup/` — **données sensibles**
   (comptes, empreintes des mots de passe), à protéger. Dans la nouvelle base, tout appartient au
   **compte de la base** (`DBUSER`), quel que soit le propriétaire dans l'ancienne ;
4. compare le nombre de lignes de chaque table, les index et les contraintes.

En cas d'échec, il rouvre l'ancienne base en écriture et ne change rien d'autre. En cas de succès,
l'ancienne base **reste** en lecture seule : enchaîner tout de suite.

Pendant la copie, Keycloak est en lecture seule : les pages s'affichent, mais **les connexions
échouent**, car chaque connexion écrit une session dans la base.

**Sans mettre l'ancienne base en lecture seule** : arrêter d'abord l'ancien Keycloak (`instances: 0`
dans sa ressource, sur son cluster), puis lancer :

```bash
tools/ha-db/migrate.sh --no-freeze
```

Le script ne change alors rien sur l'ancienne base. Il affiche le nombre de sessions ouvertes de
Keycloak : **il doit être à 0**. Sinon, l'ancien Keycloak écrit encore, et ce qu'il écrit après le début
de la copie est perdu. Ne pas redémarrer l'ancien Keycloak ensuite, sauf pour un retour en arrière.

### 8.3 Brancher Keycloak

Le changement, préparé à l'avance dans le dépôt de Keycloak, avec les fichiers de
`gitops/depot-keycloak/overlays/CHANGEME_ENV/` :

1. `keycloak-db-externalsecret.yaml` : le compte de la base pour Keycloak, dans **son** namespace
   (Keycloak ne peut pas lire le Secret `rhbk-db-app` d'un autre namespace). Mêmes valeurs qu'en
   6.1 : même store, **même entrée Vault**. Il crée le Secret `keycloak-db`.
2. `patch-keycloak-db.yaml` : la connexion à la nouvelle base. Remplacer
   `CHANGEME_DATABASE_NAMESPACE` (`NS`) et `CHANGEME_DBNAME`.
3. Les ajouter au `kustomization.yaml` de l'overlay de Keycloak (voir `kustomization-example.yaml`).
   Si l'overlay modifie déjà ces champs de la ressource Keycloak, les changer à cet endroit plutôt
   que de les ajouter. **Keycloak déployé pour la première fois** : écrire ces valeurs directement
   dans sa ressource Keycloak, sans patch.

Dès que `migrate.sh` a réussi : fusionner, puis dans ArgoCD, **Refresh** puis **Sync** de
l'Application de Keycloak, sans attendre la synchronisation automatique.

Ce que contient la ressource Keycloak ensuite :

```yaml
spec:
  instances: 2
  db:
    host: rhbk-db-rw.<namespace de la base>.svc
    database: <DBNAME>
    usernameSecret:
      name: keycloak-db
      key: username
    passwordSecret:
      name: keycloak-db
      key: password
    poolMaxSize: 20
  additionalOptions:
    - name: db-url-properties
      value: "?connectTimeout=5&socketTimeout=15&tcpKeepAlive=true"
```

| Réglage | Pourquoi |
|---|---|
| `host: rhbk-db-rw.<namespace>.svc` | ce Service désigne toujours le primaire de la nouvelle base. Depuis un autre namespace, le nom complet est nécessaire |
| `usernameSecret`, `passwordSecret` | le compte de la base, lu dans la même entrée Vault que celle de la base |
| `instances: 2` | un pod Keycloak reste disponible si l'autre est perdu |
| `poolMaxSize: 20` | avec 5, une bascule a bloqué Keycloak environ 7 min : toutes les connexions étaient prises par des requêtes qui s'attendaient entre elles. Pods × pool doit rester sous la limite de la base (100) |
| `socketTimeout=15` | abandonne en 15 s une connexion morte. **L'augmenter (ex. 600) avant une montée de version de RHBK**, dont la migration peut lancer de longues requêtes |

L'ajout dans `additionalOptions` suppose que cette liste existe déjà dans la ressource Keycloak.
Si `spec.db` contient `url` au lieu de `host`, remplacer l'adresse dans `url`.

**Réseau** : si le namespace de la base refuse par défaut le trafic entrant (NetworkPolicy), ajouter
à l'overlay de la base `networkpolicy-allow-keycloak.yaml`, avec le namespace de Keycloak. À
vérifier avant la fenêtre :

```bash
oc get networkpolicy -n "$NS"
```

Ne pas faire le branchement avec `oc patch` : ArgoCD annulerait la modification, ou Git et le
cluster ne correspondraient plus.

### 8.4 Vérifier

```bash
oc rollout status "statefulset/$KC" -n "$KC_NS" --timeout=300s
```

```bash
oc get statefulset "$KC" -n "$KC_NS" -o jsonpath='{range .spec.template.spec.containers[0].env[*]}{.name}={.value}{"\n"}{end}' | grep -E '^KC_DB_(URL_HOST|URL_PROPERTIES|POOL_MAX)'
```

```bash
curl -s -o /dev/null -w '%{http_code}\n' "$KC_URL/realms/master"
```

Attendu : `KC_DB_URL_HOST=rhbk-db-rw.<namespace de la base>.svc` et `200`. Aucune connexion ne doit
rester sur l'ancienne base (pod ou VM) :

```bash
tools/ha-db/old-db.sh status
```

Attendu : `read-only for Keycloak: YES` et `open Keycloak sessions: 0`. Pour finir, **se connecter
à la console d'administration** avec un compte existant.

Si le nouveau Keycloak remplace un Keycloak d'un autre cluster, basculer ensuite le trafic (DNS,
route) vers ce cluster.

### 8.5 Tester la copie sans basculer

Pour répéter la copie avant la vraie migration, sans nouveau Keycloak et **sans coupure** : avec
`--no-freeze`, l'ancienne base n'est ni modifiée ni mise en lecture seule, et le Keycloak actuel
continue de fonctionner.

```bash
tools/ha-db/migrate.sh --no-freeze
```

La copie est l'état de la base au début de l'export. Keycloak continuant d'écrire, quelques tables
peuvent avoir un nombre de lignes différent (sessions, événements) : le script les affiche, c'est
normal. Attendu : `identical: indexes and constraints`, puis `OK, TEST COPY ONLY`.

**Cette copie ne sert qu'au test** : ne pas y brancher Keycloak. Avant la vraie migration, vider la
nouvelle base (ci-dessous) et supprimer les copies de `~/rhbk-db-backup/`, qui contiennent des données
sensibles.

**Vider la nouvelle base.** Cette commande efface **toutes** ses données : jamais quand un Keycloak
l'utilise.

```bash
P=$(oc get cluster.postgresql.cnpg.io "$DB" -n "$NS" -o jsonpath='{.status.currentPrimary}'); oc exec -n "$NS" "$P" -c postgres -- psql -U postgres -d "$DBNAME" -c 'drop schema public cascade' -c 'create schema public authorization pg_database_owner' -c 'grant usage on schema public to public'
```

---

## 9. Revenir en arrière

L'ancienne base est intacte. **Tout ce qui a été modifié depuis le branchement est perdu.**

1. Rouvrir l'ancienne base en écriture (il faut encore le compte de migration de la section 8.1). Après
   une copie avec `--no-freeze`, remettre plutôt `instances` à sa valeur sur l'ancien Keycloak :

```bash
tools/ha-db/old-db.sh unfreeze
```

2. Annuler le branchement dans Git : `git revert` du changement de la section 8.3, pousser, puis
   **Refresh** et **Sync** de l'Application de Keycloak. Keycloak reprend l'ancienne adresse de la
   base (le nom de la VM). Si le trafic avait été basculé vers ce cluster, le remettre sur l'ancien
   Keycloak.
3. Vérifier comme en section 8.4 : `KC_DB_URL_HOST` doit être le nom de la VM.

La nouvelle base reste en place, sans être utilisée. Avant une nouvelle tentative, la vider, une fois
que plus aucun Keycloak ne l'utilise (commande à la fin de la section 8.5) : `migrate.sh` refuse une
base qui ne l'est pas.

Après plusieurs jours sans incident : supprimer le compte de migration, puis, plus tard, l'ancienne
base.

```bash
oc delete secret "$OLD_SECRET" -n "$NS"
```

---

## 10. Tester

À faire avant la mise en production, puis une à deux fois par an. Noter les durées. Les scripts
agissent directement sur le cluster, hors de Git : la base de test de la section 10.1 est créée puis
supprimée par le script, et ArgoCD n'y touche pas.

### 10.1 Restauration à une date donnée (sans impact)

```bash
tools/ha-db/test-restore.sh
```

Le script écrit 100 lignes témoins, les efface pour simuler une erreur, puis restaure une **copie**
de la base à l'instant d'avant. Attendu : `TEST OK`. La copie est supprimée à la fin.

### 10.2 Perte du primaire (coupure d'environ 30 s)

```bash
tools/ha-db/test-failover.sh pod
```

Le script supprime brutalement le pod du primaire, pendant que deux sondes tournent : une écrit
dans la base deux fois par seconde, l'autre tente un login avec un utilisateur inexistant (ces
échecs apparaissent dans les événements de Keycloak). Attendu : `LOST: 0` et une courte coupure
dans chaque sonde.

### 10.3 Perte d'un nœud (coupure d'environ 2 min)

**Toutes les applications de ce nœud s'arrêtent aussi.** Prévenir leurs responsables. Le script
affiche les pods concernés et demande de taper le nom du nœud :

```bash
tools/ha-db/test-failover.sh node
```

Attendu : `LOST: 0`. Le nœud redémarre sans arrêt propre, comme après une panne de courant, puis
revient seul. Vérifier ensuite que tout le cluster est sain (la commande ne doit rien afficher) :

```bash
oc get co --no-headers | awk '$3!="True"||$4!="False"||$5!="False"'
```

---

## 11. Exploiter au quotidien

### État

```bash
oc get cluster.postgresql.cnpg.io,scheduledbackup,backup.postgresql.cnpg.io -n "$NS"
```

```bash
oc get objectstore "$STORE" -n "$NS" -o jsonpath='{.status.serverRecoveryWindow}{"\n"}'
```

La seconde donne la date la plus ancienne restaurable et la dernière sauvegarde réussie.

### Les 3 pods et leurs Services

Chaque pod est une instance PostgreSQL complète, avec **sa propre copie de toutes les données**, sur
son propre volume et son propre nœud :

| Pod | Rôle |
|---|---|
| 1 **primaire** | le seul qui accepte les écritures. Keycloak y est connecté |
| 2 **secondaires** (*standby*, *replica*) | reçoivent en continu les écritures du primaire. Ils acceptent les lectures et refusent les écritures |

Une écriture est confirmée quand elle est sur le primaire **et** sur au moins un secondaire. Si le
primaire est perdu, l'opérateur promeut un secondaire : **aucune écriture confirmée n'est perdue**.

Les rôles ne sont pas attachés à un nom de pod : après une bascule, `$DB-1` peut être secondaire.
Pour voir qui est quoi (colonne `INSTANCEROLE`) :

```bash
oc get pods -n "$NS" -l "cnpg.io/cluster=$DB" -L cnpg.io/instanceRole
```

Il ne faut donc jamais se connecter à un pod par son nom ou son adresse, mais à un **Service**, que
l'opérateur met à jour à chaque bascule :

| Service | Instances derrière | Pour qui |
|---|---|---|
| `rhbk-db-rw` | le primaire | **Keycloak** |
| `rhbk-db-ro` | les secondaires | **consultation, outils des DBA** |
| `rhbk-db-r` | toutes, primaire compris | lecture qui doit continuer même sans secondaire. Les écritures n'y sont pas bloquées si la connexion tombe sur le primaire |

Dans le cluster, leur adresse est `<service>.<namespace de la base>.svc`, port 5432.

### Processeur et mémoire

Valeurs fournies, dans `base/database/cluster.yaml`. Elles s'appliquent à **chacun** des 3 pods :

| | `requests` (réservé) | `limits` (maximum) | Réservé pour les 3 pods |
|---|---|---|---|
| Processeur | `250m` | `1` | 0,75 CPU |
| Mémoire | `1Gi` | `1Gi` | 3 Gi |

C'est un point de départ. Comparer avec la consommation réelle, Keycloak branché et en charge :

```bash
oc adm top pods -n "$NS" --containers
```

Pour changer ces valeurs **sur une instance**, ajouter à la fin du patch de
`overlays/{instance}/kustomization.yaml` (exemple, avec les mêmes espaces) :

```yaml
      - op: replace
        path: /spec/resources
        value:
          requests:
            cpu: 500m
            memory: 2Gi
          limits:
            cpu: "2"
            memory: 2Gi
```

Pour **toutes** les instances, changer `resources` dans `base/database/cluster.yaml`.

- **Les pods redémarrent un par un**, avec une courte bascule : le faire avant de brancher Keycloak,
  ou à une heure creuse.
- Garder la même mémoire dans `requests` et `limits` : le pod est ainsi sûr d'avoir la mémoire
  prévue.
- `shared_buffers` (256 Mo), le cache de PostgreSQL, ne suit pas la mémoire du pod : l'usage est de le
  fixer à environ un quart de celle-ci, dans `postgresql.parameters`.
- Le conteneur de sauvegarde (`plugin-barman-cloud`), présent dans chaque pod, n'a pas de limites. Si
  un quota du namespace en exige, les ajouter dans `database-backup.yaml`, sous
  `instanceSidecarConfiguration.resources`.

Vérifier ce qui est appliqué :

```bash
oc get cluster.postgresql.cnpg.io "$DB" -n "$NS" -o jsonpath='{.spec.resources}{"\n"}'
```

### Accès des DBA aux données

CloudNativePG n'a pas d'interface pour voir les données. Les solutions ci-dessous se connectent aux
**secondaires** (`rhbk-db-ro`) : les DBA ne chargent pas le primaire, et ne peuvent rien y modifier.

| Besoin | Solution | Ce qui est ouvert sur le réseau |
|---|---|---|
| Consulter les données | **A.** pgAdmin dans le cluster, ouvert dans un navigateur. **Solution conseillée** : rien à connaître d'OpenShift | une page Web, pour les adresses des DBA |
| Brancher un outil existant, hors du cluster (DBeaver, supervision, rapports) | **B.** un Service `LoadBalancer` sur les secondaires | la base elle-même, pour des adresses précises |
| Dépanner, pour l'équipe qui gère OpenShift | **C.** `oc port-forward` depuis son poste | rien |

> **Attention** : un accès depuis l'extérieur expose des **données sensibles** (comptes, adresses,
> empreintes des mots de passe, clés et secrets des applications). Les lire suffit pour nuire. Les accès A
> et B doivent être validés par l'équipe sécurité.

Règles à respecter :

- **Ne jamais exposer `rhbk-db-rw`**, ni donner le compte de Keycloak (`DBUSER`) à une personne ou à un
  outil : il peut tout modifier et tout supprimer. Utiliser le compte de lecture ci-dessous.
- **Ne jamais modifier les tables de Keycloak en SQL** : Keycloak ne le voit pas (caches) et peut ne
  plus fonctionner. Passer par sa console ou son API d'administration.
- Autoriser les seules adresses nécessaires, et toujours chiffrer (`sslmode=require` au minimum).
- Les exports faits depuis un outil sont aussi sensibles que la base : les limiter, les
  supprimer après usage.

#### Compte en lecture seule

À créer d'abord, quelle que soit la solution. Les fichiers sont fournis dans `overlays/{instance}/` :

1. **Vault** : une nouvelle entrée, avec un utilisateur (par exemple `dba_lecture`) et un mot de passe.
2. `dba-account-externalsecret.yaml` : le store, le chemin et les clés de cette entrée.
3. `patch-dba-account.yaml` : remplacer `CHANGEME_DBA_USER` par **le même utilisateur** que dans Vault.
4. Dans `kustomization.yaml`, enlever le `# ` devant `- dba-account-externalsecret.yaml` et devant
   `- path: patch-dba-account.yaml`.
5. Pousser et synchroniser. La base ne redémarre pas.

Vérifier que le compte est créé. Attendu : il apparaît dans `reconciled`.

```bash
oc get cluster.postgresql.cnpg.io "$DB" -n "$NS" -o jsonpath='{.status.managedRolesStatus.byStatus}{"\n"}'
```

Puis l'autoriser à se connecter à la base, **une seule fois** : CloudNativePG réserve la connexion au
propriétaire. Adapter `dba_lecture`. Attendu : `GRANT`.

```bash
P=$(oc get cluster.postgresql.cnpg.io "$DB" -n "$NS" -o jsonpath='{.status.currentPrimary}'); oc exec -n "$NS" "$P" -c postgres -- psql -U postgres -c "grant connect on database \"$DBNAME\" to \"dba_lecture\""
```

Ce compte lit toutes les tables et les statistiques de PostgreSQL, n'écrit rien, et est limité à 30
connexions par instance, tous DBA confondus (un onglet de requête de pgAdmin en prend une).

Pour le supprimer : remettre les deux `# ` dans `kustomization.yaml`, pousser, synchroniser, puis le
retirer de la base (l'enlever de Git ne suffit pas) :

```bash
P=$(oc get cluster.postgresql.cnpg.io "$DB" -n "$NS" -o jsonpath='{.status.currentPrimary}'); oc exec -n "$NS" "$P" -c postgres -- psql -U postgres -c "revoke connect on database \"$DBNAME\" from \"dba_lecture\"" -c 'drop role "dba_lecture"'
```

#### A. pgAdmin, dans un navigateur

L'installation et l'usage sont décrits en section 14.

#### B. Outil existant, hors du cluster

Une Route OpenShift ne convient pas : elle est faite pour le Web, pas pour les connexions PostgreSQL
habituelles. Il faut un Service `LoadBalancer`, donc un répartiteur dans le cluster. Avec MetalLB,
attendu : au moins une plage d'adresses.

```bash
oc get ipaddresspools.metallb.io -A
```

1. `patch-dba-external-service.yaml` (fourni dans `overlays/{instance}/`) : remplacer
   `CHANGEME_ALLOWED_IP` par l'adresse de la machine de l'outil, une ligne par adresse.
2. Dans `kustomization.yaml`, enlever le `# ` devant `- path: patch-dba-external-service.yaml`.
3. Pousser et synchroniser, puis faire ouvrir le port 5432 vers l'adresse obtenue
   (`EXTERNAL-IP`) sur le pare-feu :

```bash
oc get svc "$DB-ro-ext" -n "$NS"
```

`EXTERNAL-IP` reste à `<pending>` : aucun répartiteur ne fournit d'adresse. Si le namespace de la base
refuse par défaut le trafic entrant, une NetworkPolicy doit aussi autoriser ces adresses.

L'outil se connecte à cette adresse, port 5432, avec le compte en lecture seule et
`sslmode=require`. **Vérifier ensuite qu'une machine non autorisée est bien refusée.**

La création et la suppression de ce Service ont été testées, mais **pas une connexion à travers un
répartiteur**, ni le filtre d'adresses : les valider d'abord hors production. Pour le fermer,
remettre le `# ` dans `kustomization.yaml`, pousser et synchroniser, puis vérifier que le Service a
disparu.

#### C. Dépannage, avec `oc port-forward`

Pour une personne qui a `oc` et un compte OpenShift.

```bash
oc port-forward -n "$NS" "svc/$DB-ro" 15432:5432
```

Laisser ce terminal ouvert, puis se connecter avec l'outil :

| Champ | Valeur |
|---|---|
| Hôte, port | `localhost`, `15432` |
| Base | le nom de la base (`DBNAME`) |
| Utilisateur, mot de passe | le compte en lecture seule (Vault) |
| SSL | `require` |

Ou avec `psql` :

```bash
psql "host=localhost port=15432 dbname=$DBNAME user=dba_lecture sslmode=require"
```

Les tables de Keycloak sont dans le schéma `public` : par exemple `realm`, `client`, `user_entity`.

La connexion s'arrête avec la commande. `lost connection to pod` s'affiche si l'outil ferme
brutalement sa connexion ou si le pod redémarre : relancer la commande. La personne a
besoin, dans le namespace de la base, de lire les pods et les Services et du droit `create` sur
`pods/portforward`. **Ne pas lui donner `pods/exec`** (inclus dans les rôles `edit` et `admin`) sans le
vouloir : il donne un accès super-utilisateur à la base, sans mot de passe.

#### À savoir pour les outils

- Un secondaire peut avoir un **léger retard** sur le primaire.
- Une requête longue peut être annulée (`canceling statement due to conflict with recovery`) : la
  relancer, ou la découper.
- Après une bascule, une connexion déjà ouverte peut se retrouver sur le nouveau primaire : c'est le
  compte en lecture seule qui garantit que l'outil n'écrit rien.
- Les tables de Keycloak changent d'une version à l'autre : un rapport en SQL est à revérifier après
  chaque montée de version.

### Sauvegarde immédiate (avant une montée de version de RHBK, par exemple)

```bash
oc create -f - <<E
apiVersion: postgresql.cnpg.io/v1
kind: Backup
metadata:
  generateName: $DB-manuel-
  namespace: $NS
spec:
  cluster:
    name: $DB
  method: plugin
  pluginConfiguration:
    name: barman-cloud.cloudnative-pg.io
E
```

### Restaurer pour de vrai (base perdue ou données corrompues)

On ne restaure pas *dans* la base existante : on crée une **nouvelle** base à partir des
sauvegardes, puis on y branche Keycloak. La base se restaure dans le dépôt de la base, le
branchement se fait dans celui de Keycloak.

1. Ajouter à l'overlay de la base le fichier `cluster-restore.yaml` ci-dessous. Y remplacer `rhbk-dbv2` si
   besoin (nom de la nouvelle base), la date visée **en UTC**, et les `CHANGEME` par les valeurs du
   patch de `kustomization.yaml`. Ajouter le fichier à ses `resources`. Sans la ligne `recoveryTarget`, la base revient au dernier état connu. Elle
   archive sous un **autre** `serverName` que l'ancienne, pour ne pas écraser ses sauvegardes.

```yaml
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: rhbk-dbv2
  annotations:
    argocd.argoproj.io/sync-options: SkipDryRunOnMissingResource=true,Prune=false,Delete=false
spec:
  instances: 3
  imageName: ghcr.io/cloudnative-pg/postgresql:18.7-202612070809-standard-trixie@sha256:1c9eaa2c2ac01df8deb789cd992f50d5814fa5b47e97e9ee83849638bd62c93f
  primaryUpdateMethod: switchover
  smartShutdownTimeout: 10
  bootstrap:
    recovery:
      source: origine
      database: CHANGEME_DBNAME
      owner: CHANGEME_DBUSER
      secret:
        name: rhbk-db-app
      recoveryTarget:
        targetTime: "2027-01-15 09:30:00+00"
  externalClusters:
    - name: origine
      plugin:
        name: barman-cloud.cloudnative-pg.io
        parameters:
          barmanObjectName: rhbk-db-backup-{instance}
          serverName: rhbk-db
  postgresql:
    synchronous:
      method: any
      number: 1
      dataDurability: required
      failoverQuorum: true
    parameters:
      shared_buffers: 256MB
  plugins:
    - name: barman-cloud.cloudnative-pg.io
      enabled: true
      isWALArchiver: true
      parameters:
        barmanObjectName: rhbk-db-backup-{instance}
        serverName: rhbk-dbv2
  affinity:
    enablePodAntiAffinity: true
    topologyKey: kubernetes.io/hostname
    podAntiAffinityType: required
  storage:
    storageClass: CHANGEME_BLOCK_STORAGECLASS
    size: 5Gi
  walStorage:
    storageClass: CHANGEME_BLOCK_STORAGECLASS
    size: 2Gi
  resources:
    requests:
      cpu: 250m
      memory: 1Gi
    limits:
      cpu: "1"
      memory: 1Gi
```

2. Pousser, synchroniser, puis attendre la fin de la restauration :

```bash
oc wait --for=condition=Ready cluster.postgresql.cnpg.io/rhbk-dbv2 -n "$NS" --timeout=1800s
```

3. Contrôler les données. Puis, dans le dépôt de la base, faire porter la sauvegarde quotidienne sur
   `rhbk-dbv2`, par un patch de plus dans le `kustomization.yaml` de l'overlay
   (`scheduledbackup.yaml` est commun à toutes les instances) :

   ```yaml
     - target:
         kind: ScheduledBackup
         name: rhbk-db-daily
       patch: |-
         - op: replace
           path: /spec/cluster/name
           value: rhbk-dbv2
   ```

   Dans celui de Keycloak, mettre `rhbk-dbv2-rw.<namespace de la base>.svc`
   comme adresse (`patch-keycloak-db.yaml`) ; pousser et synchroniser les deux Applications.
4. Dans `env.sh`, mettre `DB=rhbk-dbv2`. Le compte reste le Secret `rhbk-db-app`, utilisé par les
   deux bases.

L'ancienne base reste en place (`Delete=false`) jusqu'à sa suppression volontaire, à la main.

### Changer le mot de passe

Le compte de la base et celui de Keycloak viennent de la même entrée de Vault : modifier le mot de
passe dans Vault, puis forcer la mise à jour des deux Secrets sans attendre leur rafraîchissement
(1 h), chacun dans son namespace :

```bash
oc annotate externalsecret "$DB-app" -n "$NS" force-sync="$(date +%s)" --overwrite; oc annotate externalsecret keycloak-db -n "$KC_NS" force-sync="$(date +%s)" --overwrite
```

La base applique le nouveau mot de passe d'elle-même. Redémarrer ensuite Keycloak :

```bash
oc rollout restart "statefulset/$KC" -n "$KC_NS"
```

### Mettre à jour

| Quoi | Comment | Effet |
|---|---|---|
| PostgreSQL (18.x → 18.y) | changer `imageName` dans `cluster.yaml` : **toutes les instances** sont concernées. Pour commencer par une seule, la changer par un patch dans son overlay (`/spec/imageName`) | instances une par une, courte bascule |
| Opérateur | approuver le nouvel InstallPlan (section 4) ; mettre à jour `startingCSV` dans Git | idem |
| Plugin | nouveau `manifest.yaml` et nouvelles empreintes dans `base/kustomization.yaml` (section 5) : concerne tous les clusters | idem |
| Cluster déconnecté | copier d'abord les nouvelles images, par empreinte (section 3.3) | — |
| PostgreSQL version majeure | procédure dédiée de CloudNativePG, à tester avant | coupure |

Toujours : une sauvegarde immédiate avant, et un environnement de test d'abord. **Après** chaque
mise à jour de l'opérateur ou du plugin, vérifier que l'archivage fonctionne et refaire une
sauvegarde immédiate (ci-dessus) : pendant le POC, le passage de l'opérateur en 1.31.0 a arrêté
les sauvegardes sans autre signe.

```bash
oc get cluster.postgresql.cnpg.io "$DB" -n "$NS" -o jsonpath='{range .status.conditions[?(@.type=="ContinuousArchiving")]}{.status} {.message}{"\n"}{end}'
```

Attendu : `True`.

### À ne jamais faire

- `oc delete cluster.postgresql.cnpg.io …` sur la base en service : **supprime aussi les volumes**.
- Exposer `rhbk-db-rw` hors du cluster, ou donner le compte de Keycloak à un outil (« Accès des DBA aux
  données », ci-dessus).
- Retirer l'annotation `Prune=false,Delete=false` du Cluster : ArgoCD pourrait alors supprimer la
  base.
- Modifier à la main (`oc patch`, `oc edit`) une ressource gérée par ArgoCD : passer par Git.
- Réutiliser un `serverName` dans le même chemin S3 pour une autre base : mélange les sauvegardes.
- Remplir les `CHANGEME` de `base/database/cluster.yaml` : ces valeurs sont propres à chaque instance et
  vont dans son overlay.

---

## 12. Dépannage

| Symptôme | Cause | Solution |
|---|---|---|
| Coupure de 3 min à l'arrêt d'une instance | l'arrêt « doux » attend 180 s que Keycloak ferme ses connexions | `smartShutdownTimeout: 10` |
| Coupure de plusieurs minutes en ajoutant les sauvegardes | le primaire sans archivage est redémarré sur place, sans bascule | activer les sauvegardes dès la création |
| Après une bascule, Keycloak reste `0/1`, `acquisition timeout` dans ses logs | pool de connexions saturé | `poolMaxSize: 20` ; en urgence, redémarrer ses pods |
| Keycloak ne joint pas la base (`Connection refused`, délai dépassé, `UnknownHost`) | adresse incomplète, ou NetworkPolicy du namespace de la base | adresse `rhbk-db-rw.<namespace de la base>.svc` ; `networkpolicy-allow-keycloak.yaml` (section 8.3) |
| `too many connections for role` avec le compte des DBA | plus de 30 connexions ouvertes sur la même instance | fermer les onglets de requête inutiles, ou augmenter `connectionLimit` dans `patch-dba-account.yaml` |
| `permission denied for database` avec le compte des DBA | CloudNativePG réserve la connexion au propriétaire de la base | `grant connect` (section 11, « Compte en lecture seule ») |
| `password authentication failed` dans les logs de Keycloak | Secret `keycloak-db` différent de `rhbk-db-app` | même entrée Vault des deux côtés ; forcer la mise à jour (section 11, « Changer le mot de passe ») |
| `migrate.sh` ou `old-db.sh` : `Secret old-db-account not found` | compte de migration absent ou déjà supprimé | le recréer (section 8.1) |
| `barman-cloud` refusé par OpenShift (SCC) | UID fixe dans le manifeste officiel | correctif de la section 5 |
| `ImagePullBackOff` | image absente de Quay, empreinte différente, ou accès refusé | `mirror-images.sh check`, puis les vérifications de la section 3.3 |
| Le CSV de l'opérateur n'apparaît pas (cluster déconnecté) | catalogue ou paquet OLM (images 5 et 6) inaccessibles | `oc get catalogsource,pods -n openshift-marketplace` ; `oc describe installplan -n cnpg-system` |
| `ContinuousArchiving` à `False` | S3 injoignable, clés ou certificat | logs : commande ci-dessous |
| `SSL validation failed … No such file or directory` dans ces logs | le fichier de certificat indiqué n'existe plus dans le pod (ex. `service-ca.crt` après le passage en 1.31) | `endpointCA` dans un Secret, ou un point d'accès S3 au certificat public, puis redémarrer les instances |
| Après un redémarrage, l'ancien primaire reste non prêt (`waiting for the switchover`, `ArchiveWAL` en erreur) | il doit d'abord archiver ses derniers journaux, avec l'ancienne configuration | corriger l'archivage, puis supprimer ce pod : il est recréé avec ses données |
| Base bloquée : `unknown namespace for the cache` | namespace absent de `WATCH_NAMESPACE` du plugin | l'ajouter, avec son RoleBinding (section 5) |
| `ContinuousArchiving` à `False`, `Expected empty archive` dans les logs | le chemin S3 contient déjà les sauvegardes d'une autre base de même `serverName` | un chemin par instance dans `destinationPath` (section 6.3) |
| Nom contenant `CHANGEME` refusé à la synchronisation | une valeur du patch n'a pas été remplie | `oc kustomize overlays/{instance} \| grep CHANGEME` (section 6.7) |
| Une instance reste `Pending` | plus de nœud libre (une instance par nœud) | remettre le nœud, ou en ajouter un |
| Écritures bloquées, lectures possibles | aucun secondaire disponible | rétablir un secondaire |
| `Peer authentication failed` avec `psql` | pas d'utilisateur précisé | ajouter `-U postgres` |
| ArgoCD `OutOfSync` sur le Cluster | valeur par défaut ajoutée par l'opérateur | écrire `enabled: true` dans `plugins` |
| ArgoCD refuse de synchroniser : `… is not permitted in project` | le projet ArgoCD n'autorise pas ce type de ressource ou ce namespace | compléter le projet (section 13) |
| Synchronisation de l'Application de la base en erreur : `could not find the requested resource` | l'opérateur ou le plugin n'est pas encore installé | sections 4 et 5 d'abord, puis resynchroniser |
| Subscription synchronisée, mais pas d'opérateur | l'installation attend son approbation | approuver l'InstallPlan (section 4) |
| Une modification faite avec `oc patch` disparaît | ArgoCD rétablit ce qui est dans Git | faire la modification dans Git |

```bash
P=$(oc get cluster.postgresql.cnpg.io "$DB" -n "$NS" -o jsonpath='{.status.currentPrimary}'); oc logs -n "$NS" "$P" -c plugin-barman-cloud --tail=50
```

```bash
oc logs -n cnpg-system deploy/cnpg-controller-manager --tail=50
```

Connexions de Keycloak vues par la base (`idle in transaction` pendant plus d'une minute = blocage) :

```bash
P=$(oc get cluster.postgresql.cnpg.io "$DB" -n "$NS" -o jsonpath='{.status.currentPrimary}'); oc exec -n "$NS" "$P" -c postgres -- psql -U postgres -Atc "select client_addr, state, count(*), max(now()-state_change) from pg_stat_activity where usename='$DBUSER' group by 1,2"
```

---

## 13. Annexe : fichiers fournis et réglages d'ArgoCD

### Fichiers du dossier fourni

Les valeurs à remplacer commencent toutes par `CHANGEME` (`grep -rn CHANGEME gitops`), sauf
celles de `base/database/cluster.yaml` et de la base du plugin, qui restent en place (section 6). Le `README.md` du dossier fourni
les décrit une par une.

| Section | Fichiers (dossier `gitops/`) |
|---|---|
| 4. Opérateur | `depot-operateurs/operators/cnpg/`, `depot-operateurs/argocd/applications/cnpg-operator.yaml` |
| 5. Plugin | `depot-operateurs/operators/cnpg-barman-plugin/` (`base/` et `overlays/CHANGEME_CLUSTER/`), `depot-operateurs/argocd/applications/cnpg-barman-plugin.yaml` |
| 6.1 Compte de la base | `depot-base-de-donnees/overlays/{instance}/rhbk-db-app.yaml` |
| 6.2 Bucket | `depot-base-de-donnees/overlays/{instance}/s3-credentials-externalsecret.yaml` |
| 6.3 Réglages de sauvegarde | `depot-base-de-donnees/overlays/{instance}/database-backup.yaml` |
| 6.4 Valeurs de la base | `depot-base-de-donnees/overlays/{instance}/kustomization.yaml` (bloc `patches`) |
| 6.4, 6.5 Base et sauvegarde quotidienne, communes | `depot-base-de-donnees/base/database/` (rien à remplir) |
| 6.6 Overlay et Application de la base | `depot-base-de-donnees/overlays/{instance}/kustomization.yaml`, `depot-base-de-donnees/argocd/rhbk-db-{instance}.yaml` |
| 8.3 Branchement de Keycloak | `depot-keycloak/overlays/CHANGEME_ENV/` (`keycloak-db-externalsecret.yaml`, `patch-keycloak-db.yaml`, `kustomization-example.yaml`) |
| 11. Accès des DBA, facultatif | `depot-base-de-donnees/overlays/{instance}/` : `dba-account-externalsecret.yaml`, `patch-dba-account.yaml`, `patch-dba-external-service.yaml` |
| 14. pgAdmin, facultatif | `depot-pgadmin/` (`base/`, `overlays/{instance}/`, `argocd/pgadmin-{instance}.yaml`) |
| 8.3 Réseau, si besoin | `depot-base-de-donnees/overlays/{instance}/networkpolicy-allow-keycloak.yaml` |

Les scripts de `tools/ha-db/` se lancent depuis un poste, hors de Git, depuis le dossier qui contient
`tools/`. Le compte de migration (section 8.1) est le seul objet créé hors de Git, pour la durée de
la migration.

### Ordre de création

Les annotations `argocd.argoproj.io/sync-wave` des fichiers fixent l'ordre, dans l'Application de
la base : les ExternalSecrets et l'ObjectStore (`-1`), puis la base (`0`), puis la sauvegarde
quotidienne (`1`). L'opérateur et le plugin, dans deux autres Applications, doivent être installés
avant : l'option `SkipDryRunOnMissingResource=true` évite seulement une erreur de validation tant
que leurs types de ressources n'existent pas. Keycloak n'est branché qu'à la section 8.3.

### Projet ArgoCD

Le projet (`CHANGEME_ARGOCD_PROJECT`) des Applications `cnpg-operator` et `cnpg-barman-plugin` doit
autoriser :

| Quoi | Valeurs |
|---|---|
| Namespaces de destination | `cnpg-system` et le namespace de la base (`NS`, pour le RoleBinding du plugin), un par instance |
| Ressources à l'échelle du cluster | `Namespace`, `CustomResourceDefinition`, `ClusterRole`, `ClusterRoleBinding` |
| Ressources des namespaces | celles d'OLM (`OperatorGroup`, `Subscription`), de cert-manager (`Issuer`, `Certificate`), ainsi que `Deployment`, `Service`, `ServiceAccount`, `Secret`, `Role`, `RoleBinding` |

Le projet de l'Application de la base doit autoriser, dans le namespace de la base, les types
`Cluster`, `ScheduledBackup` (groupe `postgresql.cnpg.io`), `ObjectStore` (groupe
`barmancloud.cnpg.io`), `ExternalSecret` et, si besoin, `NetworkPolicy`. Celui de Keycloak doit
autoriser `ExternalSecret` dans le namespace de Keycloak.

Le compte de service d'ArgoCD doit aussi avoir les droits correspondants dans le cluster. Avec
l'instance d'ArgoCD de la plateforme (`openshift-gitops`), c'est en général déjà le cas pour les
opérateurs. Pour les nouveaux types de la base, vérifier (adapter le nom du compte de service) :

```bash
oc auth can-i create clusters.postgresql.cnpg.io -n "$NS" --as=system:serviceaccount:openshift-gitops:openshift-gitops-argocd-application-controller
```

---

## 14. pgAdmin : consulter la base depuis un navigateur

Facultatif. pgAdmin est une application Web pour PostgreSQL : les DBA ouvrent une page, se connectent,
et voient les tables. Rien à installer sur leur poste.

```
Navigateur du DBA → Route HTTPS → pgAdmin → rhbk-db-ro → secondaires
```

- pgAdmin a **son propre namespace**, son dossier Git et son Application : on peut l'arrêter ou le
  supprimer sans toucher à la base.
- Il ne peut joindre **que la base** (NetworkPolicy), et se connecte avec le **compte en lecture
  seule**.
- C'est un outil communautaire, non supporté par Red Hat. Suivre ses nouvelles versions, pour les
  correctifs de sécurité.

### 14.1 Préparer

1. **Compte en lecture seule** de la base, avec son `grant connect` (section 11).
2. **Namespace** de pgAdmin, par exemple `pgadmin-{instance}`, créé comme les autres et géré par
   ArgoCD.
3. **Vault** : une entrée avec le mot de passe du premier compte de pgAdmin.
4. **Image** pgAdmin 9.20, à copier dans Quay (organisation `dpage`, à créer), en gardant son
   empreinte. Depuis un poste qui accède à Internet et à Quay, connecté comme en section 3.3 :

```bash
oc image mirror -a "$REGISTRY_AUTH" --keep-manifest-list=true --filter-by-os='.*' "docker.io/dpage/pgadmin4@sha256:be5b963a2c81bef2aef121e88d0258842b9594f096d83eb95ab6b11f071e1077=$REG/dpage/pgadmin4:9.20"
```

Vérifier. Attendu : `OK`.

```bash
oc image info -a "$REGISTRY_AUTH" --filter-by-os=linux/amd64 "$REG/dpage/pgadmin4@sha256:be5b963a2c81bef2aef121e88d0258842b9594f096d83eb95ab6b11f071e1077" >/dev/null && echo OK
```

Pas de miroir à créer pour cette image : l'overlay donne directement son adresse dans Quay.

### 14.2 Remplir les fichiers

Dans `gitops/depot-pgadmin/`, même organisation que la base : `base/` est commun, **rien à y
remplir**. Les valeurs sont dans `overlays/{instance}/` :

| Fichier | Valeurs |
|---|---|
| `kustomization.yaml` | `CHANGEME_PGADMIN_NAMESPACE` ; `CHANGEME_REGISTRY` (valeur de `REG`) ; `CHANGEME_ADMIN_EMAIL`, identifiant du premier compte, en forme d'adresse mail ; `CHANGEME_BLOCK_STORAGECLASS` ; `CHANGEME_PGADMIN_HOST`, nom de la page sans `https://` ; `CHANGEME_DBA_NETWORKS`, adresses des DBA séparées par des espaces |
| `servers.json` | `CHANGEME_DBNAME` ; `CHANGEME_DBA_USER`, le compte en lecture seule (deux fois) |
| `pgadmin-admin-externalsecret.yaml` | le store, le chemin et la clé de l'entrée Vault |

Créer ensuite l'Application (exemple : `argocd/pgadmin-{instance}.yaml`). Son projet doit autoriser,
dans ce namespace : `Deployment`, `Service`, `PersistentVolumeClaim`, `ConfigMap`, `Route`,
`NetworkPolicy` et `ExternalSecret`.

Contrôler, depuis le dossier qui contient `overlays/`. Attendu : aucune ligne.

```bash
oc kustomize overlays/{instance} | grep CHANGEME
```

Pousser et synchroniser, puis attendre le démarrage (adapter le namespace) :

```bash
oc rollout status deployment/pgadmin -n pgadmin-{instance} --timeout=300s
```

Si le namespace de la base refuse par défaut le trafic entrant, y autoriser celui de pgAdmin : copier
`networkpolicy-allow-keycloak.yaml` (section 8.3) sous un autre nom, changer son `metadata.name`, et
mettre le namespace de pgAdmin.

### 14.3 Première connexion et comptes des DBA

1. Ouvrir `https://<nom de la page>`, avec `CHANGEME_ADMIN_EMAIL` et le mot de passe de Vault.
2. Changer ce mot de passe dans pgAdmin. Celui de Vault ne sert qu'au tout premier démarrage.
3. Créer **un compte par DBA**, avec le rôle `User`, dans la gestion des utilisateurs (*User Management*). Ne
   pas partager un compte : on ne saurait plus qui s'est connecté.

Ou utiliser les comptes de l'entreprise (14.5).

### 14.4 Utiliser pgAdmin

1. Se connecter, puis ouvrir **Servers → Keycloak {instance} (lecture seule)**.
2. Saisir le mot de passe du **compte en lecture seule de la base**. Il est demandé à chaque session, et
   n'est jamais enregistré.
3. Les tables sont dans **Databases → la base → Schemas → public → Tables**. Pour lancer une
   requête : **Tools → Query Tool**.

Il y a donc deux mots de passe : celui de pgAdmin, propre à chaque DBA, et celui de la base, commun.

Toute écriture est refusée (`cannot execute … in a read-only transaction`). La session se ferme après
30 minutes sans activité. Après 3 mots de passe faux, un compte local est bloqué : l'administrateur de
pgAdmin le débloque.

La liste des bases vient de `servers.json` et est rechargée à chaque démarrage : un serveur ajouté à la main
par l'administrateur disparaît, il faut l'ajouter dans Git. Pour une autre base, ajouter une entrée
`"2"` dans ce fichier, et son namespace dans la NetworkPolicy.

### 14.5 Facultatif : comptes de l'entreprise (LDAP, Active Directory)

Les DBA se connectent alors avec leur compte habituel, et un départ de l'entreprise ferme aussi cet accès.
**Ne pas utiliser ce Keycloak pour se connecter à pgAdmin** : s'il est en panne, les DBA n'auraient plus
accès au moment où ils en ont besoin.

1. `ldap.yaml` : l'entrée Vault du compte qui lit l'annuaire, l'adresse IP de l'annuaire, et le certificat
   de son autorité (`CHANGEME_LDAP_CA`, texte entre les lignes `BEGIN` et `END`, avec les mêmes
   espaces au début de chaque ligne).
2. `patch-ldap.yaml` : l'adresse de l'annuaire, le compte qui le lit, l'endroit où chercher, et **le
   groupe des DBA**. Sans ce groupe, tous les comptes de l'annuaire pourraient entrer.
3. Dans `kustomization.yaml`, enlever le `# ` devant `- ldap.yaml` et devant
   `- path: patch-ldap.yaml`. Pousser et synchroniser.
4. Vérifier qu'un DBA peut se connecter, **et qu'une personne hors du groupe est refusée**.

Les comptes locaux restent utilisables, même si l'annuaire est en panne.

### 14.6 Vérifier la sécurité

| Contrôle | Attendu |
|---|---|
| Ouvrir la page depuis une adresse non autorisée | connexion fermée, aucune page |
| Dans le Query Tool : `select current_user, pg_is_in_recovery()` | le compte en lecture seule, et `true` (secondaire) |
| Dans le Query Tool : `create table essai (id int)` | refusé |

Si les DBA passent par un proxy ou un VPN, l'adresse à autoriser est celle que voit le routeur
d'OpenShift. Les connexions et les adresses sont dans les logs du pod :

```bash
oc logs -n pgadmin-{instance} deployment/pgadmin --tail=50
```

Le certificat entre le routeur et pgAdmin est renouvelé par OpenShift, mais pgAdmin ne le relit qu'au
démarrage. **Le redémarrer au moins tous les 6 mois**, par exemple lors de sa mise à jour :

```bash
oc rollout restart deployment/pgadmin -n pgadmin-{instance}
```

### 14.7 Mettre à jour, supprimer

- **Mettre à jour** : copier la nouvelle image dans Quay, puis changer son empreinte dans
  `base/deployment.yaml`.
- **Supprimer** : supprimer l'Application avec ses ressources, puis le volume, qu'ArgoCD garde
  volontairement (`oc delete pvc pgadmin`), puis le compte de la base (section 11).

Testé sur le cluster de démonstration : démarrage sans droit particulier, filtre d'adresses,
isolement réseau, lecture, refus d'écriture, compte supplémentaire, redémarrage, et LDAPS avec un annuaire
OpenLDAP. **Pas testé** : Active Directory, le filtre par groupe `memberOf`, et la lecture des secrets de
pgAdmin dans Vault.
