//
//  SecureInputFallback.m
//  OpenKey
//

#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>
#import "SecureInputFallback.h"
#import "AppDelegate.h"
#include <dlfcn.h>

extern AppDelegate *appDelegate;

extern int vLanguage;
extern int vInputType;
extern int vSwitchKeyStatus;
extern int vSwitchLanguageWithFn;
extern BOOL IsPasswordFieldActive(void);
extern void SetSecureInputFallbackActive(BOOL active);

NSString * const OKSecureInputFallbackKey = @"SecureInputFallback";

/// The keyboard to give back, kept while the fallback is active so a restart can still give it back.
static NSString * const kPreviousSourceKey = @"SecureInputFallbackPrevious";
/// Apple input sources OpenKey enabled for the fallback, disabled again afterwards.
static NSString * const kEnabledSourcesKey = @"SecureInputFallbackEnabled";

static NSString * const kAppleVietnamese = @"com.apple.inputmethod.VietnameseIM";
static NSString * const kAppleTelex = @"com.apple.inputmethod.VietnameseIM.VietnameseTelex";
static NSString * const kAppleVNI = @"com.apple.inputmethod.VietnameseIM.VietnameseVNI";
static NSString * const kAppleSimpleTelex = @"com.apple.inputmethod.VietnameseIM.VietnameseSimpleTelex";

static const NSTimeInterval kPollInterval = 0.25;
/// Secure Input has to stay on this many polls in a row. A password field turns it on a moment
/// before OpenKey learns that the focus is in a password field, where Vietnamese is never wanted.
static const int kSecurePollsBeforeSwitch = 2;
/// Something else switched the keyboard away while Secure Input is on: select again, at most this often.
static const NSTimeInterval kReselectInterval = 1.0;
/// A keyboard OpenKey selected may still read as the old one this long afterwards.
static const NSTimeInterval kSelectSettleTime = 0.5;

static NSString *sourceID(TISInputSourceRef source) {
    return source ? (__bridge NSString *)TISGetInputSourceProperty(source, kTISPropertyInputSourceID) : nil;
}

static BOOL sourceBool(TISInputSourceRef source, CFStringRef key) {
    CFBooleanRef value = source ? (CFBooleanRef)TISGetInputSourceProperty(source, key) : NULL;
    return value && CFBooleanGetValue(value);
}

/// An input source by ID, also when it is not enabled. Caller releases.
static TISInputSourceRef copySource(NSString *identifier) {
    NSDictionary *filter = @{(__bridge NSString *)kTISPropertyInputSourceID: identifier};
    NSArray *list = CFBridgingRelease(TISCreateInputSourceList((__bridge CFDictionaryRef)filter, true));
    return list.count ? (TISInputSourceRef)CFRetain((__bridge CFTypeRef)list.firstObject) : NULL;
}

static BOOL isAppleVietnamese(NSString *identifier) {
    return [identifier hasPrefix:kAppleVietnamese];
}

// Selecting an input method (as opposed to a keyboard layout) with TISSelectInputSource from a
// process that does not have keyboard focus commits it system-wide before the focused app hears of
// it, and the focused app drops it again: the input menu shows Telex, typing stays Latin. The input
// menu instead asks the focused app to switch, through its Text Services Manager port, and that
// sticks. This does the same. The functions are private and looked up at run time; when one is
// missing or the request fails, the caller falls back to TISSelectInputSource.
// Adapted from macism (TSMUtils.swift), MIT License, Copyright (c) 2023 laishulu.
typedef int32_t (*OKKeyFocusFn)(ProcessSerialNumber *, Boolean *);
typedef OSStatus (*OKPSNToPIDFn)(const ProcessSerialNumber *, pid_t *);
typedef CFMessagePortRef (*OKRemotePortFn)(CFAllocatorRef, CFStringRef, pid_t);
typedef Boolean (*OKFlattenFn)(TISInputSourceRef, CFTypeRef *);

