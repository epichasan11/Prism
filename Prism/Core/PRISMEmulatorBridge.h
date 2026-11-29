//
//  PRISMEmulatorBridge.h
//  Prism
//
//  Public Objective-C surface of the emulation layer. Imported by
//  Prism-Bridging-Header.h and therefore visible from Swift.
//
//  Platform and presentation-mode values are plain int32_t constants rather
//  than NS_ENUMs so the Swift import is completely unambiguous.
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <QuartzCore/CAMetalLayer.h>
#import <Metal/Metal.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const PRISMEmulatorErrorDomain;

typedef NS_ERROR_ENUM(PRISMEmulatorErrorDomain, PRISMEmulatorErrorCode){
    PRISMEmulatorErrorCoreUnavailable = 1,
    PRISMEmulatorErrorUnsupportedFile = 2,
    PRISMEmulatorErrorMissingKeys = 3,
    PRISMEmulatorErrorLoadFailed = 4,
    PRISMEmulatorErrorFrameFailed = 5,
    PRISMEmulatorErrorJITRequired = 6,
    PRISMEmulatorErrorSurfaceUnavailable = 7,
};

/// 0 = Nintendo 3DS, 1 = Nintendo Switch, 2 = Nintendo DS.
typedef int32_t PRISMPlatform;
FOUNDATION_EXPORT const PRISMPlatform PRISMPlatform3DS;
FOUNDATION_EXPORT const PRISMPlatform PRISMPlatformSwitch;
FOUNDATION_EXPORT const PRISMPlatform PRISMPlatformDS;

/// 0 = core presents into the CAMetalLayer it was handed.
/// 1 = core hands RGBA8 frames back to the host (MetalPresenter uploads them).
typedef int32_t PRISMPresentationMode;
FOUNDATION_EXPORT const PRISMPresentationMode PRISMPresentationModeLayer;
FOUNDATION_EXPORT const PRISMPresentationMode PRISMPresentationModeCPUFramebuffer;

// Neutral button mask. Must stay in sync with prism::Button in PrismCore.hpp:
//   A 1<<0, B 1<<1, X 1<<2, Y 1<<3, Up 1<<4, Down 1<<5, Left 1<<6, Right 1<<7,
//   L 1<<8, R 1<<9, ZL 1<<10, ZR 1<<11, Start 1<<12, Select 1<<13,
//   Home 1<<14, Capture 1<<15, Extra1..4 1<<16..1<<19.
typedef struct PRISMPadState {
    float leftStickX;
    float leftStickY;
    float rightStickX;
    float rightStickY;
    float leftTrigger;
    float rightTrigger;
    uint32_t buttons;
    bool touchActive;
    float touchX;
    float touchY;
} PRISMPadState;

/// Called on an arbitrary (background) thread with a frame the host must copy
/// before returning.
typedef void (^PRISMCPUCopyBlock)(const void *_Nonnull rgba,
                                  uint32_t width,
                                  uint32_t height,
                                  size_t bytesPerRow);

@interface PRISMEmulatorCore : NSObject

/// NO when the core has not been vendored into the app target yet.
+ (BOOL)isCoreAvailableForPlatform:(PRISMPlatform)platform;
+ (NSString *)coreDisplayNameForPlatform:(PRISMPlatform)platform;

- (instancetype)initWithPlatform:(PRISMPlatform)platform NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@property (nonatomic, readonly) PRISMPlatform platform;
@property (nonatomic, readonly) BOOL isAvailable;
@property (nonatomic, readonly) BOOL requiresJIT;
@property (nonatomic, readonly) PRISMPresentationMode presentationMode;
@property (nonatomic, readonly, copy) NSString *coreName;

/// Read by -loadROM: when true the core may use a writable code cache.
@property (nonatomic, assign) BOOL jitEnabled;
/// 1..4 internal resolution multiplier for cores that support it.
@property (nonatomic, assign) int resolutionScale;
/// Guest RAM to reserve up front, in bytes; 0 = the core's own default. Only
/// the Switch adapters use it, and only when set before -loadROMAtURL:.
@property (nonatomic, assign) unsigned long long guestMemoryPoolBytes;

/// Set before the first -stepFrame call. Invoked on the emulation thread.
@property (nonatomic, copy, nullable) PRISMCPUCopyBlock cpuFrameHandler;
/// Invoked on an arbitrary thread; hop to main before touching UI.
@property (nonatomic, copy, nullable) void (^logHandler)(NSString *message);

- (BOOL)loadROMAtURL:(NSURL *)romURL
    keysDirectoryURL:(nullable NSURL *)keysDirectoryURL
       userDirectory:(NSURL *)userDirectory
               error:(NSError *_Nullable *_Nullable)error
    NS_SWIFT_NAME(loadROM(at:keysDirectory:userDirectory:));

- (void)attachMetalLayer:(CAMetalLayer *)layer
                  device:(id<MTLDevice>)device
            commandQueue:(id<MTLCommandQueue>)commandQueue
            drawableSize:(CGSize)drawableSize;

- (void)updateDrawableSize:(CGSize)drawableSize;

- (void)setPadState:(PRISMPadState)state;

- (BOOL)stepFrameWithError:(NSError *_Nullable *_Nullable)error
    NS_SWIFT_NAME(stepFrame());

- (void)setPaused:(BOOL)paused;
- (void)reset;
- (void)shutdown;

@end

NS_ASSUME_NONNULL_END
