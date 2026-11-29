//
//  MelonDSCoreAdapter.cpp
//  Prism
//
//  Nintendo DS core, built on the prebuilt melonDS DS libretro dylib.
//
//  -----
//  Why a dylib and not linked code
//  -----
//  melonDS DS publishes an iOS arm64 libretro core (`melondsds_libretro.dylib`)
//  from its own release page. Prism dlopens it exactly like the Azahar core, so
//  no melonDS source is vendored and the app keeps building when the core is
//  missing (it then reports "not linked" instead of failing to launch).
//
//  Video
//  -----
//  Prism has no OpenGL context, so the adapter declines
//  RETRO_ENVIRONMENT_SET_HW_RENDER. melonDS DS answers that by falling back to
//  its software renderer, which hands finished XRGB8888 frames to
//  retro_video_refresh(). They are converted to RGBA8 and pushed through the
//  same CPUFramebuffer path the 3DS core uses.
//
//  Audio
//  -----
//  Prism has no audio sink yet (see Prism/Core/README.md), so the sample
//  callbacks are accepted and dropped.
//
//  Saves and firmware
//  ------------------
//  Saves go to `<user>/save`, BIOS/firmware dumps are looked up in
//  `<user>/system` (melonDS also reads a "melonDS DS" subdirectory there).
//  Both are created on first load. Without dumps melonDS uses its built-in
//  BIOS/firmware, which is enough to boot retail DS games.
//

#include "PrismCore.hpp"

#if PRISM_HAS_MELONDS

#include <atomic>
#include <cstdarg>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <dlfcn.h>
#include <map>
#include <string>
#include <sys/stat.h>
#include <vector>

#include <libretro/libretro.h>

namespace {

// ---------------------------------------------------------------------------
// Core options this adapter forces
// ---------------------------------------------------------------------------

struct OptionOverride {
    const char* key;
    const char* value;
};

constexpr OptionOverride kOptionOverrides[] = {
    // Prism feeds touches through RETRO_DEVICE_POINTER; "touch" makes the core
    // use the pointer instead of its joystick cursor.
    {"melonds_touch_mode", "touch"},
    // Pin the stacked layout: the pointer maths below assumes the touch panel is
    // the lower half of the frame.
    {"melonds_screen_layout1", "top-bottom"},
};

const char* OptionValue(const char* key) {
    for (const auto& option : kOptionOverrides) {
        if (std::strcmp(option.key, key) == 0) {
            return option.value;
        }
    }
    return nullptr;
}

/// Defaults the core declares through RETRO_ENVIRONMENT_SET_VARIABLES. Keeping
/// them lets GET_VARIABLE answer every option instead of rejecting most of them.
std::map<std::string, std::string>& CoreDefaults() {
    static std::map<std::string, std::string> defaults;
    return defaults;
}

void CaptureCoreDefaults(const retro_variable* variables) {
    auto& defaults = CoreDefaults();
    for (; variables != nullptr && variables->key != nullptr; ++variables) {
        if (variables->value == nullptr) continue;
        const std::string text = variables->value;
        const size_t labelEnd = text.find("; ");
        std::string options = labelEnd == std::string::npos ? text : text.substr(labelEnd + 2);
        const size_t bar = options.find('|');
        if (bar != std::string::npos) options.resize(bar);
        while (!options.empty() && (options.back() == ' ' || options.back() == '\n')) {
            options.pop_back();
        }
        defaults[variables->key] = options;
    }
}

const char* CoreDefaultValue(const char* key) {
    const auto& defaults = CoreDefaults();
    const auto it = defaults.find(key);
    return it == defaults.end() ? nullptr : it->second.c_str();
}

// ---------------------------------------------------------------------------
// dlopen'd libretro entry points
// ---------------------------------------------------------------------------

struct LibretroApi {
    void (*init)() = nullptr;
    void (*deinit)() = nullptr;
    unsigned (*api_version)() = nullptr;
    void (*get_system_info)(retro_system_info*) = nullptr;
    void (*get_system_av_info)(retro_system_av_info*) = nullptr;
    void (*set_environment)(retro_environment_t) = nullptr;
    void (*set_video_refresh)(retro_video_refresh_t) = nullptr;
    void (*set_audio_sample)(retro_audio_sample_t) = nullptr;
    void (*set_audio_sample_batch)(retro_audio_sample_batch_t) = nullptr;
    void (*set_input_poll)(retro_input_poll_t) = nullptr;
    void (*set_input_state)(retro_input_state_t) = nullptr;
    void (*set_controller_port_device)(unsigned, unsigned) = nullptr;
    bool (*load_game)(const retro_game_info*) = nullptr;
    void (*unload_game)() = nullptr;
    void (*run)() = nullptr;
    void (*reset)() = nullptr;

};

class MelonDSLibrary {
public:
    static MelonDSLibrary& Instance() {
        static MelonDSLibrary library;
        return library;
    }

