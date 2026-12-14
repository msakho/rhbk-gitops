#!/usr/bin/env bash
# Copies the images of images.txt to an internal registry (Quay, Artifactory...), keeping their digests.
#   mirror-images.sh copy   <registry/path>   from a machine that reaches both sides
#   mirror-images.sh save   <directory>       from a machine with Internet access
#   mirror-images.sh load   <directory> <registry/path>   from a machine of the internal network
#   mirror-images.sh check  <registry/path>   the registry serves every image with the right digest
# Credentials: file given by REGISTRY_AUTH (podman login --authfile "$REGISTRY_AUTH" <registry>).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
MODE=${1:-}; A=${2:-}; B=${3:-}; [ -n "$A" ] || { sed -n '2,7p' "$0" >&2; exit 1; }
AUTH=(); [ -n "${REGISTRY_AUTH:-}" ] && AUTH=(-a "$REGISTRY_AUTH")
mirror() { oc image mirror ${AUTH[@]+"${AUTH[@]}"} --keep-manifest-list=true --filter-by-os='.*' "$@"; }
rc=0
while read -r src dst; do
  case $src in ''|\#*) continue;; esac
  echo "== $src"
  case $MODE in
    copy) mirror "$src=$A/$dst" < /dev/null ;;
    save) mkdir -p "$A"; mirror --dir="$A" "$src=file://$dst" < /dev/null ;;
    load) mirror --from-dir="$A" "file://$dst=$B/$dst" < /dev/null ;;
    check) if oc image info ${AUTH[@]+"${AUTH[@]}"} --filter-by-os=linux/amd64 "$A/${dst%%:*}@${src##*@}" < /dev/null >/dev/null 2>&1; then echo "   OK"; else echo "   MISSING in $A"; rc=1; fi ;;
    *) echo "unknown mode $MODE" >&2; exit 1 ;;
  esac
done < "$HERE/images.txt"
exit $rc
