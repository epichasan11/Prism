//
//  PRISMEmulatorBridge.mm
//  Prism
//
//  Objective-C++ glue between Swift and prism::Core.
//

#import "PRISMEmulatorBridge.h"

#include <cmath>
#include <memory>
#include <string>

#include "PrismCore.hpp"

NSErrorDomain const PRISMEmulatorErrorDomain = @"com.prism.emulator";

extern const PRISMPlatform PRISMPlatform3DS = 0;
extern const PRISMPlatform PRISMPlatformSwitch = 1;
extern const PRISMPlatform PRISMPlatformDS = 2;
extern const PRISMPresentationMode PRISMPresentationModeLayer = 0;
extern const PRISMPresentationMode PRISMPresentationModeCPUFramebuffer = 1;

namespace {

inline prism::Platform ToCpp(PRISMPlatform platform) {
    if (platform == PRISMPlatformSwitch) return prism::Platform::NintendoSwitch;
    if (platform == PRISMPlatformDS) return prism::Platform::NintendoDS;
    return prism::Platform::Nintendo3DS;
}

/// RenderSurface handed to the core. It forwards Metal handles straight
/// through and routes CPU frames back into Objective-C through a plain C
/// function pointer (no ARC-captured blocks inside C++).
class BridgeRenderSurface final : public prism::RenderSurface {
public:
    void *device = nullptr;
    void *queue = nullptr;
    void *layer = nullptr;
    int width = 0;
    int height = 0;

    void *frameContext = nullptr;
    void (*frameCallback)(void *, const void *, uint32_t, uint32_t, size_t) = nullptr;

    void *metalDevice() override { return device; }
    void *metalCommandQueue() override { return queue; }
    void *metalLayer() override { return layer; }

    void setDrawableSize(int w, int h) override {
        width = w;
        height = h;
    }

    void presentRGBA8(const void *rgba, uint32_t w, uint32_t h, size_t stride) override {
        if (rgba != nullptr && frameCallback != nullptr) {
            frameCallback(frameContext, rgba, w, h, stride);
        }
    }

    void requestRedraw() override {}
};

}  // namespace

static void PRISMForwardCPUFrame(void *context,
                                 const void *rgba,
                                 uint32_t width,
                                 uint32_t height,
                                 size_t bytesPerRow) {
    PRISMEmulatorCore *core = (__bridge PRISMEmulatorCore *)context;
    PRISMCPUCopyBlock handler = core.cpuFrameHandler;
    if (handler != nil) {
        handler(rgba, width, height, bytesPerRow);
    }
}

static void PRISMForwardLog(void *context, const char *message) {
    if (message == nullptr) {
        return;
    }
    PRISMEmulatorCore *core = (__bridge PRISMEmulatorCore *)context;
    void (^handler)(NSString *) = core.logHandler;
    if (handler != nil) {
        handler([NSString stringWithUTF8String:message]);
    }
}

@implementation PRISMEmulatorCore {
    std::unique_ptr<prism::Core> _core;
    std::unique_ptr<BridgeRenderSurface> _surface;
    CAMetalLayer *_attachedLayer;
    // Manual getter for -coreName, so the backing ivar is declared here.
    NSString *_coreName;
}

+ (BOOL)isCoreAvailableForPlatform:(PRISMPlatform)platform {
    return prism::IsCoreAvailable(ToCpp(platform)) ? YES : NO;
}

+ (NSString *)coreDisplayNameForPlatform:(PRISMPlatform)platform {
    const char *name = prism::CoreDisplayName(ToCpp(platform));
    return name != nullptr ? [NSString stringWithUTF8String:name] : @"Emulation core";
}

- (instancetype)initWithPlatform:(PRISMPlatform)platform {
    self = [super init];
    if (self == nil) {
        return nil;
    }

    _platform = platform;
    _jitEnabled = NO;
    _resolutionScale = 1;
    _guestMemoryPoolBytes = 0;

    _core = prism::CreateCore(ToCpp(platform));

    const char *resolvedName = _core != nullptr ? _core->name() : prism::CoreDisplayName(ToCpp(platform));
    _coreName = resolvedName != nullptr ? [NSString stringWithUTF8String:resolvedName] : @"Emulation core";

    if (_core != nullptr) {
        _surface = std::make_unique<BridgeRenderSurface>();
        _surface->frameContext = (__bridge void *)self;
        _surface->frameCallback = &PRISMForwardCPUFrame;
        // CPUFramebuffer cores never go through -attachMetalLayer:, so the
        // surface has to be handed over here or presentRGBA8 would be dropped.
        // Layer cores replace it with the Metal-backed surface on attach.
        _core->setSurface(_surface.get());
    }

    // A global sink is fine: Prism runs one core at a time. Cleared in -dealloc.
    void *logContext = (__bridge void *)self;
    prism::SetLogSink([logContext](const std::string &message) {
        PRISMForwardLog(logContext, message.c_str());
    });

    return self;
}

- (void)dealloc {
    prism::SetLogSink(nullptr);
    if (_core != nullptr) {
        _core->shutdown();
        _core->setSurface(nullptr);
    }
    _surface.reset();
    _core.reset();
}

#pragma mark - Capabilities

- (BOOL)isAvailable {
    return _core != nullptr;
}

