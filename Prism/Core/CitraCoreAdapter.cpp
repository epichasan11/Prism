//
//  CitraCoreAdapter.cpp
//  Prism
//
//  Nintendo 3DS core, built on Azahar's libretro core.
//
//  Why libretro instead of the native Citra API
//  -------------------------------------------
//  Azahar publishes a prebuilt iOS arm64 core (`azahar_libretro.dylib`) with the
//  stable libretro ABI. That means Prism can support 3DS without building a
//  single line of Azahar itself: the dylib is copied into Prism.app/Frameworks
//  and opened with dlopen at startup. Nothing here links against the core, so a
//  build without the dylib still compiles and simply reports "not linked".
//
//  Rendering
//  ---------
//  The iOS build of the core only ships the software renderer (no Metal, no
//  OpenGL, no Vulkan), which is exactly the CPUFramebuffer path the host
//  already has: the core hands us XRGB8888 frames, we convert them to RGBA8 and
//  push them through RenderSurface::presentRGBA8 into MetalPresenter.
//
//  JIT
//  ---
//  iOS forbids writable+executable guest memory in sideloaded apps, so the core
//  is told (via RETRO_ENVIRONMENT_GET_JIT_CAPABLE) that no JIT exists. Dynarmic
//  falls back to its interpreter: menus and 2D titles are usable, heavy 3D
//  titles are not. requiresJIT() stays false for that reason.
//
//  Touch
//  -----
//  Azahar's libretro window reads RETRO_DEVICE_POINTER and maps it onto the
//  bottom screen of the default top/bottom layout (400x480: bottom screen at
//  x 40..360, y 240..480). PadState carries the contact normalised to the
//  bottom screen, so it is converted into that layout before being reported.
//
//  Keys and save data
//  ------------------
//  The core treats the save directory as its user directory and appends
//  "Azahar/", then reads `sysdata/` (keys + system files) and writes `sdmc/`
//  (save data / NAND) below it. Prism points the save directory at the parent
//  of the per-game folder, so every title shares one `Saves/Azahar` directory,
//  and copies whatever key files the user imported into `sysdata/`.
//

#include "PrismCore.hpp"

#if PRISM_HAS_CITRA

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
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
    // No Metal/GL/Vulkan on iOS: the software renderer is the only backend the
    // dylib ships and the only one that feeds our CPUFramebuffer path.
    {"citra_graphics_api", "Software"},
    // Azahar's replacement for the legacy interpreter. The core only consults it
    // when the CPU JIT is disabled or unavailable, so enabling it cannot change
    // a JIT session; it is what makes the no-JIT fallback usable.
    {"citra_use_fastinterp", "enabled"},
    // Keep the screens stacked so the pointer maths below stays valid.
    {"citra_layout_option", "default"},
    {"citra_render_3d", "off"},
    {"citra_use_hw_shader", "Disabled"},
    // Touch comes from the host overlay through RETRO_DEVICE_POINTER; the
    // mouse emulation would fight it for the same pointer.
    {"citra_enable_touch_touchscreen", "Enabled"},
    {"citra_enable_mouse_touchscreen", "Disabled"},
    // Save data belongs in the host-provided directory, not next to the dylib.
    {"citra_use_virtual_sd", "Enabled"},
    {"citra_use_libretro_save_path", "LibRetro Default"},
};

/// True only for the current session and only when the host proved that
/// mmap(MAP_JIT) + mprotect(RX) work (JITDiagnostics.swift). It is read while
/// the core boots, so it must be set before retro_init().
std::atomic<bool> g_jitEnabled{false};

const char* OptionValue(const char* key) {
    for (const auto& option : kOptionOverrides) {
        if (std::strcmp(option.key, key) == 0) {
            return option.value;
        }
    }
    return nullptr;
}

