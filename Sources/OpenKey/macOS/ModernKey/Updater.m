//
//  Updater.m
//  OpenKey
//

#import "Updater.h"
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>

static NSString * const kOpenKeyBundleID = @"app.cid.openkey";
/// Used when the running copy carries no developer signature to compare with (a local build).
static NSString * const kTeamRequirement =
    @"anchor apple generic and identifier \"app.cid.openkey\" and certificate leaf[subject.OU] = \"ER3VGDY489\"";

#pragma mark - Release assets

static NSString *stringValue(id value) {
    return [value isKindOfClass:[NSString class]] ? value : nil;
}

/// The download URL of the release asset whose name passes the test.
static NSURL *assetURL(NSDictionary *release, BOOL (^matches)(NSString *name)) {
    NSArray *assets = [release[@"assets"] isKindOfClass:[NSArray class]] ? release[@"assets"] : @[];
    for (NSDictionary *asset in assets) {
        if (![asset isKindOfClass:[NSDictionary class]]) continue;
        NSString *name = stringValue(asset[@"name"]);
        NSString *url = stringValue(asset[@"browser_download_url"]);
        if (name && url && matches(name)) {
            return [NSURL URLWithString:url];
        }
    }
    return nil;
}

static NSURL *diskImageURL(NSDictionary *release) {
    return assetURL(release, ^BOOL(NSString *name) {
        return [name.lowercaseString hasSuffix:@".dmg"];
    });
}

static NSURL *checksumsURL(NSDictionary *release) {
    return assetURL(release, ^BOOL(NSString *name) {
        return [name isEqualToString:@"SHA256SUMS"];
    });
}

#pragma mark - Checks

static NSString *sha256OfFile(NSURL *file) {
    NSInputStream *stream = [NSInputStream inputStreamWithURL:file];
    [stream open];
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    uint8_t buffer[64 * 1024];
    NSInteger read;
    while ((read = [stream read:buffer maxLength:sizeof(buffer)]) > 0) {
        CC_SHA256_Update(&context, buffer, (CC_LONG)read);
    }
    [stream close];
    if (read < 0) {
        return nil;
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &context);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

/// The checksum SHA256SUMS lists for a file name ("<hex>  <name>" lines).
static NSString *listedChecksum(NSString *sums, NSString *fileName) {
    for (NSString *line in [sums componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSArray *parts = [line componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        parts = [parts filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
        if (parts.count >= 2 && [[parts.lastObject stringByReplacingOccurrencesOfString:@"*" withString:@""] isEqualToString:fileName]) {
            return [parts.firstObject lowercaseString];
        }
    }
    return nil;
}

/// The new app must be signed by the same developer, with the same identity, as the running one.
/// That keeps anyone else's app out, and keeps the Accessibility permission macOS gave OpenKey.
static BOOL hasSameSigner(NSURL *app, NSString **problem) {
    SecRequirementRef requirement = NULL;
    SecCodeRef me = NULL;
    if (SecCodeCopySelf(kSecCSDefaultFlags, &me) == errSecSuccess) {
        CFDictionaryRef info = NULL;
        if (SecCodeCopySigningInformation((SecStaticCodeRef)me, kSecCSSigningInformation, &info) == errSecSuccess) {
            NSDictionary *signing = CFBridgingRelease(info);
            if (signing[(__bridge NSString *)kSecCodeInfoTeamIdentifier]) {
                SecCodeCopyDesignatedRequirement(me, kSecCSDefaultFlags, &requirement);
            }
        }
        CFRelease(me);
    }
    if (!requirement) {
        SecRequirementCreateWithString((__bridge CFStringRef)kTeamRequirement, kSecCSDefaultFlags, &requirement);
    }
    SecStaticCodeRef code = NULL;
    OSStatus status = SecStaticCodeCreateWithPath((__bridge CFURLRef)app, kSecCSDefaultFlags, &code);
    if (status == errSecSuccess) {
        status = SecStaticCodeCheckValidity(code, kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode,
                                            requirement);
        CFRelease(code);
    }
    if (requirement) CFRelease(requirement);
    if (status != errSecSuccess && problem) {
        *problem = [NSString stringWithFormat:@"Chữ ký của bản tải về không khớp với OpenKey đang chạy (mã %d).", (int)status];
    }
    return status == errSecSuccess;
}

#pragma mark - Running tools

static BOOL runTool(NSString *path, NSArray<NSString *> *arguments, NSData **output) {
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:path];
    task.arguments = arguments;
    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    task.standardError = [NSFileHandle fileHandleWithNullDevice];
    if (![task launchAndReturnError:nil]) {
        return NO;
    }
    NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    if (output) {
        *output = data;
    }
    return task.terminationStatus == 0;
}

#pragma mark - Progress window

@interface OKUpdater () <NSURLSessionDownloadDelegate>
@end

@implementation OKUpdater {
    NSDictionary *_release;
    NSString *_version;
    NSPanel *_panel;
    NSTextField *_status;
    NSProgressIndicator *_bar;
    NSButton *_cancel;
    NSURLSession *_session;
    NSURLSessionDownloadTask *_download;
    NSURL *_workDirectory;
}

static OKUpdater *currentUpdate;

+ (BOOL)canInstallRelease:(NSDictionary *)release {
    return diskImageURL(release) != nil;
}

+ (void)installRelease:(NSDictionary *)release version:(NSString *)version {
    if (currentUpdate) {
        [currentUpdate->_panel makeKeyAndOrderFront:nil];
        return;
    }
    currentUpdate = [[OKUpdater alloc] init];
    currentUpdate->_release = release;
    currentUpdate->_version = version;
    [currentUpdate start];
}

- (void)showPanel {
    _panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 380, 118)
                                        styleMask:NSWindowStyleMaskTitled
                                          backing:NSBackingStoreBuffered defer:NO];
    _panel.title = @"Cập nhật OpenKey";
    _panel.level = NSStatusWindowLevel;
    _panel.releasedWhenClosed = NO;
    NSView *content = _panel.contentView;

    _status = [NSTextField labelWithString:@""];
    _status.frame = NSMakeRect(20, 78, 340, 20);
    [content addSubview:_status];

    _bar = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(20, 52, 340, 20)];
    _bar.style = NSProgressIndicatorStyleBar;
    _bar.minValue = 0;
    _bar.maxValue = 1;
    _bar.indeterminate = YES;
    [_bar startAnimation:nil];
    [content addSubview:_bar];

    _cancel = [NSButton buttonWithTitle:@"Huỷ" target:self action:@selector(cancel:)];
    _cancel.frame = NSMakeRect(270, 12, 90, 32);
    _cancel.keyEquivalent = @"\e";
    [content addSubview:_cancel];

    [_panel center];
    [NSApp activateIgnoringOtherApps:YES];
    [_panel makeKeyAndOrderFront:nil];
}