- (BOOL)requiresJIT {
    return _core != nullptr ? (_core->requiresJIT() ? YES : NO) : YES;
}

- (PRISMPresentationMode)presentationMode {
    if (_core == nullptr) {
        return PRISMPresentationModeCPUFramebuffer;
    }
    return _core->presentationMode() == prism::PresentationMode::Layer
               ? PRISMPresentationModeLayer
               : PRISMPresentationModeCPUFramebuffer;
}

- (NSString *)coreName {
    return _coreName;
}

#pragma mark - Lifecycle

- (BOOL)loadROMAtURL:(NSURL *)romURL
    keysDirectoryURL:(NSURL *)keysDirectoryURL
       userDirectory:(NSURL *)userDirectory
               error:(NSError **)error {
    if (_core == nullptr) {
        [self failWithError:error
                       code:PRISMEmulatorErrorCoreUnavailable
                    message:[NSString stringWithFormat:
                                          @"%@ is not linked into this build. See Prism/Core/README.md.",
                                          _coreName]];
        return NO;
    }
    if (romURL == nil || ![[NSFileManager defaultManager] fileExistsAtPath:romURL.path]) {
        [self failWithError:error
                       code:PRISMEmulatorErrorUnsupportedFile
                    message:@"The ROM file could not be read."];
        return NO;
    }

    prism::CoreConfig config;
    config.romPath = romURL.path.fileSystemRepresentation;
    config.userDirectory = userDirectory.path.fileSystemRepresentation;
    if (keysDirectoryURL != nil && keysDirectoryURL.path.length > 0) {
        config.keysDirectory = keysDirectoryURL.path.fileSystemRepresentation;
    }
    config.jitEnabled = self.jitEnabled;
    config.allowInterpreterFallback = !self.requiresJIT || !self.jitEnabled;
    config.resolutionScale = MAX(1, self.resolutionScale);
    config.guestMemoryPoolBytes = (uint64_t)self.guestMemoryPoolBytes;

    std::string message;
    if (!_core->initialize(config, message)) {
        NSString *text = message.empty() ? @"The core refused to load this file."
                                         : [NSString stringWithUTF8String:message.c_str()];
        [self failWithError:error code:PRISMEmulatorErrorLoadFailed message:text];
        return NO;
    }
    return YES;
}

- (void)attachMetalLayer:(CAMetalLayer *)layer
                  device:(id<MTLDevice>)device
            commandQueue:(id<MTLCommandQueue>)commandQueue
            drawableSize:(CGSize)drawableSize {
    if (_core == nullptr || _surface == nullptr) {
        return;
    }

    _attachedLayer = layer;
    _surface->device = (__bridge void *)device;
    _surface->queue = (__bridge void *)commandQueue;
    _surface->layer = (__bridge void *)layer;
    _surface->frameContext = (__bridge void *)self;
    _surface->frameCallback = &PRISMForwardCPUFrame;
    _surface->setDrawableSize((int)llround(drawableSize.width), (int)llround(drawableSize.height));

    _core->setSurface(_surface.get());
}

- (void)updateDrawableSize:(CGSize)drawableSize {
    if (_surface != nullptr) {
        _surface->setDrawableSize((int)llround(drawableSize.width), (int)llround(drawableSize.height));
    }
}

#pragma mark - Frame loop

- (void)setPadState:(PRISMPadState)state {
    if (_core == nullptr) {
        return;
    }
    prism::PadState pad;
    pad.leftStickX = state.leftStickX;
    pad.leftStickY = state.leftStickY;
    pad.rightStickX = state.rightStickX;
    pad.rightStickY = state.rightStickY;
    pad.leftTrigger = state.leftTrigger;
    pad.rightTrigger = state.rightTrigger;
    pad.buttons = state.buttons;
    pad.touchActive = state.touchActive;
    pad.touchX = state.touchX;
    pad.touchY = state.touchY;
    _core->setPadState(pad);
}

- (BOOL)stepFrameWithError:(NSError **)error {
    if (_core == nullptr) {
        [self failWithError:error
                       code:PRISMEmulatorErrorCoreUnavailable
                    message:@"No emulation core is loaded."];
        return NO;
    }
    std::string message;
    if (!_core->runFrame(message)) {
        NSString *text = message.empty() ? @"The core stopped unexpectedly."
                                         : [NSString stringWithUTF8String:message.c_str()];
        [self failWithError:error code:PRISMEmulatorErrorFrameFailed message:text];
        return NO;
    }
    return YES;
}

- (void)setPaused:(BOOL)paused {
    if (_core != nullptr) {
        _core->setPaused(paused ? true : false);
    }
}

- (void)reset {
    if (_core != nullptr) {
        _core->reset();
    }
}

- (void)shutdown {
    if (_core != nullptr) {
        _core->shutdown();
    }
}

#pragma mark - Errors

- (void)failWithError:(NSError **)error
                 code:(PRISMEmulatorErrorCode)code
              message:(NSString *)message {
    if (error == nullptr) {
        return;
    }
    *error = [NSError errorWithDomain:PRISMEmulatorErrorDomain
                                 code:code
                             userInfo:@{NSLocalizedDescriptionKey : message ?: @"Emulation error"}];
}

@end
