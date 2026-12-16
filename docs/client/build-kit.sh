#!/usr/bin/env bash
# Builds the archive given to the client with the document: scripts of tools/ha-db (without env.sh)
# and the GitOps files of docs/client/kit, plus the official manifest of the backup plugin.
#   docs/client/build-kit.sh OUTPUT.zip [INSTANCE NAMESPACE]
# With INSTANCE (short name of the database instance) and NAMESPACE (the one of the database), the
# GitOps files and env.example.sh are already filled with them.
set -euo pipefail
OUT=$(cd "$(dirname "${1:?usage: $0 OUTPUT.zip [INSTANCE NAMESPACE]}")" && pwd)/$(basename "$1")
INSTANCE=${2:-}; NAMESPACE=${3:-}
[ -z "$INSTANCE" ] || : "${NAMESPACE:?give the namespace of the database too}"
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
# One ObjectStore and one Secret per instance, as in the GitOps files.
sed -i.bak -E 's#^(export (S3_SECRET|STORE)=rhbk-db-backup) +#\1-CHANGEME_INSTANCE   #' "$A/tools/ha-db/env.example.sh"
grep -q '^export STORE=rhbk-db-backup-CHANGEME_INSTANCE' "$A/tools/ha-db/env.example.sh"
rm -f "$A"/tools/ha-db/*.bak
if grep -rn 'base-ha.md' "$A/tools"; then echo "references to docs/base-ha.md left in the scripts" >&2; exit 1; fi
cp -R "$HERE/kit/." "$A/"
P=$A/gitops/depot-operateurs/operators/cnpg-barman-plugin/manifest.yaml
curl -fsSL -o "$P" "$MANIFEST_URL"
[ "$(shasum -a 256 "$P" | cut -d' ' -f1)" = "$MANIFEST_SHA" ] || { echo "manifest.yaml: unexpected checksum" >&2; exit 1; }
if [ -n "$INSTANCE" ]; then
  B=$A/gitops/depot-base-de-donnees
  mv "$B/overlays/CHANGEME_INSTANCE" "$B/overlays/$INSTANCE"
  mv "$B/argocd/rhbk-db-CHANGEME_INSTANCE.yaml" "$B/argocd/rhbk-db-$INSTANCE.yaml"
  find "$A/gitops" "$A/tools/ha-db/env.example.sh" -type f ! -name manifest.yaml -exec sed -i.bak \
    -e "s#CHANGEME_INSTANCE#$INSTANCE#g" -e "s#CHANGEME_NAMESPACE#$NAMESPACE#g" \
    -e "s#CHANGEME_DATABASE_NAMESPACE#$NAMESPACE#g" {} +
  sed -i.bak -E "s#^export NS=rhbk-db +#export NS=$NAMESPACE   #" "$A/tools/ha-db/env.example.sh"
  # README: the paths only; the table of the values keeps the names.
  sed -i.bak -e "s#overlays/CHANGEME_INSTANCE#overlays/$INSTANCE#g" -e "s#rhbk-db-CHANGEME_INSTANCE#rhbk-db-$INSTANCE#g" \
    -e "s#^<!-- prefilled -->#**Déjà remplis dans cette archive** : \`CHANGEME_INSTANCE\` = \`$INSTANCE\`, \`CHANGEME_NAMESPACE\` et \`CHANGEME_DATABASE_NAMESPACE\` = \`$NAMESPACE\`.#" "$A/README.md"
  find "$A" -name '*.bak' -delete
else
  sed -i.bak '/^<!-- prefilled -->/,+1d' "$A/README.md"; rm -f "$A/README.md.bak"
fi
find "$A" -name .DS_Store -delete
rm -f "$OUT"; (cd "$T" && zip -qrX "$OUT" rhbk-ha-db)
echo "$OUT: $(unzip -Z1 "$OUT" | grep -vc '/$') files"
