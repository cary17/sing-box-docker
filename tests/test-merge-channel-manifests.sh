#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/docker" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$MOCK_LOG"
failure=""
if [[ "$*" == *docker.test/* ]]; then failure="${MOCK_FAILURE:-}"; fi
if [[ "$*" == *'imagetools create'* ]]; then
  if [[ "$4" == --dry-run ]]; then
    printf '%s\n' "$MERGED_MANIFEST"
    exit 0
  fi
  echo 'mock create output must not contaminate digest'
  if [[ "$5" == *@sha256:* ]]; then
    [[ "$5" == *@"$MANIFEST_DIGEST" ]] || exit 1
    [[ "$failure" != stage ]]
  else
    [[ "$failure" != publish ]]
  fi
  exit "$?"
fi
if [[ "$1" == run ]]; then
  [[ "$failure" != run ]] || exit 1
  version=1.2.3
  [[ "$failure" != version ]] || version=0.0.0
  printf 'sing-box version %s\nTags: with_quic,with_musl\nCGO: enabled\n' "$version"
  exit 0
fi
if [[ "$*" == *"imagetools inspect"* ]]; then
  [[ "$4" == *@"$MANIFEST_DIGEST" ]] || exit 1
  [[ "$failure" != inspect ]] || exit 1
  jq --arg failure "$failure" --arg digest "$MANIFEST_DIGEST" \
    --arg arm64_variant "${MOCK_ARM64_VARIANT:-}" '
    .digest = $digest
    | if $failure == "platform" then .manifests |= .[:1]
      elif $failure == "duplicate" then .manifests += [.manifests[0]]
      elif $failure == "extra" then .manifests += [{platform: {os: "windows", architecture: "amd64"}}]
      elif $failure == "unknown" then .manifests += [{platform: {os: "unknown", architecture: "unknown"}}]
      elif $failure == "mismatch" then .digest = ("sha256:" + ("0" * 64))
      else . end
    | if $arm64_variant != "" then .manifests |= map(if .platform.architecture == "arm64" then .platform.variant = $arm64_variant else . end) else . end
  ' <<< "$MERGED_MANIFEST"
fi
MOCK
chmod +x "$TMP/docker"

export PATH="$TMP:$PATH"
export MOCK_LOG="$TMP/docker.log"
export GITHUB_OUTPUT="$TMP/output"
: > "$GITHUB_OUTPUT"
export MERGED_MANIFEST='{"manifests":[
{"platform":{"os":"linux","architecture":"amd64"}},
{"platform":{"os":"linux","architecture":"arm64"}},
{"platform":{"os":"unknown","architecture":"unknown"},"annotations":{"vnd.docker.reference.type":"attestation-manifest"}}
]}'
MANIFEST_DIGEST="sha256:$(printf '%s' "$MERGED_MANIFEST" | sha256sum | cut -d' ' -f1)"
export MANIFEST_DIGEST
GHCR_DIGEST='sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
DOCKERHUB_DIGEST='sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
mkdir "$TMP/digests"
for slug in amd64 arm64; do
  printf '%s\n' "$GHCR_DIGEST" > "$TMP/digests/ghcr-$slug"
  printf '%s\n' "$DOCKERHUB_DIGEST" > "$TMP/digests/dockerhub-$slug"
done

# buildx may report arm64 as linux/arm64/v8; validate it on the success path.
export MOCK_ARM64_VARIANT=v8
bash "$ROOT/scripts/merge-channel-manifests.sh" stable v1.2.3 ghcr.test/sing-box docker.test/sing-box latest,stable "$TMP/digests" 1.2.3 >/dev/null
unset MOCK_ARM64_VARIANT

grep -Fq "ghcr.test/sing-box@$GHCR_DIGEST" "$MOCK_LOG"
grep -Fq "docker.test/sing-box@$DOCKERHUB_DIGEST" "$MOCK_LOG"
grep -Fq -- '-t ghcr.test/sing-box:v1.2.3 -t ghcr.test/sing-box:latest -t ghcr.test/sing-box:stable' "$MOCK_LOG"
grep -Fx "ghcr_digest=$MANIFEST_DIGEST" "$GITHUB_OUTPUT"
grep -Fx "dockerhub_digest=$MANIFEST_DIGEST" "$GITHUB_OUTPUT"
# Staging uses only digests; both images must pass before any public tag changes.
awk '
  /:build-/ { exit 1 }
  /^run / { checked++; if ($0 !~ /@sha256:/) exit 1 }
  /imagetools create --dry-run/ { previewed++; next }
  /imagetools create/ {
    if ($5 ~ /@sha256:/) staged++
    else { if (checked != 2) exit 1; published++ }
  }
  END { if (previewed != 2 || staged != 2 || checked != 2 || published != 2) exit 1 }
' "$MOCK_LOG"

# 修订版保留完整标签与 testing 浮动标签，不额外发布去掉修订号的基础标签。
: > "$MOCK_LOG"
bash "$ROOT/scripts/merge-channel-manifests.sh" testing v1.2.3-rc.4-reF1nd.2 ghcr.test/sing-box docker.test/sing-box testing "$TMP/digests" 1.2.3 >/dev/null
grep -Fq -- '-t ghcr.test/sing-box:v1.2.3-rc.4-reF1nd.2 -t ghcr.test/sing-box:testing' "$MOCK_LOG"
if grep -Fq -- '-t ghcr.test/sing-box:v1.2.3-rc.4 ' "$MOCK_LOG"; then
  echo 'testing revision unexpectedly published base prerelease tag' >&2
  exit 1
fi

# Historical-version builds publish only the version tag, without channel aliases.
: > "$MOCK_LOG"
bash "$ROOT/scripts/merge-channel-manifests.sh" stable v1.2.3 ghcr.test/sing-box docker.test/sing-box "" "$TMP/digests" 1.2.3 >/dev/null
grep -Fq -- '-t ghcr.test/sing-box:v1.2.3 ghcr.test/sing-box@' "$MOCK_LOG"
grep -Fq -- '-t docker.test/sing-box:v1.2.3 docker.test/sing-box@' "$MOCK_LOG"
if grep -Eq -- '-t [^ ]+:(latest|stable|testing)( |$)' "$MOCK_LOG"; then
  echo 'historical-version build changed a floating tag' >&2; exit 1
fi

MERGE_STABLE=(bash "$ROOT/scripts/merge-channel-manifests.sh" stable v1.2.3
  ghcr.test/sing-box docker.test/sing-box 'latest,stable' "$TMP/digests" 1.2.3)

# Validation failures must not publish either registry; publication failures must
# still fail the step and leave version-record outputs unwritten.
for failure in stage inspect platform duplicate extra unknown mismatch run version publish; do
  : > "$MOCK_LOG"
  : > "$GITHUB_OUTPUT"
  export MOCK_FAILURE="$failure"
  if "${MERGE_STABLE[@]}" >"$TMP/stdout" 2>"$TMP/stderr"; then
    echo "$failure failure unexpectedly passed" >&2
    exit 1
  fi
  [[ ! -s "$GITHUB_OUTPUT" ]]
  if [[ "$failure" == publish ]]; then
    grep -Fq "GHCR publish already completed (ghcr_digest=$MANIFEST_DIGEST)" "$TMP/stderr"
    grep -Fq "Docker Hub tags of docker.test/sing-box against intended digest $MANIFEST_DIGEST" "$TMP/stderr"
  elif grep 'imagetools create -t' "$MOCK_LOG" | grep -qvE ' -t [^ ]+@sha256:[0-9a-f]+ '; then
    echo "public tag changed before $failure validation" >&2
    exit 1
  fi
done
unset MOCK_FAILURE

: > "$MOCK_LOG"
if env -u GITHUB_OUTPUT "${MERGE_STABLE[@]}" >/dev/null 2>&1 ||
   GITHUB_OUTPUT="$TMP" "${MERGE_STABLE[@]}" >/dev/null 2>&1; then
  echo 'unusable GITHUB_OUTPUT unexpectedly passed' >&2
  exit 1
fi
[[ ! -s "$MOCK_LOG" ]] || { echo 'docker invoked before GITHUB_OUTPUT validation' >&2; exit 1; }

rm "$TMP/digests/ghcr-arm64"
if "${MERGE_STABLE[@]}" >/dev/null 2>&1; then
  echo 'missing digest unexpectedly passed' >&2
  exit 1
fi

echo 'manifest merge checks passed'
