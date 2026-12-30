#import "PDTFilterPrefs.h"
#import "PDTPreferences.h"

PrimeDitPrefs gFilterPrefs;

static void PDTLoadFilterPrefs(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    gFilterPrefs.promoted = PDTPrefBool(kPrimeDitPromoted, YES);
    gFilterPrefs.recommended = [defaults boolForKey:kPrimeDitRecommended];
    gFilterPrefs.nsfw = [defaults boolForKey:kPrimeDitNSFW];
    gFilterPrefs.awards = [defaults boolForKey:kPrimeDitAwards];
    gFilterPrefs.scores = [defaults boolForKey:kPrimeDitScores];
    gFilterPrefs.automod = [defaults boolForKey:kPrimeDitAutoCollapseAutoMod];
    gFilterPrefs.recommendationCarousels = [defaults boolForKey:kPrimeDitRecommendationCarousels];
    gFilterPrefs.extraFeedCards = [defaults boolForKey:kPrimeDitExtraFeedCards];
    gFilterPrefs.aiBoxes = [defaults boolForKey:kPrimeDitAIBoxes];
    gFilterPrefs.shopping = [defaults boolForKey:kPrimeDitShopping];
    gFilterPrefs.gameCards = [defaults boolForKey:kPrimeDitGameCards];
    gFilterPrefs.spoilers = [defaults boolForKey:kPrimeDitSpoilers];
    gFilterPrefs.hideVisitedPosts = [defaults boolForKey:kPrimeDitHideVisitedPosts];
    gFilterPrefs.removedComments = [defaults boolForKey:kPrimeDitRemovedComments];
    gFilterPrefs.keywordsEnabled = [defaults boolForKey:kPrimeDitKeywordsEnabled];
    gFilterPrefs.subredditsEnabled = [defaults boolForKey:kPrimeDitSubredditsEnabled];
    gFilterPrefs.mutedUsers = [defaults boolForKey:kPrimeDitMutedUsersEnabled];
}

static void PDTFilterPrefsChanged(CFNotificationCenterRef center, void *observer, CFStringRef name,
                                  const void *object, CFDictionaryRef userInfo) {
    PDTLoadFilterPrefs();
}

void PDTStartFilterPrefs(void) {
    PDTLoadFilterPrefs();
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, PDTFilterPrefsChanged,
                                    CFSTR(kPrimeDitPrefsNotification), NULL,
                                    CFNotificationSuspensionBehaviorCoalesce);
}
