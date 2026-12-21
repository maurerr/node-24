#!/usr/bin/env bash
set -euo pipefail

# Fast local test for the ARMv7 fork workflow:
#  - validates shell syntax and workflow YAML
#  - exercises sync-upstream.sh against temporary fake upstream/fork repos
#    (latest-tag detection, patch application, force-push, idempotency)
# Does not perform a full Node.js rebuild (see README.md for that).

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

echo "== shell syntax =="
bash -n .github/armv7/sync-upstream.sh
bash -n .github/armv7/build.sh
bash -n .github/armv7/test-local.sh

echo "== workflow YAML =="
python3 - <<'PY'
import pathlib, yaml
p = pathlib.Path('.github/workflows/sync-and-build-armv7.yml')
data = yaml.safe_load(p.read_text())
assert isinstance(data, dict), data
# PyYAML 1.1 parses bare 'on' as True.
triggers = data.get('on', data.get(True))
assert 'schedule' in triggers and 'workflow_dispatch' in triggers, triggers
jobs = data['jobs']
assert set(jobs) == {'sync', 'build', 'release'}, jobs.keys()
assert jobs['build']['needs'] == 'sync'
assert jobs['build']['if'] == "needs.sync.outputs.should_build == 'true'"
assert jobs['build']['container']['image'] == 'debian:bookworm'
assert jobs['release']['needs'] == ['sync', 'build']
assert data['permissions']['contents'] == 'write'
print('workflow YAML OK')
PY

echo "== sync/patch/idempotency test =="
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME="Test" GIT_AUTHOR_EMAIL="test@example.com"
export GIT_COMMITTER_NAME="Test" GIT_COMMITTER_EMAIL="test@example.com"

# Fake upstream with two stable tags, starting from unpatched copies of the
# two files touched by the patches.
UPSTREAM="$TMP/upstream"
mkdir -p "$UPSTREAM/deps/zlib" "$UPSTREAM/deps/v8/src/compiler/turboshaft"
cp deps/zlib/zlib.gyp "$UPSTREAM/deps/zlib/zlib.gyp"
cp deps/v8/src/compiler/turboshaft/int64-lowering-reducer.h \
   "$UPSTREAM/deps/v8/src/compiler/turboshaft/int64-lowering-reducer.h"
git -C "$UPSTREAM" init -q -b main
git -C "$UPSTREAM" apply -R "$ROOT/.github/armv7/patches/0001-zlib-armv8-crc-flag.patch"
git -C "$UPSTREAM" apply -R "$ROOT/.github/armv7/patches/0002-v8-int64-lowering-template-keyword.patch"
printf 'fixture\n' > "$UPSTREAM/README.fixture"
git -C "$UPSTREAM" add -A
git -C "$UPSTREAM" commit -q -m "upstream v24.24.0 fixture"
git -C "$UPSTREAM" tag v24.24.0
printf 'next release\n' >> "$UPSTREAM/README.fixture"
git -C "$UPSTREAM" add -A
git -C "$UPSTREAM" commit -q -m "upstream v24.24.1 fixture"
git -C "$UPSTREAM" tag v24.24.1
# Also add an RC tag to verify stable tag filtering.
git -C "$UPSTREAM" tag v24.99.0-rc.1

# Fake fork bare repo with upstream history, plus a working clone initialized
# like the fork branch (upstream v24.24.0 + our patches/workflow files).
FORK_BARE="$TMP/fork.git"
git clone -q --bare "$UPSTREAM" "$FORK_BARE"
FORK="$TMP/fork"
git clone -q "file://$FORK_BARE" "$FORK"
git -C "$FORK" checkout -q -b v24-armv7 v24.24.0
mkdir -p "$FORK/.github/workflows"
cp -a "$ROOT/.github/armv7" "$FORK/.github/armv7"
cp "$ROOT/.github/workflows/sync-and-build-armv7.yml" "$FORK/.github/workflows/"
git -C "$FORK" apply "$FORK/.github/armv7/patches/0001-zlib-armv8-crc-flag.patch"
git -C "$FORK" apply "$FORK/.github/armv7/patches/0002-v8-int64-lowering-template-keyword.patch"
printf 'v24.24.0\n' > "$FORK/.github/armv7/upstream-tag"
git -C "$FORK" add -A
git -C "$FORK" commit -q -m "ARMv7: initial branch"
git -C "$FORK" push -q -u origin v24-armv7

# Re-clone shallow, like actions/checkout with fetch-depth: 1.
rm -rf "$FORK"
git clone -q --depth 1 --branch v24-armv7 "file://$FORK_BARE" "$FORK"

# 1) Auto-detects latest stable tag (v24.24.1, not v24.99.0-rc.1), applies
# patches, commits, and force-pushes to origin.
(
  cd "$FORK"
  UPSTREAM_URL="file://$UPSTREAM" FORK_BRANCH=v24-armv7 PUSH=true \
    bash "$ROOT/.github/armv7/sync-upstream.sh" > "$TMP/sync1.log"
)
cat "$TMP/sync1.log"
grep -q '^tag=v24.24.1$' "$TMP/sync1.log"
grep -q '^changed=true$' "$TMP/sync1.log"
grep -q -- "'-march=armv8-a+crc'" "$FORK/deps/zlib/zlib.gyp"
grep -q -- '__ template Tuple<Word32, Word32>(result, __ Word32Constant(0));' \
  "$FORK/deps/v8/src/compiler/turboshaft/int64-lowering-reducer.h"
