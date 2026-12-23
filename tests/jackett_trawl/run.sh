#!/bin/sh
# All three containers share a loopback-only network namespace.
set -eu
cd "$(dirname "$0")"
lab=
trawl=
jackett=
cleanup() {
    for id in "$jackett" "$trawl" "$lab"; do
        if [ -n "$id" ]; then
            docker rm -fv "$id" >/dev/null || echo "Failed to remove $id" >&2
        fi
    done
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP

root=$(cd ../.. && pwd)
lab=$(docker run -d --network none --user 65534:65534 -e HOME=/tmp \
    --tmpfs /config:uid=65534,gid=65534 -e NASTOOL_CONFIG=/config/config.yaml \
    -v "$PWD:/lab:ro" -v "$root/run.py:/nas-tools/run.py:ro" \
    -v "$root/web:/nas-tools/web:ro" -v "$root/app:/nas-tools/app:ro" \
    -v "$root/config/config.yaml:/nas-tools/config/config.yaml:ro" \
    -v "$root/config.py:/nas-tools/config.py:ro" -v "$root/check_config.py:/nas-tools/check_config.py:ro" \
    -v "$root/db_scripts:/nas-tools/db_scripts:ro" \
    --entrypoint sleep "${ROW9_IMAGE:-ghcr.io/charmmmz/row9:5.0.0}" 600)
# Offline GeoIP database key only. No network route or public IP lookup.
trawl=$(docker run -d --network "container:$lab" --shm-size=1g \
    -e BROWSER_GEOIP_IP=8.8.8.8 -e BROWSER_POOL_SIZE=1 -e SESSION_CACHE_DRIVER=memory \
    -e MCP_ENABLED=false -e MITM_ENABLED=false ghcr.io/germondai/trawl:2.0.1)
jackett=$(docker run -d --network "container:$lab" --user 911:1001 \
    --tmpfs /config:uid=911,gid=1001 -e TMPDIR=/tmp -e HOME=/tmp \
    -v "$PWD:/lab:ro" --entrypoint /bin/sh lscr.io/linuxserver/jackett:v0.25.66-ls52 \
    -ec '
    mkdir -p /config/Jackett/Indexers /config/cardigann/definitions
    cp /lab/row9lab.yml /config/cardigann/definitions/
    # Same definition and default URL. Change only the identity and saved Site Link.
    sed "s/^id: row9lab$/id: row9proxy/;s/^name: Row9Lab$/name: Row9Proxy/" \
        /lab/row9lab.yml > /config/cardigann/definitions/row9proxy.yml
    cp /lab/ServerConfig.json /config/Jackett/
    echo "[{\"id\":\"sitelink\",\"value\":\"http://127.0.0.1:8712/\"}]" > /config/Jackett/Indexers/row9lab.json
    echo "[{\"id\":\"sitelink\",\"value\":\"http://127.0.0.1:8713/\"}]" > /config/Jackett/Indexers/row9proxy.json
    exec /app/Jackett/jackett --NoUpdates --ListenPrivate
    ')
docker exec "$lab" python3 -B /lab/configure.py
docker exec -d "$lab" /bin/sh -c 'exec python3 -Bu /nas-tools/run.py > /tmp/row9.log 2>&1'
if ! docker exec "$lab" python3 -Bu /lab/check.py; then
    docker exec "$lab" tail -30 /tmp/row9.log >&2
    docker logs --tail 12 "$jackett" >&2
    docker logs --tail 12 "$trawl" >&2
    exit 1
fi
docker logs "$trawl" 2>&1 | awk '
    /event=request.success/ && /source=native/ && /statusCode=200/ && /tier=[234] / {
        count++
        for (i=1; i<=NF; i++) if ($i ~ /^(source|statusCode|tier|totalMs)=/) printf "%s ", $i
        print ""
    }
    END { if (count != 3) exit 1 }
'
