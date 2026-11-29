# Prism/Core — wiring in a real emulation core

Prism builds with **no core linked**. The 3DS core is a prebuilt Azahar libretro
dylib that is fetched into `Vendor/azahar/` and opened at runtime, so the build
never needs Azahar's source tree and a missing dylib only means the app reports
the core as unavailable. Switch still has no adapter: launching one shows the
"core is not linked" card.

```
Swift  ──▸  PRISMEmulatorCore (ObjC, PRISMEmulatorBridge.h)
                 │
                 └──▸  prism::Core (C++, PrismCore.hpp)
                              │
                              ├── CitraCoreAdapter.cpp    (PRISM_HAS_CITRA=1)
                              └── SudachiCoreAdapter.cpp  (PRISM_HAS_SUDACHI=1)
```

## 1. How the 3DS core is wired

Azahar publishes a prebuilt iOS arm64 libretro core, and
`Scripts/fetch-azahar.sh` downloads it into `Vendor/azahar/` (pinned version and
sha256). Nothing links against it:

* `project.yml` runs a post-build script that copies `azahar_libretro.dylib`
  into `Prism.app/Frameworks/` and sets the `@rpath` search path.
* `CitraCoreAdapter.cpp` opens it with `dlopen("@rpath/azahar_libretro.dylib")`
  and resolves every libretro entry point with `dlsym`. No header or static
  library from Azahar is part of the build.
* Frames come back through `RenderSurface::presentRGBA8` (software renderer,
  XRGB8888 converted to RGBA8) and are uploaded by `MetalPresenter`.
* When the dylib is absent the adapter does not register, so Settings shows
  "Missing" and a launch fails with a message instead of a black screen.

`Scripts/build-ipa.sh` ad-hoc signs the embedded dylib, and the CI packaging
step asserts that it really is inside `Payload/Prism.app/Frameworks/`.

A newer Azahar release only needs the version and both hashes bumped in the
fetch script, followed by the adapter smoke test (`retro_api_version`, init,
load, teardown).

## 2. Implement the seven virtuals

`prism::Core` (see `PrismCore.hpp`) is intentionally small:

| Method | What it must do |
| --- | --- |
| `initialize(config, error)` | Read `config.romPath`, load keys from `config.keysDirectory`, boot the guest. Must not require a surface. |
| `setSurface(surface)` | Store it. For Layer mode, build the renderer on `surface->metalLayer()`. For CPUFramebuffer mode, call `surface->presentRGBA8(...)` once per frame. |
| `setPadState(state)` | Translate the neutral mask/sticks into the core's own input struct. Called from the emulation thread every frame. |
| `runFrame(error)` | Exactly one frame of emulation. Blocking is fine — the host paces it at 60 Hz. |
| `setPaused(bool)` | Pause/resume the guest scheduler (not the host thread). |
| `reset()` | Soft reset. |
| `shutdown()` | Tear everything down. **Must be idempotent** — the host calls it on stop and again on dealloc. |

Plus three pure-virtual describers: `platform()`, `name()`,
`presentationMode()`, and `requiresJIT()`.

## 3. Registration

The adapter registers itself from a static initialiser, so no `-force_load` or
`-all_load` flags are needed:

```cpp
struct Registrar {
    Registrar() {
        prism::RegisterCore(prism::Platform::Nintendo3DS, "Citra (Azahar)", [] {
            return std::unique_ptr<prism::Core>(new CitraCore());
        });
    }
};
Registrar g_registrar;
```

## 4. 3DS specifics (Azahar)

* Keys: the core reads `aes_keys.txt`, `prod.keys` and `title.keys` from
  `<save dir>/Azahar/sysdata`. The adapter mirrors whatever Prism imported into
  `Documents/Keys` there, so importing keys in Settings is all a user has to do.
* System files (shared font, region data) belong in the same `sysdata/` folder.
  Titles that need them show missing text or refuse to boot without a dump from
  the user's own console.
* Save data and the emulated NAND land in `Documents/Saves/Azahar/sdmc` and
  `.../nand`.
* Graphics: the iOS dylib only ships the software renderer, so the adapter
  forces `citra_graphics_api = Software` and converts XRGB8888 frames to RGBA8
  for `MetalPresenter`.
