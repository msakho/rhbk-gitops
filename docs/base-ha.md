# Base de données en haute disponibilité pour RHBK (CloudNativePG)

Ce guide remplace la base PostgreSQL unique de Red Hat build of Keycloak (RHBK) par une base à
**3 instances avec bascule automatique**, sauvegardée en continu vers un stockage S3. Il contient
toutes les commandes, dans l'ordre. Les scripts sont dans `tools/ha-db/` : les transmettre avec
le guide.

## Sommaire

1. [Ce que ça apporte](#1-ce-que-ça-apporte)
2. [Avant de commencer](#2-avant-de-commencer)
3. [Installer l'opérateur](#3-installer-lopérateur)
4. [Installer le plugin de sauvegarde](#4-installer-le-plugin-de-sauvegarde)
5. [Créer la base](#5-créer-la-base)
6. [Vérifier la base](#6-vérifier-la-base)
7. [Migrer les données et basculer Keycloak](#7-migrer-les-données-et-basculer-keycloak)
8. [Revenir en arrière](#8-revenir-en-arrière)
9. [Tester](#9-tester)
10. [Exploiter au quotidien](#10-exploiter-au-quotidien)
11. [Dépannage](#11-dépannage)
12. [Annexe : le POC sur le sandbox](#12-annexe--le-poc-sur-le-sandbox)

---

## 1. Ce que ça apporte

| | Base actuelle | Base HA |
|---|---|---|
| Instances | 1 | 3 (1 primaire, 2 secondaires), une par nœud |
| Perte d'un pod ou d'un nœud | arrêt jusqu'au redémarrage | bascule automatique |
| Écritures confirmées | sur un seul volume | sur le primaire **et** au moins un secondaire |
| Sauvegarde | `pg_dump` manuel | quotidienne + journaux en continu |
| Restauration | à l'heure du dernier `pg_dump` | à une date et une heure données |

Keycloak se connecte au Service `rhbk-db-rw`, qui suit toujours le primaire : après une bascule,
il n'y a rien à reconfigurer.

### Résultats mesurés (POC, OpenShift 4.20, RHBK 26.6)

| Test | Écritures confirmées perdues | Base indisponible | Keycloak indisponible |
|---|---|---|---|
| Suppression brutale du pod primaire | 0 | 28 s | 28 s |
| Redémarrage brutal du nœud du primaire | 0 | 1 min 41 | 90 s, puis 12 s au retour du nœud |
| Migration depuis une base sur VM (simulée, 12 Mo) | 0 | lecture seule pendant 9 s (17 s pour tout le script) | non mesuré (pas de Keycloak dans la simulation) |
| Restauration à une date donnée (base de 12 Mo) | — | 64 à 74 s pour la copie, 100 s pour une base complète à 3 instances | — |

À lire avec prudence : la perte du pod donne 27 à 28 s à chaque passage, mais la perte du nœud n'a été
mesurée qu'une fois avec ces réglages, sur un sandbox dont tous les nœuds sont dans la même zone. **À refaire sur la plateforme cible** (section 9).

### Ce qu'il faut accepter

- **Pas de support éditeur.** Le support Red Hat couvre RHBK et OpenShift, pas CloudNativePG.
  L'équipe d'exploitation doit savoir dérouler les sections 9 à 11. Un support payant peut être
  pris plus tard auprès d'un [prestataire](https://cloudnative-pg.io/support/).
- **Composants.** L'opérateur vient du catalogue certifié d'OpenShift. Le plugin de sauvegarde et
  l'image PostgreSQL (base Debian) sont communautaires.
- **Droits du plugin.** Son manifeste officiel lui donne, dans **tous** les namespaces, le droit de
  lire et créer des Secrets, des Roles et des RoleBindings. La section 4 les limite aux namespaces
  des bases. L'opérateur, installé pour tous les namespaces, garde des droits sur les Secrets de
  tout le cluster (il en a besoin pour les comptes et les certificats des bases) : à valider avec
  l'équipe sécurité.
- **Mises à jour de l'opérateur.** Pendant le POC, une mise à jour automatique (1.30.2 vers 1.31.0)
  a arrêté les sauvegardes sans alerte. D'où l'approbation `Manual` (section 3) et la vérification
  des sauvegardes après chaque mise à jour (section 10).
- **Priorité aux données.** Si les deux secondaires sont perdus, les écritures attendent plutôt
  que de risquer une perte (`dataDurability: required`).

### Ce qui n'a pas été testé

- Un nœud **définitivement** perdu : avec 3 workers, la 3e instance reste en attente, faute de
  nœud libre. Un 4e worker est recommandé.
- La perte du nœud qui porte l'**opérateur** (un seul pod), en même temps que celle du primaire :
  la bascule attend qu'OpenShift recrée ce pod, par défaut après environ 5 minutes.
- La perte d'un site ou d'une zone.
- L'installation complète sur un cluster déconnecté (section 2.3) : la copie des images est testée,
  pas le catalogue ni la redirection.
- La migration depuis une **vraie VM** : elle a été simulée par une base PostgreSQL 15 placée dans
  un autre namespace et jointe seulement par le réseau, avec un compte Keycloak non administrateur.
  Le pare-feu et le `pg_hba.conf` de la VM ne sont pas testés, ni la bascule de Keycloak dans ce
  cas (elle l'est avec une base dans un pod).
- Les alertes sur la base et ses sauvegardes : à mettre en place avant la production.

---

## 2. Avant de commencer

### 2.1 Prérequis

| Prérequis | Vérification |
|---|---|
| Droits d'administrateur du cluster | `oc auth can-i '*' '*'` répond `yes` |
| 3 workers au moins, 4 de préférence | `oc get nodes` |
| Architecture amd64 ou arm64 | commande ci-dessous |
| Stockage **bloc** (Ceph RBD, vSphere CSI, EBS…), jamais CephFS ni NFS | `oc get storageclass` |
| cert-manager (pour le plugin) | `oc get csv -A \| grep cert-manager` |
| Un bucket S3 dédié, **hors du cluster**, et ses clés | — |
| Accès à `ghcr.io` et au catalogue certifié, **ou** les images dans Artifactory | section 2.3 |
| RHBK déjà en place, base actuelle dans un pod **ou sur une VM** | `oc get keycloak -A` |
| Base sur VM : joignable depuis le namespace de Keycloak (c'est déjà le cas pour Keycloak) et, dans `pg_hba.conf`, ouverte au compte de Keycloak depuis **tous** les workers | section 7.1 |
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

### 2.2 Variables

À adapter dans `env.sh` (aucun secret dans ce fichier) :

```bash
cp tools/ha-db/env.example.sh tools/ha-db/env.sh
```

Où est la base actuelle, et avec quel compte Keycloak s'y connecte (adapter le namespace) :

```bash
oc get keycloak -n rhbk -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.db}{"\n"}{end}'
```

- `host` est un Service du cluster (ex. `postgres-db`) : renseigner `OLD` et laisser `OLDHOST`
  vide. Base et propriétaire, à reporter dans `DBNAME` et `DBUSER` :

  ```bash
  oc exec -n rhbk deploy/postgres-db -- psql -Atc "select datname, datdba::regrole from pg_database where not datistemplate"
  ```

- `host` est une VM : renseigner `OLDHOST` (et `OLDPORT`, `OLDDBNAME` si besoin). `DBUSER` est
  l'utilisateur du Secret de Keycloak (`OLD_SECRET`, avec ses clés `OLD_SECRET_USER` et `OLD_SECRET_PASS`), `DBNAME` le nom de la base (le même que sur la
  VM, sauf raison contraire). Si `spec.db` contient `url` au lieu de `host`, adapter la section 7.2.

Puis, **dans chaque terminal** :

```bash
source tools/ha-db/env.sh
```

### 2.3 Cluster sans accès à Internet : images à copier dans Artifactory

À faire **avant** la section 3. Sur un cluster qui accède à Internet, passer directement à la
section 3 : les manifestes sont les mêmes dans les deux cas, seul un miroir redirige les
téléchargements vers Artifactory.

#### Les images

Toutes existent en amd64 et arm64. Les empreintes (`sha256`) sont figées : ce sont celles du POC.

| # | Image à récupérer | Version | Chemin dans Artifactory | Rôle |
|---|---|---|---|---|
| 1 | `ghcr.io/cloudnative-pg/cloudnative-pg` | 1.30.2 | `cloudnative-pg/cloudnative-pg` | opérateur, et démarrage de chaque instance |
| 2 | `ghcr.io/cloudnative-pg/postgresql` | `18.7-202612070809-standard-trixie` | `cloudnative-pg/postgresql` | PostgreSQL, et sonde des tests |
| 3 | `ghcr.io/cloudnative-pg/plugin-barman-cloud` | v0.16.0 | `cloudnative-pg/plugin-barman-cloud` | plugin de sauvegarde |
| 4 | `ghcr.io/cloudnative-pg/plugin-barman-cloud-sidecar` | v0.16.0 | `cloudnative-pg/plugin-barman-cloud-sidecar` | sauvegarde, dans chaque pod de base |
| 5 | `registry.connect.redhat.com/enterprisedb/cloudnative-pg` | paquet OLM 1.30.2 | `enterprisedb/cloudnative-pg` | description de l'opérateur pour OpenShift |
| 6 | `registry.redhat.io/redhat/certified-operator-index` | `v4.20` : **prendre la version d'OpenShift du client** | `redhat/certified-operator-index` | catalogue, **si** le client n'en a pas déjà une copie |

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

Non compris dans cette liste : RHBK et cert-manager, supposés déjà installés, et l'image Keycloak
du client.

#### Ce qu'Artifactory doit permettre

À transmettre à l'équipe qui l'administre :

- un dépôt **Docker**, lisible depuis les nœuds OpenShift ;
- **garder les empreintes** : copier l'image multi-architecture entière. Une copie d'une seule
  architecture (`docker pull` puis `docker push`) change l'empreinte, et l'image devient
  introuvable pour OpenShift ;
- ou bien un dépôt *remote* qui relaie `ghcr.io` et `registry.connect.redhat.com` : dans ce cas,
  la copie ci-dessous est inutile.

#### Copier les images

Compte Red Hat nécessaire pour `registry.redhat.io` et `registry.connect.redhat.com`. Les mots de
passe sont demandés, sans s'afficher :

```bash
export REGISTRY_AUTH=$HOME/rhbk-registry-auth.json
```

```bash
podman login --authfile "$REGISTRY_AUTH" registry.connect.redhat.com && podman login --authfile "$REGISTRY_AUTH" registry.redhat.io && podman login --authfile "$REGISTRY_AUTH" "${REG%%/*}"
```

**Si un poste accède à la fois à Internet et à Artifactory** :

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

Le client en a peut-être déjà une copie. La commande suivante indique le catalogue qui contient
CloudNativePG :

```bash
oc get packagemanifest cloudnative-pg -n openshift-marketplace -o jsonpath='{.status.catalogSource}{"\n"}'
```

- **Elle répond un nom** : le mettre dans `CATALOG` (`env.sh`). C'est tout.
- **`NotFound`** : copier le catalogue (image 6), avec la version d'OpenShift du client :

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

#### Rediriger OpenShift vers Artifactory

D'abord, regarder ce qui existe : le client a peut-être déjà un miroir pour ces deux registres.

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

Attendre que les nœuds l'aient pris en compte (`UPDATED` à `True`) :

```bash
oc get machineconfigpool
```

#### Vérifier l'accès

Le cluster doit connaître Artifactory. Cette commande n'affiche que les **noms** des registres, et
celui d'Artifactory doit y figurer (inutile si la lecture est anonyme) :

```bash
oc get secret pull-secret -n openshift-config -o jsonpath='{.data.\.dockerconfigjson}' | base64 -d | python3 -c 'import json,sys; print(*json.load(sys.stdin)["auths"], sep="\n")'
```

Si Artifactory a un certificat d'une autorité privée, elle doit être déclarée :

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

> **Avec ArgoCD**, le dépôt Git doit aussi être interne, et le manifeste du plugin copié dans le
> dépôt (section 4).

> **Avec ArgoCD.** Les commandes `oc apply` des sections 3 à 5 peuvent être remplacées par des
> fichiers dans Git : voir la section 12. Les valeurs sont les mêmes.

---

## 3. Installer l'opérateur

```bash
oc apply -f - <<E
apiVersion: v1
kind: Namespace
metadata:
  name: cnpg-system
---
apiVersion: operators.coreos.com/v1
kind: OperatorGroup
metadata:
  name: cnpg-system
  namespace: cnpg-system
spec:
  upgradeStrategy: Default
---
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata:
  name: cloudnative-pg
  namespace: cnpg-system
spec:
  channel: stable-v1
  name: cloudnative-pg
  source: $CATALOG
  sourceNamespace: openshift-marketplace
  # Version du POC, dont les images sont listées en 2.3.
  startingCSV: cloudnative-pg.v1.30.2
  installPlanApproval: Manual
E
```

`Manual` : une mise à jour de l'opérateur redémarre les instances une par une, avec une courte
bascule. On choisit donc quand elle a lieu. L'installation elle-même doit être approuvée :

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

Attendu : `cloudnative-pg.v…` en `Succeeded` et le pod `cnpg-controller-manager` en `Running`.

---

## 4. Installer le plugin de sauvegarde

Il doit être dans le namespace de l'opérateur. Les correctifs retirent l'UID fixe du manifeste
officiel, refusé par OpenShift, et désignent les deux images par leur empreinte :

Les trois derniers correctifs **limitent les droits du plugin au namespace de la base** (`NS`) :
le manifeste officiel les lui donne dans tous les namespaces du cluster.

```bash
mkdir -p cnpg-barman-plugin && cat > cnpg-barman-plugin/rolebindings.yaml <<E
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: plugin-barman-cloud
  namespace: $NS
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: plugin-barman-cloud
subjects:
  - kind: ServiceAccount
    name: plugin-barman-cloud
    namespace: cnpg-system
E
```

```bash
cat > cnpg-barman-plugin/kustomization.yaml <<E
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - https://github.com/cloudnative-pg/plugin-barman-cloud/releases/download/v0.16.0/manifest.yaml
  - rolebindings.yaml
patches:
  - target:
      kind: Deployment
      name: barman-cloud
    patch: |-
      - op: remove
        path: /spec/template/spec/containers/0/securityContext/runAsUser
      - op: remove
        path: /spec/template/spec/containers/0/securityContext/runAsGroup
  - target:
      kind: Secret
    patch: |-
      - op: remove
        path: /data/SIDECAR_IMAGE
      - op: add
        path: /stringData
        value:
          SIDECAR_IMAGE: ghcr.io/cloudnative-pg/plugin-barman-cloud-sidecar@sha256:c669259e20ed1e11fad821f735c396c19d929985aa05b9544b13ecc8b5a386d0
  # Droits limités : seul le namespace de la base est traité...
  - target:
      kind: Deployment
      name: barman-cloud
    patch: |-
      - op: add
        path: /spec/template/spec/containers/0/env/-
        value:
          name: WATCH_NAMESPACE
          value: $NS
  # ... et la liaison à l'échelle du cluster est remplacée par rolebindings.yaml.
  - patch: |-
      \$patch: delete
      apiVersion: rbac.authorization.k8s.io/v1
      kind: ClusterRoleBinding
      metadata:
        name: plugin-barman-cloud-binding
images:
  - name: ghcr.io/cloudnative-pg/plugin-barman-cloud
    digest: sha256:6404a416718bd7aad943c67a25a7bb20d0558b43edfeab0bf167f013ca435882
E
```

Plusieurs bases dans des namespaces différents : les lister dans `WATCH_NAMESPACE`, séparés par
des virgules, et ajouter un RoleBinding par namespace. Un namespace absent de l'un ou de l'autre
ne peut pas être sauvegardé.

**Poste sans accès à Internet** : copier le manifeste (section 2.3) dans ce dossier sous le nom
`manifest.yaml`, et remplacer l'adresse `https://…` par `manifest.yaml`.

```bash
oc apply --server-side -k cnpg-barman-plugin
```

```bash
oc rollout status deploy/barman-cloud -n cnpg-system && oc get certificate -n cnpg-system
```

Attendu : déploiement terminé, 2 certificats `True`. Si le plugin était déjà installé sans
limitation, supprimer l'ancienne liaison (`oc apply` ne la retire pas) :

```bash
oc delete clusterrolebinding plugin-barman-cloud-binding --ignore-not-found
```

Vérifier les droits : `yes` pour le namespace de la base, `no` ailleurs.

```bash
for n in "$NS" openshift-config; do echo "$n: $(oc auth can-i list secrets -n "$n" --as=system:serviceaccount:cnpg-system:plugin-barman-cloud)"; done
```

---

## 5. Créer la base

La base actuelle n'est pas touchée avant la section 7. Les sauvegardes sont activées **dès la
création** : les ajouter plus tard redémarre le primaire sans bascule (3 min 26 de coupure
mesurées pendant le POC).

### 5.1 Compte de la base

Le compte de la nouvelle base doit avoir **le même utilisateur et le même mot de passe** que ceux
de Keycloak aujourd'hui : la bascule (section 7.2) ne change alors que l'adresse de la base. Le
compte est créé à partir de valeurs fournies, quel que soit l'endroit où tourne la base actuelle
(pod ou VM).

**Option A — Vault, avec GitOps (recommandée).** Le Secret de base de données de Keycloak
(`OLD_SECRET`) est créé par un ExternalSecret : le script en reprend le chemin et les clés dans
Vault, et écrit l'ExternalSecret du nouveau compte. Aucune valeur secrète n'est affichée ni écrite
dans le fichier.

```bash
tools/ha-db/db-account.sh vault
```

Il affiche le chemin et les clés trouvés dans Vault. Mettre le fichier `rhbk-db-app.yaml` dans Git,
avec les autres ressources de la base (annexe), ou l'appliquer directement :

```bash
oc apply -n "$NS" -f "$DB-app.yaml"
```

**Option B — valeurs saisies.** Sans Vault, ou si l'option A répond qu'aucun ExternalSecret ne crée
le Secret de Keycloak : l'utilisateur et le mot de passe sont demandés, sans s'afficher.

```bash
tools/ha-db/db-account.sh prompt
```

**Dans les deux cas, vérifier.** Les trois lignes doivent répondre `identical` :

```bash
tools/ha-db/db-account.sh check
```

`DIFFERENT` sur l'utilisateur : corriger `DBUSER` dans `env.sh`, ou le compte. `DIFFERENT` sur le
mot de passe : corriger le compte avant de continuer, sinon Keycloak ne pourra plus se connecter
après la bascule.

### 5.2 Bucket S3

**Option A — S3 externe (production).** Les clés sont demandées, sans s'afficher :

```bash
printf 'Access key: '; read -rs AK; echo; printf 'Secret key: '; read -rs SK; echo; oc create secret generic "$S3_SECRET" -n "$NS" --from-literal=AWS_ACCESS_KEY_ID="$AK" --from-literal=AWS_SECRET_ACCESS_KEY="$SK"; unset AK SK
```

**Option B — S3 interne d'ODF (démonstration seulement).** Ces sauvegardes disparaissent avec le
cluster. Passer par la route publique du S3 d'ODF : le Service interne demande l'autorité de
certification interne d'OpenShift, que CloudNativePG 1.31 ne monte plus dans les pods. Dans
`env.sh`, mettre pour `S3_URL` le résultat de :

```bash
oc get route s3 -n openshift-storage -o jsonpath='https://{.spec.host}{"\n"}'
```

Le certificat des routes doit être reconnu par une autorité publique ; sinon, procéder comme pour
une autorité privée (section 5.3). ODF crée le bucket et le Secret, qui porte le nom de
la demande (`S3_SECRET`) :

```bash
oc apply -f - <<E
apiVersion: objectbucket.io/v1alpha1
kind: ObjectBucketClaim
metadata:
  name: $S3_SECRET
  namespace: $NS
spec:
  storageClassName: openshift-storage.noobaa.io
  bucketName: $S3_BUCKET
E
```

```bash
oc wait --for=jsonpath='{.status.phase}'=Bound "obc/$S3_SECRET" -n "$NS" --timeout=120s
```

### 5.3 Réglages de sauvegarde

```bash
oc apply -f - <<E
apiVersion: barmancloud.cnpg.io/v1
kind: ObjectStore
metadata:
  name: $STORE
  namespace: $NS
spec:
  retentionPolicy: 7d
  configuration:
    destinationPath: s3://$S3_BUCKET/
    endpointURL: $S3_URL
    s3Credentials:
      accessKeyId:
        name: $S3_SECRET
        key: AWS_ACCESS_KEY_ID
      secretAccessKey:
        name: $S3_SECRET
        key: AWS_SECRET_ACCESS_KEY
    wal:
      compression: gzip
    data:
      compression: gzip
  instanceSidecarConfiguration:
    env:
      # Stockage S3 qui n'est pas AWS : pas de sommes de contrôle propres à AWS.
      - name: AWS_REQUEST_CHECKSUM_CALCULATION
        value: when_required
      - name: AWS_RESPONSE_CHECKSUM_VALIDATION
        value: when_required
E
```

`retentionPolicy` : durée de conservation, à faire valider (7 jours ici).

**Si le S3 a un certificat d'une autorité privée** (fichier `s3-ca.crt`) :

```text
oc create secret generic s3-ca -n "$NS" --from-file=ca.crt=s3-ca.crt
oc patch objectstore "$STORE" -n "$NS" --type merge -p '{"spec":{"configuration":{"endpointCA":{"name":"s3-ca","key":"ca.crt"}}}}'
```

### 5.4 La base

```bash
oc apply -f - <<E
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: $DB
  namespace: $NS
spec:
  instances: 3
  imageName: $PGIMAGE
  primaryUpdateMethod: switchover
  # Arrêt d'une instance : Keycloak garde ses connexions ouvertes, inutile d'attendre les 180 s
  # par défaut.
  smartShutdownTimeout: 10
  bootstrap:
    initdb:
      database: $DBNAME
      owner: $DBUSER
      secret:
        name: $DB-app
      encoding: UTF8
      # Langue intégrée à PostgreSQL : indépendante du système de l'image, gère les accents.
      localeProvider: builtin
      builtinLocale: C.UTF-8
  postgresql:
    # Écriture confirmée = présente sur le primaire ET sur au moins 1 secondaire.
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
        barmanObjectName: $STORE
        serverName: $DB
  # Jamais deux instances sur le même nœud.
  affinity:
    enablePodAntiAffinity: true
    topologyKey: kubernetes.io/hostname
    podAntiAffinityType: required
  storage:
    storageClass: $SC
    size: 5Gi
  walStorage:
    storageClass: $SC
    size: 2Gi
  resources:
    requests:
      cpu: 250m
      memory: 1Gi
    limits:
      cpu: "1"
      memory: 1Gi
E
```

```bash
oc wait --for=condition=Ready "cluster.postgresql.cnpg.io/$DB" -n "$NS" --timeout=600s
```

Deux à trois minutes. Sur plusieurs zones, remplacer `topologyKey` par
`topology.kubernetes.io/zone` (il faut alors 3 zones). Tailles et ressources : à ajuster au volume
réel de la base.

### 5.5 Sauvegarde quotidienne

```bash
oc apply -f - <<E
apiVersion: postgresql.cnpg.io/v1
kind: ScheduledBackup
metadata:
  name: $DB-daily
  namespace: $NS
spec:
  cluster:
    name: $DB
  # 6 champs, les secondes en premier : 02:00:00 UTC.
  schedule: "0 0 2 * * *"
  immediate: true
  backupOwnerReference: cluster
  method: plugin
  pluginConfiguration:
    name: barman-cloud.cloudnative-pg.io
E
```

---

## 6. Vérifier la base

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

## 7. Migrer les données et basculer Keycloak

**Coupure : environ une minute** pour une petite base (55 s mesurées pour 12 Mo). Le temps de copie
augmente avec la taille. À faire dans une fenêtre de maintenance. Avec ArgoCD, préparer le
changement de la section 7.2 **avant** de lancer la copie.

### 7.1 Copier les données

```bash
tools/ha-db/migrate.sh
```

Le script :

1. refuse de continuer si la nouvelle base n'est pas vide ;
   si la base actuelle est sur une VM, il la joint depuis un pod temporaire `rhbk-db-migrate` du
   namespace de Keycloak, avec le compte de Keycloak : **aucun compte administrateur ni aucun outil
   n'est nécessaire sur la VM** ;
2. passe l'ancienne base **en lecture seule**, pour qu'aucune écriture ne soit oubliée ;
3. copie les données et garde une copie dans `~/rhbk-db-backup/` — **données sensibles**
   (comptes, empreintes des mots de passe), à protéger ;
4. compare le nombre de lignes de chaque table, les index et les contraintes.

En cas d'échec, il rouvre l'ancienne base en écriture et ne bascule rien. En cas de succès,
l'ancienne base **reste** en lecture seule : enchaîner tout de suite.

Pendant la copie, Keycloak est en lecture seule : les pages s'affichent, mais **les connexions
échouent**, car chaque connexion écrit une session dans la base.

Base sur VM : si `pg_hba.conf` n'autorise que certains nœuds, le pod temporaire, placé sur un autre
nœud, est refusé (`no pg_hba.conf entry`). Le script s'arrête alors avant toute modification.

### 7.2 Basculer Keycloak

Sans ArgoCD :

```bash
oc patch keycloak "$KC" -n "$NS" --type json -p "[
 {\"op\":\"replace\",\"path\":\"/spec/db/host\",\"value\":\"$DB-rw\"},
 {\"op\":\"add\",\"path\":\"/spec/db/poolMaxSize\",\"value\":20},
 {\"op\":\"add\",\"path\":\"/spec/instances\",\"value\":2},
 {\"op\":\"add\",\"path\":\"/spec/additionalOptions/-\",\"value\":{\"name\":\"db-url-properties\",\"value\":\"?connectTimeout=5&socketTimeout=15&tcpKeepAlive=true\"}}
]"
```

(La dernière ligne suppose que `spec.additionalOptions` existe déjà dans la ressource Keycloak, et
la deuxième que `instances` ne dépasse pas déjà 2.)

Avec ArgoCD, les mêmes valeurs dans Git :

```yaml
spec:
  instances: 2
  db:
    host: rhbk-db-rw
    poolMaxSize: 20
  additionalOptions:
    - name: db-url-properties
      value: "?connectTimeout=5&socketTimeout=15&tcpKeepAlive=true"
```

| Réglage | Pourquoi |
|---|---|
| `instances: 2` | un pod Keycloak reste disponible si l'autre est perdu |
| `poolMaxSize: 20` | avec 5, une bascule a bloqué Keycloak environ 7 min : toutes les connexions étaient prises par des requêtes qui s'attendaient entre elles. Pods × pool doit rester sous la limite de la base (100) |
| `socketTimeout=15` | abandonne en 15 s une connexion morte. **L'augmenter (ex. 600) avant une montée de version de RHBK**, dont la migration peut lancer de longues requêtes |

### 7.3 Vérifier

```bash
oc rollout status "statefulset/$KC" -n "$NS" --timeout=300s
```

```bash
oc get statefulset "$KC" -n "$NS" -o jsonpath='{range .spec.template.spec.containers[0].env[*]}{.name}={.value}{"\n"}{end}' | grep -E '^KC_DB_(URL_HOST|URL_PROPERTIES|POOL_MAX)'
```

```bash
curl -s -o /dev/null -w '%{http_code}\n' "$KC_URL/realms/master"
```

Attendu : `KC_DB_URL_HOST=rhbk-db-rw` et `200`. Aucune connexion ne doit rester sur l'ancienne
base (pod ou VM) :

```bash
tools/ha-db/old-db.sh status
```

Attendu : `read-only for Keycloak: YES` et `open Keycloak sessions: 0`. Pour finir, **se connecter à la console d'administration** avec un compte existant.

---

## 8. Revenir en arrière

L'ancienne base est intacte. **Tout ce qui a été modifié depuis la bascule est perdu.**

```bash
tools/ha-db/old-db.sh unfreeze
```

Puis remettre l'ancienne valeur de `spec.db.host` (ici `postgres-db` ; pour une VM, son nom), dans
Git ou directement :

```bash
oc patch keycloak "$KC" -n "$NS" --type merge -p '{"spec":{"db":{"host":"postgres-db"}}}'
```

Ne supprimer l'ancienne base qu'après plusieurs jours sans incident.

---

## 9. Tester

À faire avant la mise en production, puis une à deux fois par an. Noter les durées.

### 9.1 Restauration à une date donnée (sans impact)

```bash
tools/ha-db/test-restore.sh
```

Le script écrit 100 lignes témoins, les efface pour simuler une erreur, puis restaure une **copie**
de la base à l'instant d'avant. Attendu : `TEST OK`. La copie est supprimée à la fin.

### 9.2 Perte du primaire (coupure d'environ 30 s)

```bash
tools/ha-db/test-failover.sh pod
```

Le script supprime brutalement le pod du primaire, pendant que deux sondes tournent : une écrit
dans la base deux fois par seconde, l'autre tente un login avec un utilisateur inexistant (ces
échecs apparaissent dans les événements de Keycloak). Attendu : `LOST: 0` et une courte coupure
dans chaque sonde.

### 9.3 Perte d'un nœud (coupure d'environ 2 min)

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

## 10. Exploiter au quotidien

### État

```bash
oc get cluster.postgresql.cnpg.io,scheduledbackup,backup.postgresql.cnpg.io -n "$NS"
```

```bash
oc get objectstore "$STORE" -n "$NS" -o jsonpath='{.status.serverRecoveryWindow}{"\n"}'
```

La seconde donne la date la plus ancienne restaurable et la dernière sauvegarde réussie.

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
sauvegardes, puis on y branche Keycloak.

1. Choisir le nom de la nouvelle base et la date visée, en UTC :

```bash
export NEWDB=rhbk-dbv2 TARGET="2027-01-15 09:30:00+00"
```

2. La créer. Elle doit archiver sous un **autre** `serverName`, pour ne pas écraser les sauvegardes
   de l'ancienne. Sans la ligne `recoveryTarget`, elle revient au dernier état connu.

```bash
oc apply -f - <<E
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: $NEWDB
  namespace: $NS
spec:
  instances: 3
  imageName: $PGIMAGE
  primaryUpdateMethod: switchover
  smartShutdownTimeout: 10
  bootstrap:
    recovery:
      source: origine
      database: $DBNAME
      owner: $DBUSER
      secret:
        name: $DB-app
      recoveryTarget: {targetTime: "$TARGET"}
  externalClusters:
    - name: origine
      plugin:
        name: barman-cloud.cloudnative-pg.io
        parameters: {barmanObjectName: $STORE, serverName: $DB}
  postgresql:
    synchronous: {method: any, number: 1, dataDurability: required, failoverQuorum: true}
    parameters: {shared_buffers: 256MB}
  plugins:
    - name: barman-cloud.cloudnative-pg.io
      enabled: true
      isWALArchiver: true
      parameters: {barmanObjectName: $STORE, serverName: $NEWDB}
  affinity: {enablePodAntiAffinity: true, topologyKey: kubernetes.io/hostname, podAntiAffinityType: required}
  storage: {storageClass: $SC, size: 5Gi}
  walStorage: {storageClass: $SC, size: 2Gi}
  resources:
    requests: {cpu: 250m, memory: 1Gi}
    limits: {cpu: "1", memory: 1Gi}
E
```

```bash
oc wait --for=condition=Ready "cluster.postgresql.cnpg.io/$NEWDB" -n "$NS" --timeout=1800s
```

3. Contrôler les données, puis mettre `spec.db.host` de Keycloak à `rhbk-dbv2-rw` (comme en 7.2).
4. Dans `env.sh`, mettre `DB=rhbk-dbv2`, puis refaire la section 5.5 pour la nouvelle base.
   L'ancien Secret `rhbk-db-app` est toujours utilisé : le copier sous le nom `rhbk-dbv2-app`
   (section 5.1) avant de supprimer quoi que ce soit.

### Changer le mot de passe

Modifier d'abord le Secret de la base (`rhbk-db-app`), puis celui de Keycloak, avec la **même**
valeur, et redémarrer Keycloak. Si les deux viennent du même coffre (Vault), une seule
modification suffit.

### Mettre à jour

| Quoi | Comment | Effet |
|---|---|---|
| PostgreSQL (18.x → 18.y) | changer `imageName` | instances une par une, courte bascule |
| Opérateur | approuver le nouvel InstallPlan (section 3) | idem |
| Plugin | changer la version (section 4) | idem |
| Cluster déconnecté | copier d'abord les nouvelles images, par empreinte (section 2.3) | — |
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

- `oc delete cluster.postgresql.cnpg.io …` : **supprime aussi les volumes**.
- Supprimer l'`ObjectBucketClaim` (option B) : supprime les sauvegardes.
- Réutiliser un `serverName` pour une autre base : mélange les sauvegardes.

---

## 11. Dépannage

| Symptôme | Cause | Solution |
|---|---|---|
| Coupure de 3 min à l'arrêt d'une instance | l'arrêt « doux » attend 180 s que Keycloak ferme ses connexions | `smartShutdownTimeout: 10` |
| Coupure de plusieurs minutes en ajoutant les sauvegardes | le primaire sans archivage est redémarré sur place, sans bascule | activer les sauvegardes dès la création |
| Après une bascule, Keycloak reste `0/1`, `acquisition timeout` dans ses logs | pool de connexions saturé | `poolMaxSize: 20` ; en urgence, redémarrer ses pods |
| `barman-cloud` refusé par OpenShift (SCC) | UID fixe dans le manifeste officiel | correctif de la section 4 |
| `ImagePullBackOff` | image absente d'Artifactory, empreinte différente, ou accès refusé | `mirror-images.sh check`, puis les vérifications de la section 2.3 |
| Le CSV de l'opérateur n'apparaît pas (cluster déconnecté) | catalogue ou paquet OLM (images 5 et 6) inaccessibles | `oc get catalogsource,pods -n openshift-marketplace` ; `oc describe installplan -n cnpg-system` |
| `ContinuousArchiving` à `False` | S3 injoignable, clés ou certificat | logs : commande ci-dessous |
| `SSL validation failed … No such file or directory` dans ces logs | le fichier de certificat indiqué n'existe plus dans le pod (ex. `service-ca.crt` après le passage en 1.31) | `endpointCA` dans un Secret, ou un point d'accès S3 au certificat public, puis redémarrer les instances |
| Après un redémarrage, l'ancien primaire reste non prêt (`waiting for the switchover`, `ArchiveWAL` en erreur) | il doit d'abord archiver ses derniers journaux, avec l'ancienne configuration | corriger l'archivage, puis supprimer ce pod : il est recréé avec ses données |
| Base bloquée : `unknown namespace for the cache` | namespace absent de `WATCH_NAMESPACE` du plugin | l'ajouter, avec son RoleBinding (section 4) |
| Une instance reste `Pending` | plus de nœud libre (une instance par nœud) | remettre le nœud, ou en ajouter un |
| Écritures bloquées, lectures possibles | aucun secondaire disponible | rétablir un secondaire |
| `Peer authentication failed` avec `psql` | pas d'utilisateur précisé | ajouter `-U postgres` |
| ArgoCD `OutOfSync` sur le Cluster | valeur par défaut ajoutée par l'opérateur | écrire `enabled: true` dans `plugins` |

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

## 12. Annexe : le POC sur le sandbox

Sur le sandbox, tout passe par Git et ArgoCD. `rhbk-dev` utilise la base HA ; `rhbk-prod` utilise
encore son ancienne base.

| Section du guide | Fichiers |
|---|---|
| 3. Opérateur | `rhbk-platform` : `operators/cnpg/`, `argocd/applications/cnpg-operator.yaml` |
| 4. Plugin (droits limités : `rolebindings.yaml`) | `rhbk-platform` : `operators/cnpg-barman-plugin/`, `argocd/applications/cnpg-barman-plugin.yaml` |
| 5.1 Compte (depuis Vault) | `overlays/dev/external-secrets/rhbk-db-app.yaml` |
| 5.2, 5.3 Bucket et sauvegarde | `overlays/dev/database-backup.yaml` |
| 5.4, 5.5 Base | `base/database/` |
| 7.2 Keycloak | `overlays/dev/patch-keycloak.yaml` |

Dans `rhbk-platform`, l'AppProject `platform` doit autoriser le namespace `cnpg-system` et le type
`CustomResourceDefinition`. Dans `base/database/cluster.yaml`, l'annotation
`Prune=false,Delete=false` empêche ArgoCD de supprimer la base.

Installer l'opérateur et le plugin, une fois les fichiers poussés (`sync_app` :
`docs/reconstruction.md`, section 3) :

```bash
oc annotate application platform-root -n openshift-gitops argocd.argoproj.io/refresh=normal --overwrite
```

```bash
sync_app cnpg-operator cnpg-barman-plugin
```

`rhbk-dev` se synchronise seul après un push. Pour ne pas attendre :

```bash
oc annotate application rhbk-dev -n openshift-gitops argocd.argoproj.io/refresh=normal --overwrite
```

Contrôler le rendu avant de pousser :

```bash
oc kustomize overlays/dev | oc apply --server-side --dry-run=server --field-manager=argocd-controller -f -
```

Variables du sandbox pour `env.sh` : `NS=rhbk-dev`, `KC=rhbk-dev`, `DBUSER=rhbk-user`,
`S3_BUCKET=rhbk-dev-db-backup`, `S3_URL=https://s3.openshift-storage.svc:443`.
