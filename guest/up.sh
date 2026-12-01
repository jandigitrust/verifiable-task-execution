#!/bin/sh
set -eu
umask 077

if [ "$#" -ne 5 ]; then
    echo "usage: up.sh RUN_ID SERVICE_TAR_SHA FUNNEL_TAR_SHA SERVICE_IMAGE_ID FUNNEL_IMAGE_ID" >&2
    exit 2
fi
run_id=$1
service_tar_sha=$2
funnel_tar_sha=$3
service_image_id=$4
funnel_image_id=$5
case "$run_id" in *[!0-9a-f]*|'') exit 2 ;; esac
case "$service_image_id" in sha256:*) ;; *) exit 2 ;; esac
case "$funnel_image_id" in sha256:*) ;; *) exit 2 ;; esac
service_image_hash=${service_image_id#sha256:}
funnel_image_hash=${funnel_image_id#sha256:}
case "$service_tar_sha$funnel_tar_sha$service_image_hash$funnel_image_hash" in
    *[!0-9a-f]*|'') exit 2 ;;
esac
[ "${#run_id}" -eq 16 ] && [ "${#service_tar_sha}" -eq 64 ] && \
    [ "${#funnel_tar_sha}" -eq 64 ] && \
    [ "${#service_image_hash}" -eq 64 ] && [ "${#funnel_image_hash}" -eq 64 ] || exit 2

directory=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
[ "${directory##*/}" = "vte-$run_id" ] || {
    echo "Guest directory does not match the run ID." >&2
    exit 1
}
cd "$directory"
[ "$(sha256sum service-info.tar | cut -d ' ' -f 1)" = "$service_tar_sha" ] || {
    echo "Service Info archive SHA-256 differs." >&2
    exit 1
}
[ "$(sha256sum funnel.tar | cut -d ' ' -f 1)" = "$funnel_tar_sha" ] || {
    echo "Funnel archive SHA-256 differs." >&2
    exit 1
}
socket=${VTE_DOCKER_SOCKET:-/var/run/docker.sock}
[ -S "$socket" ] && [ -w "$socket" ] || {
    echo "The pinned HashBox image has no accessible Docker socket." >&2
    exit 1
}
docker info >/dev/null
mkdir -p data/work
chmod 700 data data/work

docker load -i service-info.tar
docker load -i funnel.tar
[ "$(docker image inspect --format '{{.Id}}' vte-service-info:9f4236b)" = "$service_image_id" ] || {
    echo "Service Info image ID differs after import." >&2
    exit 1
}
[ "$(docker image inspect --format '{{.Id}}' vte-funnel-guest:0566354)" = "$funnel_image_id" ] || {
    echo "Funnel image ID differs after import." >&2
    exit 1
}

sidecar=vte-service-info-$run_id
funnel=vte-funnel-$run_id
if docker container inspect "$sidecar" >/dev/null 2>&1 || \
   docker container inspect "$funnel" >/dev/null 2>&1; then
    echo "VTE containers already exist; inspect them before another launch." >&2
    exit 1
fi

launched_sidecar=
launched_funnel=
cleanup_partial() {
    [ -z "$launched_funnel" ] || docker rm -f "$funnel" >/dev/null 2>&1 || true
    [ -z "$launched_sidecar" ] || docker rm -f "$sidecar" >/dev/null 2>&1 || true
}
trap cleanup_partial 0

docker run --detach --name "$sidecar" --network host --read-only \
    --cap-drop ALL --security-opt no-new-privileges \
    --env PORT=18081 --env SERVICE_CONFIG_PATH=/etc/vte/service-info.yaml \
    --volume "$directory/service-info.yaml:/etc/vte/service-info.yaml:ro" \
    vte-service-info:9f4236b
launched_sidecar=1
docker run --detach --name "$funnel" --network host \
    --workdir "$directory/data" \
    --env FUNNEL_CONFIG=/etc/vte/funnel.yaml \
    --env DOCKER_HOST=unix:///var/run/docker.sock \
    --volume "$directory/data:$directory/data" \
    --volume "$directory/funnel.yaml:/etc/vte/funnel.yaml:ro" \
    --volume "$socket:/var/run/docker.sock" \
    vte-funnel-guest:0566354 server run
launched_funnel=1

sidecar_id=$(docker container inspect --format '{{.Id}}' "$sidecar")
funnel_id=$(docker container inspect --format '{{.Id}}' "$funnel")
printf '{"service_info":{"name":"%s","id":"%s"},"funnel":{"name":"%s","id":"%s"}}\n' \
    "$sidecar" "$sidecar_id" "$funnel" "$funnel_id" > containers.json
trap - 0
docker ps --filter "name=$sidecar" --filter "name=$funnel" \
    --format '{{.Names}} {{.ID}} {{.Status}}'