* JIT: `RETRO_ENVIRONMENT_GET_JIT_CAPABLE` follows the host's verdict instead of
  being hardwired; the pinned Azahar build exposes no JIT core option at all.
  `JITDiagnostics` only reports JIT when `CS_DEBUGGED` is set (or the process
  really mapped RX memory) *and* an `mmap(MAP_JIT)` + `mprotect(PROT_EXEC)` test
  succeeded; the adapter copies that into the session before `retro_init()`.
  Without it the core stays on its interpreter, so `requiresJIT()` is false and a
  missing JIT is never fatal.
* Interpreter speed: the adapter forces `citra_use_fastinterp = enabled`, which
  makes Azahar use `Core::FastInterp::ARM_FastInterp` instead of the legacy
  interpreter. The core ignores that option while JIT is active. It stays slower
  than Dynarmic, but is noticeably faster than the legacy path: menus and 2D
  titles are usable, heavy 3D titles are not.
* `.cia` is not a mountable image. The core's loader decides whether it can open
  the file; if it cannot, the message the core logged is shown in the game view.
* Touch: the adapter answers `RETRO_DEVICE_POINTER` by projecting the normalised
  bottom-screen contact into Azahar's default 400x480 layout (bottom screen at
  x 40..360, y 240..480).

## 4b. Nintendo DS specifics (melonDS DS)

* Core: prebuilt iOS arm64 `melondsds_libretro.dylib` from the melonDS DS
  releases, pinned in `Scripts/fetch-melonds.sh` (v1.4.0). Nothing is linked;
  the adapter dlopens it, so a build without the dylib still compiles and only
  reports the core as missing at launch.
* Video: melonDS DS prefers OpenGL, but the adapter declines
  `SET_HW_RENDER`. The core then falls back to its software renderer and hands
  XRGB8888 frames to `retro_video_refresh`, which the adapter converts to RGBA8
  for the same CPU framebuffer path the 3DS core uses. Accepting XRGB8888 in
  `SET_PIXEL_FORMAT` is mandatory: the core logs an error and renders nothing
  otherwise.
* Screens: the default layout stacks both 256x192 screens into one 256x384
  frame, which `MetalPresenter` scales like the 3DS frame.
* Touch: `melonds_touch_mode = touch` makes the core read
  `RETRO_DEVICE_POINTER`. The adapter maps the normalised bottom-screen contact
  into libretro's -0x8000...0x7fff pointer space, in the lower half of the
  frame.
* BIOS/firmware: optional. Dumps go to `<save dir>/system` (melonDS also reads
  a `melonDS DS` subdirectory there); without them the built-in replacement
  boots retail DS games.
* Saves: `<save dir>/save`.
* JIT: `GET_JIT_CAPABLE` follows the same host verdict as the 3DS core, so the
  melonDS dynarec is only claimed when executable memory really exists. Without
  it the core uses its interpreter, which is slower but not fatal.

## 5. Switch specifics (Sudachi / Ryujinx)

* `prod.keys` is mandatory; nothing boots without it.
* The graphic backend is Vulkan-first. Bring MoltenVK into `Vendor/` and present
  through the `CAMetalLayer`, or use a fork with a Metal GAL.
* Guest RAM: 4 GB minimum for most titles. `os_proc_available_memory()` reports
  what the process may still allocate; the host surfaces it in Settings and the
  JIT/memory banner. Without `com.apple.developer.kernel.increased-memory-limit`
  you will be jetsam-killed long before that, which is why that entitlement is
  listed in `Prism.entitlements` and stripped for KSign builds.
* ARMeilleure needs executable guest code. There is no useful interpreter
  fallback: refuse to launch when `JITDiagnostics` reports no code cache.

## 6. What is intentionally not here

* Audio output. Add an `AudioSink` next to `RenderSurface` and feed CoreAudio
  (`AVAudioEngine` + `AVAudioSourceNode`); the frame pacing already exists.
* Save states, cheats, texture packs, per-game config. All belong in
  `CoreConfig`/`Core` and in the Settings screen.
* Box art extraction. `GameArtwork` generates monograms; once an adapter can read
  SMDH (`icon`, 48×48 tiled RGBA8) or `control.nacp` + `icon_NN.jpg`, write the
  PNG to `Documents/Icons/<game-uuid>.png` and the grid picks it up unchanged.
* Touch HID translation. The host side is done: `Prism/Input/ThreeDSTouchPanel.swift`
  overlays the bottom screen, hit-tests under the on-screen buttons and
  normalises contacts into `PadState::touchActive`/`touchX`/`touchY` (0...1,
  top-left origin). Each adapter still has to forward those three fields to its
  core's own HID touch entry for the revision it vendored.