/// Defaults the core declares through RETRO_ENVIRONMENT_SET_VARIABLES. Keeping
/// them lets GET_VARIABLE answer every option instead of rejecting most of them
/// (which the core logs as errors and then replaces with built-in defaults).
std::map<std::string, std::string>& CoreDefaults() {
    static std::map<std::string, std::string> defaults;
    return defaults;
}

/// SET_VARIABLES entries look like "Label; first|second|third"; the first entry
/// is the default the core would pick on its own.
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

    bool complete() const {
        return init != nullptr && deinit != nullptr && api_version != nullptr &&
               set_environment != nullptr && set_video_refresh != nullptr &&
               set_input_state != nullptr && set_input_poll != nullptr &&
               load_game != nullptr && unload_game != nullptr && run != nullptr;
    }
};

/// Process-wide handle for the dylib. Loading happens once, from the static
/// registrar below, so the UI can tell "core linked" from "core missing" before
/// a game is opened.
class AzaharLibrary {
public:
    static AzaharLibrary& Instance() {
        static AzaharLibrary library;
        return library;
    }

    const LibretroApi& api() const { return api_; }
    bool ready() const { return ready_; }
    const std::string& diagnostic() const { return diagnostic_; }

private:
    AzaharLibrary() { Load(); }

    static const char* const* CandidatePaths(size_t& count) {
        // PRISM_AZAHAR_CORE exists for the Linux smoke test and for a debug
        // build that loads a core from somewhere else; it is never set in the
        // shipping app.
        static const char* paths[] = {
            nullptr,  // filled with the environment value below
            "@rpath/azahar_libretro.dylib",
            "@executable_path/Frameworks/azahar_libretro.dylib",
            "azahar_libretro.dylib",
            "libazahar_libretro.so",
        };
        static std::string overridePath;
        if (const char* fromEnv = std::getenv("PRISM_AZAHAR_CORE")) {
            overridePath = fromEnv;
            paths[0] = overridePath.c_str();
        } else {
            paths[0] = "@rpath/azahar_libretro.dylib";
        }
        count = sizeof(paths) / sizeof(paths[0]);
        return paths;
    }

    template <typename T>
    static bool Resolve(void* handle, const char* name, T& target, std::string& missing) {
        void* symbol = dlsym(handle, name);
        if (symbol == nullptr) {
            if (!missing.empty()) missing += ", ";
            missing += name;
            return false;
        }
        target = reinterpret_cast<T>(symbol);
        return true;
    }

    void Load() {
        size_t count = 0;
        const char* const* paths = CandidatePaths(count);
        std::string lastError;

        for (size_t i = 0; i < count; ++i) {
            const char* path = paths[i];
            if (path == nullptr || path[0] == '\0') continue;
            // RTLD_NOW: a partially resolved core would crash on first use.
            void* handle = dlopen(path, RTLD_NOW | RTLD_LOCAL);
            if (handle == nullptr) {
                const char* error = dlerror();
                lastError = std::string(path) + ": " + (error != nullptr ? error : "unknown dlopen error");
                continue;
            }

            std::string missing;
            bool ok = true;
            ok &= Resolve(handle, "retro_init", api_.init, missing);
            ok &= Resolve(handle, "retro_deinit", api_.deinit, missing);
            ok &= Resolve(handle, "retro_api_version", api_.api_version, missing);
            ok &= Resolve(handle, "retro_get_system_info", api_.get_system_info, missing);
            ok &= Resolve(handle, "retro_get_system_av_info", api_.get_system_av_info, missing);
            ok &= Resolve(handle, "retro_set_environment", api_.set_environment, missing);
            ok &= Resolve(handle, "retro_set_video_refresh", api_.set_video_refresh, missing);
            ok &= Resolve(handle, "retro_set_audio_sample", api_.set_audio_sample, missing);
            ok &= Resolve(handle, "retro_set_audio_sample_batch", api_.set_audio_sample_batch, missing);
            ok &= Resolve(handle, "retro_set_input_poll", api_.set_input_poll, missing);
            ok &= Resolve(handle, "retro_set_input_state", api_.set_input_state, missing);
            ok &= Resolve(handle, "retro_set_controller_port_device",
                          api_.set_controller_port_device, missing);
            ok &= Resolve(handle, "retro_load_game", api_.load_game, missing);
            ok &= Resolve(handle, "retro_unload_game", api_.unload_game, missing);
            ok &= Resolve(handle, "retro_run", api_.run, missing);
            ok &= Resolve(handle, "retro_reset", api_.reset, missing);

            if (!ok || !api_.complete()) {
                lastError = std::string(path) + ": missing symbols " + missing;
                dlclose(handle);
                api_ = LibretroApi{};
                continue;
            }
            if (api_.api_version() != RETRO_API_VERSION) {
                lastError = std::string(path) + ": libretro API " +
                            std::to_string(api_.api_version()) + " is not " +
                            std::to_string(RETRO_API_VERSION);
                dlclose(handle);
                api_ = LibretroApi{};
                continue;
            }

            // Intentionally kept open for the process lifetime: the core is
            // needed again for the next game and dlopen would return the same
            // handle anyway.
            handle_ = handle;
            ready_ = true;
            diagnostic_ = std::string("loaded ") + path;
            return;
        }

        diagnostic_ = lastError.empty() ? "azahar_libretro.dylib was not found" : lastError;
    }

