#import "PDTExperiments.h"
#import "PDTCompatibility.h"
#import "PDTHomeFeed.h"
#import "PDTPreferences.h"
#import "fishhook/fishhook.h"
#import <stdatomic.h>

// Reddit 2026.50 reads each experiment through one function of its framework, which gives the
// name it asks about. Under a name nobody knows, Reddit falls back on its default: off.

// An experiment with several answers, the way Swift returns one: its name in two words, then them.
typedef struct {
    uint64_t name[2];
    void *answers;
} PDTVariants;
typedef __attribute__((swiftcall)) PDTVariants (*PDTVariantsReader)(void);

// An experiment that is on or off, as Reddit stores it: its name, then the answer for on.
typedef struct {
    uint64_t name[2];
    uint64_t answer[2];
} PDTSwitch;
typedef const PDTSwitch *(*PDTSwitchReader)(void);

// Set while Reddit launches. Still set at the next launch, Reddit closed too soon, maybe because
// of an experiment read as off.
static NSString *const kPDTLaunchKey = @"primedit_single_home_launching";
static const NSTimeInterval kPDTLaunched = 3.0;
static BOOL gHeldBack;

BOOL PDTExperimentsHeldBack(void) {
    return gHeldBack;
}

// A short Swift string: up to 15 letters, then a byte with a mark and their count.
static void PDTUnknownName(uint64_t name[2]) {
    char letters[16] = "primedit_off";
    letters[15] = (char)(0xE0 | strlen(letters));
    memcpy(name, letters, sizeof(letters));
}

#if PRIMEDIT_DEBUG
#define PDT_COUNT_READ(which, off)           \
    do {                                     \
        atomic_fetch_add(&reads_##which, 1); \
        atomic_store(&off_##which, (off));   \
    } while (0)
#define PDT_COUNTERS(which)           \
    static atomic_uint reads_##which; \
    static atomic_bool off_##which;
#else
#define PDT_COUNT_READ(which, off) \
    do {                           \
    } while (0)
#define PDT_COUNTERS(which)
#endif

#define PDT_VARIANTS(which, isOff)                                     \
    PDT_COUNTERS(which)                                                \
    static PDTVariantsReader orig_##which;                             \
    static __attribute__((swiftcall)) PDTVariants read_##which(void) { \
        PDTVariants experiment = orig_##which();                       \
        BOOL off = (isOff);                                            \
        PDT_COUNT_READ(which, off);                                    \
        if (off) PDTUnknownName(experiment.name);                      \
        return experiment;                                             \
    }

#define PDT_SWITCH(which, isOff)                      \
    PDT_COUNTERS(which)                               \
    static PDTSwitchReader orig_##which;              \
    static const PDTSwitch *read_##which(void) {      \
        static PDTSwitch renamed;                     \
        static dispatch_once_t once;                  \
        const PDTSwitch *experiment = orig_##which(); \
        dispatch_once(&once, ^{                       \
            renamed = *experiment;                    \
            PDTUnknownName(renamed.name);             \
        });                                           \
        BOOL off = (isOff);                           \
        PDT_COUNT_READ(which, off);                   \
        return off ? &renamed : experiment;           \
    }

#pragma mark - Home

static BOOL PDTOneFeed(void) {
    BOOL one = PDTHomeIsOneFeed();
    if (one) {
        PDTCOMPAT_REACHED(PDTCompatHomeTabs, @"one feed");
    } else {
        PDTCOMPAT_READY_ON(PDTCompatHomeTabs, @"one feed");
    }
    return one;
}

// For You and Following as two feeds of Home.
PDT_VARIANTS(forYouFollowing, PDTOneFeed())
// Home's first page sent in parts, which reach Reddit without passing by the filters.
PDT_VARIANTS(homeInParts, YES)
// Home opened on a page kept from before, wrong once Home changed between one feed and two.
PDT_VARIANTS(homeKeptPage, PDTHomeChangedFeeds())

#pragma mark - Share nudges

static BOOL PDTNoShareNudges(void) {
    PDTCOMPAT_REACHED(PDTCompatNags, @"share nudges");
    return [NSUserDefaults.standardUserDefaults boolForKey:kPrimeDitHideNags];
}

// The offers to share a post after saving it, after posting it, and after an upvote on its page.
PDT_SWITCH(shareAfterSaving, PDTNoShareNudges())
PDT_SWITCH(shareAfterPosting, PDTNoShareNudges())
PDT_SWITCH(shareAfterUpvoting, PDTNoShareNudges())

#pragma mark - Start

#define PDT_READER(symbol, name) {symbol, (void *)read_##name, (void **)&orig_##name}
#define PDT_FEED_READER "$s19ExperimentKit_Types012MultiVariantA0P04FeedB12_ExperimentsAA0deA4TypeVyAD"
#define PDT_SHARE_READER "$s19ExperimentKit_Types13SingleVariantV19Sharing_ExperimentsE"

__attribute__((constructor)) static void PDTExperimentsStart(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    gHeldBack = [defaults boolForKey:kPDTLaunchKey];
    [defaults setBool:!gHeldBack forKey:kPDTLaunchKey];
    if (gHeldBack) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kPDTLaunched * NSEC_PER_SEC)), dispatch_get_main_queue(),
                   ^{ [defaults removeObjectForKey:kPDTLaunchKey]; });
    struct rebinding readers[] = {
        PDT_READER(PDT_FEED_READER "23ForYouFollowingVariantsOGRszrlE03forjK0AIvgZ", forYouFollowing),
        PDT_READER(PDT_FEED_READER "04HomeF18DeferQueryVariantsOGRszrlE04homefjK0AIvgZ", homeInParts),
        PDT_READER(PDT_FEED_READER "04HomeF26CachePrefetchInfraVariantsOGRszrlE04homefjkL0AIvgZ", homeKeptPage),
        PDT_READER(PDT_SHARE_READER "14shareNudgeSaveACvau", shareAfterSaving),
        PDT_READER(PDT_SHARE_READER "22shareNudgePostCreationACvau", shareAfterPosting),
        PDT_READER(PDT_SHARE_READER "16shareNudgeV2GateACvau", shareAfterUpvoting),
    };
    rebind_symbols(readers, sizeof(readers) / sizeof(readers[0]));
}

#if PRIMEDIT_DEBUG
#define PDT_READ_TEXT(name, title)                                                                         \
    [NSString stringWithFormat:@"%@: %@", title,                                                           \
                               !orig_##name            ? @"not found in Reddit"                            \
                               : atomic_load(&reads_##name) == 0 ? @"not read yet"                         \
                                                       : [NSString stringWithFormat:@"read %u times, %@",  \
                                                                                    atomic_load(&reads_##name), \
                                                                                    atomic_load(&off_##name)    \
                                                                                        ? @"told off"           \
                                                                                        : @"left to Reddit"]]

NSString *PDTExperimentsText(void) {
    if (gHeldBack) return @"left to Reddit: the last launch closed too soon";
    return [@[
        PDT_READ_TEXT(forYouFollowing, @"For You and Following"), PDT_READ_TEXT(homeInParts, @"Home in parts"),
        PDT_READ_TEXT(homeKeptPage, @"Home from a kept page"), PDT_READ_TEXT(shareAfterSaving, @"share after saving"),
        PDT_READ_TEXT(shareAfterPosting, @"share after posting"),
        PDT_READ_TEXT(shareAfterUpvoting, @"share after an upvote")
    ] componentsJoinedByString:@"\n"];
}
#endif
