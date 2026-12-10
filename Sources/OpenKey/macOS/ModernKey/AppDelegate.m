//
//  AppDelegate.m
//  ModernKey
//
//  Created by Tuyen on 1/18/19.
//  Copyright © 2019 Tuyen Mai. All rights reserved.
//

#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>
#import <ServiceManagement/ServiceManagement.h>
#include <libproc.h>
#include <sys/proc_info.h>
#import "AppDelegate.h"
#import "ViewController.h"
#import "OpenKeyManager.h"
#import "MJAccessibilityUtils.h"
#import "SecureInputFallback.h"
#import "OpenKey-Swift.h"

AppDelegate* appDelegate;
extern void OnTableCodeChange(void);
extern void OnInputMethodChanged(void);
extern void RequestNewSession(void);
extern void OnActiveAppChanged(NSString *profileIdentifier, NSString *smartSwitchIdentifier);
extern BOOL HasTemporaryInputLanguage(void);
extern void OnPasswordFieldChanged(BOOL isPasswordField);
extern void OnKeyboardLayoutChanged(void);
extern void OnChromiumBrowserDetected(NSString *bundleIdentifier);

NSString * const OpenKeyAppProfilesKey = @"AppLanguageProfiles";

//see document in Engine.h
int vLanguage = 1;
int vInputType = 0;
int vFreeMark = 0;
int vCodeTable = 0;
int vCheckSpelling = 1;
int vUseModernOrthography = 1;
int vQuickTelex = 0;
#define DEFAULT_SWITCH_STATUS 0x7A000206 //default option + z
int vSwitchKeyStatus = DEFAULT_SWITCH_STATUS;
int vSwitchLanguageWithFn = 0;
int vRestoreIfWrongSpelling = 0;
extern int vEnglishContext; //owned by the engine
int vFixRecommendBrowser = 1;
int vUseMacro = 1;
int vUseMacroInEnglishMode = 1;
int vAutoCapsMacro = 0;
int vSendKeyStepByStep = 0;
int vUseSmartSwitchKey = 1;
int vUpperCaseFirstChar = 0;
int vTempOffSpelling = 0;
int vAllowConsonantZFWJ = 0;
int vQuickStartConsonant = 0;
int vQuickEndConsonant = 0;
int vRememberCode = 1; //new on version 2.0
int vOtherLanguage = 1; //new on version 2.0
int vTempOffOpenKey = 0; //new on version 2.0

int vShowIconOnDock = 0; //new on version 2.0

int vPerformLayoutCompat = 0;

//beta feature
int vFixChromiumBrowser = 0; //new on version 2.0

extern int convertToolHotKey;
extern bool convertToolDontAlertWhenCompleted;

@interface AppDelegate () <NSMenuDelegate>
- (void)refreshFocusedPasswordField;
@end

static void passwordFieldFocusChanged(AXObserverRef observer, AXUIElementRef element,
                                      CFStringRef notification, void *context) {
    [(__bridge AppDelegate *)context refreshFocusedPasswordField];
}

@implementation AppDelegate {
    NSWindowController *_macroWC;
    NSWindowController *_convertWC;
    OKLanguageHUD *_languageSwitchHUD;
    NSTimer *_languagePreviewTimer;
    NSTimer *_permissionRetryTimer;
    AXUIElementRef _observedPasswordApplication;
    AXObserverRef _passwordFieldObserver;
    AXUIElementRef _focusedPasswordField;
    pid_t _observedPasswordPID;
    
    NSStatusItem *statusItem;
    NSMenu *theMenu;
    
    NSMenuItem* mnuSecureInput;
    NSMenuItem* menuInputMethod;
    
    NSMenuItem* mnuTelex;
    NSMenuItem* mnuVNI;
    NSMenuItem* mnuSimpleTelex1;
    NSMenuItem* mnuSimpleTelex2;
    
    NSMenuItem* mnuUnicode;
    NSMenuItem* mnuTCVN;
    NSMenuItem* mnuVNIWindows;
    
    NSMenuItem* mnuUnicodeComposite;
    NSMenuItem* mnuVietnameseLocaleCP1258;
    
    NSMenuItem* mnuQuickConvert;
}

-(void)requestInputPermission {
    if (![self refreshInputPermission] && !MJAccessibilityIsEnabled()) {
        MJAccessibilityOpenPanel();
    }
}

