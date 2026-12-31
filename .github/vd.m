// Temporary: a virtual Retina display, so window captures come out at 2x.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
@interface CGVirtualDisplayDescriptor : NSObject
@property(retain) dispatch_queue_t queue;
@property(retain) NSString *name;
@property unsigned int maxPixelsWide, maxPixelsHigh, serialNum, productID, vendorID;
@property CGSize sizeInMillimeters;
@end
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned)w height:(unsigned)h refreshRate:(double)r;
@end
@interface CGVirtualDisplaySettings : NSObject
@property unsigned int hiDPI;
@property(retain) NSArray *modes;
@end
@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)d;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)s;
@property(readonly) unsigned int displayID;
@end
int main(void) { @autoreleasepool {
  setbuf(stdout, NULL);
  CGVirtualDisplayDescriptor *d = [NSClassFromString(@"CGVirtualDisplayDescriptor") new];
  d.queue = dispatch_get_main_queue(); d.name = @"Capture"; d.maxPixelsWide = 3840; d.maxPixelsHigh = 2160;
  d.sizeInMillimeters = CGSizeMake(600, 340); d.serialNum = 1; d.productID = 0x1234; d.vendorID = 0x3456;
  CGVirtualDisplay *v = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:d];
  CGVirtualDisplaySettings *s = [NSClassFromString(@"CGVirtualDisplaySettings") new];
  Class M = NSClassFromString(@"CGVirtualDisplayMode");
  s.hiDPI = 1;
  s.modes = @[[[M alloc] initWithWidth:3840 height:2160 refreshRate:60], [[M alloc] initWithWidth:1920 height:1080 refreshRate:60]];
  printf("apply %d id %u\n", [v applySettings:s], v.displayID);
  sleep(1);
  NSArray *modes = CFBridgingRelease(CGDisplayCopyAllDisplayModes(v.displayID,
    (__bridge CFDictionaryRef)@{(__bridge id)kCGDisplayShowDuplicateLowResolutionModes: @YES}));
  CGDisplayModeRef pick = NULL;
  for (id m in modes) { CGDisplayModeRef r = (__bridge CGDisplayModeRef)m;
    printf("mode %zux%zu px %zux%zu\n", CGDisplayModeGetWidth(r), CGDisplayModeGetHeight(r), CGDisplayModeGetPixelWidth(r), CGDisplayModeGetPixelHeight(r));
    if (CGDisplayModeGetWidth(r) == 1920 && CGDisplayModeGetPixelWidth(r) == 3840) pick = r; }
  CGDirectDisplayID old = CGMainDisplayID();
  CGDisplayConfigRef c; CGBeginDisplayConfiguration(&c);
  if (pick) CGConfigureDisplayWithDisplayMode(c, v.displayID, pick, NULL);
  CGConfigureDisplayOrigin(c, v.displayID, 0, 0);
  if (old != v.displayID) CGConfigureDisplayOrigin(c, old, 1920, 0);
  printf("configure %d\n", CGCompleteDisplayConfiguration(c, kCGConfigureForSession));
  dispatch_main();
} }