static BOOL selectInFocusedApp(TISInputSourceRef source) {
    static OKKeyFocusFn keyFocus;
    static OKPSNToPIDFn psnToPID;
    static OKRemotePortFn remotePort;
    static OKFlattenFn flatten;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keyFocus = (OKKeyFocusFn)dlsym(RTLD_DEFAULT, "CPSGetKeyFocusProcess");
        psnToPID = (OKPSNToPIDFn)dlsym(RTLD_DEFAULT, "GetProcessPID");
        remotePort = (OKRemotePortFn)dlsym(RTLD_DEFAULT, "CFMessagePortCreatePerProcessRemote");
        flatten = (OKFlattenFn)dlsym(RTLD_DEFAULT, "_CreateFlattenedInputSource");
    });
    if (!keyFocus || !psnToPID || !remotePort || !flatten) {
        return NO;
    }
    // The process that receives key events, not always the frontmost app.
    ProcessSerialNumber psn = {0, 0};
    Boolean ignored = false;
    pid_t pid = -1;
    if (keyFocus(&psn, &ignored) != 0 || psnToPID(&psn, &pid) != noErr || pid <= 0) {
        return NO;
    }
    CFTypeRef flat = NULL;
    if (!flatten(source, &flat) || !flat) {
        return NO;
    }
    NSDictionary *request = @{@"tsmInputSourceSelectedInpSrcKey": (__bridge_transfer id)flat};
    CFDataRef data = CFPropertyListCreateData(NULL, (__bridge CFDictionaryRef)request, kCFPropertyListXMLFormat_v1_0, 0, NULL);
    CFMessagePortRef port = remotePort(NULL, CFSTR("com.apple.tsm.portname"), pid);
    BOOL selected = NO;
    if (data && port) {
        CFDataRef reply = NULL;
        // Bounded, in case the app hangs.
        if (CFMessagePortSendRequest(port, 7, data, 0.3, 0.3, kCFRunLoopDefaultMode, &reply) == kCFMessagePortSuccess) {
            selected = YES;
            if (reply) {
                id answer = CFBridgingRelease(CFPropertyListCreateWithData(NULL, reply, 0, NULL, NULL));
                NSNumber *error = [answer isKindOfClass:[NSDictionary class]] ? answer[@"tsmInputModeReplyToServerErrorKey"] : nil;
                if ([error isKindOfClass:[NSNumber class]] && error.intValue != 0) {
                    selected = NO;
                }
                CFRelease(reply);
            }
        }
    }
    if (port) CFRelease(port);
    if (data) CFRelease(data);
    return selected;
}

/// Selects an input source so the app being typed in uses it. Also for a keyboard layout: once the
/// focused app was told to use Apple's input method, a system-wide selection does not reach it.
static void selectKeyboard(TISInputSourceRef source) {
    if (!selectInFocusedApp(source)) {
        TISSelectInputSource(source);
    }
}

/// Whether Apple's Vietnamese input method, or one of its modes, is in the input menu, as macOS
/// recorded it (see selectedKeyboard for why not kTISPropertyInputSourceIsEnabled).
static BOOL appleSourceListed(NSString *identifier) {
    CFStringRef domain = CFSTR("com.apple.HIToolbox");
    CFPreferencesAppSynchronize(domain);
    id list = CFBridgingRelease(CFPreferencesCopyAppValue(CFSTR("AppleEnabledInputSources"), domain));
    if (![list isKindOfClass:[NSArray class]]) {
        return NO;
    }
    // The preference names modes without the input method's name: …VietnameseIM.VietnameseTelex
    // is recorded as …VietnameseTelex.
    BOOL inputMethod = [identifier isEqualToString:kAppleVietnamese];
    NSString *mode = [identifier stringByReplacingOccurrencesOfString:@"VietnameseIM." withString:@""];
    for (NSDictionary *entry in list) {
        if (![entry isKindOfClass:[NSDictionary class]] || ![entry[@"Bundle ID"] isEqual:kAppleVietnamese]) {
            continue;
        }
        if (inputMethod ? [entry[@"InputSourceKind"] isEqual:@"Keyboard Input Method"]
                        : [entry[@"Input Mode"] isEqual:mode]) {
            return YES;
        }
    }
    return NO;
}

