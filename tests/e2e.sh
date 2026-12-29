#!/usr/bin/env bash
# End-to-end test of TeslaMate version selection: runs the built add-on image
# against throwaway PostgreSQL and Grafana containers and a fake Supervisor.
# Needs Docker and access to Docker Hub.
#
# Usage: bash tests/e2e.sh <add-on image>

set -euo pipefail

IMAGE=${1:?usage: tests/e2e.sh <add-on image>}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
BUNDLED=$(sed -n 's/^ARG teslamate_version=//p' "${ROOT}/Dockerfile")
WORK=$(mktemp -d)
NET=teslamate-e2e
APP=teslamate-e2e-app
DATA=e2e-data

fail() {
    echo "FAIL: $*" >&2
    docker logs "$APP" 2>&1 | tail -n 80 >&2 || true
    exit 1
}

cleanup() {
    docker rm -f "$APP" e2e-db e2e-grafana e2e-supervisor > /dev/null 2>&1 || true
    docker volume rm e2e-data e2e-data-interrupted > /dev/null 2>&1 || true
    docker network rm "$NET" > /dev/null 2>&1 || true
    rm -rf "$WORK"
}
trap cleanup EXIT

[[ "$(jq -r .options.teslamate_version "${ROOT}/config.json")" == "$BUNDLED" ]] ||
    fail "the default of teslamate_version in config.json is not the bundled version ${BUNDLED}"

# set_options <version> <database>
set_options() {
    jq --arg version "$1" --arg db "$2" '.options + {
        teslamate_version: $version, database_name: $db, database_host: "e2e-db",
        database_user: "postgres", database_pass: "postgres",
        grafana_host: "e2e-grafana", grafana_user: "admin", grafana_pass: "admin",
        disable_mqtt: true, encryption_key: "e2e-encryption-key", timezone: "UTC"
    }' "${ROOT}/config.json" > "${WORK}/options.json"
}

grafana() {
    docker exec e2e-grafana curl --silent --show-error --fail --user admin:admin \
        --header "Content-Type: application/json" "$@"
}

docker network create "$NET" > /dev/null
docker run -d --name e2e-db --network "$NET" -e POSTGRES_PASSWORD=postgres postgres:17 > /dev/null
docker run -d --name e2e-grafana --network "$NET" grafana/grafana:latest > /dev/null
set_options "$BUNDLED" teslamate
# The directory is mounted, so later changes to the options are picked up
docker run -d --name e2e-supervisor --network "$NET" --network-alias supervisor \
    -v "${WORK}:/work" -v "${ROOT}/tests/fake-supervisor.py:/fake-supervisor.py:ro" \
    python:3-alpine sh -c 'ln -s /work/options.json /options.json && exec python /fake-supervisor.py' > /dev/null

echo "Waiting for PostgreSQL and Grafana..."
timeout 120 bash -c 'until docker exec e2e-db pg_isready -h localhost > /dev/null; do sleep 2; done'
timeout 120 bash -c 'until docker exec e2e-grafana curl -sf localhost:3000/api/health > /dev/null; do sleep 2; done'
grafana -X POST http://localhost:3000/api/datasources -d '{
    "name": "TeslaMate", "type": "postgres", "access": "proxy", "url": "e2e-db:5432",
    "user": "postgres", "jsonData": {"database": "teslamate", "sslmode": "disable"},
    "secureJsonData": {"password": "postgres"}
}' > /dev/null

# start_addon [extra docker run arguments]
start_addon() {
    docker rm -f "$APP" > /dev/null 2>&1 || true
    docker run -d --name "$APP" --network "$NET" -e SUPERVISOR_TOKEN=test \
        -v "${DATA}:/data" "$@" "$IMAGE" > /dev/null
}

# Cut the add-on off from Docker Hub
OFFLINE=(--add-host registry-1.docker.io:127.0.0.1 --add-host auth.docker.io:127.0.0.1)

# No grep -q: it would close the pipe early, which pipefail reports as a failure
logged() {
    docker logs "$APP" 2>&1 | grep -F -- "$1" > /dev/null || fail "expected in the log: $1"
}

not_logged() {
    ! docker logs "$APP" 2>&1 | grep -F -- "$1" > /dev/null || fail "not expected in the log: $1"
}

