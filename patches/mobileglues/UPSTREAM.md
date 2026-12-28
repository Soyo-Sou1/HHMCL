# MobileGlues upstream and HHMCL patch

This directory pins the MobileGlues source used by HHMCL 1.0.0 and carries the
small HHMCL-specific change set separately from the fetched upstream tree.

## Upstream

- Repository: <https://github.com/LZZLHY/MobileGlues.git>
- Locked commit: `7cf33a1` (`7cf33a1d57c529ecfc9fd298c754ff2870b76a7a`)
- Upstream tag at the locked commit: `amcl/mobileglues-2.0.1-ohos-r2`
- Recursive submodules: `glslang`, `SPIRV-Cross`, `xxhash`, `perfetto`, `ska` (run `git submodule update --init --recursive`; the sync script does this automatically).
- Build checkout location: `native_runtime/src/main/cpp/third_party/MobileGlues` (ignored by Git; fetched by the sync script).

The upstream source is intentionally not vendored in Git. To populate or
restore the checkout, run from the repository root:

```powershell
node tools/sync_mobileglues.mjs
```

The sync is idempotent: it clones when absent, checks out the locked commit,
initializes recursive submodules, copies `patches/mobileglues/files/` into the
checkout, and applies the patch below. Already-applied patches are skipped.
Use the read-only verification mode to check an existing checkout:

```powershell
node tools/sync_mobileglues.mjs --check
```

## Files in this directory

- `hhmcl_ohos_framegen_and_egl.patch` — unified diff against upstream `7cf33a1`
  for `MobileGlues-cpp/CMakeLists.txt` and `MobileGlues-cpp/egl/egl.cpp`
  (12,262 bytes, UTF-8, LF; SHA-256 `7F091CAF7246FE6F3A7E1AD784D8EEBBA4D78AE224E987C768E5AD081EBE40A5`).
- `files/MobileGlues-cpp/gl/ohos_framegen.h` — new header (1,396 bytes;
  SHA-256 `96EA396336A54AA65D7BEEE07C8B8C6ABE57AD64E48B06CAC9B9362E1CA85581`).
- `files/MobileGlues-cpp/gl/ohos_framegen.cpp` — new implementation (33,890
  bytes; SHA-256 `9DAD67EDF888CAB5D716DF05106E4FF8C1EEACA4CE3128C85AAEDC22DA149ED3`).

The two new files are copied into the checkout by the sync script before the
patch is applied. The patch itself only touches the two existing upstream files.

## What the HHMCL patch changes

1. **Huawei hardware frame generation (`libframegeneration.so`, GLES engine)**
   - `gl/ohos_framegen.h` / `gl/ohos_framegen.cpp` implement lazy `dlopen` /
     `dlsym` loading of Huawei `HMS_FG_*_GLES` symbols, FG context creation,
     500 ms FPS accounting, interpolation/extrapolation present paths,
     `Bridge` control-block integration, safe fallback and repeated-failure
     auto-disable.
   - `egl/egl.cpp` routes present calls through the frame-generation module when
     enabled, including damage-swap fallback and ordinary real-frame FPS
     accounting.
   - `CMakeLists.txt` adds `gl/ohos_framegen.cpp` to `MOBILEGLUES_CORE_SOURCES`.
2. **Maleoon 910 double-gamma washout fix**
   - The EGL present path explicitly requests and fixes the native window
     `EGL_GL_COLORSPACE_LINEAR` colorspace handling so Maleoon 910 does not
     apply gamma twice and wash out the rendered image.
3. **Opaque alpha fix for XComponent RGBA8888**
   - `ensureOpaquePresentAlpha()` clears the alpha channel of the presented
     frame before the window surface is swapped, preventing transparent /
     diluted-looking output on XComponent RGBA8888 surfaces.

Keep this patch set as the source of truth for the HHMCL modifications. Do not
edit the fetched `third_party/MobileGlues` checkout as the only copy of a change:
update the files under `patches/mobileglues/` (and the patch) instead so it can
be reproduced on a clean `7cf33a1` checkout.
