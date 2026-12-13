#!/usr/bin/env bash
# Current (old) Keycloak database, pod ($OLD) or VM ($OLDHOST), see old-db.lib.sh.
#   old-db.sh status     read-only or not, and the open Keycloak sessions
#   old-db.sh unfreeze   back to read-write (rollback, guide docs/base-ha.md, step 8)
# Usage: source env.sh, then: old-db.sh status|unfreeze
set -euo pipefail
: "${NS:?source env.sh first}" "${DBNAME:?}" "${DBUSER:?}"
. "$(dirname "$0")/old-db.lib.sh"
trap old_stop EXIT
case "${1:-}" in
  status)
    old_start
    old psql -d "$ODB" -Atc "select 'read-only for Keycloak: '||(case when exists (select from pg_db_role_setting s join pg_roles r on r.oid=s.setrole where r.rolname=$WHO and 'default_transaction_read_only=on'=any(s.setconfig)) then 'YES' else 'no' end)" \
      -c "select 'open Keycloak sessions: '||count(*) from pg_stat_activity where usename=$WHO and pid<>pg_backend_pid()" ;;
  unfreeze)
    old_start
    old psql -c "ALTER ROLE $ROLE RESET default_transaction_read_only"
    echo "old database back to read-write" ;;
  *) echo "usage: $0 status|unfreeze" >&2; exit 2 ;;
esac
