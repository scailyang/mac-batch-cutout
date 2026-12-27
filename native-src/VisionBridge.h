#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>

@interface VisionBridge : NSObject
+ (NSImage * _Nullable)foregroundCutoutForImage:(NSImage * _Nonnull)image error:(NSError * _Nullable * _Nullable)error;
@end
