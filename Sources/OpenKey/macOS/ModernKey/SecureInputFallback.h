//
//  SecureInputFallback.h
//  OpenKey
//
//  While an app holds Secure Input, macOS delivers keys to no event tap, so OpenKey types nothing,
//  and no third-party input method gets them either. Apple's own Vietnamese input method still
//  does. While Secure Input is on, OpenKey's language picks the keyboard: Apple's Vietnamese input
//  mode matching OpenKey's input type (Telex, VNI, Simple Telex) for Vietnamese, the previous
//  keyboard (ABC) for English. Switching between them with ⌃Space or 🌐 switches OpenKey too, since
//  OpenKey's own shortcut cannot reach it then. When Secure Input ends, the previous keyboard
//  comes back.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 1 (default): fall back to Apple's Vietnamese input method while Secure Input is on. 0: never.
extern NSString * const OKSecureInputFallbackKey;

@interface OKSecureInputFallback : NSObject

@property (class, readonly) OKSecureInputFallback *shared;

/// True while Apple's Vietnamese input method types in OpenKey's place.
@property (readonly) BOOL active;

/// Starts following Secure Input. Gives the keyboard back if OpenKey quit while it had switched.
- (void)start;
/// Gives the previous keyboard back. Called when OpenKey quits.
- (void)stop;
/// Applies a change of language, input type or the preference at once.
- (void)reconcile;

@end

NS_ASSUME_NONNULL_END
