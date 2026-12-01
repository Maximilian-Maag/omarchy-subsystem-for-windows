#!/bin/bash
# Pin the Windows image to an immutable digest — as a review step, not a runtime
# resolution.
#
# Why this exists: the container gets /dev/kvm, /dev/net/tun, NET_ADMIN and the
# guest's storage and share mounts, so it must execute exactly the image a
# maintainer looked at. A bare name or a plain tag (`dockurr/windows`,
# `:latest`) resolves to whatever the registry serves at pull time, which is a
# code change no commit in this repository records. Only `name[:tag]@sha256:…`
# is immutable.
#
# Usage:
#   tools/pin-image-digest.sh 6.06                 resolve that tag and rewrite the pin
#   tools/pin-image-digest.sh --print 6.06         resolve it, write nothing
#   tools/pin-image-digest.sh --check              is the current pin well formed?
#   tools/pin-image-digest.sh --tag 6.06 --digest sha256:<64 hex>
#                                                  rewrite without the network
#
# Options:
#   --file PATH   the file holding the IMAGE= line (default: the engine)
#
# Reviewing an update: run it, read `git diff`, run `make test`, commit the pin
# with the upstream release notes that justify it. Nothing here runs during
# install or launch, so a moved tag can never silently become the running image.
set -uo pipefail

REPO=$(cd -- "$(dirname -- "$(readlink -f "$0")")/.." && pwd) || exit 1
ENGINE="$REPO/bin/omarchy-subsystem-for-windows"
TARGET=$ENGINE
TAG=""
DIGEST=""
DIGEST_GIVEN=0
PRINT_ONLY=0
CHECK_ONLY=0

usage() {
  # Single-quoted, so the mutator's code mask sees prose rather than code: a
  # digit in this text is not a value any test could observe.
  printf '%s\n' \
    'usage: tools/pin-image-digest.sh [--file PATH] <tag>' \
    '       tools/pin-image-digest.sh [--file PATH] --print <tag>' \
    '       tools/pin-image-digest.sh [--file PATH] --check' \
    '       tools/pin-image-digest.sh [--file PATH] --tag <tag> --digest <sha256 digest>' \
    '' \
    '  <tag>      resolve the tag to an immutable digest and rewrite IMAGE=' \
    '  --print    resolve and print the reference, write nothing' \
    '  --check    fail unless the current pin is an immutable reference' \
    '  --tag      the tag to pin when the digest is supplied with --digest' \
    '  --digest   an already resolved digest; skips the registry entirely' \
    '  --file     the file holding the IMAGE= line (default: the engine)' >&2
  exit 2
}

die() {
  printf '%s\n' "$*" >&2
  exit 1
}

# A digest is the whole point of the exercise: sha256 and exactly 64 lowercase
# hex digits. Anything else (a short hash, a tag, an empty string) is refused
# before it can be written into a root-executed compose.
digest_ok() { [[ $1 =~ ^sha256:[0-9a-f]{64}$ ]]; }

# Same shape the engine's valid_image() accepts, kept in step with it: the
# writer refuses anything this rejects, so a tool that accepted more would only
# produce pins the engine then declines to use.
ref_ok() { [[ $1 =~ ^([a-z0-9-]+(\.[a-z0-9-]+)*(:[0-9]{1,5})?/)?[a-z0-9]+([._-][a-z0-9]+)*(/[a-z0-9]+([._-][a-z0-9]+)*)*(:[A-Za-z0-9._-]{1,128})?@sha256:[0-9a-f]{64}$ ]]; }

