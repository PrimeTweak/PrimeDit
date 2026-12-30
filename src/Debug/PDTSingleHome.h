// Reddit's single Home feed, from before For You and Following. A trial in Debug builds.

#import <Foundation/Foundation.h>

#if PRIMEDIT_DEBUG

// Whether Reddit's switch between the two Homes was found, and how often Reddit read it.
FOUNDATION_EXPORT NSString *PDTSingleHomeText(void);

#endif
