# Access to the current (old) Keycloak database, sourced by migrate.sh and old-db.sh.
# Either a pod of the cluster ($OLD, in namespace $OLD_NS), reached with oc exec as postgres, or a
# server outside the cluster, a VM for example ($OLDHOST), reached from a temporary pod of the
# namespace of the new database ($NS) with the account Keycloak uses on the old database, read from
# the Secret $OLD_SECRET (migration account): no admin account and no tool are needed on the VM.
# This account must be the one Keycloak uses: freezing makes IT read-only and ends ITS sessions.
# KC_SECRET, KC_SECRET_USER and KC_SECRET_PASS are still accepted for OLD_SECRET*.
# Defines: old (runs a command against the old database), ODB (its database name),
# ROLE and WHO (the Keycloak user, in ALTER ROLE and in a query), old_start, old_unfreeze, old_stop.
POD=rhbk-db-migrate
OLD_SECRET=${OLD_SECRET:-${KC_SECRET:-}}
OLD_SECRET_USER=${OLD_SECRET_USER:-${KC_SECRET_USER:-username}}
OLD_SECRET_PASS=${OLD_SECRET_PASS:-${KC_SECRET_PASS:-password}}
OLD_NS=${OLD_NS:-${KC_NS:-$NS}}
old_start() {
  if [ -n "${OLDHOST:-}" ]; then
    # Old database on a VM: commands run in a temporary pod, connected as the Keycloak user.
    : "${OLD_SECRET:?set OLD_SECRET (Secret of the migration account)}" "${PGIMAGE:?}"
    oc get secret "$OLD_SECRET" -n "$NS" >/dev/null 2>&1 || { echo "Secret $OLD_SECRET not found in namespace $NS: create the migration account first (guide, section 8.1)" >&2; exit 1; }
    ODB=${OLDDBNAME:-$DBNAME}
    ROLE=CURRENT_USER; WHO=current_user
    old() { oc exec -i -n "$NS" "$POD" -- "$@"; }
    oc delete pod $POD -n "$NS" --ignore-not-found >/dev/null
    oc apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: $POD
  namespace: $NS
  labels: {app: $POD}
spec:
  restartPolicy: Never
  terminationGracePeriodSeconds: 1
  automountServiceAccountToken: false
  containers:
  - name: pg
    image: $PGIMAGE
    command: [sleep, "86400"]
    env:
    - {name: PGHOST, value: "$OLDHOST"}
    - {name: PGPORT, value: "${OLDPORT:-5432}"}
    - {name: PGDATABASE, value: "$ODB"}
    - {name: PGSSLMODE, value: "${OLDSSLMODE:-prefer}"}
    - {name: PGCONNECT_TIMEOUT, value: "10"}
    # The script's own sessions must stay writable to reset the read-only flag.
    - {name: PGOPTIONS, value: "-c default_transaction_read_only=off"}
    - name: PGUSER
      valueFrom: {secretKeyRef: {name: $OLD_SECRET, key: $OLD_SECRET_USER}}
    - name: PGPASSWORD
      valueFrom: {secretKeyRef: {name: $OLD_SECRET, key: $OLD_SECRET_PASS}}
    resources:
      requests: {cpu: 100m, memory: 128Mi}
      limits: {memory: 512Mi}
    securityContext:
      allowPrivilegeEscalation: false
      runAsNonRoot: true
      capabilities: {drop: [ALL]}
      seccompProfile: {type: RuntimeDefault}
EOF
    oc wait pod/$POD -n "$NS" --for=condition=Ready --timeout=180s >/dev/null
    old psql -Atc "select 'old database reached: PostgreSQL '||current_setting('server_version')||', user '||current_user"
  else
    : "${OLD:?set OLD (pod) or OLDHOST (VM)}"
    # Old database in a pod: its database and the Keycloak user (OLDUSER) default to the new ones.
    ODB=${OLDDBNAME:-$DBNAME}; OU=${OLDUSER:-$DBUSER}
    ROLE="\"$OU\""; WHO="'$OU'"
    old() { oc exec -i -n "$OLD_NS" "$OLD" -- "$@"; }
  fi
}
# Back to read-write. The sessions opened during the freeze keep their read-only setting: they are
# ended too, Keycloak opens new ones by itself.
old_unfreeze() {
  old psql -d "$ODB" -c "ALTER ROLE $ROLE RESET default_transaction_read_only" || return 1
  old psql -d "$ODB" -qAt -c "select pg_terminate_backend(pid) from pg_stat_activity where usename=$WHO and pid<>pg_backend_pid()" >/dev/null
}
old_stop() { [ -z "${OLDHOST:-}" ] || oc delete pod $POD -n "$NS" --ignore-not-found >/dev/null; }
