#import <AppKit/AppKit.h>

@interface AppController : NSObject {
    NSWindow *window;
    NSTextField *status, *detail;
    NSString *project;
}
- (void)send:(id)sender;
- (void)exportWidget:(id)sender;
@end