    bool ready() const { return ready_; }
    const LibretroApi& api() const { return api_; }
    const std::string& diagnostic() const { return diagnostic_; }

private:
    MelonDSLibrary() { Load(); }

    template <typename T>
    bool Resolve(void* handle, const char* name, T& out, std::string& missing) {
        out = reinterpret_cast<T>(dlsym(handle, name));
        if (out == nullptr) {
            if (!missing.empty()) missing += ", ";
            missing += name;
            return false;
        }
        return true;
    }

    void Load() {
        const char* paths[] = {
            "@rpath/melondsds_libretro.dylib",
            "@executable_path/Frameworks/melondsds_libretro.dylib",
            "melondsds_libretro.dylib",
            "libmelondsds_libretro.so",
        };

        std::string lastError;
        for (const char* path : paths) {
            void* handle = dlopen(path, RTLD_LAZY | RTLD_LOCAL);
            if (handle == nullptr) {
                const char* reason = dlerror();
                if (reason != nullptr) lastError = reason;
                continue;
            }

            std::string missing;
            LibretroApi api;
            bool ok = true;
            ok &= Resolve(handle, "retro_init", api.init, missing);
            ok &= Resolve(handle, "retro_deinit", api.deinit, missing);
            ok &= Resolve(handle, "retro_api_version", api.api_version, missing);
            ok &= Resolve(handle, "retro_get_system_info", api.get_system_info, missing);
            ok &= Resolve(handle, "retro_get_system_av_info", api.get_system_av_info, missing);
            ok &= Resolve(handle, "retro_set_environment", api.set_environment, missing);
            ok &= Resolve(handle, "retro_set_video_refresh", api.set_video_refresh, missing);
            ok &= Resolve(handle, "retro_set_audio_sample", api.set_audio_sample, missing);
            ok &= Resolve(handle, "retro_set_audio_sample_batch", api.set_audio_sample_batch, missing);
            ok &= Resolve(handle, "retro_set_input_poll", api.set_input_poll, missing);
            ok &= Resolve(handle, "retro_set_input_state", api.set_input_state, missing);
            ok &= Resolve(handle, "retro_load_game", api.load_game, missing);
            ok &= Resolve(handle, "retro_unload_game", api.unload_game, missing);
            ok &= Resolve(handle, "retro_run", api.run, missing);
            ok &= Resolve(handle, "retro_reset", api.reset, missing);

            // Optional: only newer cores export it, and it is not required.
            api.set_controller_port_device = reinterpret_cast<decltype(api.set_controller_port_device)>(
                dlsym(handle, "retro_set_controller_port_device"));

            if (!ok) {
                diagnostic_ = "melonDS is missing: " + missing;
                dlclose(handle);
                continue;
            }

            handle_ = handle;
            api_ = api;
            ready_ = true;
            diagnostic_.clear();
            return;
        }

        ready_ = false;
        diagnostic_ = lastError.empty() ? "melonDS is not available" : lastError;
    }