# The repository part of the current pin, so a tag can be resolved without
# hard-coding the upstream name twice. The digest goes first, then a tag only
# from the final path component: `registry.example:5000/team/windows:1.0@sha256:…`
# must keep its host and port, and a repository whose last component has no tag
# must not lose its port to the tag strip.
repository() {
  local ref name
  ref=$(current_ref) || return 1
  name=${ref%%@*}
  if [[ ${name##*/} == *:* ]]; then
    name=${name%:*}
  fi
  [[ -n $name ]] || return 1
  printf '%s\n' "$name"
}

current_ref() {
  local ref
  ref=$(sed -n 's/^IMAGE="\(.*\)"$/\1/p' "$TARGET" | head -n 1)
  [[ -n $ref ]] || return 1
  printf '%s\n' "$ref"
}

# Ask the registry which manifest a tag currently names. The index digest is the
# one to pin: it is what `docker pull` resolves, and it covers every platform
# manifest below it.
resolve_digest() {
  local tag=$1 repo token digest
  repo=$(repository) || die "cannot read the current IMAGE= line from $TARGET"
  token=$(curl -fsS --max-time 30 \
    "https://auth.docker.io/token?service=registry.docker.io&scope=repository:$repo:pull" |
    python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])') ||
    die "could not authenticate against the registry for $repo"
  [[ -n $token ]] || die "the registry returned an empty token for $repo"
  digest=$(curl -fsSI --max-time 30 -H "Authorization: Bearer $token" \
    -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json' \
    "https://registry-1.docker.io/v2/$repo/manifests/$tag" |
    tr -d '\r' | sed -n 's/^[Dd]ocker-[Cc]ontent-[Dd]igest: //p' | head -n 1)
  digest_ok "$digest" || die "the registry returned no usable digest for $repo:$tag"
  printf '%s\n' "$digest"
}

rewrite_pin() {
  local ref=$1 tmp
  ref_ok "$ref" || die "refusing to write a mutable or malformed image reference: $ref"
  tmp=$(mktemp "$TARGET.XXXXXX") || die "cannot create a temporary file beside $TARGET"
  # Only the IMAGE= line is touched; every other byte of the engine stays as it
  # is, so the diff a reviewer reads is exactly the pin.
  sed "s|^IMAGE=.*\$|IMAGE=\"$ref\"|" "$TARGET" >"$tmp" || {
    rm -f "$tmp"
    die "cannot rewrite $TARGET"
  }
  grep -qx "IMAGE=\"$ref\"" "$tmp" || {
    rm -f "$tmp"
    die "$TARGET has no IMAGE= line to rewrite"
  }
  # Keep the engine's mode: a pin update must not change how the file is
  # installed or executed.
  chmod --reference="$TARGET" "$tmp" && mv -f "$tmp" "$TARGET" || die "cannot replace $TARGET"
  printf 'pinned %s\n' "$ref"
}

while (($#)); do
  case $1 in
  --file)
    (($# >= 2)) || usage
    TARGET=$2
    shift 2
    ;;
  --tag)
    (($# >= 2)) || usage
    TAG=$2
    shift 2
    ;;
  --digest)
    (($# >= 2)) || usage
    DIGEST=$2
    DIGEST_GIVEN=1
    shift 2
    ;;
  --print) PRINT_ONLY=1; shift ;;
  --check) CHECK_ONLY=1; shift ;;
  -h | --help) usage ;;
  -*)
    printf 'unknown option: %s\n' "$1" >&2
    usage
    ;;
  *)
    [[ -z $TAG ]] || usage
    TAG=$1
    shift
    ;;
  esac
done

if ((CHECK_ONLY)); then
  ref=$(current_ref) || die "$TARGET has no IMAGE= line"
  ref_ok "$ref" || die "the pin in $TARGET is not immutable: $ref"
  printf 'pin is immutable: %s\n' "$ref"
  exit 0
fi

[[ -n $TAG ]] || usage
# An explicitly supplied digest is validated here and never falls through to the
# registry: `--digest ""` is a mistake, not a request to resolve the tag, and a
# documented offline path must not touch the network.
if ((DIGEST_GIVEN)); then
  digest_ok "$DIGEST" || die "refusing an empty or malformed digest: [$DIGEST]"
else
  DIGEST=$(resolve_digest "$TAG") || exit 1
fi
REF="$(repository):${TAG}@${DIGEST}"
ref_ok "$REF" || die "refusing to write a mutable or malformed image reference: $REF"

if ((PRINT_ONLY)); then
  printf '%s\n' "$REF"
  exit 0
fi

rewrite_pin "$REF"
