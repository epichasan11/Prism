//
//  PrismCore.hpp
//  Prism
//
//  The only C++ surface the host app speaks. Adapters for real emulator cores
//  (Citra/Azahar, Sudachi/Ryujinx) implement prism::Core and register
//  themselves from a translation unit that is part of the app target, so no
//  linker flags such as -force_load are needed.
//
//  Rules for adapters:
//    * initialize() must NOT require a render surface; setSurface() may arrive
//      before or after it.
//    * runFrame() is called from a single dedicated emulation thread. The core
//      owns its own worker threads if it needs them.
//    * setPadState() may be called from any thread and must be cheap/lock-free
//      enough not to stall runFrame().
//    * Nothing here throws across the ObjC++ boundary; failures are reported as
//      std::string + false.
//

#pragma once

#include <cstddef>
#include <cstdint>
#include <functional>
#include <memory>
#include <string>

namespace prism {

enum class Platform : int32_t {
    Nintendo3DS = 0,
    NintendoSwitch = 1,
    NintendoDS = 2,
};

/// How the core hands finished frames to the host.
enum class PresentationMode : int32_t {
    /// The core draws straight into the CAMetalLayer it was given (Citra's
    /// Metal renderer, or a Vulkan core through MoltenVK).
    Layer = 0,
    /// The core renders on the CPU and pushes RGBA8 frames to the surface.
    CPUFramebuffer = 1,
};

/// Neutral button mask. Mirrored by PadButton in Swift and by
/// PRISM_BUTTON_* in PRISMEmulatorBridge.h -- keep the three in sync.
enum Button : uint32_t {
    kButtonA        = 1u << 0,
    kButtonB        = 1u << 1,
    kButtonX        = 1u << 2,
    kButtonY        = 1u << 3,
    kButtonUp       = 1u << 4,
    kButtonDown     = 1u << 5,
    kButtonLeft     = 1u << 6,
    kButtonRight    = 1u << 7,
    kButtonL        = 1u << 8,
    kButtonR        = 1u << 9,
    kButtonZL       = 1u << 10,
    kButtonZR       = 1u << 11,
    kButtonStart    = 1u << 12,  // Start (3DS) / Plus (Switch)
    kButtonSelect   = 1u << 13,  // Select (3DS) / Minus (Switch)
    kButtonHome     = 1u << 14,
    kButtonCapture  = 1u << 15,
    kButtonExtra1   = 1u << 16,
    kButtonExtra2   = 1u << 17,
    kButtonExtra3   = 1u << 18,
    kButtonExtra4   = 1u << 19,
};

struct PadState {
    float leftStickX = 0.0f;
    float leftStickY = 0.0f;
    float rightStickX = 0.0f;
    float rightStickY = 0.0f;
    float leftTrigger = 0.0f;   // analog ZL
    float rightTrigger = 0.0f;  // analog ZR
    uint32_t buttons = 0;

    /// Bottom-screen / touch-panel contact, normalised to 0..1 in guest space.
    bool touchActive = false;
    float touchX = 0.0f;
    float touchY = 0.0f;
};

struct CoreConfig {
    std::string romPath;
    std::string userDirectory;   // writable: save data, shader cache, states
    std::string keysDirectory;   // prod.keys / title.keys / aes_keys.txt
    bool jitEnabled = false;
    bool allowInterpreterFallback = true;
    int resolutionScale = 1;     // 1..4, used by cores that support it

    /// Guest RAM the core should reserve up front, in bytes; 0 = the core's own
    /// default. Switch cores carve out their whole guest pool at init, so this
    /// is the only knob that lets a small title boot on a 4 GB phone. Ignored
    /// by cores that do not reserve a fixed pool (3DS).
    uint64_t guestMemoryPoolBytes = 0;
};

class RenderSurface {
public:
    virtual ~RenderSurface() = default;

    /// MTLDevice*, MTLCommandQueue* and CAMetalLayer* bridged as opaque
    /// pointers so this header never has to include Metal.
    virtual void* metalDevice() = 0;
    virtual void* metalCommandQueue() = 0;
    virtual void* metalLayer() = 0;

    /// Drawable size in pixels (already multiplied by contentsScale).
    virtual void setDrawableSize(int width, int height) = 0;

    /// CPUFramebuffer path: tightly packed (or strided) RGBA8, top-left origin.
    virtual void presentRGBA8(const void* rgba, uint32_t width, uint32_t height,
                              size_t bytesPerRow) = 0;

    /// Called by the core when it presented a frame itself (Layer mode).
    virtual void requestRedraw() = 0;
};

class Core {
public:
    virtual ~Core() = default;

    virtual Platform platform() const = 0;
    virtual const char* name() const = 0;
    virtual PresentationMode presentationMode() const = 0;

    /// True when the core cannot run without a writable+executable code cache
    /// (Dynarmic / ARMeilleure). The host uses this to warn before launch and
    /// to decide whether an interpreter fallback is even possible.
    virtual bool requiresJIT() const = 0;

    virtual bool initialize(const CoreConfig& config, std::string& error) = 0;
    virtual void shutdown() = 0;

    virtual void setSurface(RenderSurface* surface) = 0;
    virtual void setPadState(const PadState& state) = 0;

    /// Emulate exactly one frame. Returns false with a message on fatal error.
    virtual bool runFrame(std::string& error) = 0;

    virtual void setPaused(bool paused) = 0;
    virtual void reset() = 0;
};

using CoreFactory = std::unique_ptr<Core> (*)();

void RegisterCore(Platform platform, const char* displayName, CoreFactory factory);
std::unique_ptr<Core> CreateCore(Platform platform);
bool IsCoreAvailable(Platform platform);

/// Human readable name for the *intended* core, available even when it is not
/// linked in ("Citra / Azahar", "Sudachi / Ryujinx").
const char* CoreDisplayName(Platform platform);

/// Diagnostics. The ObjC++ bridge forwards these to the Swift log panel.
void SetLogSink(std::function<void(const std::string&)> sink);
void Log(const std::string& message);

}  // namespace prism