    void* handle_ = nullptr;
    LibretroApi api_{};
    bool ready_ = false;
    std::string diagnostic_;
};

// ---------------------------------------------------------------------------
// Adapter
// ---------------------------------------------------------------------------

class MelonDSCore;

/// The core calls back into these while it runs; they forward to the single
/// live instance (the bridge enforces one core at a time).
MelonDSCore* g_active = nullptr;

/// Set in initialize() from the host's JIT probe, read by the core through
/// RETRO_ENVIRONMENT_GET_JIT_CAPABLE while it boots.
std::atomic<bool> g_jitEnabled{false};

void EnsureDirectory(const std::string& path) {
    if (path.empty()) return;
    std::string current;
    for (size_t i = 0; i < path.size(); ++i) {
        current.push_back(path[i]);
        if (path[i] == '/' || i + 1 == path.size()) {
            if (current == "/") continue;
            mkdir(current.c_str(), 0755);
        }
    }
}

class MelonDSCore final : public prism::Core {
public:
    MelonDSCore() = default;
    ~MelonDSCore() override { shutdownInternal(); }

    prism::Platform platform() const override { return prism::Platform::NintendoDS; }
    const char* name() const override { return "melonDS DS"; }

    /// The software renderer hands finished frames to the CPU path.
    prism::PresentationMode presentationMode() const override {
        return prism::PresentationMode::CPUFramebuffer;
    }

    /// melonDS' dynarec is optional; the interpreter boots every title.
    bool requiresJIT() const override { return false; }

    bool initialize(const prism::CoreConfig& config, std::string& error) override {
        if (!MelonDSLibrary::Instance().ready()) {
            error = "melonDS is not available: " + MelonDSLibrary::Instance().diagnostic() +
                    ". Put melondsds_libretro.dylib into the app's Frameworks folder.";
            return false;
        }
        if (inited_) {
            shutdownInternal();
        }
        lastMessage_.clear();

        baseDirectory_ = config.userDirectory;
        systemDirectory_ = baseDirectory_ + "/system";
        saveDirectory_ = baseDirectory_ + "/save";
        if (baseDirectory_.empty()) {
            error = "The DS core needs a writable user directory.";
            return false;
        }
        EnsureDirectory(systemDirectory_);
        EnsureDirectory(saveDirectory_);

        g_jitEnabled.store(config.jitEnabled);
        prism::Log(std::string("melonDS CPU core: ") +
                   (config.jitEnabled ? "dynarec (JIT)" : "interpreter (no JIT)"));

        g_active = this;
        pixelFormat_ = RETRO_PIXEL_FORMAT_XRGB8888;

        const LibretroApi& api = MelonDSLibrary::Instance().api();
        api.set_environment(&MelonDSCore::EnvironmentCallback);
        api.set_video_refresh(&MelonDSCore::VideoCallback);
        api.set_audio_sample(&MelonDSCore::AudioSampleCallback);
        api.set_audio_sample_batch(&MelonDSCore::AudioBatchCallback);
        api.set_input_poll(&MelonDSCore::InputPollCallback);
        api.set_input_state(&MelonDSCore::InputStateCallback);

        api.init();
        inited_ = true;

        retro_system_info systemInfo{};
        api.get_system_info(&systemInfo);
        prism::Log(std::string("melonDS core: ") +
                   (systemInfo.library_name != nullptr ? systemInfo.library_name : "unknown") +
                   " " +
                   (systemInfo.library_version != nullptr ? systemInfo.library_version : ""));

        if (api.set_controller_port_device != nullptr) {
            api.set_controller_port_device(0, RETRO_DEVICE_JOYPAD);
        }

        retro_game_info game{};
        game.path = config.romPath.c_str();
        game.data = nullptr;
        game.size = 0;
        game.meta = nullptr;

        if (!api.load_game(&game)) {
            error = lastMessage_.empty()
                        ? "melonDS refused this file. It must be a .nds image."
                        : lastMessage_;
            Teardown();
            return false;
        }

        loaded_ = true;
        running_ = true;

        retro_system_av_info avInfo{};
        api.get_system_av_info(&avInfo);
        prism::Log("melonDS running at " + std::to_string(avInfo.timing.fps) + " fps, " +
                   std::to_string(avInfo.timing.sample_rate) + " Hz audio");
        return true;
    }

    void shutdown() override { shutdownInternal(); }

