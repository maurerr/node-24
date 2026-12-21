# Node.js 24 ARMv7 hard-float/NEON build

This fork tracks stable `v24.x.y` releases from [`nodejs/node`](https://github.com/nodejs/node)
and builds a 32-bit ARMv7 hard-float binary with NEON enabled.

The default branch `v24-armv7` contains the upstream source plus the minimal
build patches. Upstream's GitHub Actions workflows are removed on this branch so
that upstream cron and CI jobs do not run on the fork; only the ARMv7
sync/build workflow is kept.

- `patches/0001-zlib-armv8-crc-flag.patch` — use `-march=armv8-a+crc` instead of
  `-march=armv8-a+aes+crc` for zlib's CRC32 object (GCC 12 rejects `+aes` for
  `armv8-a` on 32-bit ARM).
- `patches/0002-v8-int64-lowering-template-keyword.patch` — add the missing
  `template` keyword to two `__ Tuple<Word32, Word32>(...)` calls in V8's
  32-bit int64 lowering reducer.

The build uses target-only `CFLAGS`/`CXXFLAGS="-mfpu=neon -mfloat-abi=hard"`,
`LDFLAGS=-latomic`, and 32-bit x86 host tools (`gcc-12 -m32` / `g++-12 -m32`)
matching the 32-bit target pointer size.

## Workflow

`.github/workflows/sync-and-build-armv7.yml` runs:

- hourly on `schedule`, to detect new stable upstream `v24.x.y` tags;
- on `workflow_dispatch`, optionally with an explicit `tag` input.

The `sync` job updates `v24-armv7` to the newest upstream tag and applies the
patch files. If the tag changed (or `force_build` is true on manual dispatch),
the `build` job cross-compiles in a Debian 12 (bookworm) container, verifies the
binary under `qemu-arm-static`, and uploads the tarball plus SHA-256 checksum.
The `release` job publishes them as a GitHub Release tagged `<upstream-tag>-armv7`.

> On a new GitHub fork, scheduled workflows may need to be enabled once in the
> repository's Actions tab. The workflow also needs `contents: write` (already
> set in the workflow) to push the synced branch and publish releases.

## Local testing

Fast tests (workflow YAML, shell syntax, and upstream sync/patch/idempotency
against temporary local git repositories):

```bash
bash .github/armv7/test-local.sh
```

Full build in the local checkout (requires the Debian 12 cross packages used by
the workflow):

```bash
NODE_ARM_JOBS=4 bash .github/armv7/build.sh
```

Artifacts are written to `out/armv7-dist/`.
