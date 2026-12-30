#import "PDTExperiments.h"
#import "PDTCompatibility.h"
#import "PDTHomeFeed.h"
#import "PDTPreferences.h"
#import "fishhook/fishhook.h"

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

// An experiment behind a question of Reddit's own, which also says whether the answer counts.
typedef __attribute__((swiftcall)) bool (*PDTQuestionReader)(bool counts,
                                                             __attribute__((swift_context)) void *manager);

// Set while Reddit launches. Still set at the next launch, Reddit closed too soon, maybe because
// of an experiment read as off.
static NSString *const kPDTLaunchKey = @"primedit_launching";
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

// The first two kinds of reader give a name nobody knows while their experiment is to read as off;
// the third answers no.
#define PDT_VARIANTS(which, isOff)                                     \
    static PDTVariantsReader orig_##which;                             \
    static __attribute__((swiftcall)) PDTVariants read_##which(void) { \
        PDTVariants experiment = orig_##which();                       \
        if (isOff) PDTUnknownName(experiment.name);                    \
        return experiment;                                             \
    }

#define PDT_SWITCH(which, isOff)                      \
    static PDTSwitchReader orig_##which;              \
    static const PDTSwitch *read_##which(void) {      \
        static PDTSwitch renamed;                     \
        static dispatch_once_t once;                  \
        const PDTSwitch *experiment = orig_##which(); \
        dispatch_once(&once, ^{                       \
            renamed = *experiment;                    \
            PDTUnknownName(renamed.name);             \
        });                                           \
        return (isOff) ? &renamed : experiment;       \
    }

#define PDT_QUESTION(which, isOff)                                                                              \
    static PDTQuestionReader orig_##which;                                                                      \
    static __attribute__((swiftcall)) bool read_##which(bool counts,                                            \
                                                        __attribute__((swift_context)) void *manager) {         \
        return (isOff) ? false : orig_##which(counts, manager);                                                 \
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

#pragma mark - Notification prompts

static BOOL PDTNoPrompts(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:kPrimeDitHideNags];
}

// Prompts about notifications that Reddit's servers call for, before iOS was asked and after a no.
// Without them, Reddit goes by the date of its last prompt, which PDTInterface.x answers.
PDT_QUESTION(serverPrompts, PDTNoPrompts())
PDT_QUESTION(serverReminders, PDTNoPrompts())

#pragma mark - Start

#define PDT_READER(symbol, name) {symbol, (void *)read_##name, (void **)&orig_##name}
#define PDT_FEED_READER "$s19ExperimentKit_Types012MultiVariantA0P04FeedB12_ExperimentsAA0deA4TypeVyAD"
#define PDT_SHARE_READER "$s19ExperimentKit_Types13SingleVariantV19Sharing_ExperimentsE"
#define PDT_PROMPT_READER "$s014ExperimentKit_A10Management0A7ManagerC25Notifications_ExperimentsE"

#if PRIMEDIT_DEBUG
// An experiment without its reader is out of reach, and so is what an option does with it.
static void PDTCheckReaders(void) {
    if (!orig_forYouFollowing || !orig_homeInParts || !orig_homeKeptPage)
        PDTCOMPAT_FAIL(PDTCompatHomeTabs, @"Reddit\u2019s experiments for Home were not found");
    if (!orig_shareAfterSaving || !orig_shareAfterPosting || !orig_shareAfterUpvoting)
        PDTCOMPAT_FAIL(PDTCompatNags, @"Reddit\u2019s share nudges were not found");
    if (!orig_serverPrompts || !orig_serverReminders)
        PDTCOMPAT_FAIL(PDTCompatNags, @"The notification prompts of Reddit\u2019s servers were not found");
}
#endif

__attribute__((constructor)) static void PDTExperimentsStart(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    gHeldBack = [defaults boolForKey:kPDTLaunchKey];
    [defaults setBool:!gHeldBack forKey:kPDTLaunchKey];
    if (gHeldBack) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kPDTLaunched * NSEC_PER_SEC)), dispatch_get_main_queue(),
                   ^{
        [defaults removeObjectForKey:kPDTLaunchKey];
#if PRIMEDIT_DEBUG
        PDTCheckReaders();
#endif
    });
    struct rebinding readers[] = {
        PDT_READER(PDT_FEED_READER "23ForYouFollowingVariantsOGRszrlE03forjK0AIvgZ", forYouFollowing),
        PDT_READER(PDT_FEED_READER "04HomeF18DeferQueryVariantsOGRszrlE04homefjK0AIvgZ", homeInParts),
        PDT_READER(PDT_FEED_READER "04HomeF26CachePrefetchInfraVariantsOGRszrlE04homefjkL0AIvgZ", homeKeptPage),
        PDT_READER(PDT_SHARE_READER "14shareNudgeSaveACvau", shareAfterSaving),
        PDT_READER(PDT_SHARE_READER "22shareNudgePostCreationACvau", shareAfterPosting),
        PDT_READER(PDT_SHARE_READER "16shareNudgeV2GateACvau", shareAfterUpvoting),
        PDT_READER(PDT_PROMPT_READER "38isRepromptUxtsDeferredPromptingEnabled12shouldExposeS2b_tF", serverPrompts),
        PDT_READER(PDT_PROMPT_READER "42isReenablementUxtsDeferredPromptingEnabled12shouldExposeS2b_tF",
                   serverReminders),
    };
    rebind_symbols(readers, sizeof(readers) / sizeof(readers[0]));
}
