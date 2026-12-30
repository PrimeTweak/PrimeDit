// Compatibility: what every option was seen doing on this version of Reddit, the
// check that finds out and the stethoscope that opens it. Everything but the
// option list compiles out in release.

#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, PDTCompatOption) {
    PDTCompatOptionNone = -1,
    PDTCompatPromoted,
    PDTCompatRecommended,
    PDTCompatNSFW,
    PDTCompatSpoilers,
    PDTCompatCommunityRecs,
    PDTCompatSuggestionCards,
    PDTCompatAIAnswers,
    PDTCompatVisitedPosts,
    PDTCompatKeywords,
    PDTCompatSubreddits,
    PDTCompatMutedUsers,
    PDTCompatAwards,
    PDTCompatCounts,
    PDTCompatAutoMod,
    PDTCompatRemovedComments,
    PDTCompatChatTab,
    PDTCompatGamesTab,
    PDTCompatLaunchTab,
    PDTCompatHoldYou,
    PDTCompatKeepTabBar,
    PDTCompatKeepHomeFeed,
    PDTCompatConfirmHomeRefresh,
    PDTCompatConfirmPullRefresh,
    PDTCompatNags,
    PDTCompatThreadLines,
    PDTCompatLeftMenu,
    PDTCompatBackup,
    PDTCompatSettingsButton,
    PDTCompatShopping,
    PDTCompatGameCards,
    PDTCompatHomeTabs,
    PDTCompatOptionCount,
};

#if PRIMEDIT_DEBUG

#import <UIKit/UIKit.h>

// Record activity is on: the stethoscope shows and every event is logged.
FOUNDATION_EXPORT BOOL PDTCompatRecording;

// The name an option's proofs are kept under.
FOUNDATION_EXPORT NSString *PDTCompatProof(PDTCompatOption option);

// The option changed something (acted), or is off and met something it would
// have changed (ready). Either one proves that its hooks still reach Reddit.
FOUNDATION_EXPORT void PDTCompatNote(PDTCompatOption option, BOOL acted);
// Something the option needs failed; it stays broken until the check passes again.
FOUNDATION_EXPORT void PDTCompatFail(PDTCompatOption option, NSString *detail);
FOUNDATION_EXPORT void PDTCompatPass(PDTCompatOption option);

// The places an option acts in when it has several, as the report names them; empty otherwise.
FOUNDATION_EXPORT NSArray<NSString *> *PDTCompatPaths(PDTCompatOption option);
FOUNDATION_EXPORT NSString *PDTCompatPathProof(PDTCompatOption option, NSString *path);
// Reddit came through one of these places, whatever the option says. It never proves
// the option; a place that is not in the list is ignored.
FOUNDATION_EXPORT void PDTCompatNotePath(PDTCompatOption option, NSString *path);

// One line of the Record activity log.
FOUNDATION_EXPORT void PDTCompatLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
FOUNDATION_EXPORT NSString *PDTCompatLogText(void);

// What came back from Reddit's servers, for the Reddit data rows and the check.
FOUNDATION_EXPORT void PDTCompatRecordResponse(NSString *operation);
FOUNDATION_EXPORT NSUInteger PDTCompatResponseCount(NSArray<NSString *> *operations);
FOUNDATION_EXPORT NSString *PDTCompatResponsesText(void);
// Feed card types that no filter knows, for the copied report.
FOUNDATION_EXPORT void PDTCompatRecordFeedUnit(NSString *typeName);
FOUNDATION_EXPORT NSString *PDTCompatFeedUnitsText(void);
// A field a filter relies on, present or missing on one post or comment.
FOUNDATION_EXPORT void PDTCompatRecordField(PDTCompatOption option, NSString *field, BOOL present);
// The same, for a field every answer of its kind carries: one answer settles it.
FOUNDATION_EXPORT void PDTCompatRecordFieldNow(PDTCompatOption option, BOOL present, NSString *missing);
// Whether the account's tab bar had the tab an option acts on, when Reddit built it.
FOUNDATION_EXPORT void PDTCompatRecordTab(PDTCompatOption option, BOOL present);
FOUNDATION_EXPORT NSNumber *PDTCompatTabSeen(PDTCompatOption option);

// The post with the most comments seen in a feed, which the check opens.
FOUNDATION_EXPORT void PDTCompatNotePost(NSString *permalink, NSInteger comments);
FOUNDATION_EXPORT NSString *PDTCompatBestPost(void);

// Opens the Compatibility page over whatever shows.
FOUNDATION_EXPORT void PDTCompatOpenPage(void);

// The page, built by the settings.
@interface PDTCompatibilityViewController : UITableViewController
@end

// What the check reads on screen, from the options that draw there: the thread
// lines of the comments on screen, and the sections of the last menu shown.
FOUNDATION_EXPORT NSString *PDTCompatCheckThreadLines(void);
FOUNDATION_EXPORT NSString *PDTCompatLeftMenuSeen(void);

#define PDTCOMPAT_ACTED(option, ...)                                                                  \
    do {                                                                                              \
        PDTCompatNote((option), YES);                                                                 \
        if (PDTCompatRecording)                                                                       \
            PDTCompatLog(@"%@: %@", PDTCompatProof(option), [NSString stringWithFormat:__VA_ARGS__]); \
    } while (0)
#define PDTCOMPAT_READY(option) PDTCompatNote((option), NO)
#define PDTCOMPAT_ACTED_ON(option, path, ...)  \
    do {                                       \
        PDTCompatNotePath((option), (path));   \
        PDTCOMPAT_ACTED((option), __VA_ARGS__); \
    } while (0)
#define PDTCOMPAT_READY_ON(option, path)     \
    do {                                     \
        PDTCompatNotePath((option), (path)); \
        PDTCompatNote((option), NO);         \
    } while (0)
#define PDTCOMPAT_REACHED(option, path) PDTCompatNotePath((option), (path))
#define PDTCOMPAT_FAIL(option, ...) PDTCompatFail((option), [NSString stringWithFormat:__VA_ARGS__])
#define PDTCOMPAT_PASS(option) PDTCompatPass(option)
#define PDTCOMPAT_RESPONSE(operation) PDTCompatRecordResponse(operation)

#else

#define PDTCOMPAT_ACTED(option, ...) \
    do {                             \
    } while (0)
#define PDTCOMPAT_READY(option) \
    do {                        \
    } while (0)
#define PDTCOMPAT_ACTED_ON(option, path, ...) \
    do {                                      \
    } while (0)
#define PDTCOMPAT_READY_ON(option, path) \
    do {                                 \
    } while (0)
#define PDTCOMPAT_REACHED(option, path) \
    do {                                \
    } while (0)
#define PDTCOMPAT_FAIL(option, ...) \
    do {                            \
    } while (0)
#define PDTCOMPAT_PASS(option) \
    do {                       \
    } while (0)
#define PDTCOMPAT_RESPONSE(operation) \
    do {                              \
    } while (0)

#endif
