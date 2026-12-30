// Measurements for the options still to build, read in the copied report of Debug builds:
// what Home's feeds hold, the experiments behind them, and the screens and views Reddit
// puts up. Removed once those options are built.

#import <UIKit/UIKit.h>

#if PRIMEDIT_DEBUG

// Reddit's answers before any filter: every one as it arrives, then the ones the filter reads.
FOUNDATION_EXPORT void PDTProbeIgnoredAnswer(NSString *operation, NSString *body, NSData *data);
FOUNDATION_EXPORT void PDTProbeAnswer(NSString *operation, NSString *body, NSDictionary *json);

// Writes down the tabs Home's bar shows in that window.
FOUNDATION_EXPORT void PDTProbeNoteHome(UIWindow *window);

FOUNDATION_EXPORT NSString *PDTProbeReport(void);

#endif
