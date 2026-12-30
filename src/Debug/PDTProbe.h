// Measurements for the options still to build, read in the copied report of Debug builds:
// what Home's feeds hold, the experiments behind Home's bar, the counts in Reddit's answers,
// and the screens and views Reddit puts up. Removed once those options are built.

#import <UIKit/UIKit.h>

#if PRIMEDIT_DEBUG

// Reddit's answers before any filter: every one as it arrives, then the ones the filter reads.
FOUNDATION_EXPORT void PDTProbeIgnoredAnswer(NSString *operation, NSString *body, NSData *data);
FOUNDATION_EXPORT void PDTProbeAnswer(NSString *operation, NSString *body, NSDictionary *json);

// Home's top bar: the names it shows, and a tap on one of them as a person would; nil when
// nothing by that name was found.
FOUNDATION_EXPORT NSString *PDTProbeHomeBar(UIView *root);
FOUNDATION_EXPORT NSString *PDTProbeTapHomeTab(UIView *root, NSString *name);

// The feed answer that came last, and a line the check writes about Home's tabs.
FOUNDATION_EXPORT NSString *PDTProbeLastFeed(void);
FOUNDATION_EXPORT void PDTProbeNoteHomeTabs(NSString *line);
FOUNDATION_EXPORT BOOL PDTProbeHomeTabsDone(void);

FOUNDATION_EXPORT NSString *PDTProbeReport(void);

#endif
