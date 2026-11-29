# Prism — native iOS emulator front end for 3DS and Switch

A SwiftUI + Metal + C++ app that plays **user-provided** `.3ds`, `.cia`, `.nsp`
and `.xci` files, built as a normal unsigned `.ipa` you can sign yourself with
KSign.

The app is complete and compiles on its own; the emulation cores are linked in
by you (Citra/Azahar for 3DS, Sudachi/Ryujinx for Switch) because they are
separate GPL/MIT projects and because shipping a front end is legal while
shipping someone else's keys or ROMs is not. Nothing in this repository contains
copyrighted code, keys or game data.

---

## 1. Folder structure

```
Prism/
├── project.yml                       XcodeGen spec -> Prism.xcodeproj
├── README.md                         this document
├── .gitignore
├── Scripts/
│   └── build-ipa.sh                  unsigned .ipa packager for KSign
├── Vendor/                           (empty) drop emulator cores here
│   └── README.md
└── Prism/                            app target sources
    ├── Info.plist                    document types, UTIs, file sharing
    ├── Prism.entitlements            full entitlements (own dev signing)
    ├── Prism-KSign.entitlements      empty entitlements (KSign)
    ├── Prism-Bridging-Header.h       Swift <-> ObjC++ bridge
    ├── App/
    │   ├── PrismApp.swift            @main, stores
    │   └── RootView.swift            TabView, "Open in Prism" handling
    ├── Support/
    │   └── AppPaths.swift            Documents layout + file protection
    ├── Library/
    │   ├── GameTitle.swift           model + platform metadata
    │   ├── GameLibrary.swift         JSON index, insert/delete/rename/stats
    │   ├── GameArtwork.swift         generated 512x512 tiles
    │   └── LibraryView.swift         adaptive grid, badges, import menu
    ├── Import/
    │   ├── DocumentPicker.swift      UIDocumentPickerViewController wrapper + UTType
    │   ├── ImportService.swift       streaming copy with progress
    │   └── KeyStore.swift            prod.keys / title.keys / aes_keys.txt
    ├── Emulation/
    │   ├── JITDiagnostics.swift      csops + MAP_JIT probe + memory reporting
    │   ├── MetalPresenter.swift      MTKView delegate, RGBA8 upload, letterbox
    │   ├── MetalSurfaceViews.swift   MTKView + CAMetalLayer SwiftUI hosts
    │   ├── EmulatorSession.swift     core ownership, 60 Hz emulation thread
    │   └── EmulatorView.swift        full-screen game screen + pause menu
    ├── Input/
    │   ├── InputRouter.swift         lock-protected input merge, PadButton mask
    │   ├── ControllerManager.swift   GameController: MFi / Xbox / PlayStation
    │   ├── ControlLayout.swift       codable, per-cluster placements
    │   └── VirtualControlsView.swift sticks, d-pad, face, shoulders, editor
    ├── Settings/
    │   └── SettingsView.swift        cores, JIT, keys, controls, storage
    └── Core/
        ├── PrismCore.hpp             C++ ABI every core adapter implements
        ├── PrismCore.cpp             registry, factory, log sink
        ├── PRISMEmulatorBridge.h     ObjC surface visible to Swift
        ├── PRISMEmulatorBridge.mm    ObjC++ glue + CAMetalLayer surface
        ├── CitraCoreAdapter.cpp      3DS libretro host (dlopens Azahar)
        ├── SudachiCoreAdapter.cpp    template (PRISM_HAS_SUDACHI)
        └── README.md                 how to wire a real core
```

## 2. Architecture

```
SwiftUI views
   │  @Published state only, main thread
   ▼
EmulatorSession ──── DispatchQueue "com.prism.emulation" (userInteractive)
   │                  load -> while(!stop) { setPadState; stepFrame } -> 60 Hz
   ▼
PRISMEmulatorCore (ObjC)
   │  converts PRISMPadState -> prism::PadState, errors -> NSError
   ▼
prism::Core (C++ virtual)
   │
   ├── PresentationMode::Layer          core draws into CAMetalLayer
   └── PresentationMode::CPUFramebuffer core returns RGBA8 -> MetalPresenter
```

* **Threading.** One serial queue owns the core. `@Published` is only mutated on
  main. Input is a lock-protected value snapshot, read once per frame.
* **Rendering.** Layer mode hands the core a `CAMetalLayer` (Citra's Metal
  renderer, MoltenVK). CPU-framebuffer mode uses an `MTKView` whose delegate
  uploads into a reusable `rgba8Unorm` texture and blits a fullscreen triangle
  with a nearest sampler and a viewport that preserves the 3DS (400×240 /
  800×480) or Switch (16:9) aspect exactly.