# running <version>: TeslaMate serves requests and its VM is that version's
running() {
    local version=$1 expected="/opt/app/" exe

    echo "Waiting for TeslaMate ${version}..."
    for _ in $(seq 150); do
        docker exec "$APP" curl -sf -o /dev/null http://localhost:4000/ 2> /dev/null && break
        [[ "$(docker inspect -f '{{.State.Running}}' "$APP")" == true ]] || fail "the add-on stopped"
        sleep 2
    done
    docker exec "$APP" curl -sf -o /dev/null http://localhost:4000/ || fail "TeslaMate is not serving"
    logged "Starting TeslaMate ${version}..."

    [[ "$version" == "$BUNDLED" ]] || expected="/data/teslamate/versions/${version}/app/"
    exe=$(docker exec "$APP" sh -c 'for p in /proc/[0-9]*; do readlink $p/exe; done 2> /dev/null | grep beam.smp | head -n 1')
    [[ "$exe" == "${expected}"* ]] || fail "expected TeslaMate from ${expected}, running ${exe}"
    [[ "$(docker exec "$APP" cat /data/teslamate/last-used)" == "$version" ]] || fail "last-used is not ${version}"
    echo "OK: TeslaMate ${version} is running from ${expected}"
}

# The panels in Grafana are those of the running version's dashboard files
dashboards_match() {
    local directory=$1 count=0 file uid want got

    logged "Finished Importing Grafana Dashboards"
    for file in $(docker exec "$APP" find "$directory" -name '*.json'); do
        docker exec "$APP" cat "$file" > "${WORK}/dashboard.json"
        uid=$(jq -r '.uid // empty' "${WORK}/dashboard.json")
        [[ -n "$uid" && "${file##*/}" != home.json ]] || continue
        want=$(jq -c '[.panels[].title] | sort' "${WORK}/dashboard.json")
        got=$(grafana "http://localhost:3000/api/dashboards/uid/${uid}" | jq -c '[.dashboard.panels[].title] | sort') ||
            fail "dashboard ${file} is not in Grafana"
        [[ "$want" == "$got" ]] || fail "dashboard ${file} differs in Grafana"
        count=$((count + 1))
    done
    [[ "$count" -gt 10 ]] || fail "only ${count} dashboards checked"
    echo "OK: ${count} dashboards match ${directory}"
}

# The newest release, asked the same way a person would look it up
LATEST=$(curl -sf "https://hub.docker.com/v2/repositories/teslamate/teslamate/tags?page_size=100" |
    jq -r '.results[].name' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -n 1)
echo "Bundled ${BUNDLED}, latest ${LATEST}"

echo "--- The default runs the bundled release without Docker Hub"
set_options "$BUNDLED" teslamate
start_addon "${OFFLINE[@]}"
running "$BUNDLED"
not_logged "Downloading TeslaMate"
dashboards_match /dashboards

# The newest release is downloaded, unless the add-on already ships it
latest_dashboards=/data/teslamate/versions/${LATEST}/dashboards
[[ "$LATEST" != "$BUNDLED" ]] || latest_dashboards=/dashboards

echo "--- A newer pinned version is downloaded and migrates the database"
set_options "$LATEST" teslamate
start_addon
running "$LATEST"
[[ "$LATEST" == "$BUNDLED" ]] || logged "Downloading TeslaMate ${LATEST}"
dashboards_match "$latest_dashboards"

echo "--- A cached version starts without Docker Hub"
start_addon "${OFFLINE[@]}"
running "$LATEST"
not_logged "Downloading TeslaMate"

echo "--- A version that does not exist falls back to the last one used"
set_options 9.9.9 teslamate
start_addon
running "$LATEST"
logged "TeslaMate version 9.9.9 does not exist"
logged "Starting TeslaMate ${LATEST} instead"

echo "--- latest resolves to the newest release"
set_options latest teslamate
start_addon
running "$LATEST"
logged "The latest TeslaMate version is ${LATEST}"

echo "--- latest without Docker Hub uses the last one"
start_addon "${OFFLINE[@]}"
running "$LATEST"
logged "Could not determine the latest TeslaMate version"

# Releases before 4.1 need netcat; 2.0.0 is built on an older Debian
for version in 4.0.1 3.0.0 2.0.0; do
    echo "--- Older release ${version}, on its own database"
    set_options "$version" "teslamate_${version//./_}"
    start_addon
    running "$version"
    logged "is older than"
    dashboards_match "/data/teslamate/versions/${version}/dashboards"
done

echo "--- Only the version in use and the one before it are kept"
kept=$(docker exec "$APP" ls /data/teslamate/versions | sort | tr '\n' ' ')
[[ "$kept" == "2.0.0 3.0.0 " ]] || fail "unexpected cached versions: ${kept}"

echo "--- An interrupted download is never used"
docker rm -f "$APP" > /dev/null
DATA=e2e-data-interrupted
set_options 4.4.0 teslamate_interrupted
start_addon
timeout 120 bash -c "until docker exec $APP test -d /data/teslamate/staging/teslamate 2> /dev/null; do sleep 0.2; done" ||
    fail "the download did not start"
docker kill "$APP" > /dev/null
start_addon "${OFFLINE[@]}"
running "$BUNDLED"
docker exec "$APP" test ! -e /data/teslamate/staging || fail "staging was left behind"
docker exec "$APP" test ! -e /data/teslamate/versions/4.4.0 || fail "a partial download was kept"

echo "All end-to-end tests passed"