-(BOOL)refreshInputPermission {
    BOOL ready = [OpenKeyManager initEventTap];
    [OKControlPanel.shared updatePermissionWithReady:ready hasAccessibility:ready || MJAccessibilityIsEnabled()];
    if (ready) {
        [self stopPermissionRetry];
    } else if (!_permissionRetryTimer) {
        _permissionRetryTimer = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                                 target:self
                                                               selector:@selector(retryInputPermission:)
                                                               userInfo:nil repeats:YES];
    }
    return ready;
}

-(void)retryInputPermission:(NSTimer *)timer {
    [self refreshInputPermission];
}

-(void)stopPermissionRetry {
    [_permissionRetryTimer invalidate];
    _permissionRetryTimer = nil;
}

- (void)applicationDidFinishLaunching:(NSNotification *)aNotification {
    appDelegate = self;
    
    [self registerSupportedNotification];
    
    //set quick tooltip
    [[NSUserDefaults standardUserDefaults] setObject: [NSNumber numberWithInt: 50]
                                              forKey: @"NSInitialToolTipDelay"];
    
    //check whether this app has been launched before that or not
    //Only check instances owned by current user (for multi-user/Fast User Switching support)
    uid_t currentUID = getuid();
    NSArray<NSRunningApplication *>* runningApps = [[NSWorkspace sharedWorkspace] runningApplications];
    pid_t myPID = [[NSProcessInfo processInfo] processIdentifier];
    BOOL alreadyRunning = NO;

    for (NSRunningApplication *app in runningApps) {
        if ([app.bundleIdentifier isEqualToString:OPENKEY_BUNDLE] &&
            app.processIdentifier != myPID) {
            pid_t pid = app.processIdentifier;
            struct proc_bsdinfo proc;
            int size = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &proc, sizeof(proc));
            if (size == sizeof(proc) && proc.pbi_uid == currentUID) {
                alreadyRunning = YES;
                break;
            }
        }
    }

    if (alreadyRunning) {
        [NSApp terminate:nil];
        return;
    }
    
    vShowIconOnDock = (int)[[NSUserDefaults standardUserDefaults] integerForKey:@"vShowIconOnDock"];
    if (vShowIconOnDock)
        [NSApp setActivationPolicy: NSApplicationActivationPolicyRegular];
    
    if (vSwitchKeyStatus & 0x8000)
        NSBeep();

    [self createStatusBarMenu];
    [OKSecureInputFallback.shared start];
    
    //init
    dispatch_async(dispatch_get_main_queue(), ^{
        if (![self refreshInputPermission]) {
            [self onControlPanelSelected];
        } else {
            NSInteger showui = [[NSUserDefaults standardUserDefaults] integerForKey:@"ShowUIOnStartup"];
            if (showui == 1) {
                [self onControlPanelSelected];
            }
        }
        [self setQuickConvertString];
    });
    
    //load default config if is first launch
    if ([[NSUserDefaults standardUserDefaults] boolForKey:@"NonFirstTime"] == 0) {
        [self loadDefaultConfig];
    }
    [[NSUserDefaults standardUserDefaults] setInteger:1 forKey:@"NonFirstTime"];
    
    //check update if enable
    NSInteger dontCheckUpdate = [[NSUserDefaults standardUserDefaults] integerForKey:@"DontCheckUpdate"];
    if (!dontCheckUpdate)
        [OpenKeyManager checkNewVersion:nil callbackFunc:nil];
    
    //correct run on startup
    NSInteger val = [[NSUserDefaults standardUserDefaults] integerForKey:@"RunOnStartup"];
    [appDelegate setRunOnStartup:val];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    [self onControlPanelSelected];
    return YES;
}

- (void)applicationWillTerminate:(NSNotification *)aNotification {
    [self stopPermissionRetry];
    [self stopObservingPasswordFields];
    [OKSecureInputFallback.shared stop];
}