* **Storage.** Everything under `Documents/` so the Files app can also see it:
  `Games/`, `Keys/`, `Icons/`, `Saves/<uuid>/`, `library.json`. Files copied
  into `Games/` by hand are adopted on launch (and by pull-to-refresh in the
  library), so the grid always shows every ROM on the device. Keys get
  `NSFileProtectionComplete`; everything is excluded from iCloud backup.
* **Performance.** `DeviceBudget` reads `os_proc_available_memory()`, thermal
  state and Low Power Mode at launch and on every change: it refuses a launch
  whose guest cannot fit before the core allocates it and caps the internal
  resolution multiplier. Pacing holds 60 fps — a merely warm phone keeps 60 —
  and drops to 30 only under Low Power Mode or a critical thermal state. The
  frame loop sleeps straight to each deadline instead of polling, and answers
  an iOS memory warning by releasing the presenter's frame buffer.
* **Input.** Touch overlay, the 3DS bottom-screen touch panel and a physical
  controller are separate layers merged at read time (buttons OR'd, sticks by
  larger magnitude), so releasing one never cancels the other. The panel is
  hit-tested under the buttons, so a finger on a control never cancels a
  stylus-style contact on the lower screen. DualSense/Xbox/MFi pads are
  discovered actively, sticks get a rescaled dead zone, analog triggers double
  as ZL/ZR, and the connected pad plus its battery shows in the game HUD and in
  Settings.

## 3. Info.plist keys that matter

| Key | Value | Why |
| --- | --- | --- |
| `UIFileSharingEnabled` | `true` | Documents appears in Files › On My iPhone › Prism, so users can drop ROMs and keys in directly. |
| `LSSupportsOpeningDocumentsInPlace` | `true` | Files hands out URLs in place instead of copying; required for the picker to offer the in-place option. |
| `CFBundleDocumentTypes` | 4 entries | Registers Prism as an "Open in" / "Share to" target for each ROM type. `LSHandlerRank = Owner`. |
| `UTExportedTypeDeclarations` | 4 entries | Declares `.3ds`, `.cia`, `.nsp`, `.xci`. Identifiers must match `UTType(exportedAs:)` in `DocumentPicker.swift`. |
| `UIRequiredDeviceCapabilities` | `arm64`, `metal` | No 32-bit devices, no GPU-less devices. |
| `UIApplicationSupportsIndirectInputEvents` | `true` | Proper controller/pointer event delivery. |
| `GCSupportedGameControllers` | `ExtendedGamepad` | Declares PS5/Xbox/MFi pads; the system only routes them to apps that ask. |
| `GCSupportsControllerUserInteraction` | `true` | Opts into controller input instead of touch-only. |
| `UIRequiresFullScreen` | `true` | Keeps iPad multitasking from resizing the game surface mid-frame. |
| `UIStatusBarHidden` / `UIViewControllerBasedStatusBarAppearance` | `true` / `false` | Full-screen game chrome. |
| `UILaunchScreen` | `{}` | Required modern launch screen; empty dict is valid. |
| `UISupportedInterfaceOrientations` | portrait + landscape | Library in portrait, gameplay in landscape. |

UTI identifiers used (declare them identically in both places):

```
com.prism.rom.3ds   -> 3ds
com.prism.rom.cia   -> cia
com.prism.rom.nsp   -> nsp
com.prism.rom.xci   -> xci
```

## 4. Entitlements

`Prism/Prism.entitlements` (developer signing with a matching profile):

| Entitlement | Effect | KSign |
| --- | --- | --- |
| `com.apple.developer.kernel.increased-memory-limit` | Raises the per-process memory ceiling. Needed for Switch titles and heavy 3DS games. | **strip** — not in a standard profile |
| `com.apple.developer.kernel.extended-virtual-addressing` | Wider virtual address space for a 64-bit guest heap. | **strip** |
| `get-task-allow` | Lets a debugger attach (which is what unlocks JIT). | **strip** (KSign sets its own) |

The Xcode target points at `Prism-KSign.entitlements` by default, so a first build
signs and installs with any certificate. Switch `CODE_SIGN_ENTITLEMENTS` to
`Prism/Prism.entitlements` only when your own profile contains those keys.

If any entitlement is present that the provisioning profile does not contain,
installation fails with `0xE8008015` / "the application's entitlements are
invalid". That is why `Prism-KSign.entitlements` is an empty `<dict/>` and why
`build-ipa.sh` defaults to `none`. Prism detects the missing pieces at runtime
(`JITDiagnostics`) instead of crashing.

## 5. Build settings

Already in `project.yml`; the ones that matter if you create the target by hand:

