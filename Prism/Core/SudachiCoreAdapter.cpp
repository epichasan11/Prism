//
//  SudachiCoreAdapter.cpp
//  Prism
//
//  Adapter skeleton for Sudachi / Ryujinx (Nintendo Switch).
//
//  HOW TO FILL THIS IN
//  -------------------
//  1. Vendor the core into Vendor/ and link it. Switch cores are large:
//     expect ARM64 only, several hundred MB of shader cache on disk.
//  2. Flip PRISM_HAS_SUDACHI to 1 in project.yml.
//  3. Replace the TODOs with the calls of the revision you vendored:
//        Ryujinx.HLE.Horizon / Switch device creation
//        IRenderer + IWindow (a Metal-backed window, or MoltenVK for Vulkan)
//        Horizon.Run()  -> single frame step
//        Horizon.Device.System.Hid for input
//        LibHac keys loading from config.keysDirectory (prod.keys, title.keys)
//  4. Sudachi/Ryujinx are Vulkan-first. On iOS you either
//        (a) bring MoltenVK (build it into Vendor/, ~2 MB) and present through
//            the CAMetalLayer from RenderSurface::metalLayer(), or
//        (b) target the Metal GAL backend if your fork has one.
//     Either way the presentation mode stays PresentationMode::Layer.
//  5. Memory: Switch titles expect a 4 GB+ guest heap. Without
//     com.apple.developer.kernel.increased-memory-limit the process is killed
//     by jetsam, so the host checks os_proc_available_memory() before launch and
//     will refuse titles whose configured RAM size does not fit.
//
//  JIT: ARMeilleure requires executable guest code. There is no interpreter
//  fallback worth shipping, so requiresJIT() is true and the host blocks launch
//  when no debugger-attached code cache is available.
//

#include "PrismCore.hpp"

#if PRISM_HAS_SUDACHI

namespace {

class SudachiCore final : public prism::Core {
public:
    prism::Platform platform() const override { return prism::Platform::NintendoSwitch; }
    const char* name() const override { return "Sudachi (Ryujinx)"; }
    prism::PresentationMode presentationMode() const override { return prism::PresentationMode::Layer; }
    bool requiresJIT() const override { return true; }

    bool initialize(const prism::CoreConfig& config, std::string& error) override {
        // TODO: load prod.keys/title.keys from config.keysDirectory, build the
        // Horizon system, create the Metal/MoltenVK window on
        // surface_->metalLayer(), mount the NSP/XCI.
        error = "Sudachi adapter is a template: wire initialization to your vendored core.";
        return false;
    }

    void shutdown() override {
        // TODO: dispose the Horizon system and release the window.
    }

    void setSurface(prism::RenderSurface* surface) override { surface_ = surface; }

    void setPadState(const prism::PadState& state) override { pad_ = state; }

    bool runFrame(std::string& error) override {
        // TODO: push pad_ into the HID device, then Horizon.Run() one frame.
        error = "Sudachi adapter has no frame loop yet.";
        return false;
    }

    void setPaused(bool paused) override {
        // TODO: pause the Horizon scheduler.
        (void)paused;
    }

    void reset() override {
        // TODO: reboot the guest.
    }

private:
    prism::RenderSurface* surface_ = nullptr;
    prism::PadState pad_{};
};

struct SudachiRegistrar {
    SudachiRegistrar() {
        prism::RegisterCore(prism::Platform::NintendoSwitch, "Sudachi (Ryujinx)", [] {
            return std::unique_ptr<prism::Core>(new SudachiCore());
        });
    }
};

SudachiRegistrar g_sudachi_registrar;

}  // namespace

#endif  // PRISM_HAS_SUDACHI