    void setSurface(prism::RenderSurface* surface) override { surface_ = surface; }

    void setPadState(const prism::PadState& state) override {
        padButtons_.store(state.buttons);
        padTouchActive_.store(state.touchActive);
        padTouchX_.store(state.touchX);
        padTouchY_.store(state.touchY);
    }

    bool runFrame(std::string& error) override {
        if (!running_ || !inited_) {
            error = "The melonDS core is not running.";
            return false;
        }
        if (paused_.load()) {
            return true;
        }
        MelonDSLibrary::Instance().api().run();
        return true;
    }

    void setPaused(bool paused) override { paused_.store(paused); }

    void reset() override {
        if (running_ && inited_) {
            MelonDSLibrary::Instance().api().reset();
        }
    }

private:
    void shutdownInternal() {
        if (g_active == this) {
            g_active = nullptr;
        }
        Teardown();
    }

    void Teardown() {
        running_ = false;
        if (!inited_) return;
        const LibretroApi& api = MelonDSLibrary::Instance().api();
        if (loaded_) {
            api.unload_game();
            loaded_ = false;
        }
        api.deinit();
        inited_ = false;
        surface_ = nullptr;
    }

    // MARK: - libretro callbacks

    static bool EnvironmentCallback(unsigned cmd, void* data) {
        switch (cmd & 0xFFFFu) {
            case RETRO_ENVIRONMENT_SET_PIXEL_FORMAT: {
                if (data == nullptr) return false;
                const auto format = *static_cast<const retro_pixel_format*>(data);
                if (format != RETRO_PIXEL_FORMAT_XRGB8888 &&
                    format != RETRO_PIXEL_FORMAT_RGB565 &&
                    format != RETRO_PIXEL_FORMAT_0RGB1555) {
                    return false;
                }
                if (g_active != nullptr) g_active->pixelFormat_ = format;
                return true;
            }
            case RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY: {
                if (data == nullptr || g_active == nullptr) return false;
                *static_cast<const char**>(data) = g_active->systemDirectory_.c_str();
                return true;
            }
            case RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY: {
                if (data == nullptr || g_active == nullptr) return false;
                *static_cast<const char**>(data) = g_active->saveDirectory_.c_str();
                return true;
            }
            case RETRO_ENVIRONMENT_GET_LOG_INTERFACE: {
                if (data == nullptr) return false;
                static retro_log_callback callback = {&MelonDSCore::LogCallback};
                *static_cast<retro_log_callback*>(data) = callback;
                return true;
            }
            case RETRO_ENVIRONMENT_GET_VARIABLE: {
                if (data == nullptr) return false;
                auto* variable = static_cast<retro_variable*>(data);
                if (variable->key == nullptr) return false;
                const char* value = OptionValue(variable->key);
                if (value == nullptr) value = CoreDefaultValue(variable->key);
                if (value == nullptr) return false;
                variable->value = value;
                return true;
            }
            case RETRO_ENVIRONMENT_SET_VARIABLES: {
                if (data != nullptr) {
                    CaptureCoreDefaults(static_cast<const retro_variable*>(data));
                }
                return true;
            }
            case RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE: {
                if (data == nullptr) return false;
                *static_cast<bool*>(data) = false;
                return true;
            }
            case RETRO_ENVIRONMENT_GET_JIT_CAPABLE: {
                if (data == nullptr) return false;
                // Only claimed when the host proved executable memory exists.
                *static_cast<bool*>(data) = g_jitEnabled.load();
                return true;
            }
            case RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION: {
                if (data == nullptr) return false;
                // 0 = legacy SET_VARIABLES; the overrides above are all this
                // adapter needs and it keeps every core path simple.
                *static_cast<unsigned*>(data) = 0;
                return true;
            }
            case RETRO_ENVIRONMENT_GET_LANGUAGE: {
                if (data == nullptr) return false;
                *static_cast<unsigned*>(data) = RETRO_LANGUAGE_ENGLISH;
                return true;
            }
            case RETRO_ENVIRONMENT_GET_CAN_DUPE: {
                if (data == nullptr) return false;
                *static_cast<bool*>(data) = true;
                return true;
            }
            case RETRO_ENVIRONMENT_SET_HW_RENDER:
                // No OpenGL context: melonDS falls back to its software renderer.
                return false;
            default:
                // Everything else (geometry, descriptors, VFS, achievements…) is
                // optional: declining lets the core keep its own defaults.
                return false;
        }
    }