-(void) createStatusBarMenu {
    vLanguage = (int)[[NSUserDefaults standardUserDefaults] integerForKey:@"InputMethod"];
    NSStatusBar *statusBar = [NSStatusBar systemStatusBar];
    statusItem = [statusBar statusItemWithLength:NSVariableStatusItemLength];
    statusItem.button.image = [NSImage imageNamed:@"Status"];
    statusItem.button.alternateImage = [NSImage imageNamed:@"StatusHighlighted"];
    
    theMenu = [[NSMenu alloc] initWithTitle:@""];
    [theMenu setAutoenablesItems:NO];
    theMenu.delegate = self;

    //shown only while another app holds Secure Input, see menuNeedsUpdate:
    mnuSecureInput = [theMenu addItemWithTitle:@"" action:nil keyEquivalent:@""];
    mnuSecureInput.enabled = NO;
    mnuSecureInput.hidden = YES;
    
    menuInputMethod = [theMenu addItemWithTitle:@"Bật Tiếng Việt"
                                                     action:@selector(onInputMethodSelected)
                                              keyEquivalent:@""];
    [theMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem* menuInputType = [theMenu addItemWithTitle:@"Kiểu gõ" action:nil keyEquivalent:@""];
    
    [theMenu addItem:[NSMenuItem separatorItem]];
    
    mnuUnicode = [theMenu addItemWithTitle:@"Unicode dựng sẵn" action:@selector(onCodeSelected:) keyEquivalent:@""];
    mnuUnicode.tag = 0;
    mnuTCVN = [theMenu addItemWithTitle:@"TCVN3 (ABC)" action:@selector(onCodeSelected:) keyEquivalent:@""];
    mnuTCVN.tag = 1;
    mnuVNIWindows = [theMenu addItemWithTitle:@"VNI Windows" action:@selector(onCodeSelected:) keyEquivalent:@""];
    mnuVNIWindows.tag = 2;
    NSMenuItem* menuCode = [theMenu addItemWithTitle:@"Bảng mã khác" action:nil keyEquivalent:@""];
    
    [theMenu addItem:[NSMenuItem separatorItem]];
    
    [theMenu addItemWithTitle:@"Công cụ chuyển mã..." action:@selector(onConvertTool) keyEquivalent:@""];
    mnuQuickConvert = [theMenu addItemWithTitle:@"Chuyển mã nhanh" action:@selector(onQuickConvert) keyEquivalent:@""];
    
    [theMenu addItem:[NSMenuItem separatorItem]];
    
    [theMenu addItemWithTitle:@"Bảng điều khiển..." action:@selector(onControlPanelSelected) keyEquivalent:@""];
    NSMenuItem *profiles = [theMenu addItemWithTitle:@"Chế độ gõ theo ứng dụng…"
                                              action:@selector(onAppProfilesSelected) keyEquivalent:@""];
    profiles.target = self;
    [theMenu addItemWithTitle:@"Gõ tắt..." action:@selector(onMacroSelected) keyEquivalent:@""];
    [theMenu addItemWithTitle:@"Giới thiệu" action:@selector(onAboutSelected) keyEquivalent:@""];
    [theMenu addItem:[NSMenuItem separatorItem]];
    
    [theMenu addItemWithTitle:@"Thoát" action:@selector(terminate:) keyEquivalent:@"q"];
    
    
    [self setInputTypeMenu:menuInputType];
    [self setCodeMenu:menuCode];
    
    //set menu
    [statusItem setMenu:theMenu];
    
    [self fillData];
}

-(void)menuNeedsUpdate:(NSMenu *)menu {
    NSString *holder = [OpenKeyManager secureInputHolder];
    mnuSecureInput.hidden = holder == nil;
    if (holder && OKSecureInputFallback.shared.active) {
        mnuSecureInput.title = holder.length
            ? [NSString stringWithFormat:@"%@ đang bật Secure Input, đang gõ bằng bộ gõ tiếng Việt của Apple", holder]
            : @"Secure Input đang bật, đang gõ bằng bộ gõ tiếng Việt của Apple";
    } else if (holder.length) {
        mnuSecureInput.title = [NSString stringWithFormat:@"⚠︎ %@ đang bật Secure Input, OpenKey không nhận được phím", holder];
    } else if (holder) {
        mnuSecureInput.title = @"⚠︎ Secure Input đang bật, OpenKey không nhận được phím";
    }
}

-(void)setQuickConvertString {
    NSMutableString* hotKey = [NSMutableString stringWithString:@""];
    bool hasAdd = false;
    if (convertToolHotKey & 0x100) {
        [hotKey appendString:@"⌃"];
        hasAdd = true;
    }
    if (convertToolHotKey & 0x200) {
        if (hasAdd)
            [hotKey appendString:@" + "];
        [hotKey appendString:@"⌥"];
        hasAdd = true;
    }
    if (convertToolHotKey & 0x400) {
        if (hasAdd)
            [hotKey appendString:@" + "];
        [hotKey appendString:@"⌘"];
        hasAdd = true;
    }
    if (convertToolHotKey & 0x800) {
        if (hasAdd)
            [hotKey appendString:@" + "];
        [hotKey appendString:@"⇧"];
        hasAdd = true;
    }
    
    unsigned short k = ((convertToolHotKey>>24) & 0xFF);
    if (k != 0xFE) {
        if (hasAdd)
            [hotKey appendString:@" + "];
        if (k == kVK_Space)
            [hotKey appendFormat:@"%@", @"␣ "];
        else
            [hotKey appendFormat:@"%c", k];
    }
    [mnuQuickConvert setTitle: hasAdd ? [NSString stringWithFormat:@"Chuyển mã nhanh - [%@]", [hotKey uppercaseString]] : @"Chuyển mã nhanh"];
}

-(void)loadDefaultConfig {
    vLanguage = 1; [[NSUserDefaults standardUserDefaults] setInteger:vLanguage forKey:@"InputMethod"];
    vInputType = 0; [[NSUserDefaults standardUserDefaults] setInteger:vInputType forKey:@"InputType"];
    vFreeMark = 0; [[NSUserDefaults standardUserDefaults] setInteger:vFreeMark forKey:@"FreeMark"];
    vCheckSpelling = 1; [[NSUserDefaults standardUserDefaults] setInteger:vCheckSpelling forKey:@"Spelling"];
    vCodeTable = 0; [[NSUserDefaults standardUserDefaults] setInteger:vCodeTable forKey:@"CodeTable"];
    vSwitchKeyStatus = DEFAULT_SWITCH_STATUS; [[NSUserDefaults standardUserDefaults] setInteger:vCodeTable forKey:@"SwitchKeyStatus"];
    vSwitchLanguageWithFn = 0; [[NSUserDefaults standardUserDefaults] setBool:NO forKey:@"SwitchLanguageWithFn"];
    [[NSUserDefaults standardUserDefaults] setBool:NO forKey:@"ShowLanguageSwitchHUD"];
    vQuickTelex = 0; [[NSUserDefaults standardUserDefaults] setInteger:vQuickTelex forKey:@"QuickTelex"];
    vUseModernOrthography = 0; [[NSUserDefaults standardUserDefaults] setInteger:vUseModernOrthography forKey:@"ModernOrthography"];
    vRestoreIfWrongSpelling = 0; [[NSUserDefaults standardUserDefaults] setInteger:vRestoreIfWrongSpelling forKey:@"RestoreIfInvalidWord"];
    vEnglishContext = 0; [[NSUserDefaults standardUserDefaults] setInteger:vEnglishContext forKey:@"vEnglishContext"];
    vFixRecommendBrowser = 1; [[NSUserDefaults standardUserDefaults] setInteger:vFixRecommendBrowser forKey:@"FixRecommendBrowser"];
    vUseMacro = 1; [[NSUserDefaults standardUserDefaults] setInteger:vUseMacro forKey:@"UseMacro"];
    vUseMacroInEnglishMode = 0; [[NSUserDefaults standardUserDefaults] setInteger:vUseMacroInEnglishMode forKey:@"UseMacroInEnglishMode"];
    vSendKeyStepByStep = 0;[[NSUserDefaults standardUserDefaults] setInteger:vUseMacroInEnglishMode forKey:@"SendKeyStepByStep"];
    vUseSmartSwitchKey = 1;[[NSUserDefaults standardUserDefaults] setInteger:vUseSmartSwitchKey forKey:@"UseSmartSwitchKey"];
    vUpperCaseFirstChar = 0;[[NSUserDefaults standardUserDefaults] setInteger:vUpperCaseFirstChar forKey:@"UpperCaseFirstChar"];
    vTempOffSpelling = 0;[[NSUserDefaults standardUserDefaults] setInteger:vTempOffSpelling forKey:@"vTempOffSpelling"];
    vAllowConsonantZFWJ = 0;[[NSUserDefaults standardUserDefaults] setInteger:vAllowConsonantZFWJ forKey:@"vAllowConsonantZFWJ"];
    vQuickStartConsonant = 0;[[NSUserDefaults standardUserDefaults] setInteger:vQuickStartConsonant forKey:@"vQuickStartConsonant"];
    vQuickEndConsonant = 0;[[NSUserDefaults standardUserDefaults] setInteger:vQuickEndConsonant forKey:@"vQuickEndConsonant"];
    vRememberCode = 1;[[NSUserDefaults standardUserDefaults] setInteger:vRememberCode forKey:@"vRememberCode"];
    vOtherLanguage = 1;[[NSUserDefaults standardUserDefaults] setInteger:vOtherLanguage forKey:@"vOtherLanguage"];
    vTempOffOpenKey = 0;[[NSUserDefaults standardUserDefaults] setInteger:vTempOffOpenKey forKey:@"vTempOffOpenKey"];
    vShowIconOnDock = 0;[[NSUserDefaults standardUserDefaults] setInteger:vShowIconOnDock forKey:@"vShowIconOnDock"];
    vFixChromiumBrowser = 0;[[NSUserDefaults standardUserDefaults] setInteger:vFixChromiumBrowser forKey:@"vFixChromiumBrowser"];
    vPerformLayoutCompat = 0;[[NSUserDefaults standardUserDefaults] setInteger:vPerformLayoutCompat forKey:@"vPerformLayoutCompat"];
    [[NSUserDefaults standardUserDefaults] setInteger:1 forKey:OKSecureInputFallbackKey];

    [[NSUserDefaults standardUserDefaults] setInteger:1 forKey:@"GrayIcon"];
    [[NSUserDefaults standardUserDefaults] setInteger:1 forKey:@"RunOnStartup"];

    [self refreshActiveApp];
    [self fillData];
    [OKControlPanel.shared reload];
}

-(void)setRunOnStartup:(BOOL)val {
    SMAppService *service = SMAppService.mainAppService;
    BOOL enabled = service.status == SMAppServiceStatusEnabled;
    if (val == enabled) {
        return;
    }
    NSError *error = nil;
    if (val) {
        [service registerAndReturnError:&error];
    } else {
        [service unregisterAndReturnError:&error];
    }
    if (error) {
        NSLog(@"OpenKey: could not update login item: %@", error);
    }
}

-(void)setGrayIcon:(BOOL)val {
    [self fillData];
}

-(void)showIconOnDock:(BOOL)val {
    [NSApp setActivationPolicy: val ? NSApplicationActivationPolicyRegular : NSApplicationActivationPolicyAccessory];
}

#pragma mark -StatusBar menu data

- (void)setInputTypeMenu:(NSMenuItem*) parent {
    //sub for Kieu Go
    NSMenu *sub = [[NSMenu alloc] initWithTitle:@""];
    [sub setAutoenablesItems:NO];
    mnuTelex = [sub addItemWithTitle:@"Telex" action:@selector(onInputTypeSelected:) keyEquivalent:@""];
    mnuTelex.tag = 0;
    mnuVNI = [sub addItemWithTitle:@"VNI" action:@selector(onInputTypeSelected:) keyEquivalent:@""];
    mnuVNI.tag = 1;
    mnuSimpleTelex1 = [sub addItemWithTitle:@"Simple Telex 1" action:@selector(onInputTypeSelected:) keyEquivalent:@""];
    mnuSimpleTelex1.tag = 2;
    mnuSimpleTelex2 = [sub addItemWithTitle:@"Simple Telex 2" action:@selector(onInputTypeSelected:) keyEquivalent:@""];
    mnuSimpleTelex2.tag = 3;
    [theMenu setSubmenu:sub forItem:parent];
}

- (void)setCodeMenu:(NSMenuItem*) parent {
    //sub for Code
    NSMenu *sub = [[NSMenu alloc] initWithTitle:@""];
    [sub setAutoenablesItems:NO];
    mnuUnicodeComposite = [sub addItemWithTitle:@"Unicode tổ hợp" action:@selector(onCodeSelected:) keyEquivalent:@""];
    mnuUnicodeComposite.tag = 3;
    mnuVietnameseLocaleCP1258 = [sub addItemWithTitle:@"Vietnamese Locale CP 1258" action:@selector(onCodeSelected:) keyEquivalent:@""];
    mnuVietnameseLocaleCP1258.tag = 4;
    
    [theMenu setSubmenu:sub forItem:parent];
}

- (void) fillData {
    //fill data
    NSInteger grayIcon = [[NSUserDefaults standardUserDefaults] integerForKey:@"GrayIcon"];
    if (vLanguage == 1) {
        [menuInputMethod setState:NSControlStateValueOn];
        statusItem.button.image = [NSImage imageNamed:@"Status"];
        [statusItem.button.image setTemplate:(grayIcon ? YES : NO)];
        statusItem.button.alternateImage = [NSImage imageNamed:@"StatusHighlighted"];
    } else {
        [menuInputMethod setState:NSControlStateValueOff];
        statusItem.button.image = [NSImage imageNamed:@"StatusEng"];
        [statusItem.button.image setTemplate:(grayIcon ? YES : NO)];
        statusItem.button.alternateImage = [NSImage imageNamed:@"StatusHighlightedEng"];
    }
    NSInteger intInputType = [[NSUserDefaults standardUserDefaults] integerForKey:@"InputType"];
    [mnuTelex setState:NSControlStateValueOff];
    [mnuVNI setState:NSControlStateValueOff];
    [mnuSimpleTelex1 setState:NSControlStateValueOff];
    [mnuSimpleTelex2 setState:NSControlStateValueOff];
    if (intInputType == 0) {
        [mnuTelex setState:NSControlStateValueOn];
    } else if (intInputType == 1) {
        [mnuVNI setState:NSControlStateValueOn];
    } else if (intInputType == 2) {
        [mnuSimpleTelex1 setState:NSControlStateValueOn];
    } else if (intInputType == 3) {
        [mnuSimpleTelex2 setState:NSControlStateValueOn];
    }
    vInputType = (int)intInputType;
    
    NSInteger intSwitchKeyStatus = [[NSUserDefaults standardUserDefaults] integerForKey:@"SwitchKeyStatus"];
    vSwitchKeyStatus = (int)intSwitchKeyStatus;
    if (vSwitchKeyStatus == 0)
        vSwitchKeyStatus = DEFAULT_SWITCH_STATUS;
    
    NSInteger intCode = [[NSUserDefaults standardUserDefaults] integerForKey:@"CodeTable"];
    [mnuUnicode setState:NSControlStateValueOff];
    [mnuTCVN setState:NSControlStateValueOff];
    [mnuVNIWindows setState:NSControlStateValueOff];
    [mnuUnicodeComposite setState:NSControlStateValueOff];
    [mnuVietnameseLocaleCP1258 setState:NSControlStateValueOff];
    if (intCode == 0) {
        [mnuUnicode setState:NSControlStateValueOn];
    } else if (intCode == 1) {
        [mnuTCVN setState:NSControlStateValueOn];
    } else if (intCode == 2) {
        [mnuVNIWindows setState:NSControlStateValueOn];
    } else if (intCode == 3) {
        [mnuUnicodeComposite setState:NSControlStateValueOn];
    } else if (intCode == 4) {
        [mnuVietnameseLocaleCP1258 setState:NSControlStateValueOn];
    }
    vCodeTable = (int)intCode;
    
    //
    NSInteger intRunOnStartup = [[NSUserDefaults standardUserDefaults] integerForKey:@"RunOnStartup"];
    [self setRunOnStartup:intRunOnStartup ? YES : NO];

}

-(void)setInputLanguage:(int)language remember:(BOOL)remember {
    vLanguage = language;
    if (remember) {
        [[NSUserDefaults standardUserDefaults] setInteger:language forKey:@"InputMethod"];
    }
    [self fillData];
    [OKControlPanel.shared reload];
    [OKSecureInputFallback.shared reconcile];
}

#pragma mark -StatusBar menu action
- (void)onInputMethodSelected {
    [self setInputLanguage:!vLanguage remember:!HasTemporaryInputLanguage()];
    OnInputMethodChanged();
}

- (void)showLanguageSwitchHUD {
    [self showLanguageSwitchHUDWhileHeld:NO];
}

- (void)showLanguageSwitchHUDWhileHeld:(BOOL)whileHeld {
    if (![[NSUserDefaults standardUserDefaults] boolForKey:@"ShowLanguageSwitchHUD"]) {
        return;
    }
    if (!_languageSwitchHUD) {
        _languageSwitchHUD = [[OKLanguageHUD alloc] init];
    }
    [_languageSwitchHUD showVietnamese:vLanguage == 1 whileHeld:whileHeld];
}

- (void)beginLanguageSwitchPreviewAfter:(NSTimeInterval)delay {
    if (![[NSUserDefaults standardUserDefaults] boolForKey:@"ShowLanguageSwitchHUD"]) {
        return;
    }
    [_languagePreviewTimer invalidate];
    _languagePreviewTimer = [NSTimer timerWithTimeInterval:delay
                                                  target:self selector:@selector(showLanguageSwitchPreview:)
                                                userInfo:nil repeats:NO];
    [NSRunLoop.mainRunLoop addTimer:_languagePreviewTimer forMode:NSRunLoopCommonModes];
}

- (void)showLanguageSwitchPreview:(NSTimer *)timer {
    _languagePreviewTimer = nil;
    if (vSwitchLanguageWithFn) {
        [self showLanguageSwitchHUDWhileHeld:YES];
    }
}

- (void)endLanguageSwitchPreview {
    [_languagePreviewTimer invalidate];
    _languagePreviewTimer = nil;
    [_languageSwitchHUD dismiss];
}

- (void)finishLanguageSwitchPreview {
    [_languagePreviewTimer invalidate];
    _languagePreviewTimer = nil;
    [_languageSwitchHUD finishPreviewWithVietnamese:vLanguage == 1];
}

- (void)onAppProfilesSelected {
    [OKControlPanel.shared showAppProfiles];
}

- (void)onInputTypeSelected:(id)sender {
    NSMenuItem *menuItem = (NSMenuItem*) sender;
    [self onInputTypeSelectedIndex:(int)menuItem.tag];
}

- (void)onInputTypeSelectedIndex:(int)index {
    [[NSUserDefaults standardUserDefaults] setInteger:index forKey:@"InputType"];
    vInputType = index;
    [self fillData];
    [OKControlPanel.shared reload];
    [OKSecureInputFallback.shared reconcile];
}

- (void)onCodeTableChanged:(int)index {
    [[NSUserDefaults standardUserDefaults] setInteger:index forKey:@"CodeTable"];
    vCodeTable = index;
    [self fillData];
    [OKControlPanel.shared reload];
    OnTableCodeChange();
}

- (void)onCodeSelected:(id)sender {
    NSMenuItem *menuItem = (NSMenuItem*) sender;
    [self onCodeTableChanged:(int)menuItem.tag];
}

-(void)onConvertTool {
    if (_convertWC == nil) {
        _convertWC = [[NSStoryboard storyboardWithName:@"Main" bundle:nil] instantiateControllerWithIdentifier:@"ConvertWindow"];
    }
    //[OpenKeyManager showDockIcon:YES];
    if ([_convertWC.window isVisible])
        return;
    [_convertWC.window makeKeyAndOrderFront:nil];
    [_convertWC.window setLevel:NSFloatingWindowLevel];
}

-(void)onQuickConvert {
    if ([OpenKeyManager quickConvert]) {
        if (!convertToolDontAlertWhenCompleted) {
            [OpenKeyManager showMessage: nil message:@"Chuyển mã thành công!" subMsg:@"Kết quả đã được lưu trong clipboard."];
        }
    } else {
        [OpenKeyManager showMessage: nil message:@"Không có dữ liệu trong clipboard!" subMsg:@"Hãy sao chép một đoạn text để chuyển đổi!"];
    }
}

-(void) onControlPanelSelected {
    [OKControlPanel.shared show];
}

-(void) onMacroSelected {
    if (_macroWC == nil) {
        _macroWC = [[NSStoryboard storyboardWithName:@"Main" bundle:nil] instantiateControllerWithIdentifier:@"MacroWindow"];
    }
    //[OpenKeyManager showDockIcon:YES];
    if ([_macroWC.window isVisible])
        return;
    
    [_macroWC.window makeKeyAndOrderFront:nil];
    [_macroWC.window setLevel:NSFloatingWindowLevel];
}

-(void) onAboutSelected {
    [OKControlPanel.shared showAbout];
}

#pragma mark -Short key event
-(void)onSwitchLanguage {
    [self onInputMethodSelected];
}

#pragma mark Reset OpenKey after mac computer awake
-(void)receiveWakeNote: (NSNotification*)note {
    [self refreshInputPermission];
}

-(void)receiveSleepNote: (NSNotification*)note {
    [self stopPermissionRetry];
    [self endLanguageSwitchPreview];
    [self stopObservingPasswordFields];
    [OpenKeyManager stopEventTap];
}

-(void)receiveActiveSpaceChanged: (NSNotification*)note {
    RequestNewSession();
}

-(void)keyboardLayoutChanged: (NSNotification*)note {
    OnKeyboardLayoutChanged();
}

-(void)activeAppChanged: (NSNotification*)note {
    [self applyProfilesForApplication:note.userInfo[NSWorkspaceApplicationKey]];
}

-(void)refreshActiveApp {
    [self applyProfilesForApplication:[NSWorkspace sharedWorkspace].frontmostApplication];
}

-(void)applyProfilesForApplication:(NSRunningApplication *)app {
    if (app && [OpenKeyManager isInited]) {
        if (_observedPasswordPID != app.processIdentifier) {
            [self stopObservingPasswordFields];
        }
        NSString *profileIdentifier = [OpenKeyManager profileIdentifierForApplication:app displayName:NULL];
        OnChromiumBrowserDetected([OpenKeyManager isChromiumBrowser:app] ? app.bundleIdentifier : nil);
        OnActiveAppChanged(profileIdentifier, app.bundleIdentifier ?: app.localizedName);
        if (app.processIdentifier != getpid() && !_observedPasswordApplication) {
            [self observePasswordFieldsInApplication:app.processIdentifier];
        }
    }
}

- (void)observePasswordFieldsInApplication:(pid_t)pid {
    _observedPasswordPID = pid;
    _observedPasswordApplication = AXUIElementCreateApplication(pid);
    AXUIElementSetMessagingTimeout(_observedPasswordApplication, 0.05f);
    if (AXObserverCreate(pid, passwordFieldFocusChanged, &_passwordFieldObserver) == kAXErrorSuccess) {
        void *context = (__bridge void *)self;
        AXObserverAddNotification(_passwordFieldObserver, _observedPasswordApplication,
                                  kAXFocusedUIElementChangedNotification, context);
        AXObserverAddNotification(_passwordFieldObserver, _observedPasswordApplication,
                                  kAXFocusedWindowChangedNotification, context);
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(_passwordFieldObserver), kCFRunLoopCommonModes);
    }
    [self refreshFocusedPasswordField];
}