[ "$(cat "$FORK/.github/armv7/upstream-tag")" = "v24.24.1" ]
[ "$(git -C "$FORK" rev-parse HEAD)" = "$(git -C "$FORK_BARE" rev-parse refs/heads/v24-armv7)" ]

# 2) Re-running the same tag is a no-op.
(
  cd "$FORK"
  UPSTREAM_URL="file://$UPSTREAM" FORK_BRANCH=v24-armv7 PUSH=true \
    bash "$ROOT/.github/armv7/sync-upstream.sh" > "$TMP/sync2.log"
)
cat "$TMP/sync2.log"
grep -q '^tag=v24.24.1$' "$TMP/sync2.log"
grep -q '^changed=false$' "$TMP/sync2.log"

# 3) Explicit older tag works too (simulates workflow_dispatch tag input).
(
  cd "$FORK"
  UPSTREAM_URL="file://$UPSTREAM" FORK_BRANCH=v24-armv7 PUSH=true \
    bash "$ROOT/.github/armv7/sync-upstream.sh" --tag v24.24.0 > "$TMP/sync3.log"
)
cat "$TMP/sync3.log"
grep -q '^tag=v24.24.0$' "$TMP/sync3.log"
grep -q '^changed=true$' "$TMP/sync3.log"
[ "$(cat "$FORK/.github/armv7/upstream-tag")" = "v24.24.0" ]

echo "== build script packaging test (stubbed configure/make) =="
BS="$TMP/build-sandbox"
STUBBIN="$TMP/stubbin"
mkdir -p "$BS/deps/zlib" "$BS/deps/v8/src/compiler/turboshaft" "$BS/.github/armv7" "$STUBBIN"
cp deps/zlib/zlib.gyp "$BS/deps/zlib/zlib.gyp"
cp deps/v8/src/compiler/turboshaft/int64-lowering-reducer.h \
   "$BS/deps/v8/src/compiler/turboshaft/int64-lowering-reducer.h"
cp .github/armv7/build.sh "$BS/.github/armv7/build.sh"
cp .github/armv7/upstream-tag "$BS/.github/armv7/upstream-tag"

cat > "$BS/configure" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" > configure-args.log
mkdir -p out
printf 'CC.host ?= gcc-12 -m32\nCXX.host ?= g++-12 -m32\nCC.target ?= arm-linux-gnueabihf-gcc\nCXX.target ?= arm-linux-gnueabihf-g++\n' > out/Makefile
EOF
cat > "$STUBBIN/make" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> make-args.log
env | grep -E '^(CC|CXX|AR|CC_host|CXX_host|LDFLAGS|CFLAGS|CXXFLAGS)=' | sort > make-env.log || true
dest=""
for arg in "$@"; do
  case "$arg" in
    DESTDIR=*) dest="${arg#DESTDIR=}" ;;
  esac
done
if [ -n "$dest" ]; then
  mkdir -p "$dest/usr/local/bin"
  printf '#!/bin/sh\necho fake node\n' > "$dest/usr/local/bin/node"
  chmod +x "$dest/usr/local/bin/node"
fi
EOF
cat > "$STUBBIN/arm-linux-gnueabihf-strip" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$STUBBIN/qemu-arm-static" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$BS/configure" "$STUBBIN/make" "$STUBBIN/arm-linux-gnueabihf-strip" "$STUBBIN/qemu-arm-static"

(
  cd "$BS"
  PATH="$STUBBIN:$PATH" NODE_ARM_TAG=v24.24.0 NODE_ARM_JOBS=3 \
    bash .github/armv7/build.sh > "$TMP/build.log"
)
cat "$TMP/build.log"
grep -q -- '--cross-compiling --dest-os=linux --dest-cpu=arm --with-arm-float-abi=hard --with-arm-fpu=neon --prefix=/usr/local' "$BS/configure-args.log"
grep -q -- '^CC=arm-linux-gnueabihf-gcc$' "$BS/make-env.log"
grep -q -- '^CXX=arm-linux-gnueabihf-g++$' "$BS/make-env.log"
grep -q -- 'CC.host=gcc-12 -m32' "$BS/make-args.log"
grep -q -- 'CXX.host=g++-12 -m32' "$BS/make-args.log"
grep -q -- '^CC_host=gcc-12 -m32$' "$BS/make-env.log"
grep -q -- '^CXX_host=g++-12 -m32$' "$BS/make-env.log"
grep -q -- '^LDFLAGS=-latomic$' "$BS/make-env.log"
grep -q -- '^CFLAGS=-mfpu=neon -mfloat-abi=hard$' "$BS/make-env.log"
grep -q -- '^CXXFLAGS=-mfpu=neon -mfloat-abi=hard$' "$BS/make-env.log"
[ -f "$BS/out/armv7-dist/node-v24.24.0-linux-armv7.tar.gz" ]
[ -f "$BS/out/armv7-dist/node-v24.24.0-linux-armv7.tar.gz.sha256" ]
( cd "$BS/out/armv7-dist" && sha256sum -c node-v24.24.0-linux-armv7.tar.gz.sha256 >/dev/null )
tar -tzf "$BS/out/armv7-dist/node-v24.24.0-linux-armv7.tar.gz" | grep -q '^\./usr/local/bin/node$'

echo "local workflow tests passed"
