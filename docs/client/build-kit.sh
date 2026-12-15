#!/usr/bin/env bash
# Builds the archive given to the client with the document: scripts of tools/ha-db (without env.sh)
# and the GitOps files of docs/client/kit, plus the official manifest of the backup plugin.
#   docs/client/build-kit.sh OUTPUT.zip
set -euo pipefail
OUT=$(cd "$(dirname "${1:?usage: $0 OUTPUT.zip}")" && pwd)/$(basename "$1")
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(cd "$HERE/../.." && pwd)
MANIFEST_URL=https://github.com/cloudnative-pg/plugin-barman-cloud/releases/download/v0.16.0/manifest.yaml
MANIFEST_SHA=aee614683892dd4b44ff9f7afaca55254f1c28de17abbaa0552bf2e1228f7155
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
A=$T/rhbk-ha-db; mkdir -p "$A/tools"
cp -R "$ROOT/tools/ha-db" "$A/tools/"; rm -f "$A/tools/ha-db/env.sh"
# db-account.sh: same account as an existing Keycloak (guide of the POC). The client document gives
# the new database its own account (rhbk-db-app.yaml of the GitOps files).
rm -f "$A/tools/ha-db/db-account.sh"
# References to the guide of the POC become references to the client document.
sed -i.bak 's#(guide docs/base-ha.md, step 7)#(guide, section 8.3)#' "$A/tools/ha-db/migrate.sh"
sed -i.bak 's#(rollback, guide docs/base-ha.md, step 8)#(rollback, guide, section 9)#' "$A/tools/ha-db/old-db.sh"
sed -i.bak 's#(guide, section 2.3)#(guide, section 3.3)#' "$A/tools/ha-db/env.example.sh"
rm -f "$A"/tools/ha-db/*.bak
if grep -rn 'base-ha.md' "$A/tools"; then echo "references to docs/base-ha.md left in the scripts" >&2; exit 1; fi
cp -R "$HERE/kit/." "$A/"
P=$A/gitops/depot-operateurs/operators/cnpg-barman-plugin/manifest.yaml
curl -fsSL -o "$P" "$MANIFEST_URL"
[ "$(shasum -a 256 "$P" | cut -d' ' -f1)" = "$MANIFEST_SHA" ] || { echo "manifest.yaml: unexpected checksum" >&2; exit 1; }
find "$A" -name .DS_Store -delete
rm -f "$OUT"; (cd "$T" && zip -qrX "$OUT" rhbk-ha-db)
echo "$OUT: $(unzip -Z1 "$OUT" | grep -vc '/$') files"