- (void)refreshFocusedPasswordField {
    if (!_observedPasswordApplication) {
        return;
    }
    CFTypeRef focusedValue = NULL;
    AXError focusResult = AXUIElementCopyAttributeValue(_observedPasswordApplication, kAXFocusedUIElementAttribute, &focusedValue);
    __attribute__((objc_precise_lifetime)) id focused = CFBridgingRelease(focusedValue);
    if (focusResult == kAXErrorCannotComplete) {
        return;
    }
    AXUIElementRef passwordField = NULL;
    if (focused && CFGetTypeID((__bridge CFTypeRef)focused) == AXUIElementGetTypeID()) {
        AXUIElementRef element = (__bridge AXUIElementRef)focused;
        AXUIElementSetMessagingTimeout(element, 0.05f);
        CFTypeRef subroleValue = NULL;
        AXError result = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute, &subroleValue);
        id subrole = CFBridgingRelease(subroleValue);
        if (result == kAXErrorCannotComplete) {
            return;
        }
        if ([subrole isEqual:(__bridge NSString *)kAXSecureTextFieldSubrole]) {
            passwordField = element;
        }
    }

    if (passwordField && _focusedPasswordField && CFEqual(passwordField, _focusedPasswordField)) {
        return;
    }
    if (_focusedPasswordField) {
        CFRelease(_focusedPasswordField);
    }
    _focusedPasswordField = passwordField ? (AXUIElementRef)CFRetain(passwordField) : NULL;
    OnPasswordFieldChanged(passwordField != NULL);
}

