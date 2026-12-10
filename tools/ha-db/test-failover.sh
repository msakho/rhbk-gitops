#!/usr/bin/env bash
# Measures a database failover: outage duration and confirmed writes lost.
#   test-failover.sh pod    force-deletes the pod of the primary
#   test-failover.sh node   hard-reboots the node of the primary (OTHER APPLICATIONS ON IT STOP)
# Needs: env.sh loaded, python3, curl; cluster-admin for "node". Works on macOS and Linux.
set -uo pipefail
: "${NS:?source env.sh first}" "${DB:?}" "${DBNAME:?}" "${PGIMAGE:?}"
MODE=${1:-}; case $MODE in pod|node) ;; *) echo "usage: $0 pod|node" >&2; exit 1;; esac
HERE=$(cd "$(dirname "$0")" && pwd); T=$(mktemp -d); PROBE=ha-probe; HTTP= ; DBG=
status() { oc get cluster.postgresql.cnpg.io "$DB" -n "$NS" --request-timeout=5s -o jsonpath="$1"; }
sql() { oc exec -i -n "$NS" "$(status '{.status.currentPrimary}')" -c postgres -- psql -U postgres -d "$DBNAME" -qAt "$@"; }
cleanup() {
  [ -n "$HTTP" ] && kill "$HTTP" 2>/dev/null
  [ -n "$DBG" ] && kill "$DBG" 2>/dev/null
  oc delete pod $PROBE -n "$NS" --ignore-not-found --wait=false >/dev/null 2>&1
  sql -c 'drop table if exists ha_test.probe' -c 'drop schema if exists ha_test' >/dev/null 2>&1
  rm -rf "$T"
}
[ "$(status '{.status.phase}')" = "Cluster in healthy state" ] || { echo "the database is not healthy: nothing done" >&2; exit 1; }
PRIMARY=$(status '{.status.currentPrimary}')
NODE=$(oc get pod "$PRIMARY" -n "$NS" -o jsonpath='{.spec.nodeName}')
OTHER=$(oc get pods -n "$NS" -l "cnpg.io/cluster=$DB" -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' | grep -v "^$NODE$" | tail -1)
[ -n "$OTHER" ] || { echo "no second node carries an instance" >&2; exit 1; }
echo "primary $PRIMARY on node $NODE"
if [ $MODE = node ]; then
  echo "Pods that will stop:"; oc get pods -A --field-selector spec.nodeName="$NODE" --no-headers | awk '{print "  "$1"/"$2}' | grep -v '^  openshift-' || true
  printf 'Type the node name to reboot it hard: '; read -r a; [ "$a" = "$NODE" ] || { echo "cancelled"; exit 1; }
fi
trap cleanup EXIT; trap 'exit 130' INT TERM
sql -c 'create schema ha_test' -c 'create table ha_test.probe(id bigint primary key)' -c "grant usage on schema ha_test to \"$DBUSER\"" -c "grant insert, select on ha_test.probe to \"$DBUSER\"" || exit 1

# Database probe: a pod on another node, one confirmed INSERT about every 0.5 s.
oc apply -f - >/dev/null <<Y
apiVersion: v1
kind: Pod
metadata: {name: $PROBE, namespace: $NS}
spec:
  restartPolicy: Never
  nodeSelector: {kubernetes.io/hostname: $OTHER}
  securityContext: {runAsNonRoot: true, seccompProfile: {type: RuntimeDefault}}
  containers:
    - name: probe
      image: $PGIMAGE
      securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
      env:
        - {name: PGUSER, valueFrom: {secretKeyRef: {name: $DB-app, key: username}}}
        - {name: PGPASSWORD, valueFrom: {secretKeyRef: {name: $DB-app, key: password}}}
        - {name: PGHOST, value: $DB-rw}
        - {name: PGDATABASE, value: $DBNAME}
        - {name: PGCONNECT_TIMEOUT, value: "2"}
      command: [bash, -c]
      args:
        - |
          i=0; trap exit TERM; while true; do i=\$((i+1)); if timeout 3 psql -Atqc "insert into ha_test.probe values(\$i)" >/dev/null 2>&1; then echo "\$(date -u +%s.%3N) \$i OK"; else echo "\$(date -u +%s.%3N) \$i KO"; fi; sleep 0.4; done
Y
oc wait --for=condition=Ready "pod/$PROBE" -n "$NS" --timeout=120s >/dev/null || exit 1

# Login probe: a failed login of a user that does not exist (reads the database every time).
# Expected answers: 200 for the realm, 400 or 401 for the login.
if [ -n "${KC_URL:-}" ]; then
  ( while true; do
      a=$(curl -s -m 3 -o /dev/null -w '%{http_code}' "$KC_URL/realms/master")
      b=$(curl -s -m 3 -o /dev/null -w '%{http_code}' -d 'grant_type=password&client_id=admin-cli&username=ha-probe-nobody&password=none' "$KC_URL/realms/master/protocol/openid-connect/token")
      r=KO; case "$a/$b" in 200/400|200/401) r=OK;; esac
      echo "$(python3 -c 'import time;print("%.3f"%time.time())') $a/$b $r"; sleep 0.5
    done ) > "$T/http" 2>/dev/null & HTTP=$!
fi
sleep 15
tail -1 "$T/http" 2>/dev/null | grep -q OK$ || [ -z "${KC_URL:-}" ] || { echo "login probe not OK before the test: $(tail -1 "$T/http")" >&2; exit 1; }
BOOT=$(oc get node "$NODE" -o jsonpath='{.status.nodeInfo.bootID}')
echo "$(date -u +%T) failure triggered ($MODE)"
if [ $MODE = pod ]; then
  oc delete pod "$PRIMARY" -n "$NS" --grace-period=0 --force >/dev/null 2>&1; MIN=30; MAX=100
else
  oc debug "node/$NODE" -n default --quiet -- chroot /host systemctl reboot --force --force >/dev/null 2>&1 & DBG=$!; MIN=70; MAX=200
fi
last=; for i in $(seq $MAX); do
  sleep 3
  now="primary=$(status '{.status.currentPrimary}') ready=$(status '{.status.readyInstances}') $(status '{.status.phase}')"
  [ "$now" = "$last" ] || echo "$(date -u +%T)   $now"; last=$now
  [ "$i" -gt $MIN ] && case $now in *"ready=$(status '{.spec.instances}') Cluster in healthy state") break;; esac
done
if [ $MODE = node ]; then
  [ "$BOOT" = "$(oc get node "$NODE" -o jsonpath='{.status.nodeInfo.bootID}')" ] && echo "WARNING: the node did NOT reboot, test not valid"
fi
[ -n "$HTTP" ] && kill "$HTTP" 2>/dev/null && wait "$HTTP" 2>/dev/null; HTTP=
oc logs $PROBE -n "$NS" > "$T/db"
python3 "$HERE/report.py" "database writes" "$T/db"
[ -s "$T/http" ] && python3 "$HERE/report.py" "Keycloak logins" "$T/http"
awk '$3=="OK"{print $2}' "$T/db" | sort > "$T/ack"; sql -c 'select id from ha_test.probe' | sort > "$T/got"
echo "confirmed writes: $(wc -l < "$T/ack" | tr -d ' '), LOST: $(comm -23 "$T/ack" "$T/got" | wc -l | tr -d ' ')"
