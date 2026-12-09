#!/usr/bin/env bash
# CI job ci-image (.gitlab-ci.yml): make sure the registry has the CI image
# for this nix/ci-image.nix and flake.lock, and hand its name to the test job
# (dotenv CI_IMAGE). Runs in nixos/nix, which has bash, curl and nix.
set -euo pipefail

tag=$(cat flake.lock nix/ci-image.nix | sha256sum | cut -c1-16)
image="$CI_REGISTRY_IMAGE/ci:$tag"
echo "CI_IMAGE=$image" >ci-image.env

# A registry token for this project's ci repository, from the job token.
# The job token goes to curl on stdin, not its command line. nixos/nix has no
# sed: cut the token out of the JSON with bash.
reply=$(printf 'user = "gitlab-ci-token:%s"\n' "$CI_JOB_TOKEN" |
  curl -fsS -K - "$CI_SERVER_URL/jwt/auth?service=container_registry&scope=repository:$CI_PROJECT_PATH/ci:pull,push")
token=${reply#*\"token\":\"}
token=${token%%\"*}
manifests="application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json"
if printf 'header = "Authorization: Bearer %s"\n' "$token" |
  curl -fsS -o /dev/null -K - -H "Accept: $manifests" "https://$CI_REGISTRY/v2/$CI_PROJECT_PATH/ci/manifests/$tag"; then
  echo "$image is in the registry"
  exit 0
fi

echo "building $image"
nix build .#ci-image --out-link ci-image
./ci-image >ci-image.tar
trap 'rm -f auth.json ci-image.tar' EXIT
printf '{"auths":{"%s":{"auth":"%s"}}}\n' "$CI_REGISTRY" \
  "$(printf 'gitlab-ci-token:%s' "$CI_JOB_TOKEN" | base64 -w0)" >auth.json
nix shell --inputs-from . nixpkgs#skopeo -c \
  skopeo copy --insecure-policy --authfile auth.json docker-archive:ci-image.tar "docker://$image"
echo "pushed $image"