- (void)stopObservingPasswordFields {
    if (_passwordFieldObserver) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(_passwordFieldObserver), kCFRunLoopCommonModes);
        CFRelease(_passwordFieldObserver);
        _passwordFieldObserver = NULL;
    }
    if (_observedPasswordApplication) {
        CFRelease(_observedPasswordApplication);
        _observedPasswordApplication = NULL;
    }
    if (_focusedPasswordField) {
        CFRelease(_focusedPasswordField);
        _focusedPasswordField = NULL;
        OnPasswordFieldChanged(NO);
    }
    _observedPasswordPID = 0;
}

-(void)registerSupportedNotification {
    [[[NSWorkspace sharedWorkspace] notificationCenter] addObserver: self
                                                           selector: @selector(receiveWakeNote:)
                                                               name: NSWorkspaceDidWakeNotification object: NULL];
    
    [[[NSWorkspace sharedWorkspace] notificationCenter] addObserver: self
                                                           selector: @selector(receiveSleepNote:)
                                                               name: NSWorkspaceWillSleepNotification object: NULL];
    
    [[[NSWorkspace sharedWorkspace] notificationCenter] addObserver: self
                                                           selector: @selector(receiveActiveSpaceChanged:)
                                                               name: NSWorkspaceActiveSpaceDidChangeNotification object: NULL];
    
    [[[NSWorkspace sharedWorkspace] notificationCenter] addObserver: self
                                                           selector: @selector(activeAppChanged:)
                                                               name: NSWorkspaceDidActivateApplicationNotification object: NULL];

    [[NSDistributedNotificationCenter defaultCenter] addObserver: self
                                                        selector: @selector(keyboardLayoutChanged:)
                                                            name: (__bridge NSString *)kTISNotifySelectedKeyboardInputSourceChanged
                                                          object: nil
                                              suspensionBehavior: NSNotificationSuspensionBehaviorDeliverImmediately];
}
@end
