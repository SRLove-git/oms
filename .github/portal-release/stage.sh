#!/usr/bin/env bash
set -euo pipefail
sha=$1
base=7562fe22d07363a96dc9d8429a811fafc9aa6ffd
test "$(git -C storefront rev-parse HEAD)" = "$sha"
git -C storefront merge-base --is-ancestor "$base" "$sha"
short=${sha:0:7}
host="$DEPLOY_USER@$DEPLOY_HOST"
opts="ssh -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR -o ConnectTimeout=20 -o ServerAliveInterval=20"
ssh=(sshpass -e ssh -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR -o ConnectTimeout=20 -o ServerAliveInterval=20 "$host")
dir="/opt/buzud/releases/storefront-$short-$GITHUB_RUN_ID"
"${ssh[@]}" "bash -s -- '$dir' '$base'" <<'REMOTE'
set -euo pipefail
umask 077
dest=$1
old_image=$(docker inspect -f '{{.Image}}' buzud-frontend-portal)
test "$(docker image inspect -f '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$old_image")" = "$2"
test "$(docker inspect -f '{{.State.Health.Status}}' buzud-frontend-portal)" = healthy
old_files=$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project.config_files"}}' buzud-frontend-portal)
prev=$(dirname "$(dirname "${old_files%%,*}")")
test -d "$prev/frontend"
mkdir "$dest"
shopt -s dotglob nullglob
for path in "$prev"/*; do
  case "${path##*/}" in
    portal-ops|portal-intro-before.json|portal-intro-candidate.json|portal-image.tar) continue ;;
  esac
  cp -a --reflink=auto "$path" "$dest/"
done
mkdir -p "$dest/portal-ops"
REMOTE

# The previous immutable source snapshot supplies unchanged paths. Overlay each
# tracked change and delete only paths removed by this commit in the new snapshot.
mapfile -d '' -t removed < <(git -C storefront diff --no-renames --name-only -z --diff-filter=D "$base" "$sha")
if ((${#removed[@]})); then
    printf '%s\0' "${removed[@]}" | "${ssh[@]}" "cd '$dir' && xargs -0 -r rm -f --"
fi
mapfile -d '' -t changed < <(git -C storefront diff --no-renames --name-only -z --diff-filter=ACMRT "$base" "$sha")
if ((${#changed[@]})); then
    git -C storefront archive --format=tar.gz "$sha" -- "${changed[@]}" | "${ssh[@]}" "tar -xzf - -C '$dir'"
fi
tar -czf - -C ops/.github/portal-release check-account.py | "${ssh[@]}" "tar -xzf - -C '$dir/portal-ops'"

# Preserve the exact runner-built image. When enough disk is available rsync
# reconstructs its archive against the live image, leaving the live container alone.
image="buzud-frontend-portal:$short"
docker save -o "$RUNNER_TEMP/portal-image.tar" "$image"
size=$(stat -c %s "$RUNNER_TEMP/portal-image.tar")
digest=$(sha256sum "$RUNNER_TEMP/portal-image.tar" | cut -d" " -f1)
if "${ssh[@]}" "command -v rsync >/dev/null && [ \$(df --output=avail -B1 '$dir' | tail -1) -gt $((3*size+1073741824)) ]"; then
  if "${ssh[@]}" "docker save -o '$dir/portal-image.tar' \$(docker inspect -f '{{.Image}}' buzud-frontend-portal)" &&
     SSHPASS="$SSHPASS" rsync -tz --compress-level=1 --inplace --no-whole-file --ignore-times --stats -e "sshpass -e $opts" "$RUNNER_TEMP/portal-image.tar" "$host:$dir/portal-image.tar" &&
     "${ssh[@]}" "cd '$dir' && echo '$digest  portal-image.tar' | sha256sum -c - && docker load -i portal-image.tar && rm -f portal-image.tar"; then
    echo "The reconstructed image archive matched SHA-256."
  else
    echo "Falling back to the verified compressed image stream."
    "${ssh[@]}" "rm -f '$dir/portal-image.tar'"
    gzip -1 -c "$RUNNER_TEMP/portal-image.tar" | "${ssh[@]}" 'docker load'
  fi
else
  gzip -1 -c "$RUNNER_TEMP/portal-image.tar" | "${ssh[@]}" 'docker load'
fi
"${ssh[@]}" "bash -s -- '$dir' '$sha'" < ops/.github/portal-release/cutover.sh