- (void)setStatus:(NSString *)text {
    _status.stringValue = text;
}

#pragma mark - Steps

- (void)start {
    [self showPanel];
    NSURL *image = diskImageURL(_release);
    if (!image) {
        [self fail:@"Bản phát hành này không có file cài đặt cho macOS."];
        return;
    }
    _workDirectory = [[NSFileManager defaultManager].temporaryDirectory
                      URLByAppendingPathComponent:[@"OpenKeyUpdate-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    [[NSFileManager defaultManager] createDirectoryAtURL:_workDirectory withIntermediateDirectories:YES attributes:nil error:nil];

    [self setStatus:[NSString stringWithFormat:@"Đang tải OpenKey %@…", _version]];
    NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    configuration.HTTPAdditionalHeaders = @{@"User-Agent": @"OpenKey-macOS"};
    _session = [NSURLSession sessionWithConfiguration:configuration delegate:self delegateQueue:NSOperationQueue.mainQueue];
    _download = [_session downloadTaskWithURL:image];
    [_download resume];
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task didWriteData:(int64_t)written
 totalBytesWritten:(int64_t)total totalBytesExpectedToWrite:(int64_t)expected {
    if (expected > 0) {
        _bar.indeterminate = NO;
        _bar.doubleValue = (double)total / expected;
    }
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task didFinishDownloadingToURL:(NSURL *)location {
    NSInteger statusCode = [task.response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)task.response).statusCode : 0;
    if (statusCode != 200) {
        return; //reported in didCompleteWithError
    }
    // The file at location is gone once this returns.
    NSURL *image = [_workDirectory URLByAppendingPathComponent:task.originalRequest.URL.lastPathComponent];
    [[NSFileManager defaultManager] moveItemAtURL:location toURL:image error:nil];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    [_session finishTasksAndInvalidate];
    _session = nil;
    if (error.code == NSURLErrorCancelled) {
        return;
    }
    NSInteger statusCode = [task.response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)task.response).statusCode : 0;
    NSURL *image = [_workDirectory URLByAppendingPathComponent:task.originalRequest.URL.lastPathComponent];
    if (error || statusCode != 200 || ![[NSFileManager defaultManager] fileExistsAtPath:image.path]) {
        [self fail:@"Không tải được bản mới. Hãy kiểm tra kết nối mạng rồi thử lại."];
        return;
    }
    _cancel.enabled = NO; //from here on the work finishes quickly and should not be cut halfway
    _bar.indeterminate = YES;
    [_bar startAnimation:nil];
    [self setStatus:@"Đang kiểm tra và cài đặt…"];
    NSURL *sums = checksumsURL(_release);
    NSString *version = _version;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *problem = nil;
        NSURL *installed = [OKUpdater installImage:image checksums:sums version:version problem:&problem];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (installed) {
                [self relaunch:installed];
            } else {
                [self fail:problem ?: @"Không cài được bản mới."];
            }
        });
    });
}