    LibretroApi api_{};
    void* handle_ = nullptr;
    bool ready_ = false;
    std::string diagnostic_;
};

// ---------------------------------------------------------------------------
// Adapter
// ---------------------------------------------------------------------------

class AzaharCore;

/// The core calls back into these while it runs; they forward to the single
/// live instance. Prism runs exactly one core at a time (the bridge enforces
/// that), so a process-wide pointer is enough and keeps the callbacks free of
/// user data, which the libretro ABI does not provide.
AzaharCore* g_active = nullptr;

class AzaharCore final : public prism::Core {
public:
    AzaharCore() = default;

    ~AzaharCore() override { shutdownInternal(); }

    // MARK: - prism::Core

    prism::Platform platform() const override { return prism::Platform::Nintendo3DS; }
    const char* name() const override { return "Azahar"; }

    /// The iOS dylib has no Metal/GL/Vulkan backend, so frames arrive on the CPU.
    prism::PresentationMode presentationMode() const override {
        return prism::PresentationMode::CPUFramebuffer;
    }

    /// Interpreter fallback exists (Dynarmic), so a missing JIT is not fatal.
    bool requiresJIT() const override { return false; }

    bool initialize(const prism::CoreConfig& config, std::string& error) override {
        if (!AzaharLibrary::Instance().ready()) {
            error = "Azahar is not available: " + AzaharLibrary::Instance().diagnostic() +
                    ". Put azahar_libretro.dylib into the app's Frameworks folder.";
            return false;
        }
        if (running_) {
            shutdownInternal();
        }
        // A previous failed load must not leak its message into this attempt.
        lastMessage_.clear();

        const LibretroApi& api = AzaharLibrary::Instance().api();

        if (!PrepareDirectories(config, error)) {
            return false;
        }

        // Only trust what the host actually measured. config.jitEnabled is set
        // from JITDiagnostics, which requires CS_DEBUGGED (or a successful RX
        // mapping) *and* a real mmap(MAP_JIT) test before returning true.
        g_jitEnabled.store(config.jitEnabled);
        prism::Log(std::string("Azahar CPU core: ") +
                   (config.jitEnabled ? "Dynarmic (JIT)" : "interpreter (no JIT)"));

        g_active = this;
        pixelFormat_ = RETRO_PIXEL_FORMAT_XRGB8888;

        api.set_environment(&AzaharCore::EnvironmentCallback);
        api.set_video_refresh(&AzaharCore::VideoCallback);
        api.set_audio_sample(&AzaharCore::AudioSampleCallback);
        api.set_audio_sample_batch(&AzaharCore::AudioBatchCallback);
        api.set_input_poll(&AzaharCore::InputPollCallback);
        api.set_input_state(&AzaharCore::InputStateCallback);

        api.init();
        inited_ = true;

        retro_system_info systemInfo{};
        api.get_system_info(&systemInfo);
        prism::Log(std::string("Azahar core: ") +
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
            // The core logged the reason (bad format, encrypted ROM, missing
            // keys). Give the user the actionable half of it.
            std::string reason = lastMessage_;
            if (reason.empty()) {
                reason = "Azahar refused this file. It must be a decrypted .3ds/.cci/.cxi image"
                         " with matching keys in Documents/Keys.";
            }
            error = reason;
            Teardown();
            return false;
        }

        loaded_ = true;
        running_ = true;

        retro_system_av_info avInfo{};
        api.get_system_av_info(&avInfo);
        prism::Log("Azahar running at " + std::to_string(avInfo.timing.fps) + " fps, " +
                   std::to_string(avInfo.timing.sample_rate) + " Hz audio");
        return true;
    }

