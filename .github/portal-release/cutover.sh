#!/usr/bin/env bash
set -euo pipefail
umask 077
sha=$2
short=${sha:0:7}
release=$1
cd "$release"
exec 9>/opt/buzud/releases/.app-portal-deploy.lock
flock -w 30 9
active=buzud-frontend-portal
expected_revision=7562fe22d07363a96dc9d8429a811fafc9aa6ffd
old_image=$(docker inspect -f '{{.Image}}' "$active")
test "$(docker image inspect -f '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$old_image")" = "$expected_revision"
test "$(docker inspect -f '{{.State.Health.Status}}' "$active")" = healthy
old_file=$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project.config_files"}}' "$active")
old_file=${old_file%%,*}
old_dir=$(dirname "$(dirname "$old_file")")
test -f "$old_file"
test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$active")" = buzud
test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.service"}}' "$active")" = app-portal
image="buzud-frontend-portal:$short"
test "$(docker image inspect -f '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$image")" = "$sha"
test "$(docker image inspect -f '{{.Architecture}}' "$image")" = "$(docker image inspect -f '{{.Architecture}}' "$old_image")"
binding=$(docker port "$active" 3000/tcp)
export APP_BIND_ADDRESS="${binding%:*}" PORTAL_APP_PORT="${binding##*:}"
test "$PORTAL_APP_PORT" = 3102
cms=$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/app/src/data"}}{{.Source}}{{end}}{{end}}' "$active")
test "$cms" = /opt/buzud/cms-data

# Preserve the active production compose settings and compare their effective
# environment to the live process before starting a replacement.
cp -p "$old_file" deploy/portal-production.yml
env_args=()
for file in .env .env.local deploy/.env; do
  if [ -f "$old_dir/$file" ]; then
    install -m 600 "$old_dir/$file" "$release/$file"
    env_args+=(--env-file "$release/$file")
  fi
done
backup="buzud-frontend-portal:rollback-7562fe2-${release##*-}"
printf '{"services":{"app-portal":{"image":"%s","command":["node","server.js"]}}}\n' "$image" > deploy/portal-image.json
printf '{"services":{"app-portal":{"image":"%s","command":["node","server.js"]}}}\n' "$backup" > deploy/portal-rollback.json
compose=(docker compose "${env_args[@]}" -p buzud -f "$release/deploy/portal-production.yml")
next=("${compose[@]}" -f "$release/deploy/portal-image.json")
previous=("${compose[@]}" -f "$release/deploy/portal-rollback.json")
"${next[@]}" config --format json | python3 -c '
import json,subprocess,sys
def inspect(*args): return json.loads(subprocess.check_output(["docker",*args]))[0]
def env(data): return dict(s.split("=",1) for s in data if "=" in s)
service=json.load(sys.stdin)["services"]["app-portal"]
live=inspect("inspect","buzud-frontend-portal")
old=env(live["Config"]["Env"])
proposed=env(inspect("image","inspect",service["image"])["Config"]["Env"])
proposed.update(service.get("environment",{}))
diff=sorted(k for k in set(old)|set(proposed) if old.get(k)!=proposed.get(k) and k not in {"NODE_VERSION","YARN_VERSION","PATH"})
if diff: sys.exit("Runtime environment mismatch (names only): "+", ".join(diff))
actual=live["HostConfig"]["PortBindings"]["3000/tcp"]
ports=service["ports"]
assert len(ports)==len(actual)==1 and ports[0]["host_ip"]==actual[0]["HostIp"] and str(ports[0]["published"])==actual[0]["HostPort"]
assert {(v["source"],v["target"],not v.get("read_only",False)) for v in service["volumes"]}=={(m["Source"],m["Destination"],m["RW"]) for m in live["Mounts"]}
print("Active runtime environment, port and persistent mounts match.")
'
candidate="portal-check-${release##*-}"
switched=0
base="http://$binding"
intro="$cms/site-intros/portal.json"
intro_checksum=$(sha256sum "$intro" | cut -d" " -f1)
cleanup() {
  result=$?
  trap - EXIT
  if ((result != 0 && switched)); then
    echo "Portal verification failed. Restoring the previous release."
    "${previous[@]}" up -d --no-build --no-deps app-portal
    docker image tag "$old_image" buzud-frontend-portal:latest
    curl -fsSL --retry 8 --retry-all-errors "$base/en/" >/dev/null
  fi
  if docker container inspect "$candidate" >/dev/null 2>&1; then docker rm -f "$candidate" >/dev/null; fi
  exit "$result"
}
trap cleanup EXIT
trap 'exit 130' HUP INT TERM
"${next[@]}" run -d --no-deps -T --name "$candidate" --volume "$cms:/app/src/data:ro" --publish 127.0.0.1::3000 --entrypoint node app-portal server.js >/dev/null
candidate_binding=$(docker port "$candidate" 3000/tcp)
check_page() {
  curl -fsSL --retry 8 --retry-delay 2 --retry-all-errors "$1" | python3 "$release/portal-ops/check-account.py" "$2"
}
for locale in en zh; do check_page "http://$candidate_binding/$locale/" "$locale"; done
photo=/images/cms/buzud-hero-company.jpg
expected=650ed399d30929b9689c654e7b5eab4dc589e5087958143bbba3c0c30f01cd71
test "$(sha256sum "frontend/public$photo" | cut -d" " -f1)" = "$expected"
actual=$(curl -fsS --retry 3 "http://$candidate_binding$photo" | sha256sum | cut -d" " -f1)
test "$expected" = "$actual"
echo "Candidate passed both language checks and the original planet photograph hash with a read-only CMS."

docker image tag "$old_image" "$backup"
# Keep any code hotfixed into the running container in the local rollback image.
if docker diff "$active" | awk '$2 ~ /^\/app\/(public\/|server\.js|\.next\/(server|static)\/)/ {found=1} END {exit !found}'; then
  docker commit --pause=false "$active" "$backup" >/dev/null
fi
switched=1
"${next[@]}" up -d --no-build --no-deps app-portal
test "$(docker inspect -f '{{.Image}}' "$active")" = "$(docker image inspect -f '{{.Id}}' "$image")"
for locale in en zh; do
  check_page "$base/$locale/" "$locale"
  check_page "https://life-sg.com/$locale/" "$locale"
done
actual=$(curl -fsS --retry 3 "https://life-sg.com$photo" | sha256sum | cut -d" " -f1)
test "$expected" = "$actual"
for n in $(seq 1 60); do
  if [ "$(docker inspect -f '{{.State.Health.Status}}' "$active")" = healthy ]; then break; fi
  sleep 2
done
test "$(docker inspect -f '{{.State.Health.Status}}' "$active")" = healthy
if [ "$(sha256sum "$intro" | cut -d" " -f1)" != "$intro_checksum" ]; then
  echo "The CMS intro changed independently during release. Checking the latest saved copy."
  for locale in en zh; do check_page "$base/$locale/" "$locale"; done
else
  echo "Live CMS introduction remains byte-for-byte identical."
fi
docker image tag "$image" buzud-frontend-portal:latest
switched=0
printf 'Portal is healthy at revision %s. Local rollback image %s.\n' "$sha" "$backup"
