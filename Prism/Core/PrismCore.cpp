//
//  PrismCore.cpp
//  Prism
//

#include "PrismCore.hpp"

#include <cstdio>
#include <vector>

namespace prism {
namespace {

struct Entry {
    Platform platform;
    const char* displayName;
    CoreFactory factory;
};

// Registration happens from static initialisers in the adapter translation
// units, i.e. before main() and before any Swift code runs, so no locking is
// required for lookups afterwards.
std::vector<Entry>& Registry() {
    static std::vector<Entry> entries;
    return entries;
}

std::function<void(const std::string&)>& Sink() {
    static std::function<void(const std::string&)> sink;
    return sink;
}

}  // namespace

void RegisterCore(Platform platform, const char* displayName, CoreFactory factory) {
    if (factory == nullptr) {
        return;
    }
    for (auto& entry : Registry()) {
        if (entry.platform == platform) {
            entry.displayName = displayName;
            entry.factory = factory;
            return;
        }
    }
    Registry().push_back(Entry{platform, displayName, factory});
}

std::unique_ptr<Core> CreateCore(Platform platform) {
    for (const auto& entry : Registry()) {
        if (entry.platform == platform && entry.factory != nullptr) {
            return entry.factory();
        }
    }
    return nullptr;
}

bool IsCoreAvailable(Platform platform) {
    for (const auto& entry : Registry()) {
        if (entry.platform == platform && entry.factory != nullptr) {
            return true;
        }
    }
    return false;
}

const char* CoreDisplayName(Platform platform) {
    for (const auto& entry : Registry()) {
        if (entry.platform == platform) {
            return entry.displayName;
        }
    }
    switch (platform) {
        case Platform::Nintendo3DS:
            return "Citra / Azahar";
        case Platform::NintendoSwitch:
            return "Sudachi / Ryujinx";
        case Platform::NintendoDS:
            return "melonDS DS";
    }
    return "Emulation core";
}

void SetLogSink(std::function<void(const std::string&)> sink) {
    Sink() = std::move(sink);
}

void Log(const std::string& message) {
    auto& sink = Sink();
    if (sink) {
        sink(message);
    } else {
        std::fprintf(stderr, "[prism] %s\n", message.c_str());
    }
}

}  // namespace prism
