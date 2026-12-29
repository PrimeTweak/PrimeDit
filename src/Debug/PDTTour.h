// The Compatibility check: opens Reddit's screens one after the other so each
// option meets what it changes. It opens a post and the menu, posts nothing,
// and stops at any time.

#import <Foundation/Foundation.h>

#if PRIMEDIT_DEBUG

// Opens every screen, or only those with something left to prove.
FOUNDATION_EXPORT void PDTTourStart(BOOL everything);
// How many screens that is, and how long it takes, as in "5 screens, about 30 s".
FOUNDATION_EXPORT NSUInteger PDTTourScreens(BOOL everything);
FOUNDATION_EXPORT NSString *PDTTourLength(BOOL everything);

// Runs a full check once Reddit opens again.
FOUNDATION_EXPORT void PDTTourSchedule(void);

// At launch: runs the check that was asked for, or offers one on a new version.
FOUNDATION_EXPORT void PDTTourArm(void);

#endif
