// Reddit tries its new features as experiments, on for some accounts. The options below read
// one of them as off, whatever Reddit answered for the account.

#import <Foundation/Foundation.h>

// The last launch closed before Reddit was up: every experiment stays Reddit's this time.
FOUNDATION_EXPORT BOOL PDTExperimentsHeldBack(void);

#if PRIMEDIT_DEBUG
// Each experiment, with how often Reddit read it and what it was told.
FOUNDATION_EXPORT NSString *PDTExperimentsText(void);
#endif
