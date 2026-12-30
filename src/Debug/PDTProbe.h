// What Reddit does behind the options, read in the copied report of Debug builds: Home's
// requests, the experiments of the account, and the screens and views Reddit puts up.

#import <UIKit/UIKit.h>

#if PRIMEDIT_DEBUG

// Reddit's answers before any filter: every one as it arrives, then the name of those the filters read.
FOUNDATION_EXPORT void PDTProbeIgnoredAnswer(NSString *operation, NSString *body, NSData *data);
FOUNDATION_EXPORT void PDTProbeAnswer(NSString *operation);

// How long Reddit is away, on this account, before it reloads its feeds.
FOUNDATION_EXPORT NSTimeInterval PDTProbeReloadDelay(void);

// Writes down the tabs Home's bar shows in that window.
FOUNDATION_EXPORT void PDTProbeNoteHome(UIWindow *window);

FOUNDATION_EXPORT NSString *PDTProbeReport(void);

#endif