    void shutdown() override { shutdownInternal(); }

    void setSurface(prism::RenderSurface* surface) override { surface_ = surface; }

    void setPadState(const prism::PadState& state) override {
        padButtons_.store(state.buttons);
        padLeftX_.store(state.leftStickX);
        padLeftY_.store(state.leftStickY);
        padRightX_.store(state.rightStickX);
        padRightY_.store(state.rightStickY);
        padTouchActive_.store(state.touchActive);
        padTouchX_.store(state.touchX);
        padTouchY_.store(state.touchY);
    }

    bool runFrame(std::string& error) override {
        if (!running_ || !inited_) {
            error = "The Azahar core is not running.";
            return false;
        }
        AzaharLibrary::Instance().api().run();
        return true;
    }

    /// The host owns the pause: it simply stops calling runFrame(). libretro has
    /// no pause entry point, and the guest thread is inside retro_run().
    void setPaused(bool paused) override { (void)paused; }

    void reset() override {
        if (running_ && AzaharLibrary::Instance().api().reset != nullptr) {
            AzaharLibrary::Instance().api().reset();
        }
    }

private:
    // MARK: - Directory layout

    bool PrepareDirectories(const prism::CoreConfig& config, std::string& error) {
        // The core appends "Azahar/" to the save directory and uses that as its
        // user directory, so a shared parent keeps one sysdata/sdmc for every
        // title. config.userDirectory is Documents/Saves/<uuid>.
        std::string base = config.userDirectory;
        if (!base.empty() && base.back() == '/') {
            base.pop_back();
        }
        const size_t slash = base.find_last_of('/');
        if (slash == std::string::npos) {
            error = "The save directory is not usable.";
            return false;
        }
        const std::string savesRoot = base.substr(0, slash);
        // The core appends "Azahar/" to whatever save directory it is given, so
        // the save directory has to be the parent, not the final folder.
        saveDirectory_ = savesRoot;
        dataDirectory_ = savesRoot + "/Azahar";
        systemDirectory_ = dataDirectory_ + "/sysdata";

        if (!MakeDirectories(dataDirectory_) || !MakeDirectories(systemDirectory_)) {
            error = "Prism could not create " + dataDirectory_ + ".";
            return false;
        }

        MirrorKeys(config.keysDirectory);
        return true;
    }

    static bool MakeDirectories(const std::string& path) {
        std::string current;
        current.reserve(path.size());
        for (size_t i = 0; i < path.size(); ++i) {
            current.push_back(path[i]);
            if (path[i] == '/' && current.size() > 1) {
                ::mkdir(current.c_str(), 0755);
            }
        }
        ::mkdir(current.c_str(), 0755);
        struct stat info {};
        return ::stat(path.c_str(), &info) == 0 && S_ISDIR(info.st_mode);
    }