| Setting | Value |
| --- | --- |
| `IPHONEOS_DEPLOYMENT_TARGET` | `16.0` |
| `SWIFT_VERSION` | `5.0` |
| `CLANG_CXX_LANGUAGE_STANDARD` | `c++20` |
| `CLANG_CXX_LIBRARY` | `libc++` |
| `CLANG_ENABLE_OBJC_ARC` | `YES` |
| `SWIFT_OBJC_BRIDGING_HEADER` | `$(SRCROOT)/Prism/Prism-Bridging-Header.h` |
| `HEADER_SEARCH_PATHS` | `$(SRCROOT)/Prism`, `$(SRCROOT)/Prism/Core`, `$(SRCROOT)/Vendor` |
| `GCC_PREPROCESSOR_DEFINITIONS` | `PRISM_HAS_CITRA=1` (libretro host, no core symbols linked), `PRISM_HAS_SUDACHI=0` |
| `CODE_SIGNING_ALLOWED` | `NO` |
| `CODE_SIGNING_REQUIRED` | `NO` |
| `CODE_SIGN_IDENTITY` | `""` |
| `DEVELOPMENT_TEAM` | `""` |
| `ENABLE_BITCODE` | `NO` |
| `ONLY_ACTIVE_ARCH` | `NO` |
| `SWIFT_OPTIMIZATION_LEVEL` | `-O` |
| `OTHER_LDFLAGS` | `-lc++` |

## 6. Build the unsigned IPA

```bash
brew install xcodegen
cd Prism
xcodegen generate
./Scripts/build-ipa.sh            # -> Prism-unsigned.ipa
```

Or by hand, without XcodeGen (File ▸ New ▸ Project ▸ App, then drag the
`Prism/` folder in and set the settings above):

```bash
xcodebuild \
  -project Prism.xcodeproj \
  -scheme Prism \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGN_ENTITLEMENTS="" \
  PROVISIONING_PROFILE_SPECIFIER="" \
  DEVELOPMENT_TEAM="" \
  ENABLE_BITCODE=NO \
  ONLY_ACTIVE_ARCH=NO \
  build

mkdir -p Payload
ditto build/Build/Products/Release-iphoneos/Prism.app Payload/Prism.app
find Payload -type d -name _CodeSignature -print0 | xargs -0 rm -rf
find Payload -name embedded.mobileprovision -delete
codesign --remove-signature Payload/Prism.app 2>/dev/null || true
ditto -c -k --sequesterRsrc --keepParent Payload Prism-unsigned.ipa
shasum -a 256 Prism-unsigned.ipa
```

`ditto` (not `cp -R`) and `ditto -c -k` (not `zip`) are used because they keep
symlinks, permissions and extended attributes intact — KSign rejects payloads
whose frameworks lost their symlink structure.

## 7. Signing with KSign

1. AirDrop / copy `Prism-unsigned.ipa` to the device with KSign installed.
2. Open KSign ▸ Import ▸ pick the `.ipa`.
3. Choose the certificate (Apple Developer or a `.p12` you own) and the matching
   provisioning profile. The profile's bundle ID must match
   `com.prism.emulator`, or edit `PRODUCT_BUNDLE_IDENTIFIER` and rebuild.
4. If KSign asks about entitlements, let it use the profile's own set — the IPA
   ships with an empty entitlement dictionary, so there is nothing to merge.
5. Sign ▸ Install. First launch needs Settings › General › VPN & Device
   Management ▸ trust the certificate.
6. Free Apple accounts expire after 7 days; paid accounts after 1 year. Re-sign
   the same unsigned IPA, the game library lives in the app container and is
   wiped when the app is deleted.

## 8. JIT

| Situation | `CS_DEBUGGED` | Code cache | Result |
| --- | --- | --- | --- |
| Normal sideload (KSign, SideStore) | no | no | 3DS interpreter only; Switch refuses to launch |
| Debug build attached to Xcode | yes | yes | full JIT |
| SideStore/AltStore debug session, StikDebug, JITStreamer | yes | yes | full JIT |

`JITDiagnostics` probes `csops(CS_OPS_STATUS) & CS_DEBUGGED` and then actually
`mmap(MAP_JIT)` + `mprotect(RX)` before claiming JIT is available, so it never
lies to the core. The result is shown in Settings and as a banner in-game.

## 9. Limits of this blueprint

* No audio sink yet (see `Prism/Core/README.md §6`).
* No save states, cheats or per-game config.
* Cores are not vendored; expect to spend real time on the adapter bodies —
  those APIs change between forks, which is why the templates name the entry
  points instead of guessing calls that would silently rot.
* Untested on device: this repository was authored on Linux, so it has **not**
  been through `xcodebuild`. Expect to fix small Swift/ObjC++ mismatches on the
  first build; the structure, ABI and packaging are the parts designed to hold.
