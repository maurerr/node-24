#!/usr/bin/env bash
set -euo pipefail

# Cross-build Node.js 24 for 32-bit ARMv7 hard-float with NEON.
# Run from anywhere inside the patched Node.js checkout.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

if ! grep -q -- "'-march=armv8-a+crc'" deps/zlib/zlib.gyp; then
  echo "ERROR: zlib ARMv8 CRC patch is not applied" >&2
  exit 1
fi
if ! grep -q -- '__ template Tuple<Word32, Word32>(result, __ Word32Constant(0));' \
      deps/v8/src/compiler/turboshaft/int64-lowering-reducer.h; then
  echo "ERROR: V8 int64-lowering template patch is not applied" >&2
  exit 1
fi

export CC="${CC:-arm-linux-gnueabihf-gcc}"
export CXX="${CXX:-arm-linux-gnueabihf-g++}"
export AR="${AR:-arm-linux-gnueabihf-ar}"
export CC_host="${CC_host:-gcc-12 -m32}"
export CXX_host="${CXX_host:-g++-12 -m32}"
export LDFLAGS="${LDFLAGS:--latomic}"
# Target-only flags: do NOT add -march=armv7-a here, it would override the
# zlib ARMv8 CRC object's -march=armv8-a+crc and break GCC 12's feature check.
export CFLAGS="${CFLAGS:--mfpu=neon -mfloat-abi=hard}"
export CXXFLAGS="${CXXFLAGS:-$CFLAGS}"

JOBS="${NODE_ARM_JOBS:-$(nproc)}"
TAG="${NODE_ARM_TAG:-$(cat .github/armv7/upstream-tag 2>/dev/null || echo v24.24.0)}"
VERSION="${TAG#v}"
STAGE="$ROOT/out/armv7-stage"
DIST="$ROOT/out/armv7-dist"
TARBALL="node-v${VERSION}-linux-armv7.tar.gz"

echo "Building Node.js $TAG for ARMv7 hard-float/NEON with -j$JOBS"
./configure \
  --cross-compiling \
  --dest-os=linux \
  --dest-cpu=arm \
  --with-arm-float-abi=hard \
  --with-arm-fpu=neon \
  --prefix=/usr/local

make -j"$JOBS"

rm -rf "$STAGE" "$DIST"
mkdir -p "$STAGE" "$DIST"
make -j"$JOBS" install DESTDIR="$STAGE"

arm-linux-gnueabihf-strip "$STAGE/usr/local/bin/node"

file "$STAGE/usr/local/bin/node"

if command -v qemu-arm-static >/dev/null 2>&1 && [ -e /usr/arm-linux-gnueabihf/lib/ld-linux-armhf.so.3 ]; then
  QEMU="qemu-arm-static -L /usr/arm-linux-gnueabihf"
  $QEMU "$STAGE/usr/local/bin/node" --version
  $QEMU "$STAGE/usr/local/bin/node" -p \
    'JSON.stringify({version:process.version,arch:process.arch,arm_fpu:process.config.variables.arm_fpu,arm_float_abi:process.config.variables.arm_float_abi})'
  $QEMU "$STAGE/usr/local/bin/node" -e \
    'const crypto=require("crypto"),zlib=require("zlib"); const s=Buffer.alloc(100000,7); console.log("sha256",crypto.createHash("sha256").update("ok").digest("hex").slice(0,8),"deflate",zlib.deflateSync(s).length,"inflate",zlib.inflateSync(zlib.deflateSync(s)).length)'
fi

tar -C "$STAGE" -czf "$DIST/$TARBALL" .
tar -tzf "$DIST/$TARBALL" >/dev/null
( cd "$DIST" && sha256sum "$TARBALL" > "$TARBALL.sha256" )

echo "Artifacts:"
ls -lh "$DIST/$TARBALL" "$DIST/$TARBALL.sha256"
cat "$DIST/$TARBALL.sha256"
