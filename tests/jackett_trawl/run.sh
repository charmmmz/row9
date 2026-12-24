#!/bin/sh
# Isolate the network and give Jackett its own source address.
set -eu
cd "$(dirname "$0")"
lab=
trawl=
jackett=
network=
cleanup() {
    for id in "$jackett" "$trawl" "$lab"; do
        if [ -n "$id" ]; then
            docker rm -fv "$id" >/dev/null || echo "Failed to remove $id" >&2
        fi
    done
    if [ -n "$network" ]; then docker network rm "$network" >/dev/null; fi
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP

root=$(cd ../.. && pwd)
network=$(docker network create --internal "row9-js-lab-$$")
lab=$(docker run -d --network "$network" --network-alias row9lab --user 65534:65534 -e HOME=/tmp \
    --tmpfs /config:uid=65534,gid=65534 -e NASTOOL_CONFIG=/config/config.yaml \
    -v "$PWD:/lab:ro" -v "$root/run.py:/nas-tools/run.py:ro" \
    -v "$root/web:/nas-tools/web:ro" -v "$root/app:/nas-tools/app:ro" \
    -v "$root/config/config.yaml:/nas-tools/config/config.yaml:ro" \
    -v "$root/config.py:/nas-tools/config.py:ro" -v "$root/check_config.py:/nas-tools/check_config.py:ro" \
    -v "$root/db_scripts:/nas-tools/db_scripts:ro" \
    --entrypoint sleep "${ROW9_IMAGE:-ghcr.io/charmmmz/row9:5.0.0}" 600)
# Offline GeoIP database key only. No network route or public IP lookup.
trawl=$(docker run -d --network "$network" --network-alias trawl --shm-size=1g \
    -e ROW9_RENDER_CLIENT=row9lab -v "$root/docker/trawl/row9.ts:/app/apps/api/src/row9.ts:ro" \
    -v "$PWD/browser.ts:/app/apps/api/src/fixture.ts:ro" -v "$PWD/rows.json:/lab/rows.json:ro" \
    -e BROWSER_GEOIP_IP=8.8.8.8 -e BROWSER_POOL_SIZE=1 -e SESSION_CACHE_DRIVER=memory \
    -e MCP_ENABLED=false -e MITM_ENABLED=false ghcr.io/germondai/trawl:2.0.1 bun run apps/api/src/fixture.ts)
jackett=$(docker run -d --network "$network" --network-alias jackett --user 911:1001 \
    --tmpfs /config:uid=911,gid=1001 -e TMPDIR=/tmp -e HOME=/tmp \
    -v "$PWD:/lab:ro" --entrypoint /bin/sh lscr.io/linuxserver/jackett:v0.25.66-ls52 \
    -ec '
    mkdir -p /config/Jackett/Indexers /config/cardigann/definitions
    cp /lab/row9lab.yml /config/cardigann/definitions/
    # Same definition and default URL. Change only the identity and saved Site Link.
    sed "s/^id: row9lab$/id: row9proxy/;s/^name: Row9Lab$/name: Row9Proxy/" \
        /lab/row9lab.yml > /config/cardigann/definitions/row9proxy.yml
    cp /lab/ServerConfig.json /config/Jackett/
    echo "[{\"id\":\"sitelink\",\"value\":\"http://row9lab:8712/\"}]" > /config/Jackett/Indexers/row9lab.json
    echo "[{\"id\":\"sitelink\",\"value\":\"http://row9lab:8713/\"}]" > /config/Jackett/Indexers/row9proxy.json
    for pair in 1337x:8714 uindex:8715 torrentdownload:8716; do
        echo "[{\"id\":\"sitelink\",\"value\":\"http://row9lab:${pair#*:}/\"}]" > "/config/Jackett/Indexers/${pair%:*}.json"
    done
    exec /app/Jackett/jackett --NoUpdates --ListenPublic
    ')
docker exec "$lab" python3 -B /lab/configure.py
docker exec -d "$lab" /bin/sh -c 'exec python3 -Bu /nas-tools/run.py > /tmp/row9.log 2>&1'
# Only the Jackett container can open the ten detail links.
check_links() {
    passed=false
    while IFS= read -r line; do
        echo "$line"
        case "$line" in
            DETAILS\ *)
                docker exec "$jackett" sh -ec '
                    for i in 0 1 2 3 4 5 6 7 8 9; do
                        actual=$(curl -fsS --max-time 5 "http://row9lab:8713/item/$i")
                        test "$actual" = "$(printf "List %s item %02d" "$1" "$((i+1))")"
                    done
                ' sh "${line#DETAILS }" || return 1 ;;
            SITE\ *)
                actual=$(docker exec "$jackett" curl -fsS --max-time 5 "${line#SITE }") || return 1
                case "$actual" in *"<p>fixture detail</p>"*) ;; *) return 1 ;; esac ;;
            PASS:*) passed=true ;;
        esac
    done
    test "$passed" = true
}
if ! docker exec "$lab" python3 -Bu /lab/check.py | check_links; then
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
if ! docker exec "$lab" python3 -Bu /lab/sites.py | check_links; then
    docker exec "$lab" tail -15 /tmp/row9.log >&2
    docker logs --tail 16 "$jackett" >&2
    docker logs --tail 26 "$trawl" >&2
    exit 1
fi
docker exec "$jackett" sh -ec '
    for i in 1 2; do
        result=$(curl -sS --max-time 8 -w " %{http_code}" "http://row9lab:8715/search.php?search=hold&c=0")
        case "$result" in *manual_verification_required*" 428") ;; *) echo "$result"; exit 1 ;; esac
    done
    test "$(curl -sS --max-time 5 -o /dev/null -w "%{http_code}" -X POST http://trawl:8193/row9/render)" = 403
'
docker logs "$trawl" 2>&1 | awk '
    /row9-fixture document/ { docs++ }
    /row9-fixture data/ { data++ }
    /row9-fixture unexpected/ { bad++ }
    /row9-fixture hold/ { hold++ }
    /row9.*browser .* 428 manual_verification_required/ { stop++ }
    /row9.*browser .* 200/ { ok++ }
    END {
        print "Browser documents:", docs, "JS data:", data, "successes:", ok, "challenge:", hold, "stops:", stop
        if (docs != 9 || data != 6 || ok != 9 || hold != 2 || stop != 2 || bad != 0) exit 1
    }
'
