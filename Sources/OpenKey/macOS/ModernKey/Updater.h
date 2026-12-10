//
//  Updater.h
//  OpenKey
//
//  Installs a release from GitHub in place: downloads its disk image, checks it against the
//  release's SHA256SUMS, checks that the app inside is signed by the same developer as the running
//  one (so macOS keeps its Accessibility permission), swaps it in and starts it.
//

#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

@interface OKUpdater : NSObject

/// Whether a GitHub release (as the releases API returns it) has a disk image to install.
+ (BOOL)canInstallRelease:(NSDictionary *)release;

/// Downloads and installs the release, showing progress, then restarts OpenKey. On failure it says
/// why and offers the release page.
+ (void)installRelease:(NSDictionary *)release version:(NSString *)version;

@end

NS_ASSUME_NONNULL_END
