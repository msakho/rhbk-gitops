# Access to the current (old) Keycloak database, sourced by migrate.sh and old-db.sh.
# Either a pod of the cluster ($OLD), reached with oc exec as postgres, or a server outside the
# cluster, a VM for example ($OLDHOST), reached from a temporary pod of namespace $NS (same network
# path as Keycloak) with the Keycloak account read from $KC_SECRET: no admin account and no tool
# are needed on the VM.
# Defines: old (runs a command against the old database), ODB (its database name),
# ROLE and WHO (the Keycloak user, in ALTER ROLE and in a query), old_start, old_stop.
POD=rhbk-db-migrate
old_start() {
  if [ -n "${OLDHOST:-}" ]; then
    # Old database on a VM: commands run in a temporary pod, connected as the Keycloak user.
    : "${KC_SECRET:?}" "${KC_SECRET_USER:?}" "${KC_SECRET_PASS:?}" "${PGIMAGE:?}"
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
      valueFrom: {secretKeyRef: {name: $KC_SECRET, key: $KC_SECRET_USER}}
    - name: PGPASSWORD
      valueFrom: {secretKeyRef: {name: $KC_SECRET, key: $KC_SECRET_PASS}}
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
    ODB=$DBNAME
    ROLE="\"$DBUSER\""; WHO="'$DBUSER'"
    old() { oc exec -i -n "$NS" "$OLD" -- "$@"; }
  fi
}
old_stop() { [ -z "${OLDHOST:-}" ] || oc delete pod $POD -n "$NS" --ignore-not-found >/dev/null; }
