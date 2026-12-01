#!/usr/bin/env bash
set -euo pipefail
umask 077

sha=$1
run=$2
short=${sha:0:7}
release="/opt/buzud/releases/referral-$short-$run"
mkdir -p "$release"
exec 9>/opt/buzud/releases/.referral-deploy.lock
flock -w 30 9

containers=(buzud-server buzud-frontend-medical buzud-frontend-home buzud-frontend-portal)
services=(buzud-server app app-home app-portal)
images=(buzud-server buzud-frontend-medical buzud-frontend-home buzud-frontend-portal)
expected=(
  sha256:856c4976d10dd4a76b914584f13b66796611db5e30116e6ab10b8d933cf4c04b
  sha256:9928597b20fed833be05fcaece83afd21f5afd121571fa1ca008d808349cbcc0
  sha256:05ba5d8d27cb0fcee30681033c86135dd2030af33b091cc1b66707ec93b8ebbb
  sha256:b7511143e33f584f275686f2341d41263bca90b43666be92e92a1b28eeed0aaf
)
old_images=()
configs=()
switched=()

for i in 0 1 2 3; do
  container=${containers[$i]}
  old_images[$i]=$(docker inspect -f '{{.Image}}' "$container")
  test "${old_images[$i]}" = "${expected[$i]}"
  test "$(docker inspect -f '{{.State.Health.Status}}' "$container")" = healthy
  test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$container")" = buzud
  test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.service"}}' "$container")" = "${services[$i]}"
  configs[$i]=$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project.config_files"}}' "$container")
  tag="${images[$i]}:$short"
  test "$(docker image inspect -f '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$tag")" = "$sha"
  test "$(docker image inspect -f '{{.Architecture}}' "$tag")" = "$(docker image inspect -f '{{.Architecture}}' "${old_images[$i]}")"
  printf '{"services":{"%s":{"image":"%s"}}}\n' "${services[$i]}" "$tag" > "$release/new-$i.json"
  printf '{"services":{"%s":{"image":"%s"}}}\n' "${services[$i]}" "${old_images[$i]}" > "$release/old-$i.json"
done

app_binding=$(docker port buzud-frontend-medical 3000/tcp)
home_binding=$(docker port buzud-frontend-home 3000/tcp)
portal_binding=$(docker port buzud-frontend-portal 3000/tcp)
server_binding=$(docker port buzud-server 8080/tcp)
export APP_BIND_ADDRESS="${app_binding%:*}" PORT="${app_binding##*:}"
export HOME_APP_PORT="${home_binding##*:}" PORTAL_APP_PORT="${portal_binding##*:}"
export SERVER_BIND_ADDRESS="${server_binding%:*}" SERVER_PORT="${server_binding##*:}"
test "$PORT" = 3100
test "$HOME_APP_PORT" = 3101
test "$PORTAL_APP_PORT" = 3102
test "$SERVER_PORT" = 8181

compose_for() {
  local i=$1 override=$2
  shift 2
  local -a files=() envs=()
  IFS=, read -r -a files <<< "${configs[$i]}"
  local first=${files[0]}
  local source_dir
  source_dir=$(dirname "$(dirname "$first")")
  for file in "$source_dir/.env" "$source_dir/.env.local" "$source_dir/deploy/.env"; do
    if [ -f "$file" ]; then envs+=(--env-file "$file"); fi
  done
  local -a args=()
  for file in "${files[@]}"; do
    test -f "$file"
    args+=(-f "$file")
  done
  docker compose "${envs[@]}" -p buzud "${args[@]}" -f "$override" "$@"
}

# The live Compose files and env files remain the source of configuration.
# The only override is the pinned image for the selected service.
for i in 0 1 2 3; do
  compose_for "$i" "$release/new-$i.json" config --format json |
    python3 -c 'import json,sys; d=json.load(sys.stdin); assert sys.argv[1] in d["services"]; assert d["services"][sys.argv[1]]["image"] == sys.argv[2]' +      "${services[$i]}" "${images[$i]}:$short"
  docker image tag "${old_images[$i]}" "${images[$i]}:rollback-referral-$run"
done

rollback() {
  result=$?
  trap - EXIT
  if (( result != 0 )); then
    echo "Release failed; restoring switched services."
    for ((j=${#switched[@]}-1; j>=0; j--)); do
      i=${switched[$j]}
      compose_for "$i" "$release/old-$i.json" up -d --no-build --no-deps --force-recreate "${services[$i]}" || true
      docker image tag "${old_images[$i]}" "${images[$i]}:latest" || true
    done
  fi
  exit "$result"
}
trap rollback EXIT
trap 'exit 130' HUP INT TERM

for i in 0 1 2 3; do
  switched+=("$i")
  compose_for "$i" "$release/new-$i.json" up -d --no-build --no-deps --force-recreate "${services[$i]}"
  test "$(docker inspect -f '{{.Image}}' "${containers[$i]}")" = "$(docker image inspect -f '{{.Id}}' "${images[$i]}:$short")"
  for n in $(seq 1 60); do
    status=$(docker inspect -f '{{.State.Health.Status}}' "${containers[$i]}")
    if [ "$status" = healthy ]; then break; fi
    if [ "$status" = unhealthy ]; then exit 1; fi
    sleep 3
  done
  test "$(docker inspect -f '{{.State.Health.Status}}' "${containers[$i]}")" = healthy
  case $i in
    0) curl -fsS --retry 8 --retry-delay 2 --retry-all-errors "http://$server_binding/api/v1/health" >/dev/null ;;
    1) curl -fsS --retry 8 --retry-delay 2 --retry-all-errors "https://medical-sg.com/zh/referral/" >/dev/null ;;
    2) curl -fsS --retry 8 --retry-delay 2 --retry-all-errors "https://home-sg.com/zh/referral/" >/dev/null ;;
    3) curl -fsS --retry 8 --retry-delay 2 --retry-all-errors "https://life-sg.com/zh/profile/" >/dev/null ;;
  esac
  docker image tag "${images[$i]}:$short" "${images[$i]}:latest"
  echo "${services[$i]} healthy at $sha"
done

docker exec buzud-postgres psql -U buzud -d buzud -tAc \
  "SELECT version FROM flyway_schema_history WHERE version = '28' AND success = true" | grep -qx 28
docker exec buzud-postgres psql -U buzud -d buzud -tAc \
  "SELECT to_regclass('public.referral_order_reward')" | grep -qx referral_order_reward
printf '%s\n' "$sha" > "$release/source-revision"
echo "All four storefront services healthy; Flyway V28 applied."
