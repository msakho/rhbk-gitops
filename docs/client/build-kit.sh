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
cp -R "$HERE/kit/." "$A/"
P=$A/gitops/depot-operateurs/operators/cnpg-barman-plugin/manifest.yaml
curl -fsSL -o "$P" "$MANIFEST_URL"
[ "$(shasum -a 256 "$P" | cut -d' ' -f1)" = "$MANIFEST_SHA" ] || { echo "manifest.yaml: unexpected checksum" >&2; exit 1; }
find "$A" -name .DS_Store -delete
rm -f "$OUT"; (cd "$T" && zip -qrX "$OUT" rhbk-ha-db)
echo "$OUT: $(unzip -Z1 "$OUT" | grep -vc '/$') files"