typedef NS_ENUM(int, OKKeyboardKind) {
    OKKeyboardOther,
    OKKeyboardEnglish,      //a keyboard layout such as ABC
    OKKeyboardVietnamese,   //a mode of Apple's Vietnamese input method
};

/// The selected keyboard as macOS recorded it, and what it types. TISCopyCurrentKeyboardInputSource
/// cannot tell: in an app that is never active it keeps answering with what that app selected last,
/// whatever was selected since.
static NSString *selectedKeyboard(OKKeyboardKind *kind) {
    *kind = OKKeyboardOther;
    CFStringRef domain = CFSTR("com.apple.HIToolbox");
    CFPreferencesAppSynchronize(domain);
    id list = CFBridgingRelease(CFPreferencesCopyAppValue(CFSTR("AppleSelectedInputSources"), domain));
    if (![list isKindOfClass:[NSArray class]]) {
        return nil;
    }
    for (NSDictionary *entry in list) {
        if (![entry isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSString *entryKind = entry[@"InputSourceKind"];
        if ([entryKind isEqual:@"Keyboard Layout"]) {
            *kind = OKKeyboardEnglish;
            return [NSString stringWithFormat:@"layout %@", entry[@"KeyboardLayout ID"]];
        }
        if ([entryKind isEqual:@"Input Mode"] || [entryKind isEqual:@"Keyboard Input Method"]) {
            NSString *bundle = entry[@"Bundle ID"];
            *kind = [bundle isEqual:kAppleVietnamese] ? OKKeyboardVietnamese : OKKeyboardOther;
            return entry[@"Input Mode"] ?: bundle;
        }
    }
    return nil;
}

@implementation OKSecureInputFallback {
    NSTimer *_timer;
    int _securePolls;
    BOOL _inEpisode;
    BOOL _active;
    CFAbsoluteTime _selectedAt;
    /// The selected keyboard as macOS recorded it after OpenKey's last change. Another one means
    /// the user switched.
    NSString *_expectedKeyboard;
    // The switch shortcuts, followed by asking the keyboard state while Secure Input is on.
    NSTimer *_shortcutTimer;
    CGEventFlags _heldModifiers;   //modifiers held since all were up
    BOOL _otherKeyPressed;         //a key other than a modifier was pressed while they were held
    BOOL _switchKeyWasDown;
    BOOL _fnDown;
    BOOL _fnArmed;
    CFAbsoluteTime _fnPressedAt;
    int _lastLanguage;
    CFAbsoluteTime _languageChangedAt;
    /// Keeps App Nap from delaying the shortcut polls of a background app while Secure Input is on.
    id<NSObject> _latencyActivity;
}

+ (OKSecureInputFallback *)shared {
    static OKSecureInputFallback *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        shared = [[OKSecureInputFallback alloc] init];
    });
    return shared;
}

- (BOOL)active {
    return _active;
}

- (NSUserDefaults *)defaults {
    return [NSUserDefaults standardUserDefaults];
}

/// Apple's mode for OpenKey's input type: 0 Telex, 1 VNI, 2 and 3 Simple Telex.
- (NSString *)wantedModeID {
    switch (vInputType) {
        case 1: return kAppleVNI;
        case 2:
        case 3: return kAppleSimpleTelex;
        default: return kAppleTelex;
    }
}

