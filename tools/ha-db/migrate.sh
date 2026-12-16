#!/usr/bin/env bash
# Copies the current Keycloak database into the CloudNativePG cluster $DB.
# The current database is a pod of the cluster ($OLD) or a server outside it, a VM for example
# ($OLDHOST): see old-db.lib.sh.
# 1. sets the old database read-only for the Keycloak user (no write can be missed), unless --no-freeze,
# 2. dumps it (the dump is kept in $BACKUP_DIR), restores it, compares the row counts.
# On any failure, the old database is set back to read-write and nothing is switched.
# On success, it STAYS read-only: switch Keycloak right after (guide docs/base-ha.md, step 7).
# The new owner of every object is $DBUSER (account of the new database), whatever the old owner.
# Usage: source env.sh, then: migrate.sh [--no-freeze]
# --no-freeze: changes NOTHING on the old database and ends no session (Keycloak keeps working).
#   The copy is the state of the old database when the dump starts: what is written later is not in
#   it. For a test, or for the real migration once the old Keycloak is STOPPED (no open session).
set -euo pipefail
FREEZE=yes
case "${1:-}" in "") ;; --no-freeze) FREEZE=no ;; *) echo "usage: $0 [--no-freeze]" >&2; exit 2 ;; esac
: "${NS:?source env.sh first}" "${DB:?}" "${DBNAME:?}" "${DBUSER:?}"
BACKUP_DIR=${BACKUP_DIR:-$HOME/rhbk-db-backup}; umask 077; mkdir -p "$BACKUP_DIR"
DUMP=$BACKUP_DIR/$NS-$(date +%Y%m%d-%H%M%S).dump
T=$(mktemp -d)
C=cluster.postgresql.cnpg.io
PRIMARY=$(oc get $C "$DB" -n "$NS" -o jsonpath='{.status.currentPrimary}')
new() { oc exec -i -n "$NS" "$PRIMARY" -c postgres -- "$@"; }
. "$(dirname "$0")/old-db.lib.sh"

# done=no from the moment the old database is read-only: any failure then sets it back.
done=yes; LIVE=no
finish() {
  local rc=$?
  rm -rf "$T"
  [ $rc = 0 ] || [ $FREEZE = yes ] || echo "FAILED: old database unchanged" >&2
  if [ $done != yes ]; then
    if old_unfreeze >&2; then echo "FAILED: old database set back to read-write, Keycloak not switched" >&2
    else echo "FAILED, and the old database may still be READ-ONLY: run old-db.sh unfreeze" >&2; fi
  fi
  old_stop
}
trap finish EXIT
trap 'exit 130' INT TERM

old_start

n=$(new psql -U postgres -d "$DBNAME" -Atc "select count(*) from pg_tables where schemaname='public'")
[ "$n" = 0 ] || { echo "the new database already contains $n tables: nothing done" >&2; exit 1; }


if [ $FREEZE = yes ]; then
  done=no
  echo "$(date -u +%T) old database read-only"
  old psql -q -c "ALTER ROLE $ROLE SET default_transaction_read_only = on"
  old psql -qAt -c "select pg_terminate_backend(pid) from pg_stat_activity where usename=$WHO and pid<>pg_backend_pid()" >/dev/null
else
  n=$(old psql -d "$ODB" -Atc "select count(*) from pg_stat_activity where usename=$WHO and pid<>pg_backend_pid()")
  echo "$(date -u +%T) old database NOT frozen, open Keycloak sessions: $n"
  [ "$n" = 0 ] && LIVE=no || LIVE=yes
fi
# jgroups_ping: list of the live Keycloak pods, rebuilt at startup, must not be copied.
old pg_dump -Fc -d "$ODB" --exclude-table-data=jgroups_ping > "$DUMP"
echo "$(date -u +%T) dump: $DUMP"
new pg_restore -U postgres -d "$DBNAME" --no-owner --no-acl --role="$DBUSER" --exit-on-error --single-transaction < "$DUMP"
Q="select table_name||' '||(xpath('/row/c/text()', query_to_xml('select count(*) c from public.'||quote_ident(table_name),false,true,'')))[1]::text from information_schema.tables where table_schema='public' and table_type='BASE TABLE' and table_name<>'jgroups_ping' order by table_name collate \"C\""
old psql -d "$ODB" -Atc "$Q" > "$T/old"; new psql -U postgres -d "$DBNAME" -Atc "$Q" > "$T/new"
[ -s "$T/new" ]
if [ $LIVE = yes ] && ! diff "$T/old" "$T/new" > "$T/diff"; then
  # Keycloak was running: the old database has moved on since the dump.
  [ "$(cut -d' ' -f1 "$T/old")" = "$(cut -d' ' -f1 "$T/new")" ] || { echo "the lists of tables differ" >&2; exit 1; }
  echo "$(date -u +%T) same tables; rows that differ, to be expected with Keycloak running (< old, > new):"
  cat "$T/diff"
else
  diff "$T/old" "$T/new"
  echo "$(date -u +%T) identical: $(wc -l < "$T/new" | tr -d ' ') tables, $(awk '{s+=$2} END{print s}' "$T/new") rows"
fi
for q in "select count(*) from pg_indexes where schemaname='public'" "select count(*) from pg_constraint where connamespace='public'::regnamespace and contype in ('p','f','u')"; do
  [ "$(old psql -d "$ODB" -Atc "$q")" = "$(new psql -U postgres -d "$DBNAME" -Atc "$q")" ]
done
echo "identical: indexes and constraints"
new psql -q -U postgres -d "$DBNAME" -c analyze
done=yes
if [ $FREEZE = yes ]; then
  echo "$(date -u +%T) OK. The old database stays READ-ONLY: connect Keycloak to the new database now."
elif [ $LIVE = yes ]; then
  echo "$(date -u +%T) OK, TEST COPY ONLY: Keycloak was running, its later writes are not in the new database. Old database unchanged."
else
  echo "$(date -u +%T) OK. Old database unchanged and NOT frozen: do not start the old Keycloak again before switching."
fi
