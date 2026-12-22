// Temporary Mac-check helper: a 2x virtual screen for a CI Mac that only has a 1x one, so the app
// paints at Retina resolution as it does on a real Mac. Runs until killed.
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
@interface CGVirtualDisplayDescriptor : NSObject
@property(retain, nonatomic) dispatch_queue_t queue;
@property(retain, nonatomic) NSString *name;
@property(nonatomic) unsigned int maxPixelsHigh, maxPixelsWide, productID, vendorID, serialNum;
@property(nonatomic) CGSize sizeInMillimeters;
@end
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)w height:(unsigned int)h refreshRate:(double)r;
@end
@interface CGVirtualDisplaySettings : NSObject
@property(retain, nonatomic) NSArray *modes;
@property(nonatomic) unsigned int hiDPI;
@end
@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)d;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)s;
@property(readonly, nonatomic) unsigned int displayID;
@end
int main(void) {
    @autoreleasepool {
        CGVirtualDisplayDescriptor *d = [NSClassFromString(@"CGVirtualDisplayDescriptor") new];
        if (!d) { printf("VDISPLAY unavailable\n"); return 1; }
        d.queue = dispatch_get_main_queue();
        d.name = @"CI Retina";
        d.maxPixelsWide = 3024; d.maxPixelsHigh = 1964;
        d.sizeInMillimeters = CGSizeMake(301, 195);
        d.productID = 0x1234; d.vendorID = 0x3456; d.serialNum = 1;
        CGVirtualDisplay *v = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:d];
        CGVirtualDisplaySettings *s = [NSClassFromString(@"CGVirtualDisplaySettings") new];
        s.hiDPI = 1;
        s.modes = @[[[NSClassFromString(@"CGVirtualDisplayMode") alloc] initWithWidth:1512 height:982 refreshRate:60]];
        BOOL ok = [v applySettings:s];
        CGDirectDisplayID id = v.displayID, old = CGMainDisplayID();
        printf("VDISPLAY id=%u applied=%d\n", id, ok);
        if (!ok || id == 0) return 1;
        [NSThread sleepForTimeInterval:1.5];
        CGDisplayConfigRef c;
        CGBeginDisplayConfiguration(&c);
        CGConfigureDisplayOrigin(c, id, 0, 0);
        CGConfigureDisplayOrigin(c, old, 1512, 0);
        printf("VDISPLAY made main result=%d\n", CGCompleteDisplayConfiguration(c, kCGConfigureForSession));
        fflush(stdout);
        [[NSRunLoop mainRunLoop] run];
    }
}