/// Checks the disk image, copies its app next to the running one, checks the copy and swaps it in.
/// Runs off the main thread. Returns the app's location.
+ (NSURL *)installImage:(NSURL *)image checksums:(NSURL *)checksums version:(NSString *)version problem:(NSString **)problem {
    NSFileManager *files = [NSFileManager defaultManager];

    if (checksums) {
        NSString *sums = [NSString stringWithContentsOfURL:checksums encoding:NSUTF8StringEncoding error:nil];
        NSString *expected = sums ? listedChecksum(sums, image.lastPathComponent) : nil;
        if (!expected || ![expected isEqualToString:sha256OfFile(image)]) {
            *problem = @"File tải về không khớp với mã kiểm tra của bản phát hành.";
            return nil;
        }
    }

    NSURL *running = [NSBundle mainBundle].bundleURL;
    NSURL *folder = running.URLByDeletingLastPathComponent;
    if (![files isWritableFileAtPath:folder.path] || ![files isWritableFileAtPath:running.path]) {
        *problem = [NSString stringWithFormat:@"Không có quyền ghi vào %@.", folder.path];
        return nil;
    }

    NSURL *mountPoint = [image.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"mount"];
    [files createDirectoryAtURL:mountPoint withIntermediateDirectories:YES attributes:nil error:nil];
    if (!runTool(@"/usr/bin/hdiutil", @[@"attach", @"-nobrowse", @"-readonly", @"-noautoopen", @"-noverify",
                                         @"-mountpoint", mountPoint.path, image.path], NULL)) {
        *problem = @"Không mở được file cài đặt.";
        return nil;
    }

    // The app in the image, found by its bundle identifier.
    NSURL *source = nil;
    for (NSURL *item in [files contentsOfDirectoryAtURL:mountPoint includingPropertiesForKeys:nil options:0 error:nil]) {
        if ([item.pathExtension isEqualToString:@"app"] && [[NSBundle bundleWithURL:item].bundleIdentifier isEqualToString:kOpenKeyBundleID]) {
            source = item;
            break;
        }
    }
    // Staged in the same folder, so the swap is a rename on the same volume.
    NSURL *staged = [folder URLByAppendingPathComponent:[NSString stringWithFormat:@".OpenKey-%@-%@.app", version, NSUUID.UUID.UUIDString]];
    BOOL copied = source && runTool(@"/usr/bin/ditto", @[source.path, staged.path], NULL);
    runTool(@"/usr/bin/hdiutil", @[@"detach", mountPoint.path, @"-force"], NULL);
    if (!copied) {
        [files removeItemAtURL:staged error:nil];
        *problem = @"Không tìm thấy OpenKey trong file cài đặt.";
        return nil;
    }

    NSString *stagedVersion = [NSBundle bundleWithURL:staged].infoDictionary[@"CFBundleShortVersionString"];
    if (![stagedVersion isEqualToString:version]) {
        [files removeItemAtURL:staged error:nil];
        *problem = [NSString stringWithFormat:@"File cài đặt chứa phiên bản %@, không phải %@.", stagedVersion ?: @"?", version];
        return nil;
    }
    if (!hasSameSigner(staged, problem)) {
        [files removeItemAtURL:staged error:nil];
        return nil;
    }

    // The running copy keeps working from the files it has open; the next start uses the new one.
    NSError *error = nil;
    NSURL *result = nil;
    if (![files replaceItemAtURL:running withItemAtURL:staged backupItemName:nil options:0 resultingItemURL:&result error:&error]) {
        [files removeItemAtURL:staged error:nil];
        *problem = [NSString stringWithFormat:@"Không thay được bản cũ: %@", error.localizedDescription];
        return nil;
    }
    [files removeItemAtURL:image.URLByDeletingLastPathComponent error:nil];
    return result ?: running;
}

/// Starts the new copy once this one has quit (OpenKey allows only one copy at a time).
- (void)relaunch:(NSURL *)app {
    [self setStatus:@"Đã cài xong. Đang khởi động lại…"];
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:@"/bin/sh"];
    task.arguments = @[@"-c", @"while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$2\"",
                       @"sh", [NSString stringWithFormat:@"%d", NSProcessInfo.processInfo.processIdentifier], app.path];
    if (![task launchAndReturnError:nil]) {
        [self fail:@"Đã cài bản mới. Hãy mở lại OpenKey để dùng."];
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [NSApp terminate:nil];
    });
}

- (void)cancel:(id)sender {
    [_download cancel];
    [self finish];
}

- (void)fail:(NSString *)problem {
    [_panel orderOut:nil];
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Không cập nhật được OpenKey";
    alert.informativeText = problem;
    [alert addButtonWithTitle:@"Mở trang phát hành"];
    [alert addButtonWithTitle:@"Đóng"];
    alert.window.level = NSStatusWindowLevel;
    [NSApp activateIgnoringOtherApps:YES];
    if ([alert runModal] == NSAlertFirstButtonReturn) {
        NSString *page = stringValue(_release[@"html_url"]) ?: @"https://github.com/ducvd89/OpenKey/releases";
        [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:page]];
    }
    [self finish];
}

- (void)finish {
    [_panel orderOut:nil];
    if (_workDirectory) {
        [[NSFileManager defaultManager] removeItemAtURL:_workDirectory error:nil];
    }
    currentUpdate = nil;
}

@end