- (void)start {
    if (_timer) {
        return;
    }
    [[self defaults] registerDefaults:@{OKSecureInputFallbackKey: @1}];
    if ([[self defaults] stringForKey:kPreviousSourceKey]) {
        [self endEpisode]; //OpenKey quit while Apple's input method typed for it
    }
    _timer = [NSTimer timerWithTimeInterval:kPollInterval target:self selector:@selector(poll:) userInfo:nil repeats:YES];
    _timer.tolerance = 0.05;
    [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
}

- (void)stop {
    [_timer invalidate];
    _timer = nil;
    _securePolls = 0;
    if (_inEpisode || [[self defaults] stringForKey:kPreviousSourceKey]) {
        [self endEpisode];
    }
}

- (void)poll:(NSTimer *)timer {
    _securePolls = IsSecureEventInputEnabled() ? MIN(_securePolls + 1, kSecurePollsBeforeSwitch) : 0;
    [self applyAtOnce:NO];
}

- (void)reconcile {
    if (vLanguage != _lastLanguage) {
        _lastLanguage = vLanguage;
        _languageChangedAt = CFAbsoluteTimeGetCurrent();
    }
    [self applyAtOnce:YES];
}

/// While Secure Input is on, OpenKey's language picks the keyboard: Apple's Vietnamese mode for
/// Vietnamese, the keyboard from before (ABC) for English and in password fields.
- (void)applyAtOnce:(BOOL)atOnce {
    BOOL episode = [[self defaults] boolForKey:OKSecureInputFallbackKey] && _securePolls >= kSecurePollsBeforeSwitch;
    if (!episode) {
        if (_inEpisode) {
            [self endEpisode];
        }
        return;
    }

    OKKeyboardKind kind;
    NSString *selected = selectedKeyboard(&kind);

    if (!_inEpisode) {
        if (kind == OKKeyboardOther) {
            return; //someone typing Japanese, Chinese… keeps their own input method
        }
        _inEpisode = YES;
        if (![[self defaults] stringForKey:kPreviousSourceKey]) {
            // The keyboard to give back: the layout in use, or the Latin layout macOS uses beside
            // Apple's Vietnamese input method when that was in use already.
            TISInputSourceRef layout = TISCopyCurrentASCIICapableKeyboardLayoutInputSource();
            NSString *layoutID = sourceID(layout);
            if (layoutID) {
                [[self defaults] setObject:layoutID forKey:kPreviousSourceKey];
            }
            if (layout) CFRelease(layout);
        }
        _expectedKeyboard = selected;
        [self enableAppleMode]; //in the input menu for the whole episode, so ⌃Space and 🌐 can reach it
        [self startShortcuts];
    }

    BOOL settled = CFAbsoluteTimeGetCurrent() - _selectedAt > kSelectSettleTime;
    if (!_expectedKeyboard && settled) {
        _expectedKeyboard = selected; //what OpenKey selected, as macOS records it
    }
    // Switched with ⌃Space or 🌐, while OpenKey's own shortcut cannot reach it: OpenKey follows.
    if (!atOnce && settled && selected && _expectedKeyboard && ![selected isEqualToString:_expectedKeyboard] &&
        !IsPasswordFieldActive()) {
        _expectedKeyboard = selected;
        if (kind == OKKeyboardOther) {
            [self setActive:NO]; //another language's input method: leave it alone
            return;
        }
        int language = kind == OKKeyboardVietnamese ? 1 : 0;
        if (language != vLanguage) {
            [appDelegate onInputMethodSelected]; //comes back here with the new language
            return;
        }
    }

    BOOL vietnamese = vLanguage == 1 && !IsPasswordFieldActive();
    NSString *wanted = vietnamese ? [self wantedModeID] : [self englishSourceID];
    [self setActive:vietnamese];
    BOOL alreadyThere = vietnamese ? (kind == OKKeyboardVietnamese && [selected hasSuffix:[@"." stringByAppendingString:wanted.pathExtension]])
                                   : kind == OKKeyboardEnglish;
    if (alreadyThere) {
        return;
    }
    if (!atOnce && CFAbsoluteTimeGetCurrent() - _selectedAt < kReselectInterval) {
        return; //enabling takes a moment, and nothing should be fought over every poll
    }
    if (vietnamese) {
        [self enableAppleMode]; //the input type may have changed
    }
    TISInputSourceRef source = copySource(wanted);
    if (source) {
        _selectedAt = CFAbsoluteTimeGetCurrent();
        _expectedKeyboard = nil;
        selectKeyboard(source);
        CFRelease(source);
    }
}

/// The keyboard for English while Secure Input is on: the one from before, unless that was
/// Apple's Vietnamese input method itself.
- (NSString *)englishSourceID {
    NSString *previous = [[self defaults] stringForKey:kPreviousSourceKey];
    if (previous && !isAppleVietnamese(previous)) {
        return previous;
    }
    TISInputSourceRef layout = TISCopyCurrentASCIICapableKeyboardLayoutInputSource();
    NSString *identifier = [sourceID(layout) copy];
    if (layout) CFRelease(layout);
    return identifier ?: @"com.apple.keylayout.ABC";
}

- (void)enableAppleMode {
    NSMutableArray *enabledByOpenKey = [[[self defaults] arrayForKey:kEnabledSourcesKey] mutableCopy] ?: [NSMutableArray array];
    for (NSString *identifier in @[kAppleVietnamese, [self wantedModeID]]) {
        if (appleSourceListed(identifier)) {
            continue;
        }
        TISInputSourceRef source = copySource(identifier);
        if (source) {
            TISEnableInputSource(source);
            CFRelease(source);
            if (![enabledByOpenKey containsObject:identifier]) {
                [enabledByOpenKey addObject:identifier];
            }
        }
    }
    [[self defaults] setObject:enabledByOpenKey forKey:kEnabledSourcesKey];
}

#pragma mark - Switch shortcuts while Secure Input is on

// The event tap sees no key while Secure Input is on, not even 🌐/Fn, but the keyboard state can
// still be read. Asking it every few milliseconds gives back the shortcuts that switch between
// English and Vietnamese. A shortcut with a character key cannot be held back from the app then.

static const NSTimeInterval kShortcutPollInterval = 0.02;
// As the event tap: a quick tap, plus what polling adds to the measured length (a poll interval on
// both the press and the release)…
static const NSTimeInterval kFnQuickTap = 0.16 + 2 * 0.02;
static const NSTimeInterval kFnLongHold = 2.0;    //…or a hold of 2 seconds switches
static const CGEventFlags kShortcutModifiers = kCGEventFlagMaskControl | kCGEventFlagMaskAlternate |
                                               kCGEventFlagMaskCommand | kCGEventFlagMaskShift;

static BOOL isModifierKey(CGKeyCode key) {
    return (key >= 54 && key <= 63) || key == 179; //⌘ ⇧ ⇪ ⌥ ⌃ right-hand ones, Fn, 🌐
}

static BOOL anyOtherKeyDown(void) {
    for (CGKeyCode key = 0; key < 128; key++) {
        if (!isModifierKey(key) && CGEventSourceKeyState(kCGEventSourceStateHIDSystemState, key)) {
            return YES;
        }
    }
    return NO;
}

/// Whether the held modifiers are exactly the ones of the switch shortcut.
static BOOL modifiersMatchShortcut(CGEventFlags flags) {
    int status = vSwitchKeyStatus;
    return ((status & 0x100) != 0) == ((flags & kCGEventFlagMaskControl) != 0) &&
           ((status & 0x200) != 0) == ((flags & kCGEventFlagMaskAlternate) != 0) &&
           ((status & 0x400) != 0) == ((flags & kCGEventFlagMaskCommand) != 0) &&
           ((status & 0x800) != 0) == ((flags & kCGEventFlagMaskShift) != 0);
}

- (void)startShortcuts {
    [_shortcutTimer invalidate];
    _heldModifiers = 0;
    _otherKeyPressed = NO;
    _switchKeyWasDown = NO;
    _fnDown = NO;
    _fnArmed = NO;
    if (!_latencyActivity) {
        _latencyActivity = [[NSProcessInfo processInfo] beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep |
                                                                                 NSActivityLatencyCritical
                                                                          reason:@"Switch shortcuts while Secure Input is on"];
    }
    _shortcutTimer = [NSTimer timerWithTimeInterval:kShortcutPollInterval target:self selector:@selector(pollShortcuts:)
                                           userInfo:nil repeats:YES];
    _shortcutTimer.tolerance = 0;
    [[NSRunLoop mainRunLoop] addTimer:_shortcutTimer forMode:NSRunLoopCommonModes];
}

/// A key event posted by another program can still reach OpenKey's event tap, which then switches
/// for the same press.
static const NSTimeInterval kSameSwitchWindow = 0.3;

- (void)switchLanguage {
    if (CFAbsoluteTimeGetCurrent() - _languageChangedAt < kSameSwitchWindow) {
        return;
    }
    if (vSwitchKeyStatus & 0x8000) {
        NSBeep();
    }
    [appDelegate onInputMethodSelected]; //the keyboard follows through reconcile
    [appDelegate showLanguageSwitchHUD];
}

- (void)pollShortcuts:(NSTimer *)timer {
    CGEventFlags flags = CGEventSourceFlagsState(kCGEventSourceStateHIDSystemState);
    CGEventFlags modifiers = flags & kShortcutModifiers;
    BOOL fn = (flags & kCGEventFlagMaskSecondaryFn) != 0;
    int status = vSwitchKeyStatus;
    int switchKey = status & 0xFF;
    BOOL emptyShortcut = (status & ~0x8000) == (int)0xFE0000FE;
    BOOL anyHeld = modifiers != 0 || fn;
    BOOL otherKey = anyHeld && anyOtherKeyDown();

    // 🌐/Fn alone, tapped quickly or held for 2 seconds.
    if (fn && !_fnDown) {
        _fnDown = YES;
        _fnArmed = vSwitchLanguageWithFn && modifiers == 0;
        _fnPressedAt = CFAbsoluteTimeGetCurrent();
    } else if (fn && (modifiers != 0 || otherKey)) {
        _fnArmed = NO; //Fn used with another key
    } else if (!fn && _fnDown) {
        _fnDown = NO;
        NSTimeInterval held = CFAbsoluteTimeGetCurrent() - _fnPressedAt;
        if (_fnArmed && (held <= kFnQuickTap || held >= kFnLongHold)) {
            [self switchLanguage];
        }
        _fnArmed = NO;
    }

    if (emptyShortcut) {
        return;
    }
    if (switchKey != 0xFE) {
        // Modifiers and a key: switch when the key goes down with exactly those modifiers.
        BOOL keyDown = CGEventSourceKeyState(kCGEventSourceStateHIDSystemState, (CGKeyCode)switchKey);
        if (keyDown && !_switchKeyWasDown && modifiersMatchShortcut(modifiers)) {
            [self switchLanguage];
        }
        _switchKeyWasDown = keyDown;
        return;
    }
    // Modifiers only: switch when they are released, if nothing else was pressed meanwhile.
    if (modifiers != 0) {
        _heldModifiers |= modifiers;
        _otherKeyPressed = _otherKeyPressed || otherKey;
    } else if (_heldModifiers != 0) {
        if (!_otherKeyPressed && modifiersMatchShortcut(_heldModifiers)) {
            [self switchLanguage];
        }
        _heldModifiers = 0;
        _otherKeyPressed = NO;
    }
}

- (void)endEpisode {
    _inEpisode = NO;
    [_shortcutTimer invalidate];
    _shortcutTimer = nil;
    if (_latencyActivity) {
        [[NSProcessInfo processInfo] endActivity:_latencyActivity];
        _latencyActivity = nil;
    }
    _expectedKeyboard = nil;
    OKKeyboardKind kind;
    selectedKeyboard(&kind);
    NSString *previousID = [[self defaults] stringForKey:kPreviousSourceKey];
    if (previousID && kind != OKKeyboardOther) {
        TISInputSourceRef previous = copySource(previousID);
        if (!previous) {
            previous = TISCopyCurrentASCIICapableKeyboardLayoutInputSource();
        }
        if (previous) {
            _selectedAt = CFAbsoluteTimeGetCurrent();
            selectKeyboard(previous);
            CFRelease(previous);
        }
    }
    // Out of the input menu again: the modes first, the input method last.
    NSArray *enabledByOpenKey = [[self defaults] arrayForKey:kEnabledSourcesKey];
    for (NSString *identifier in enabledByOpenKey.reverseObjectEnumerator) {
        TISInputSourceRef source = copySource(identifier);
        if (source) {
            TISDisableInputSource(source);
            CFRelease(source);
        }
    }
    [[self defaults] removeObjectForKey:kEnabledSourcesKey];
    [[self defaults] removeObjectForKey:kPreviousSourceKey];
    [self setActive:NO];
}

- (void)setActive:(BOOL)active {
    if (_active != active) {
        _active = active;
        SetSecureInputFallbackActive(active);
    }
}

@end
