// While Record activity is on, writes down each screen of Reddit the first time
// it shows, with every view on it. The copied report carries the result.

#import <UIKit/UIKit.h>
#import "PDTCompatibility.h"

#if PRIMEDIT_DEBUG

static const NSInteger kPDTDeepest = 14;
static const NSInteger kPDTMostViews = 400;

static void PDTLogView(UIView *view, NSInteger depth, NSInteger *count) {
    if (depth > kPDTDeepest || *count > kPDTMostViews) return;
    (*count)++;

    NSString *text = @"";
    if ([view isKindOfClass:UILabel.class]) {
        text = [NSString stringWithFormat:@"  \"%@\"", ((UILabel *)view).text ?: @""];
    } else if ([view isKindOfClass:UIButton.class]) {
        text = [NSString stringWithFormat:@"  \"%@\"", [(UIButton *)view titleForState:UIControlStateNormal] ?: @""];
    }
    if (view.accessibilityLabel.length > 0)
        text = [text stringByAppendingFormat:@"  a11y=\"%@\"", view.accessibilityLabel];

    CGRect frame = view.frame;
    PDTCompatLog(@"%@%@ (%.0f,%.0f %.0fx%.0f)%@%@",
                 [@"" stringByPaddingToLength:(NSUInteger)depth * 2 withString:@" " startingAtIndex:0],
                 NSStringFromClass(view.class), frame.origin.x, frame.origin.y, frame.size.width, frame.size.height,
                 view.hidden ? @" HIDDEN" : @"", text);
    for (UIView *child in view.subviews) PDTLogView(child, depth + 1, count);
}

// The tweak's own screens and the plain containers of iOS are left out.
static BOOL PDTIsWorthLogging(NSString *name) {
    if ([name hasPrefix:@"PDT"]) return NO;
    return ![@[ @"UINavigationController", @"UITabBarController", @"UIInputWindowController" ] containsObject:name];
}

%hook UIViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    if (!PDTCompatRecording) return;

    static NSMutableSet<NSString *> *seen = nil;
    if (seen == nil) seen = [NSMutableSet set];
    NSString *name = NSStringFromClass(self.class);
    if (!PDTIsWorthLogging(name) || [seen containsObject:name]) return;
    [seen addObject:name];

    PDTCompatLog(@"=== %@ ===", name);
    NSInteger count = 0;
    UIView *view = self.viewIfLoaded;
    if (view != nil) PDTLogView(view, 1, &count);
}

%end

%ctor {
    %init;
}

#endif
