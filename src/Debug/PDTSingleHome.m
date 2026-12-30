#import "PDTSingleHome.h"

#if PRIMEDIT_DEBUG

#import "fishhook/fishhook.h"
#import <stdatomic.h>

// A Reddit experiment the way Swift returns one: its name in two words, then its variants.
typedef struct {
    uint64_t name;
    uint64_t nameEnd;
    void *variants;
} PDTExperiment;

typedef __attribute__((swiftcall)) PDTExperiment (*PDTExperimentReader)(void);

// The function Reddit reads its For You and Following experiment with.
static const char kPDTReader[] = "$s19ExperimentKit_Types012MultiVariantA0P04FeedB12_ExperimentsAA0deA4TypeVyAD23"
                                 "ForYouFollowingVariantsOGRszrlE03forjK0AIvgZ";

// Set while Reddit launches with the single Home. Still set at the next launch, Reddit closed
// doing so, and its Home is left as it is.
static NSString *const kPDTLaunchKey = @"primedit_single_home_launching";
static const NSTimeInterval kPDTLaunched = 3.0;

static PDTExperimentReader orig_forYouFollowing;
static atomic_uint gReads;
static BOOL gHeldBack;

// The experiment behind For You and Following, under a name Reddit has no answer for. Reddit
// then uses its default, where Home is one feed.
static __attribute__((swiftcall)) PDTExperiment PDTForYouFollowing(void) {
    atomic_fetch_add(&gReads, 1);
    PDTExperiment experiment = orig_forYouFollowing();
    // A short Swift string: up to 15 letters, then a byte with a mark and their count.
    char name[16] = "primedit_off";
    name[15] = (char)(0xE0 | strlen(name));
    memcpy(&experiment.name, name, sizeof(name));
    return experiment;
}

NSString *PDTSingleHomeText(void) {
    if (gHeldBack) return @"single Home: off, the last launch closed with it";
    if (!orig_forYouFollowing) return @"single Home: Reddit's switch was not found";
    return [NSString stringWithFormat:@"single Home: on \u00b7 Reddit read its switch %u times", atomic_load(&gReads)];
}

__attribute__((constructor)) static void PDTSingleHomeStart(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    gHeldBack = [defaults boolForKey:kPDTLaunchKey];
    [defaults setBool:!gHeldBack forKey:kPDTLaunchKey];
    if (gHeldBack) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kPDTLaunched * NSEC_PER_SEC)), dispatch_get_main_queue(),
                   ^{ [defaults removeObjectForKey:kPDTLaunchKey]; });
    struct rebinding reader = {kPDTReader, (void *)PDTForYouFollowing, (void **)&orig_forYouFollowing};
    rebind_symbols(&reader, 1);
}

#endif