    static void LogCallback(enum retro_log_level level, const char* fmt, ...) {
        if (fmt == nullptr) return;
        char buffer[1024];
        va_list args;
        va_start(args, fmt);
        vsnprintf(buffer, sizeof(buffer), fmt, args);
        va_end(args);

        std::string message(buffer);
        while (!message.empty() && (message.back() == '\n' || message.back() == '\r')) {
            message.pop_back();
        }
        if (message.empty()) return;

        if (g_active != nullptr) {
            g_active->lastMessage_ = message;
        }
        const char* prefix = level == RETRO_LOG_ERROR ? "melonDS error: " : "melonDS: ";
        prism::Log(prefix + message);
    }

    static void AudioSampleCallback(int16_t, int16_t) {}
    static size_t AudioBatchCallback(const int16_t*, size_t frames) { return frames; }
    static void InputPollCallback() {}

    static int16_t InputStateCallback(unsigned port, unsigned device, unsigned, unsigned id) {
        if (port != 0 || g_active == nullptr) return 0;
        const uint32_t buttons = g_active->padButtons_.load();

        if (device == RETRO_DEVICE_JOYPAD) {
            bool pressed = false;
            switch (id) {
                case RETRO_DEVICE_ID_JOYPAD_A: pressed = (buttons & prism::kButtonA) != 0; break;
                case RETRO_DEVICE_ID_JOYPAD_B: pressed = (buttons & prism::kButtonB) != 0; break;
                case RETRO_DEVICE_ID_JOYPAD_X: pressed = (buttons & prism::kButtonX) != 0; break;
                case RETRO_DEVICE_ID_JOYPAD_Y: pressed = (buttons & prism::kButtonY) != 0; break;
                case RETRO_DEVICE_ID_JOYPAD_UP: pressed = (buttons & prism::kButtonUp) != 0; break;
                case RETRO_DEVICE_ID_JOYPAD_DOWN: pressed = (buttons & prism::kButtonDown) != 0; break;
                case RETRO_DEVICE_ID_JOYPAD_LEFT: pressed = (buttons & prism::kButtonLeft) != 0; break;
                case RETRO_DEVICE_ID_JOYPAD_RIGHT: pressed = (buttons & prism::kButtonRight) != 0; break;
                case RETRO_DEVICE_ID_JOYPAD_L: pressed = (buttons & prism::kButtonL) != 0; break;
                case RETRO_DEVICE_ID_JOYPAD_R: pressed = (buttons & prism::kButtonR) != 0; break;
                case RETRO_DEVICE_ID_JOYPAD_START: pressed = (buttons & prism::kButtonStart) != 0; break;
                case RETRO_DEVICE_ID_JOYPAD_SELECT: pressed = (buttons & prism::kButtonSelect) != 0; break;
                default: break;
            }
            return pressed ? 1 : 0;
        }

        if (device == RETRO_DEVICE_POINTER) {
            // Libretro pointer space is -0x8000...0x7fff over the whole frame.
            // The default melonDS layout stacks the screens, so the touch panel
            // is the lower half.
            const bool active = g_active->padTouchActive_.load();
            const float x = g_active->padTouchX_.load();
            const float y = g_active->padTouchY_.load();
            switch (id) {
                case RETRO_DEVICE_ID_POINTER_X:
                    return (int16_t)((x * 2.0f - 1.0f) * 0x7fff);
                case RETRO_DEVICE_ID_POINTER_Y: {
                    const float frameY = 0.5f + y * 0.5f;
                    return (int16_t)((frameY * 2.0f - 1.0f) * 0x7fff);
                }
                case RETRO_DEVICE_ID_POINTER_PRESSED:
                    return active ? 1 : 0;
                default:
                    return 0;
            }
        }

        return 0;
    }

