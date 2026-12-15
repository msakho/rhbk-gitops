# Copy to env.sh, adapt, then load it in EVERY terminal:  source tools/ha-db/env.sh
# No secret in this file.

# New database
export NS=rhbk-db                               # namespace of the new database (also the one of Keycloak, if shared)
export DB=rhbk-db                               # name of the new database cluster
export DBNAME=rhbk                              # database name in the new cluster
export DBUSER=rhbk                              # owner: user of the account of the new database (Vault entry)
export SC=ocs-storagecluster-ceph-rbd           # BLOCK storage class
export PGIMAGE=ghcr.io/cloudnative-pg/postgresql:18.7-202612070809-standard-trixie@sha256:1c9eaa2c2ac01df8deb789cd992f50d5814fa5b47e97e9ee83849638bd62c93f

# Keycloak (RHBK), in its own namespace
export KC_NS=rhbk                               # namespace of Keycloak
export KC=rhbk                                  # name of the Keycloak resource (oc get keycloak -n $KC_NS)
export KC_URL=https://sso.example.com           # public URL of Keycloak (empty: no login probe in the tests)

# Current database: EITHER a pod of the cluster (OLD) OR a server outside it, a VM for example (OLDHOST)
export OLD=deploy/postgres-db                   # pod or Deployment (leave OLDHOST empty)
export OLD_NS=$KC_NS                            #   its namespace
export OLDHOST=                                 # VM: host name, as in spec.db.host of the current Keycloak
export OLDPORT=5432                             #   its port
export OLDDBNAME=                               #   its database name, if different from DBNAME
export OLDUSER=                                 #   pod only: the Keycloak user, if different from DBUSER
export OLDSSLMODE=prefer                        #   require if the VM only accepts TLS
# Migration account (VM only): temporary Secret, in $NS, with the account Keycloak uses on the
# current database (guide, section 8.1)
export OLD_SECRET=old-db-account
export OLD_SECRET_USER=username                 #   its key for the user
export OLD_SECRET_PASS=password                 #   its key for the password

# Disconnected cluster only (guide, section 2.3)
export REG=quay.example.com                      # internal registry (Quay host, or host/path), without https://
export CATALOG=certified-operators              # OpenShift catalog that contains cloudnative-pg

export S3_URL=https://s3.example.com            # S3 endpoint
export S3_BUCKET=rhbk-db-backup                 # bucket, dedicated to this database
export S3_SECRET=rhbk-db-backup                 # Secret with AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY
export STORE=rhbk-db-backup                     # name of the ObjectStore resource (backup settings)
