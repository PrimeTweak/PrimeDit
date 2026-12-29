// What each option was seen doing on this version of Reddit, kept between
// launches. A new version starts over; a new build of PrimeDit forgets only
// the options whose code changed.

#import <Foundation/Foundation.h>

#if PRIMEDIT_DEBUG

typedef NS_ENUM(NSInteger, PDTProofKind) {
    PDTProofAsked,  // Reddit reached the hook.
    PDTProofReady,  // The option is off and would have changed something.
    PDTProofActed,  // The option changed something.
};

FOUNDATION_EXPORT void PDTProofNote(PDTProofKind kind, NSString *name);
FOUNDATION_EXPORT void PDTProofFail(NSString *name, NSString *detail);
// Takes a failure back once the same check passes again.
FOUNDATION_EXPORT void PDTProofUnfail(NSString *name);
FOUNDATION_EXPORT NSUInteger PDTProofCount(PDTProofKind kind, NSArray<NSString *> *names);
FOUNDATION_EXPORT NSString *PDTProofFailure(NSArray<NSString *> *names);

// Whether one of these source files changed since the proofs were recorded.
FOUNDATION_EXPORT BOOL PDTProofSourcesChanged(NSArray<NSString *> *files);
FOUNDATION_EXPORT void PDTProofForget(BOOL (^matches)(NSString *name));

// What the last check met on a screen: empty when it opened, the reason when it
// did not, nil when it was not checked yet.
FOUNDATION_EXPORT void PDTProofSetScreen(NSString *screen, NSString *outcome);
FOUNDATION_EXPORT NSString *PDTProofScreen(NSString *screen);

// The lines of the last check, for the copied report.
FOUNDATION_EXPORT void PDTProofSetJournal(NSArray<NSString *> *lines);
FOUNDATION_EXPORT NSArray<NSString *> *PDTProofJournal(void);

// Whether this version of Reddit still waits for its first full check.
FOUNDATION_EXPORT BOOL PDTProofCheckIsDue(void);
FOUNDATION_EXPORT void PDTProofCheckDone(void);

// When the counting started, on this version or on this build of PrimeDit.
FOUNDATION_EXPORT NSDate *PDTProofSince(BOOL build);
// Every count by name, for the copied report.
FOUNDATION_EXPORT NSString *PDTProofCountsText(void);
FOUNDATION_EXPORT void PDTProofSave(void);
FOUNDATION_EXPORT void PDTProofClear(void);

#endif