    /// Azahar reads aes_keys.txt / title.keys / prod.keys from `<user>/sysdata`.
    /// Prism's KeyStore keeps them flat in Documents/Keys, so they are copied
    /// once into the directory the core actually looks at.
    void MirrorKeys(const std::string& keysDirectory) {
        if (keysDirectory.empty()) return;
        const char* names[] = {"aes_keys.txt", "prod.keys", "title.keys"};
        for (const char* name : names) {
            const std::string source = keysDirectory + "/" + name;
            if (!FileExists(source)) continue;
            const std::string destination = systemDirectory_ + "/" + name;
            // Always overwrite: Documents/Keys is what the user imports and
            // updates in Settings, so a stale copy must never win.
            CopyFile(source, destination);
        }
    }

    static bool FileExists(const std::string& path) {
        struct stat info {};
        return ::stat(path.c_str(), &info) == 0 && S_ISREG(info.st_mode);
    }

    static void CopyFile(const std::string& from, const std::string& to) {
        FILE* input = std::fopen(from.c_str(), "rb");
        if (input == nullptr) return;
        FILE* output = std::fopen(to.c_str(), "wb");
        if (output == nullptr) {
            std::fclose(input);
            return;
        }
        char buffer[16 * 1024];
        size_t read = 0;
        while ((read = std::fread(buffer, 1, sizeof(buffer), input)) > 0) {
            std::fwrite(buffer, 1, read, output);
        }
        std::fclose(output);
        std::fclose(input);
    }

    // MARK: - Teardown

    void shutdownInternal() {
        if (g_active == this) {
            g_active = nullptr;
        }
        Teardown();
    }

