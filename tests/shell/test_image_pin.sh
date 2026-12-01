#!/bin/bash
# The image pin: the container runs with KVM, NET_ADMIN and the guest's storage
# mounted, so it must execute exactly the image a maintainer reviewed. A tag is
# a moving name; only `repo:tag@sha256:<64 hex>` is immutable.

set -euo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

TMPDIR=$(mktemp -d)
export HOME="$TMPDIR/home"
mkdir -p "$HOME"
trap 'rm -rf "$TMPDIR"' EXIT

# The engine refuses a non-x86_64 host before defining anything, and sourcing it
# there would end this test with it.
STUB_BIN="$TMPDIR/bin"
mkdir -p "$STUB_BIN"
printf '#!/bin/bash\nexit 0\n' >"$STUB_BIN/omarchy-hw-x86"
chmod +x "$STUB_BIN/omarchy-hw-x86"
PATH="$STUB_BIN:$PATH"

set -- help
source "$ROOT/bin/omarchy-subsystem-for-windows" >/dev/null 2>&1

HEX64=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
TOOL="$ROOT/tools/pin-image-digest.sh"
ENGINE="$ROOT/bin/omarchy-subsystem-for-windows"

# The shipped pin is immutable, names the reviewed upstream repository, and is
# the value the writer accepts. A bare name or a tag here is the finding.
[[ $(sed -n 's/^IMAGE="\(.*\)"$/\1/p' "$ENGINE") == "$IMAGE" ]] || fail "IMAGE is read from the engine's own pin line"
[[ $IMAGE =~ ^dockurr/windows:[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}$ ]] || fail "the shipped pin is an immutable dockurr/windows reference: $IMAGE"
valid_image "$IMAGE" || fail "the writer accepts the shipped pin"
pass "the shipped image reference is an immutable digest pin"

# Everything mutable or malformed is refused, so a later edit that drops the
# digest fails the writer instead of shipping.
for bad in \
  'dockurr/windows' \
  'dockurr/windows:latest' \
  'dockurr/windows:6.06' \
  "dockurr/windows@sha256:${HEX64:0:63}" \
  "dockurr/windows@sha256:${HEX64:0:63}g" \
  "dockurr/windows@sha512:$HEX64" \
  "dockurr/windows@sha256:${HEX64^^}" \
  "dockurr/windows:6.06@sha256:$HEX64 " \
  "dockurr/windows:6.06@sha256:$HEX64;rm -rf /" \
  ""; do
  valid_image "$bad" && fail "mutable or malformed reference accepted: [$bad]"
done
valid_image "dockurr/windows@sha256:$HEX64" || fail "a digest without a tag is a valid immutable reference"
valid_image "registry.example:5000/team/windows:1.0@sha256:$HEX64" || fail "a registry host with a port is a valid immutable reference"
pass "valid_image accepts only digest-pinned references"

# The privileged writer is the only path from the constant to a root-executed
# compose, so it re-proves the pin rather than trusting the constant.
COMPOSE_FILE="$TMPDIR/win/docker-compose.yml"
mkdir -p "$TMPDIR/win"
saved_image=$IMAGE
IMAGE='dockurr/windows'
out=$(printf 'RAM=4G\nCORES=2\nDISK=64G\nUSERNAME=ok\nPASSWORD=p\nTZ=UTC\n' | __priv_write_compose 2>&1) &&
  fail "the writer accepted a mutable image reference"
case $out in *'mutable image reference'*) ;; *) fail "the refusal names the reason" "$out" ;; esac
[[ ! -f $COMPOSE_FILE ]] || fail "a refused image wrote a compose"
IMAGE=$saved_image
pass "the privileged writer refuses to emit a compose for a mutable image"

# --- the update tool ---------------------------------------------------------

bash "$TOOL" --check >/dev/null || fail "--check accepts the shipped pin"

# Offline rewrite: only the IMAGE= line changes, and the file stays executable.
fixture="$TMPDIR/engine"
cp "$ENGINE" "$fixture"
chmod 0750 "$fixture"
bash "$TOOL" --file "$fixture" --tag 9.99 --digest "sha256:$HEX64" >/dev/null || fail "an explicit digest is written"
[[ $(sed -n 's/^IMAGE="\(.*\)"$/\1/p' "$fixture") == "dockurr/windows:9.99@sha256:$HEX64" ]] || fail "the tool rewrote the pin"
diff -q <(grep -v '^IMAGE=' "$ENGINE") <(grep -v '^IMAGE=' "$fixture") >/dev/null || fail "the tool changed more than the IMAGE= line"
[[ $(stat -c '%a' "$fixture") == 750 ]] || fail "the rewritten engine keeps its mode"
pass "the tool rewrites exactly the IMAGE= line"

# A bad digest or a bad tag is refused and the file is left alone. The digest is
# validated before any registry access, so `--digest ""` must not fall through to
# the network: a curl that records its invocation proves the offline path.
marker="$TMPDIR/curl-was-called"
net="$TMPDIR/net"
mkdir -p "$net"
printf '#!/bin/bash\ntouch %q\nexit 22\n' "$marker" >"$net/curl"
chmod +x "$net/curl"
before=$(cat "$fixture")
for bad in "sha256:${HEX64:0:63}" "${HEX64^^}" "sha256:${HEX64^^}" "9.99" ""; do
  PATH="$net:$PATH" bash "$TOOL" --file "$fixture" --tag 9.99 --digest "$bad" >/dev/null 2>&1 &&
    fail "the tool accepted a malformed digest: [$bad]"
