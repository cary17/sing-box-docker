#!/usr/bin/env bash
set -euo pipefail

CHANNEL="${1:?usage: merge-channel-manifests.sh <channel> <version-tag> <ghcr-image> <dockerhub-image> <aliases> <digest-dir> <source-version>}"
VERSION_TAG="${2:?missing version tag}"
GHCR_IMAGE="${3:?missing GHCR image}"
DOCKERHUB_IMAGE="${4:?missing Docker Hub image}"
ALIASES="${5?missing comma-separated aliases}"
DIGEST_DIR="${6:?missing digest directory}"
SOURCE_VERSION="${7:?missing source version}"
[[ "$CHANNEL" == stable || "$CHANNEL" == testing ]] || { echo "invalid channel: $CHANNEL" >&2; exit 1; }

[[ -n "${GITHUB_OUTPUT:-}" ]] || { echo 'GITHUB_OUTPUT is not set' >&2; exit 1; }
[[ -f "$GITHUB_OUTPUT" && -w "$GITHUB_OUTPUT" ]] || {
  echo "GITHUB_OUTPUT is not a writable regular file: $GITHUB_OUTPUT" >&2
  exit 1
}

SLUGS=(amd64 arm64)

merge_registry() {
  local image="$1"
  local prefix="$2"
  local -a sources=()
  local alias digest manifest actual manifest_digest

  for alias in "${SLUGS[@]}"; do
    [[ -f "$DIGEST_DIR/$prefix-$alias" ]] || { echo "missing digest: $prefix-$alias" >&2; exit 1; }
    digest="$(<"$DIGEST_DIR/$prefix-$alias")"
    [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "invalid digest: $prefix-$alias" >&2; exit 1; }
    sources+=("${image}@${digest}")
  done
  # Push by digest so failed or cancelled releases cannot leave staging tags.
  # Explicit returns also work inside command substitutions, where errexit is cleared.
  manifest="$(docker buildx imagetools create --dry-run "${sources[@]}")" || return 1
  manifest_digest="sha256:$(printf '%s' "$manifest" | sha256sum | cut -d' ' -f1)" || return 1
  docker buildx imagetools create -t "${image}@${manifest_digest}" "${sources[@]}" >&2 || return 1
  manifest="$(docker buildx imagetools inspect "${image}@${manifest_digest}" --format '{{json .Manifest}}')" || return 1
  # BuildKit 的 SBOM/provenance 描述符不是可运行的平台。
  actual="$(jq -c '
    [.manifests[]
     | select(.platform.os != "unknown"
              or .platform.architecture != "unknown"
              or .annotations["vnd.docker.reference.type"] != "attestation-manifest")
     | (.platform.os + "/" + .platform.architecture
        + (if .platform.variant then "/" + .platform.variant else "" end))
     | if . == "linux/arm64/v8" then "linux/arm64" else . end]
    | sort
  ' <<< "$manifest")" || return 1
  [[ "$actual" == '["linux/amd64","linux/arm64"]' ]] || {
    echo "platform list mismatch for $image: expected [linux/amd64, linux/arm64], got $actual" >&2
    return 1
  }
  digest="$(jq -er '.digest' <<< "$manifest")" || return 1
  [[ "$digest" == "$manifest_digest" ]] || { echo "invalid manifest digest: $image" >&2; return 1; }
  printf '%s\n' "$digest"
}

verify_image() {
  local output
  output="$(docker run --rm --platform linux/amd64 "$1@$2" version)" || return 1
  printf '%s\n' "$output"
  grep -Fx "sing-box version $SOURCE_VERSION" <<< "$output" || return 1
}

publish_registry() {
  local image="$1" digest="$2" alias
  local -a tags=(-t "${image}:${VERSION_TAG}") alias_list=()
  IFS=',' read -ra alias_list <<< "$ALIASES"
  for alias in "${alias_list[@]}"; do
    tags+=(-t "${image}:${alias}")
  done
  docker buildx imagetools create "${tags[@]}" "$image@$digest"
}

GHCR_DIGEST="$(merge_registry "$GHCR_IMAGE" ghcr)"
DOCKERHUB_DIGEST="$(merge_registry "$DOCKERHUB_IMAGE" dockerhub)"
verify_image "$GHCR_IMAGE" "$GHCR_DIGEST"
verify_image "$DOCKERHUB_IMAGE" "$DOCKERHUB_DIGEST"
# Both registries must pass validation before any public tag changes.
publish_registry "$GHCR_IMAGE" "$GHCR_DIGEST"
if ! publish_registry "$DOCKERHUB_IMAGE" "$DOCKERHUB_DIGEST"; then
  printf '%s\n' \
    "Docker Hub publish failed; GHCR publish already completed (ghcr_digest=$GHCR_DIGEST)." \
    "Verify current Docker Hub tags of $DOCKERHUB_IMAGE against intended digest $DOCKERHUB_DIGEST." >&2
  exit 1
fi
printf 'ghcr_digest=%s\ndockerhub_digest=%s\n' "$GHCR_DIGEST" "$DOCKERHUB_DIGEST" >> "$GITHUB_OUTPUT"
printf 'GHCR digest: %s\nDocker Hub digest: %s\n' "$GHCR_DIGEST" "$DOCKERHUB_DIGEST"