    void Teardown() {
        running_ = false;
        if (!inited_) return;
        const LibretroApi& api = AzaharLibrary::Instance().api();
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
        // Experimental commands carry RETRO_ENVIRONMENT_EXPERIMENTAL in the high
        // bits; the command itself is the low half.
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
                // The core appends "Azahar/" itself; the adapter owns the final
                // path and mirrors keys into it.
                *static_cast<const char**>(data) = g_active->saveDirectory_.c_str();
                return true;
            }
            case RETRO_ENVIRONMENT_GET_LOG_INTERFACE: {
                if (data == nullptr) return false;
                static retro_log_callback callback = {&AzaharCore::LogCallback};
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
            case RETRO_ENVIRONMENT_SET_MESSAGE: {
                if (data == nullptr) return false;
                const auto* message = static_cast<const retro_message*>(data);
                if (message->msg != nullptr) {
                    if (g_active != nullptr) g_active->lastMessage_ = message->msg;
                    prism::Log(std::string("[azahar] ") + message->msg);
                }
                return true;
            }
            case RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS:
            case RETRO_ENVIRONMENT_SET_PERFORMANCE_LEVEL:
            case RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME:
            case RETRO_ENVIRONMENT_SET_CONTROLLER_INFO:
            case RETRO_ENVIRONMENT_SET_GEOMETRY:
            case RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO:
            case RETRO_ENVIRONMENT_SET_MEMORY_MAPS:
            case RETRO_ENVIRONMENT_SET_SUBSYSTEM_INFO:
            case RETRO_ENVIRONMENT_SET_SERIALIZATION_QUIRKS:
                return true;
            case RETRO_ENVIRONMENT_GET_CAN_DUPE: {
                if (data == nullptr) return false;
                *static_cast<bool*>(data) = true;
                return true;
            }
            case RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE: {
                if (data == nullptr) return false;
                *static_cast<bool*>(data) = false;
                return true;
            }
            case RETRO_ENVIRONMENT_GET_JIT_CAPABLE: {
                if (data == nullptr) return false;
                // Claimed only when the host proved executable memory is
                // available for this process (debugger attached / JIT-enabled
                // install). Otherwise the core stays on its interpreter, which
                // is slow but can never fault.
                *static_cast<bool*>(data) = g_jitEnabled.load();
                return true;
            }
            case RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION: {
                if (data == nullptr) return false;
                // 0 = legacy SET_VARIABLES; the overrides above are all this
                // adapter needs, and returning 0 keeps every core path simple.
                *static_cast<unsigned*>(data) = 0;
                return true;
            }
            case RETRO_ENVIRONMENT_GET_LANGUAGE: {
                if (data == nullptr) return false;
                *static_cast<unsigned*>(data) = RETRO_LANGUAGE_ENGLISH;
                return true;
            }
            case RETRO_ENVIRONMENT_GET_INPUT_DEVICE_CAPABILITIES: {
                if (data == nullptr) return false;
                *static_cast<uint64_t*>(data) = (1u << RETRO_DEVICE_JOYPAD) |
                                                (1u << RETRO_DEVICE_ANALOG) |
                                                (1u << RETRO_DEVICE_POINTER);
                return true;
            }
            case RETRO_ENVIRONMENT_SET_HW_RENDER:
            case RETRO_ENVIRONMENT_SET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE:
                // No GL/Vulkan/Metal backend in the iOS dylib.
                return false;
            default:
                return false;
        }
    }

    static void LogCallback(enum retro_log_level level, const char* format, ...) {
        if (format == nullptr) return;
        char buffer[1024];
        va_list args;
        va_start(args, format);
        std::vsnprintf(buffer, sizeof(buffer), format, args);
        va_end(args);

        std::string message = buffer;
        while (!message.empty() && (message.back() == '\n' || message.back() == '\r')) {
            message.pop_back();
        }
        if (level <= RETRO_LOG_ERROR && g_active != nullptr) {
            g_active->lastMessage_ = message;
        }
        prism::Log("[azahar] " + message);
    }

    static void VideoCallback(const void* data, unsigned width, unsigned height, size_t pitch) {
        AzaharCore* core = g_active;
        if (core == nullptr || data == nullptr || width == 0 || height == 0) {
            // nullptr means "repeat the previous frame"; the host already shows
            // the last presented one.
            return;
        }
        if (data == RETRO_HW_FRAME_BUFFER_VALID) return;
        if (core->surface_ == nullptr) return;

        core->rgba_.resize(static_cast<size_t>(width) * height * 4);
        uint8_t* destination = core->rgba_.data();
        const uint8_t* source = static_cast<const uint8_t*>(data);

        for (unsigned y = 0; y < height; ++y) {
            const uint8_t* row = source + y * pitch;
            uint8_t* out = destination + static_cast<size_t>(y) * width * 4;
            switch (core->pixelFormat_) {
                case RETRO_PIXEL_FORMAT_XRGB8888: {
                    const uint32_t* pixels = reinterpret_cast<const uint32_t*>(row);
                    for (unsigned x = 0; x < width; ++x) {
                        const uint32_t pixel = pixels[x];
                        out[x * 4 + 0] = static_cast<uint8_t>((pixel >> 16) & 0xFF);
                        out[x * 4 + 1] = static_cast<uint8_t>((pixel >> 8) & 0xFF);
                        out[x * 4 + 2] = static_cast<uint8_t>(pixel & 0xFF);
                        out[x * 4 + 3] = 0xFF;
                    }
                    break;
                }
                case RETRO_PIXEL_FORMAT_RGB565: {
                    const uint16_t* pixels = reinterpret_cast<const uint16_t*>(row);
                    for (unsigned x = 0; x < width; ++x) {
                        const uint16_t pixel = pixels[x];
                        const uint8_t r = static_cast<uint8_t>((pixel >> 11) & 0x1F);
                        const uint8_t g = static_cast<uint8_t>((pixel >> 5) & 0x3F);
                        const uint8_t b = static_cast<uint8_t>(pixel & 0x1F);
                        out[x * 4 + 0] = static_cast<uint8_t>((r << 3) | (r >> 2));
                        out[x * 4 + 1] = static_cast<uint8_t>((g << 2) | (g >> 4));
                        out[x * 4 + 2] = static_cast<uint8_t>((b << 3) | (b >> 2));
                        out[x * 4 + 3] = 0xFF;
                    }
                    break;
                }
                case RETRO_PIXEL_FORMAT_0RGB1555:
                default: {
                    const uint16_t* pixels = reinterpret_cast<const uint16_t*>(row);
                    for (unsigned x = 0; x < width; ++x) {
                        const uint16_t pixel = pixels[x];
                        const uint8_t r = static_cast<uint8_t>((pixel >> 10) & 0x1F);
                        const uint8_t g = static_cast<uint8_t>((pixel >> 5) & 0x1F);
                        const uint8_t b = static_cast<uint8_t>(pixel & 0x1F);
                        out[x * 4 + 0] = static_cast<uint8_t>((r << 3) | (r >> 2));
                        out[x * 4 + 1] = static_cast<uint8_t>((g << 3) | (g >> 2));
                        out[x * 4 + 2] = static_cast<uint8_t>((b << 3) | (b >> 2));
                        out[x * 4 + 3] = 0xFF;
                    }
                    break;
                }
            }
        }

        core->surface_->presentRGBA8(core->rgba_.data(), width, height,
                                     static_cast<size_t>(width) * 4);
    }

    static void AudioSampleCallback(int16_t left, int16_t right) {
        (void)left;
        (void)right;
        // Audio output is not part of the host yet; the core keeps running.
    }

    static size_t AudioBatchCallback(const int16_t* data, size_t frames) {
        (void)data;
        return frames;
    }

    static void InputPollCallback() {}

    static int16_t InputStateCallback(unsigned port, unsigned device, unsigned index, unsigned id) {
        (void)index;
        AzaharCore* core = g_active;
        if (core == nullptr || port != 0) return 0;

        switch (device) {
            case RETRO_DEVICE_JOYPAD: {
                if (!core->buttonPressed(id)) return 0;
                return 1;
            }
            case RETRO_DEVICE_ANALOG: {
                // libretro's Y axis points down; Citra's PadState expects up.
                if (id == RETRO_DEVICE_ID_ANALOG_X) {
                    const float value = index == RETRO_DEVICE_INDEX_ANALOG_RIGHT
                                            ? core->padRightX_.load()
                                            : core->padLeftX_.load();
                    return toAxis(value);
                }
                if (id == RETRO_DEVICE_ID_ANALOG_Y) {
                    const float value = index == RETRO_DEVICE_INDEX_ANALOG_RIGHT
                                            ? core->padRightY_.load()
                                            : core->padLeftY_.load();
                    return toAxis(-value);
                }
                return 0;
            }
            case RETRO_DEVICE_POINTER: {
                if (!core->padTouchActive_.load()) return 0;
                if (id == RETRO_DEVICE_ID_POINTER_PRESSED) return 1;
                // Azahar maps the pointer onto the whole framebuffer and then
                // checks the bottom-screen rect of the default 400x480 layout:
                // x 40..360, y 240..480. PadState's contact is normalised to the
                // bottom screen, so it is projected into that rect here.
                const float contactX = std::min(std::max(core->padTouchX_.load(), 0.0f), 1.0f);
                const float contactY = std::min(std::max(core->padTouchY_.load(), 0.0f), 1.0f);
                const float frameX = 0.10f + contactX * 0.80f;
                const float frameY = 0.50f + contactY * 0.50f;
                if (id == RETRO_DEVICE_ID_POINTER_X) return toPointer(frameX);
                if (id == RETRO_DEVICE_ID_POINTER_Y) return toPointer(frameY);
                return 0;
            }
            default:
                return 0;
        }
    }

    bool buttonPressed(unsigned id) const {
        const uint32_t buttons = padButtons_.load();
        auto has = [buttons](prism::Button button) {
            return (buttons & static_cast<uint32_t>(button)) != 0;
        };
        switch (id) {
            case RETRO_DEVICE_ID_JOYPAD_A: return has(prism::kButtonA);
            case RETRO_DEVICE_ID_JOYPAD_B: return has(prism::kButtonB);
            case RETRO_DEVICE_ID_JOYPAD_X: return has(prism::kButtonX);
            case RETRO_DEVICE_ID_JOYPAD_Y: return has(prism::kButtonY);
            case RETRO_DEVICE_ID_JOYPAD_UP: return has(prism::kButtonUp);
            case RETRO_DEVICE_ID_JOYPAD_DOWN: return has(prism::kButtonDown);
            case RETRO_DEVICE_ID_JOYPAD_LEFT: return has(prism::kButtonLeft);
            case RETRO_DEVICE_ID_JOYPAD_RIGHT: return has(prism::kButtonRight);
            case RETRO_DEVICE_ID_JOYPAD_L: return has(prism::kButtonL);
            case RETRO_DEVICE_ID_JOYPAD_R: return has(prism::kButtonR);
            case RETRO_DEVICE_ID_JOYPAD_L2: return has(prism::kButtonZL);
            case RETRO_DEVICE_ID_JOYPAD_R2: return has(prism::kButtonZR);
            case RETRO_DEVICE_ID_JOYPAD_START: return has(prism::kButtonStart);
            case RETRO_DEVICE_ID_JOYPAD_SELECT: return has(prism::kButtonSelect);
            // Azahar uses L3 as Home/Swap Screens and R3 as the touch toggle.
            case RETRO_DEVICE_ID_JOYPAD_L3:
                return has(prism::kButtonHome) || has(prism::kButtonExtra1);
            case RETRO_DEVICE_ID_JOYPAD_R3: return has(prism::kButtonExtra2);
            default: return false;
        }
    }

    static int16_t toAxis(float value) {
        const float clamped = std::min(std::max(value, -1.0f), 1.0f);
        return static_cast<int16_t>(std::lround(clamped * 32767.0f));
    }

    static int16_t toPointer(float normalised) {
        const float clamped = std::min(std::max(normalised, 0.0f), 1.0f);
        return static_cast<int16_t>(std::lround(clamped * 65534.0f - 32767.0f));
    }

    // MARK: - State

    prism::RenderSurface* surface_ = nullptr;
    std::string saveDirectory_;
    std::string dataDirectory_;
    std::string systemDirectory_;
    std::string lastMessage_;
    std::vector<uint8_t> rgba_;
    bool inited_ = false;
    bool loaded_ = false;
    bool running_ = false;
    retro_pixel_format pixelFormat_ = RETRO_PIXEL_FORMAT_XRGB8888;

    std::atomic<uint32_t> padButtons_{0};
    std::atomic<float> padLeftX_{0};
    std::atomic<float> padLeftY_{0};
    std::atomic<float> padRightX_{0};
    std::atomic<float> padRightY_{0};
    std::atomic<bool> padTouchActive_{false};
    std::atomic<float> padTouchX_{0};
    std::atomic<float> padTouchY_{0};
};

struct AzaharRegistrar {
    AzaharRegistrar() {
        if (!AzaharLibrary::Instance().ready()) {
            // Not an error: a build without the dylib still runs, and the UI
            // reports the core as missing instead of offering a broken launch.
            prism::Log("Azahar core not linked: " + AzaharLibrary::Instance().diagnostic());
            return;
        }
        prism::RegisterCore(prism::Platform::Nintendo3DS, "Azahar", [] {
            return std::unique_ptr<prism::Core>(new AzaharCore());
        });
    }
};

AzaharRegistrar g_azahar_registrar;

}  // namespace

#endif  // PRISM_HAS_CITRA