done
[[ ! -e $marker ]] || fail "an explicit digest reached the registry instead of being validated"
bash "$TOOL" --file "$fixture" --tag 'bad tag' --digest "sha256:$HEX64" >/dev/null 2>&1 &&
  fail "the tool accepted a tag that cannot form a reference"
bash "$TOOL" --file "$fixture" --tag '9.99@sha256' --digest "sha256:$HEX64" >/dev/null 2>&1 &&
  fail "the tool accepted a tag containing a digest separator"
[[ $(cat "$fixture") == "$before" ]] || fail "a refused digest changed the engine"
pass "the tool refuses a malformed digest or tag and leaves the file untouched"

# The repository is read out of the pin: a digest and a tag are stripped from
# the end, a registry host and port are not. A wrong parse would silently pin a
# different repository.
for pair in \
  'dockurr/windows:6.06@SHA|dockurr/windows' \
  'registry.example:5000/team/windows:1.0@SHA|registry.example:5000/team/windows' \
  'registry.example:5000/team/windows@SHA|registry.example:5000/team/windows' \
  'ghcr.io/a/b/c:2@SHA|ghcr.io/a/b/c'; do
  ref=${pair%%|*}
  want=${pair##*|}
  sed -i "s|^IMAGE=.*\$|IMAGE=\"${ref/@SHA/@sha256:$HEX64}\"|" "$fixture"
  got=$(bash "$TOOL" --file "$fixture" --print --tag 9.99 --digest "sha256:$HEX64")
  [[ $got == "${want}:9.99@sha256:$HEX64" ]] || fail "the repository was parsed wrong for $ref: got $got"
done
# Back to the shipped pin, so the cases below start from a known reference.
cp "$ENGINE" "$fixture"
chmod 0750 "$fixture"
before=$(cat "$fixture")
pass "the tool keeps the registry host and port and strips only the tag"

# --print resolves and writes nothing.
bash "$TOOL" --file "$fixture" --print --tag 9.99 --digest "sha256:$HEX64" >"$TMPDIR/printed" ||
  fail "--print failed with an explicit digest"
[[ $(cat "$TMPDIR/printed") == "dockurr/windows:9.99@sha256:$HEX64" ]] || fail "--print names the reference"
[[ $(cat "$fixture") == "$before" ]] || fail "--print wrote the file"
pass "--print resolves the reference and writes nothing"

# The registry path: the first digest header wins, because a registry can send
# more than one and the manifest's own digest is the one that was asked for.
reg="$TMPDIR/reg"
mkdir -p "$reg"
cat >"$reg/curl" <<'STUB'
#!/bin/bash
url=${!#}
case $url in
*auth.docker.io*) printf '{"token":"stub-token"}\n' ;;
*manifests/*) printf 'HTTP/2 200\r\ndocker-content-digest: sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\r\ndocker-content-digest: sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\r\n\r\n' ;;
*) exit 22 ;;
esac
STUB
chmod +x "$reg/curl"
PATH="$reg:$PATH" bash "$TOOL" --file "$fixture" 9.99 >/dev/null || fail "the registry path failed with a stub"
[[ $(sed -n 's/^IMAGE="\(.*\)"$/\1/p' "$fixture") == "dockurr/windows:9.99@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" ]] ||
  fail "the registry path pinned something other than the manifest digest"
pass "the tool resolves the tag's manifest digest from the registry"

# No digest header, an empty token, and a missing IMAGE= line all fail closed.
for stub in nodigest notoken noimage; do
  case $stub in
  nodigest)
    cat >"$reg/curl" <<'STUB'
#!/bin/bash
url=${!#}
case $url in
*auth.docker.io*) printf '{"token":"stub-token"}\n' ;;
*) printf 'HTTP/2 404\r\n\r\n' ;;
esac
STUB
    ;;
  notoken)
    cat >"$reg/curl" <<'STUB'
#!/bin/bash
url=${!#}
case $url in
*auth.docker.io*) printf '{"token":""}\n' ;;
*) exit 22 ;;
esac
STUB
    ;;
  noimage)
    printf '#!/bin/bash\nprintf "%s\\n" "$@"\n' >"$reg/curl"
    ;;
  esac
  chmod +x "$reg/curl"
  case $stub in
  noimage)
    printf 'no pin here\n' >"$fixture"
    PATH="$reg:$PATH" bash "$TOOL" --file "$fixture" 9.99 >/dev/null 2>&1 && fail "a file without an IMAGE= line was accepted"
    bash "$TOOL" --file "$fixture" --check >/dev/null 2>&1 && fail "--check accepted a file without an IMAGE= line"
    ;;
  *)
    PATH="$reg:$PATH" bash "$TOOL" --file "$fixture" 9.99 >/dev/null 2>&1 && fail "the registry path succeeded without a usable digest ($stub)"
    ;;
  esac
  pass "the tool fails closed on $stub"
done
