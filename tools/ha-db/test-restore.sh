#!/usr/bin/env bash
# Point-in-time restore test, in a separate one-instance cluster ($DB-restore): the live database
# is only used to write then delete witness rows in its own schema (ha_restore).
# Usage: source env.sh, then: test-restore.sh
set -euo pipefail
: "${NS:?source env.sh first}" "${DB:?}" "${DBNAME:?}" "${DBUSER:?}" "${SC:?}" "${STORE:?}" "${PGIMAGE:?}"
C=cluster.postgresql.cnpg.io; R=$DB-restore
P=$(oc get $C "$DB" -n "$NS" -o jsonpath='{.status.currentPrimary}')
live() { oc exec -i -n "$NS" "$P" -c postgres -- psql -U postgres -d "$DBNAME" -qAt "$@"; }
oc get $C "$R" -n "$NS" >/dev/null 2>&1 && { echo "$R already exists: nothing done" >&2; exit 1; }
cleanup() { live -c 'drop table if exists ha_restore.witness' -c 'drop schema if exists ha_restore' >/dev/null 2>&1 || true; oc delete $C "$R" -n "$NS" --ignore-not-found >/dev/null 2>&1 || true; }
trap cleanup EXIT; trap 'exit 130' INT TERM
live -c 'create schema ha_restore' -c "create table ha_restore.witness as select g id from generate_series(1,100) g"
sleep 5; TARGET=$(live -c "select to_char(now() at time zone 'UTC','YYYY-MM-DD HH24:MI:SS.US')||'+00'"); sleep 5
echo "target time: $TARGET (100 witness rows), then simulated mistake: they are deleted"
live -c 'delete from ha_restore.witness'
W=$(live -c 'select pg_walfile_name(pg_switch_wal())')
for _ in $(seq 60); do [ "$(live -c "select coalesce(last_archived_wal,'') >= '$W' from pg_stat_archiver")" = t ] && break; sleep 2; done
t0=$(date +%s)
oc apply -f - <<Y
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata: {name: $R, namespace: $NS}
spec:
  instances: 1
  imageName: $PGIMAGE
  bootstrap:
    recovery:
      source: origin
      database: $DBNAME
      owner: $DBUSER
      recoveryTarget: {targetTime: "$TARGET"}
  externalClusters:
    - name: origin
      plugin:
        name: barman-cloud.cloudnative-pg.io
        parameters: {barmanObjectName: $STORE, serverName: $DB}
  storage: {storageClass: $SC, size: 5Gi}
  walStorage: {storageClass: $SC, size: 2Gi}
  resources:
    requests: {cpu: 250m, memory: 1Gi}
    limits: {cpu: "1", memory: 1Gi}
Y
for _ in $(seq 300); do [ "$(oc get $C "$R" -n "$NS" -o jsonpath='{.status.readyInstances}')" = 1 ] && break; sleep 2; done
echo "restored in $(( $(date +%s) - t0 )) s"
rest() { oc exec -i -n "$NS" "$R-1" -c postgres -- psql -U postgres -d "$DBNAME" -qAt -c "$1"; }
n=$(rest 'select count(*) from ha_restore.witness')
q="select count(*) from pg_tables where schemaname='public'"
echo "witness rows found: $n (expected 100); Keycloak tables: $(rest "$q") (live: $(live -c "$q"))"
[ "$n" = 100 ] && echo "TEST OK" || { echo "TEST FAILED"; exit 1; }