    static void VideoCallback(const void* data, unsigned width, unsigned height, size_t pitch) {
        if (g_active == nullptr || data == nullptr || width == 0 || height == 0) {
            return;
        }
        g_active->PresentFrame(data, width, height, pitch);
    }

    void PresentFrame(const void* data, unsigned width, unsigned height, size_t pitch) {
        if (surface_ == nullptr) return;

        const size_t pixels = static_cast<size_t>(width) * height;
        rgba_.resize(pixels * 4);

        const uint8_t* src = static_cast<const uint8_t*>(data);
        uint8_t* dst = rgba_.data();

        if (pixelFormat_ == RETRO_PIXEL_FORMAT_XRGB8888) {
            for (unsigned y = 0; y < height; ++y) {
                const uint32_t* row = reinterpret_cast<const uint32_t*>(src + y * pitch);
                for (unsigned x = 0; x < width; ++x) {
                    const uint32_t pixel = row[x];
                    *dst++ = static_cast<uint8_t>((pixel >> 16) & 0xFF);
                    *dst++ = static_cast<uint8_t>((pixel >> 8) & 0xFF);
                    *dst++ = static_cast<uint8_t>(pixel & 0xFF);
                    *dst++ = 0xFF;
                }
            }
        } else if (pixelFormat_ == RETRO_PIXEL_FORMAT_RGB565) {
            for (unsigned y = 0; y < height; ++y) {
                const uint16_t* row = reinterpret_cast<const uint16_t*>(src + y * pitch);
                for (unsigned x = 0; x < width; ++x) {
                    const uint16_t pixel = row[x];
                    const uint8_t r = static_cast<uint8_t>(((pixel >> 11) & 0x1F) * 255 / 31);
                    const uint8_t g = static_cast<uint8_t>(((pixel >> 5) & 0x3F) * 255 / 63);
                    const uint8_t b = static_cast<uint8_t>((pixel & 0x1F) * 255 / 31);
                    *dst++ = r;
                    *dst++ = g;
                    *dst++ = b;
                    *dst++ = 0xFF;
                }
            }
        } else {
            // RETRO_PIXEL_FORMAT_0RGB1555
            for (unsigned y = 0; y < height; ++y) {
                const uint16_t* row = reinterpret_cast<const uint16_t*>(src + y * pitch);
                for (unsigned x = 0; x < width; ++x) {
                    const uint16_t pixel = row[x];
                    const uint8_t r = static_cast<uint8_t>(((pixel >> 10) & 0x1F) * 255 / 31);
                    const uint8_t g = static_cast<uint8_t>(((pixel >> 5) & 0x1F) * 255 / 31);
                    const uint8_t b = static_cast<uint8_t>((pixel & 0x1F) * 255 / 31);
                    *dst++ = r;
                    *dst++ = g;
                    *dst++ = b;
                    *dst++ = 0xFF;
                }
            }
        }

        surface_->presentRGBA8(rgba_.data(), width, height, static_cast<size_t>(width) * 4);
    }

    std::string baseDirectory_;
    std::string systemDirectory_;
    std::string saveDirectory_;
    std::string lastMessage_;
    prism::RenderSurface* surface_ = nullptr;
    retro_pixel_format pixelFormat_ = RETRO_PIXEL_FORMAT_XRGB8888;
    bool inited_ = false;
    bool loaded_ = false;
    bool running_ = false;
    std::vector<uint8_t> rgba_;

    std::atomic<uint32_t> padButtons_{0};
    std::atomic<bool> padTouchActive_{false};
    std::atomic<float> padTouchX_{0.0f};
    std::atomic<float> padTouchY_{0.0f};
    std::atomic<bool> paused_{false};
};

struct MelonDSRegistrar {
    MelonDSRegistrar() {
        prism::RegisterCore(prism::Platform::NintendoDS, "melonDS DS", [] {
            return std::unique_ptr<prism::Core>(new MelonDSCore());
        });
    }
};

MelonDSRegistrar g_melonDSRegistrar;

}  // namespace

#endif  // PRISM_HAS_MELONDS
