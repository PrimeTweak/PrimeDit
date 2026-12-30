#import "PDTCheckList.h"

#if PRIMEDIT_DEBUG

#ifndef PRIMEDIT_VERSION
#define PRIMEDIT_VERSION "?"
#endif
// Number of fleXD sources compiled in, set by the Makefile.
#ifndef PDT_FLEX_SOURCES
#define PDT_FLEX_SOURCES 0
#endif

#import "PDTCompatibility.h"
#import "PDTDataPaths.h"
#import "PDTPreferences.h"
#import "PDTProbe.h"
#import "PDTProofs.h"
#import "PDTRefresh.h"
#import <objc/runtime.h>

NSString *const PDTScreenHome = @"home";
NSString *const PDTScreenPost = @"post";
NSString *const PDTScreenInbox = @"inbox";
NSString *const PDTScreenMenu = @"menu";
NSString *const PDTScreenReturn = @"return";
NSString *const PDTScreenPopular = @"popular";
NSString *const PDTScreenYou = @"you";
NSString *const PDTDataSection = @"Reddit data";

static NSString *const kPDTTraffic = @"traffic";

@implementation PDTCheckResult
@end

#pragma mark - Options

// What brings the proof of an option: a screen the check opens, with the reason
// given when that screen had nothing for it, or something only the user can do.
static NSDictionary *PDTByScreen(NSArray<NSString *> *screens, NSString *nothing) {
    return @{@"screens" : screens, @"nothing" : nothing};
}

static NSDictionary *PDTByUse(NSString *how) {
    return @{@"use" : how};
}

// The files hold the option's code, and done says what its proofs mean. The
// needs are what it uses in Reddit, read by PDTIsPresent below.
static NSDictionary *PDTOption(PDTCompatOption option, NSString *section, NSString *title,
                               NSArray<NSString *> *files, NSString *done, NSDictionary *seen,
                               NSArray<NSArray<NSString *> *> *needs) {
    NSString *proof = PDTCompatProof(option);
    NSMutableDictionary *entry = [@{@"option" : @(option), @"section" : section, @"title" : title, @"files" : files,
                                    @"proofs" : @[proof, [proof stringByAppendingString:@" data"]],
                                    @"done" : done, @"needs" : needs} mutableCopy];
    [entry addEntriesFromDictionary:seen];
    NSArray<NSString *> *paths = PDTCompatPaths(option);
    if (paths.count) entry[@"paths"] = paths;
    return entry;
}

// The requirements for several members of one class.
static NSArray<NSArray<NSString *> *> *PDTMembers(NSString *owner, NSArray<NSString *> *members) {
    NSMutableArray *needs = [NSMutableArray array];
    for (NSString *member in members) [needs addObject:@[owner, member, @"m"]];
    return needs;
}

// The left menu moved between modules in Reddit 2026.50: the one this build of Reddit has.
static NSString *PDTDrawerClass(NSString *name) {
    NSString *moved = [@"_TtC34CommunityDrawer_Rendering_Internal" stringByAppendingString:name];
    NSString *before = [@"_TtC15CommunityDrawer" stringByAppendingString:name];
    return NSClassFromString(moved) || !NSClassFromString(before) ? moved : before;
}

static NSArray<NSDictionary *> *PDTOptions(void) {
    static NSArray *options = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *tabBar = @"_TtC10MainTabBar24MainTabBarControllerImpl";
        NSString *inbox = @"_TtC16MainTabBar_Inbox19InboxViewController";
        NSString *post = @"_TtC27RedditCore_RedditCoreModels4Post";
        NSString *comment = @"_TtC27RedditCore_RedditCoreModels7Comment";
        NSString *drawer = PDTDrawerClass(@"39CommunityDrawerTableViewDelegateHandler");
        NSString *drawerScreen = PDTDrawerClass(@"29CommunityDrawerViewController");
        NSArray *network = @[ @[ @"NSURLSession", @"dataTaskWithRequest:completionHandler:", @"m" ] ];
        NSArray *feed = @[ @"PDTFeedFilter.x" ];
        NSArray *awards = @[ @"awardingTotals", @"totalAwardsReceived", @"canAward" ];
        NSString *threadLine =
                @"_TtC63Components_CommentTreeItem_CommentTreeItemPresentation_Internal30CommentTreeItemVerticalDivider";
        NSString *prompts = @"_TtC47Notifications_NotificationsPrompting_ObjCBridge36PushNotificationPromptingManagerObjC";
        NSString *asks = @"_TtC45Notifications_NotificationsPrompting_Internal36PushNotificationPromptingManagerImpl";
        NSString *home = @"_TtC9Home_Impl24HomeScreenViewController";
        options = @[
            PDTOption(PDTCompatHomeTabs, @"Feed", @"Home tabs", @[ @"PDTHomeFeed.m", @"PDTExperiments.m" ],
                      @"Mixed Following into Home %@", PDTByScreen(@[ PDTScreenHome ], @"Home loaded no page"),
                      network),
            PDTOption(PDTCompatPromoted, @"Feed", @"Promoted", @[ @"PDTFeedFilter.x", @"PDTInterface.x" ],
                      @"Removed ads %@", PDTByScreen(@[ PDTScreenHome, PDTScreenPost ], @"No ad came by"), network),
            PDTOption(PDTCompatRecommended, @"Feed", @"Recommended", feed, @"Removed recommended posts %@",
                      PDTByScreen(@[ PDTScreenHome ], @"No recommended post came by"), network),
            PDTOption(PDTCompatCommunityRecs, @"Feed", @"Community recommendations", feed,
                      @"Removed community suggestions %@",
                      PDTByScreen(@[ PDTScreenHome ], @"No community suggestion came by"), network),
            PDTOption(PDTCompatSuggestionCards, @"Feed", @"Suggestion cards", feed, @"Removed suggestion cards %@",
                      PDTByScreen(@[ PDTScreenHome ], @"No suggestion card came by"), network),
            PDTOption(PDTCompatAIAnswers, @"Feed", @"AI answers & summaries", @[ @"PDTFeedFilter.x", @"PDTInterface.x" ],
                      @"Removed AI boxes %@", PDTByScreen(@[ PDTScreenHome, PDTScreenPost ], @"No AI box came by"),
                      [network arrayByAddingObject:@[ @"_TtC20Search_Core_Internal25SearchBarAskAnswersButton", @"",
                                                      @"k" ]]),
            PDTOption(PDTCompatShopping, @"Feed", @"Shopping", feed, @"Removed product cards %@",
                      PDTByScreen(@[ PDTScreenHome, PDTScreenPost ], @"No product card came by"), network),
            PDTOption(PDTCompatGameCards, @"Feed", @"Games", feed, @"Removed game cards %@",
                      PDTByScreen(@[ PDTScreenHome, PDTScreenMenu ], @"No game card came by"), network),
            PDTOption(PDTCompatNSFW, @"Feed", @"NSFW", feed, @"Removed NSFW posts %@",
                      PDTByScreen(@[ PDTScreenHome ], @"No NSFW post came by"), network),
            PDTOption(PDTCompatSpoilers, @"Feed", @"Spoilers", feed, @"Removed spoilers %@",
                      PDTByScreen(@[ PDTScreenHome ], @"No spoiler came by"), network),
            PDTOption(PDTCompatVisitedPosts, @"Feed", @"Visited posts", feed, @"Removed visited posts %@",
                      PDTByScreen(@[ PDTScreenHome ], @"No visited post came by"), network),
            PDTOption(PDTCompatKeywords, @"Filter lists", @"Keywords", feed, @"Removed matching posts %@",
                      PDTByScreen(@[ PDTScreenHome, PDTScreenPost ], @"Nothing matched your keywords"), network),
            PDTOption(PDTCompatSubreddits, @"Filter lists", @"Subreddits", feed, @"Removed posts from them %@",
                      PDTByScreen(@[ PDTScreenHome, PDTScreenPost ], @"Nothing came from your subreddits"), network),
            PDTOption(PDTCompatMutedUsers, @"Filter lists", @"Muted users", feed, @"Removed what they wrote %@",
                      PDTByScreen(@[ PDTScreenHome, PDTScreenPost ], @"Nothing came from your muted users"),
                      network),
            PDTOption(PDTCompatAwards, @"Posts & comments", @"Awards", @[ @"PDTFeedFilter.x", @"PDTAwardsAndScores.x" ],
                      @"Took awards off %@", PDTByScreen(@[ PDTScreenHome, PDTScreenPost ], @"No post came by"),
                      [PDTMembers(post, awards) arrayByAddingObjectsFromArray:PDTMembers(comment, awards)]),
            PDTOption(PDTCompatCounts, @"Posts & comments", @"Counts",
                      @[ @"PDTFeedFilter.x", @"PDTAwardsAndScores.x" ], @"Hid counts %@",
                      PDTByScreen(@[ PDTScreenHome, PDTScreenPost ], @"No post came by"),
                      @[ @[ post, @"isScoreHidden", @"m" ], @[ comment, @"isScoreHidden", @"m" ] ]),
            PDTOption(PDTCompatRemovedComments, @"Comments", @"Deleted & removed comments", feed,
                      @"Removed deleted comments %@",
                      PDTByScreen(@[ PDTScreenPost ], @"No deleted comment came by"), network),
            PDTOption(PDTCompatAutoMod, @"Comments", @"Collapse AutoMod comments",
                      @[ @"PDTFeedFilter.x", @"PDTAutoModCollapse.x" ], @"Folded AutoMod comments %@",
                      PDTByScreen(@[ PDTScreenPost ], @"No AutoMod comment came by"),
                      PDTMembers(comment, @[ @"shouldAutoCollapse", @"authorPk" ])),
            PDTOption(PDTCompatThreadLines, @"Comments", @"Comment thread lines", @[ @"PDTInterface.x" ],
                      @"Colored thread lines %@", PDTByScreen(@[ PDTScreenPost ], @"No reply thread came by"),
                      @[ @[ threadLine, @"", @"k" ] ]),
            PDTOption(PDTCompatNags, @"Interface", @"Pop-ups & nudges", @[ @"PDTInterface.x", @"PDTExperiments.m" ],
                      @"Kept a pop-up away %@",
                      PDTByScreen(@[ PDTScreenHome, PDTScreenPost ], @"No pop-up came up"),
                      @[ @[ prompts, @"showUpvotePromptIfNeeded", @"m" ],
                         @[ asks, @"", @"k" ],
                         @[ @"_TtC11AppSettings11AppSettings", @"triggeredInviteRejectCount", @"m" ],
                         @[ @"_TtC14RedditTooltips11TooltipView", @"", @"k" ],
                         @[ @"_TtC19Premium_UI_Internal41AnswersPremiumPurchasePopupViewController", @"", @"k" ],
                         @[ @"_TtC30AnonymousBrowsing_IncognitoNUX24IncognitoNUXTutorialView", @"", @"k" ] ]),
            PDTOption(PDTCompatLeftMenu, @"Interface", @"Left menu", @[ @"PDTLeftMenu.x" ], @"Hid menu sections %@",
                      PDTByScreen(@[ PDTScreenMenu ], @"The menu had no section to show"),
                      [PDTMembers(drawer, @[ @"tableView:viewForHeaderInSection:",
                                             @"tableView:heightForHeaderInSection:",
                                             @"tableView:willDisplayCell:forRowAtIndexPath:" ])
                              arrayByAddingObject:@[ drawerScreen, @"viewDidAppear:", @"m" ]]),
            PDTOption(PDTCompatChatTab, @"Tabs", @"Chat tab", @[ @"PDTTabs.x", @"PDTFeedFilter.x" ],
                      @"Split Inbox and Chat %@", PDTByScreen(@[ PDTScreenInbox ], @"Inbox did not show"),
                      [[PDTMembers(inbox, @[ @"navigateToChatTab", @"navigateToActivityTab", @"segmentedControl",
                                             @"segmentWrapper", @"segmentWrapperHeightConstraint",
                                             @"pageViewController", @"currentOnScreenViewController" ])
                              arrayByAddingObject:@[ tabBar, @"tabBarController:shouldSelectViewController:", @"m" ]]
                              arrayByAddingObject:@[ @"REDPageViewController", @"setScrollEnabled:", @"m" ]]),
            PDTOption(PDTCompatGamesTab, @"Tabs", @"Games tab", @[ @"PDTTabs.x" ], @"Removed the Games tab %@",
                      PDTByScreen(@[ PDTScreenHome ], @"No Games tab in your tab bar"),
                      @[ @[ tabBar, @"setViewControllers:animated:", @"m" ] ]),
            PDTOption(PDTCompatLaunchTab, @"Tabs", @"Launch tab", @[ @"PDTTabs.x" ], @"Opened on your tab %@",
                      PDTByUse(@"relaunch Reddit"),
                      PDTMembers(tabBar, @[ @"initialFeedDidLoad", @"switchToProfileTab",
                                            @"showViewControllerForDeeplink:animated:" ])),
            PDTOption(PDTCompatHoldYou, @"Tabs", @"Account switcher", @[ @"PDTTabs.x" ], @"Kept a long press %@",
                      PDTByScreen(@[ PDTScreenYou ], @"Reddit did not take the long press"),
                      @[ @[ @"_TtC30MainTabBar_ProfileTabItem_Impl29ProfileTabItemViewModelImplV2", @"handleLongPress:",
                            @"m" ] ]),
            PDTOption(PDTCompatKeepTabBar, @"Tabs", @"Compact tab bar", @[ @"PDTTabs.x" ],
                      @"Kept the tab bar full size %@",
                      PDTByScreen(@[ PDTScreenHome ], @"Reddit did not ask to shrink the tab bar"),
                      @[ @[ tabBar, @"setTabBarMinimizeBehavior:", @"m" ] ]),
            PDTOption(PDTCompatKeepHomeFeed, @"Refresh", @"Remember Home position", @[ @"PDTRefresh.x" ],
                      @"Kept Home in place %@",
                      PDTByScreen(@[ PDTScreenReturn ], @"Proven by use: come back after a long break"),
                      @[ @[ home, @"refreshActiveFeedWithReason:", @"m" ],
                         @[ @"_TtC20FeedKit_LegacyBridge25BridgedFeedViewController", @"fetchData", @"m" ],
                         @[ @"_TtC12FeedKit_Core17FeedListViewModel", @"", @"k" ] ]),
            PDTOption(PDTCompatConfirmHomeRefresh, @"Refresh", @"Confirm Home refresh", @[ @"PDTRefresh.x", @"PDTTabs.x" ],
                      @"Asked before a refresh %@",
                      PDTByScreen(@[ PDTScreenHome ], @"Home was not at the top of its feed"),
                      PDTMembers(tabBar, @[ @"tabBarController:shouldSelectViewController:", @"isHomeFeedVisible" ])),
            PDTOption(PDTCompatConfirmPullRefresh, @"Refresh", @"Confirm pull to refresh", @[ @"PDTRefresh.x" ],
                      @"Asked before a refresh %@", PDTByUse(@"pull a feed down"),
                      @[ @[ @"UIRefreshControl", @"sendActionsForControlEvents:", @"m" ] ]),
            PDTOption(PDTCompatBackup, @"Tools", @"Backup & reset", @[ @"PDTSettingsViewController.x", @"PDTCache.m" ],
                      @"Saved, restored or cleared %@", PDTByUse(@"export, import or reset your settings"), @[]),
            // No switch turns this one off: it is the way into these settings.
            PDTOption(PDTCompatSettingsButton, @"Tools", @"Settings button", @[ @"PDTSettingsEntry.x" ],
                      @"Placed the button %@", PDTByUse(@"open Reddit\u2019s settings"), @[]),
        ];
    });
    return options;
}

#pragma mark - What the settings show

// As the switch reads in the settings: on where you have what it names.
static NSString *PDTShown(NSString *key, BOOL fallback, BOOL shownWhenOn) {
    BOOL stored = PDTPrefBool(key, fallback);
    return (shownWhenOn ? !stored : stored) ? @"On" : @"Off";
}

static NSString *PDTState(PDTCompatOption option) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    switch (option) {
        case PDTCompatHomeTabs: return PDTShown(kPrimeDitHomeTabsDisabled, YES, YES);
        case PDTCompatPromoted: return PDTShown(kPrimeDitPromoted, YES, YES);
        case PDTCompatRecommended: return PDTShown(kPrimeDitRecommended, NO, YES);
        case PDTCompatCommunityRecs: return PDTShown(kPrimeDitRecommendationCarousels, NO, YES);
        case PDTCompatSuggestionCards: return PDTShown(kPrimeDitExtraFeedCards, NO, YES);
        case PDTCompatAIAnswers: return PDTShown(kPrimeDitAIBoxes, NO, YES);
        case PDTCompatShopping: return PDTShown(kPrimeDitShopping, NO, YES);
        case PDTCompatGameCards: return PDTShown(kPrimeDitGameCards, NO, YES);
        case PDTCompatNSFW: return PDTShown(kPrimeDitNSFW, NO, YES);
        case PDTCompatSpoilers: return PDTShown(kPrimeDitSpoilers, NO, YES);
        case PDTCompatVisitedPosts: return PDTShown(kPrimeDitHideVisitedPosts, NO, YES);
        case PDTCompatKeywords: return PDTShown(kPrimeDitKeywordsEnabled, NO, NO);
        case PDTCompatSubreddits: return PDTShown(kPrimeDitSubredditsEnabled, NO, NO);
        case PDTCompatMutedUsers: return PDTShown(kPrimeDitMutedUsersEnabled, NO, NO);
        case PDTCompatAwards: return PDTShown(kPrimeDitAwards, NO, YES);
        case PDTCompatCounts: return PDTShown(kPrimeDitScores, NO, YES);
        case PDTCompatRemovedComments: return PDTShown(kPrimeDitRemovedComments, NO, YES);
        case PDTCompatAutoMod: return PDTShown(kPrimeDitAutoCollapseAutoMod, NO, NO);
        case PDTCompatThreadLines: return PDTShown(kPrimeDitThreadLinesEnabled, NO, NO);
        case PDTCompatNags: return PDTShown(kPrimeDitHideNags, NO, YES);
        case PDTCompatLeftMenu: return [defaults arrayForKey:kPrimeDitLeftMenuHidden].count ? @"On" : @"Off";
        case PDTCompatChatTab: return PDTShown(kPrimeDitChatTabDisabled, YES, YES);
        case PDTCompatGamesTab: return PDTShown(kPrimeDitGamesTabDisabled, NO, YES);
        case PDTCompatLaunchTab: return [defaults integerForKey:kPrimeDitLaunchTab] > 0 ? @"On" : @"Off";
        case PDTCompatHoldYou: return PDTShown(kPrimeDitProfileAccountSwitcher, YES, NO);
        case PDTCompatKeepTabBar: return PDTShown(kPrimeDitKeepTabBarExpanded, NO, YES);
        case PDTCompatKeepHomeFeed: return PDTShown(kPrimeDitKeepFeedOnTabReturn, NO, NO);
        case PDTCompatConfirmHomeRefresh: return PDTShown(kPrimeDitConfirmHomeRefresh, NO, NO);
        case PDTCompatConfirmPullRefresh: return PDTShown(kPrimeDitConfirmPullToRefresh, NO, NO);
        default: return @"Always on";
    }
}

#pragma mark - Verdicts

NSString *PDTRedditVersion(void) {
    return NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"?";
}

// A need is a class, one of its members and the kind of member: m method,
// c class method, i ivar, k the class alone.
static BOOL PDTIsPresent(NSArray<NSString *> *need) {
    Class cls = NSClassFromString(need[0]);
    if (cls == Nil) return NO;
    NSString *kind = need[2];
    if ([kind isEqualToString:@"m"]) return [cls instancesRespondToSelector:NSSelectorFromString(need[1])];
    if ([kind isEqualToString:@"c"]) return [cls respondsToSelector:NSSelectorFromString(need[1])];
    if ([kind isEqualToString:@"i"]) return class_getInstanceVariable(cls, need[1].UTF8String) != NULL;
    return YES;
}

// Everything an option needs that this Reddit build no longer has.
static NSArray<NSString *> *PDTMissingRequirements(NSArray<NSArray<NSString *> *> *needs) {
    NSMutableArray<NSString *> *missing = [NSMutableArray array];
    for (NSArray<NSString *> *need in needs) {
        if (PDTIsPresent(need)) continue;
        NSString *name = [[NSString stringWithFormat:@"%@ %@", need[0], need[1]]
                stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        [missing addObject:name];
    }
    return missing;
}

static BOOL PDTIsProven(NSDictionary *option) {
    return PDTProofCount(PDTProofActed, option[@"proofs"]) + PDTProofCount(PDTProofReady, option[@"proofs"]) > 0;
}

static NSArray *PDTListFor(PDTCompatOption option) {
    NSString *key = option == PDTCompatKeywords ? kPrimeDitKeywords
                  : option == PDTCompatSubreddits ? kPrimeDitSubreddits
                  : option == PDTCompatMutedUsers ? kPrimeDitMutedUsers : nil;
    return key ? [NSUserDefaults.standardUserDefaults arrayForKey:key] ?: @[] : nil;
}

// Why an option has no proof yet, from what the check met on its screens.
static NSString *PDTReasonNotTested(NSDictionary *option) {
    PDTCompatOption which = [option[@"option"] integerValue];
    NSArray *list = PDTListFor(which);
    if (list && list.count == 0) return @"Your list is empty";
    if (which == PDTCompatGamesTab && [PDTCompatTabSeen(which) isEqual:@NO]) return option[@"nothing"];
    if (option[@"use"] != nil) return [@"Proven by use: " stringByAppendingString:option[@"use"]];
    NSString *closed = nil;
    for (NSString *screen in option[@"screens"]) {
        NSString *outcome = PDTProofScreen(screen);
        if (outcome == nil) continue;
        if (outcome.length == 0) return option[@"nothing"];
        closed = closed ?: outcome;
    }
    return closed ?: @"Not checked yet";
}

static NSString *PDTTimes(NSUInteger count) {
    return count == 1 ? @"once" : [NSString stringWithFormat:@"%lu times", (unsigned long)count];
}

// "paths 2/3, not seen yet: ad slots" for an option that acts in several places; a
// place is seen as soon as Reddit comes through it.
static NSString *PDTPathsNote(NSDictionary *option) {
    NSArray<NSString *> *paths = option[@"paths"];
    if (!paths.count) return nil;
    PDTCompatOption which = [option[@"option"] integerValue];
    NSMutableArray<NSString *> *missing = [NSMutableArray array];
    for (NSString *path in paths)
        if (!PDTProofCount(PDTProofActed, @[ PDTCompatPathProof(which, path) ])) [missing addObject:path];
    NSString *note = [NSString stringWithFormat:@"paths %lu/%lu", (unsigned long)(paths.count - missing.count),
                                                (unsigned long)paths.count];
    if (!missing.count) return note;
    return [note stringByAppendingFormat:@", not seen yet: %@", [missing componentsJoinedByString:@", "]];
}

static NSString *PDTWith(NSString *text, NSString *more) {
    if (!text.length || !more.length) return text.length ? text : more;
    return [NSString stringWithFormat:@"%@ \u00b7 %@", text, more];
}

static NSString *PDTEvidence(NSDictionary *option) {
    NSUInteger acted = PDTProofCount(PDTProofActed, option[@"proofs"]);
    NSUInteger ready = PDTProofCount(PDTProofReady, option[@"proofs"]);
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (acted > 0) [parts addObject:[option[@"done"] stringByReplacingOccurrencesOfString:@"%@" withString:PDTTimes(acted)]];
    if (ready > 0) [parts addObject:[@"while off, had something to change " stringByAppendingString:PDTTimes(ready)]];
    return [parts componentsJoinedByString:@", "];
}

#pragma mark - Reddit's data

// The fixed addresses the filter reads in Reddit's answers, by operation.
static NSDictionary<NSString *, NSArray<NSString *> *> *PDTDataRows(void) {
    return @{
        @"HomeFeedSdui" : @[ @"Home feed", @"open Home" ],
        @"PopularFeedSdui" : @[ @"Popular feed", @"open Popular" ],
        @"FeedPostDetailsByIds" : @[ @"Posts in feed", @"scroll Home" ],
        @"PostInfoById" : @[ @"Post and comments", @"open a post" ],
        @"PdpCommentsAds" : @[ @"Post page ads", @"open a post" ],
    };
}

static NSArray<PDTCheckResult *> *PDTDataResults(void) {
    NSMutableArray<PDTCheckResult *> *results = [NSMutableArray array];
    PDTCheckResult *traffic = [[PDTCheckResult alloc] init];
    traffic.section = PDTDataSection;
    traffic.title = @"Traffic";
    traffic.state = @"";
    NSUInteger answers = PDTProofCount(PDTProofActed, @[ kPDTTraffic ]);
    traffic.verdict = answers ? PDTVerdictWorking : PDTVerdictNotTested;
    traffic.detail = answers ? nil : @"No answer from Reddit read yet";
    traffic.evidence = answers ? [@"Read Reddit\u2019s answers " stringByAppendingString:PDTTimes(answers)] : nil;
    [results addObject:traffic];

    NSDictionary<NSString *, NSArray<NSString *> *> *rows = PDTDataRows();
    for (NSDictionary *record in [[PDTDataPathTracker shared] snapshot]) {
        NSString *operation = record[kPDTDataPathOperation];
        NSString *name = [@"data " stringByAppendingString:operation];
        PDTCheckResult *result = [[PDTCheckResult alloc] init];
        result.section = PDTDataSection;
        result.title = rows[operation][0] ?: operation;
        result.state = @"";
        NSUInteger hits = PDTProofCount(PDTProofActed, @[ name ]);
        NSString *failure = PDTProofFailure(@[ name ]);
        NSString *discovered = record[kPDTDataPathDiscovered];
        result.evidence = [NSString stringWithFormat:@"%@ at %@%@", hits ? [@"Found " stringByAppendingString:PDTTimes(hits)]
                                                                         : @"Not found yet",
                                                    record[kPDTDataPathExpected],
                                                    discovered.length ? [@", now " stringByAppendingString:discovered]
                                                                      : @""];
        if (failure) {
            result.verdict = PDTVerdictBroken;
            result.detail = failure;
            if (discovered.length) {
                result.clipboardText = discovered;
                result.clipboardTitle = @"Copy address";
            } else if ([record[kPDTDataPathFailedJSON] length]) {
                result.clipboardText = record[kPDTDataPathFailedJSON];
                result.clipboardTitle = @"Copy data";
            }
        } else if (hits) {
            result.verdict = PDTVerdictWorking;
        } else {
            result.verdict = PDTVerdictNotTested;
            result.detail = [@"Not seen yet \u00b7 " stringByAppendingString:rows[operation][1] ?: @"use Reddit"];
        }
        [results addObject:result];
    }
    return results;
}

#pragma mark - Results

NSArray<PDTCheckResult *> *PDTCheckResults(void) {
    NSMutableArray<PDTCheckResult *> *results = [NSMutableArray array];
    for (NSDictionary *option in PDTOptions()) {
        PDTCheckResult *result = [[PDTCheckResult alloc] init];
        result.section = option[@"section"];
        result.title = option[@"title"];
        result.state = PDTState([option[@"option"] integerValue]);
        NSString *paths = PDTPathsNote(option);
        result.evidence = PDTWith(PDTEvidence(option), paths);

        NSArray<NSString *> *missing = PDTMissingRequirements(option[@"needs"]);
        NSString *failure = PDTProofFailure(option[@"proofs"]);
        if (missing.count > 0) {
            result.verdict = PDTVerdictBroken;
            result.detail = [@"Missing: " stringByAppendingString:[missing componentsJoinedByString:@", "]];
        } else if (failure != nil) {
            result.verdict = PDTVerdictBroken;
            result.detail = failure;
        } else if (PDTIsProven(option)) {
            result.verdict = PDTVerdictWorking;
        } else {
            result.verdict = PDTVerdictNotTested;
            result.detail = PDTReasonNotTested(option);
            // The page shows the places seen so far; none at all is only for the copied report.
            if (paths && ![paths hasPrefix:@"paths 0/"]) {
                result.detail = PDTWith(result.detail, paths);
                result.evidence = nil;
            }
        }
        [results addObject:result];
    }
    [results addObjectsFromArray:PDTDataResults()];
    return results;
}

NSUInteger PDTCheckCount(NSArray<PDTCheckResult *> *results, PDTVerdict verdict) {
    NSUInteger count = 0;
    for (PDTCheckResult *result in results)
        if (result.verdict == verdict) count++;
    return count;
}

NSUInteger PDTCheckOptionCount(NSArray<PDTCheckResult *> *results) {
    NSUInteger count = 0;
    for (PDTCheckResult *result in results)
        if (![result.section isEqualToString:PDTDataSection]) count++;
    return count;
}

NSArray<NSString *> *PDTCheckOwed(NSString *screen) {
    NSMutableArray<NSString *> *owed = [NSMutableArray array];
    for (NSDictionary *option in PDTOptions()) {
        NSArray *list = PDTListFor([option[@"option"] integerValue]);
        if (list && list.count == 0) continue;
        if ([option[@"screens"] containsObject:screen] && !PDTIsProven(option)) [owed addObject:option[@"title"]];
    }
    if ([screen isEqualToString:PDTScreenPopular] && !PDTProofCount(PDTProofActed, @[ @"data PopularFeedSdui" ]))
        [owed addObject:@"Popular feed"];
    return owed;
}

// Forgets the proofs of the options whose code changed, and those of an option or a place gone since.
void PDTCheckArm(void) {
    NSMutableSet<NSString *> *current = [NSMutableSet set];
    for (NSDictionary *option in PDTOptions()) {
        if (PDTProofSourcesChanged(option[@"files"])) continue;
        [current addObjectsFromArray:option[@"proofs"]];
        for (NSString *path in option[@"paths"])
            [current addObject:PDTCompatPathProof([option[@"option"] integerValue], path)];
    }
    BOOL filter = PDTProofSourcesChanged(@[ @"PDTFeedFilter.x", @"PDTDataPaths.x" ]);
    PDTProofForget(^BOOL(NSString *name) {
        BOOL read = [name isEqualToString:kPDTTraffic] || [name hasPrefix:@"data "];
        return read ? filter : ![current containsObject:name];
    });
}

#pragma mark - Status

static NSString *PDTProblems(NSUInteger count) {
    return [NSString stringWithFormat:@"%lu problem%@", (unsigned long)count, count == 1 ? @"" : @"s"];
}

NSString *PDTCompatStatusText(void) {
    NSArray<PDTCheckResult *> *results = PDTCheckResults();
    NSUInteger broken = PDTCheckCount(results, PDTVerdictBroken);
    NSUInteger waiting = PDTCheckCount(results, PDTVerdictNotTested);
    if (broken > 0) return PDTProblems(broken);
    if (PDTProofCheckIsDue()) return @"Not checked yet";
    return waiting > 0 ? [NSString stringWithFormat:@"%lu not tested", (unsigned long)waiting] : @"Compatible";
}

UIColor *PDTCompatStatusColor(void) {
    NSArray<PDTCheckResult *> *results = PDTCheckResults();
    if (PDTCheckCount(results, PDTVerdictBroken) > 0) return UIColor.systemRedColor;
    if (PDTProofCheckIsDue()) return UIColor.systemOrangeColor;
    return PDTCheckCount(results, PDTVerdictNotTested) > 0 ? UIColor.secondaryLabelColor : UIColor.systemGreenColor;
}

#pragma mark - Copied report

static NSString *PDTMark(PDTVerdict verdict) {
    switch (verdict) {
        case PDTVerdictWorking: return @"[OK]";
        case PDTVerdictBroken: return @"[XX]";
        default: return @"[--]";
    }
}

NSString *PDTCheckReport(void) {
    NSArray<PDTCheckResult *> *results = PDTCheckResults();
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    NSDateFormatter *day = [[NSDateFormatter alloc] init];
    day.dateStyle = NSDateFormatterMediumStyle;
    day.timeStyle = NSDateFormatterShortStyle;
    NSMutableString *text = [NSMutableString stringWithFormat:
            @"PrimeDit %@ \u00b7 Reddit %@ (%@) \u00b7 iOS %@ \u00b7 fleXD %d sources\n"
            @"%lu broken \u00b7 %lu not tested \u00b7 %lu working\n"
            @"Counting since %@ \u00b7 this build since %@\n",
            @PRIMEDIT_VERSION, PDTRedditVersion(), info[@"CFBundleVersion"] ?: @"?", UIDevice.currentDevice.systemVersion,
            (int)PDT_FLEX_SOURCES, (unsigned long)PDTCheckCount(results, PDTVerdictBroken),
            (unsigned long)PDTCheckCount(results, PDTVerdictNotTested),
            (unsigned long)PDTCheckCount(results, PDTVerdictWorking), [day stringFromDate:PDTProofSince(NO)],
            [day stringFromDate:PDTProofSince(YES)]];

    NSString *section = nil;
    for (PDTCheckResult *result in results) {
        if (![result.section isEqualToString:section]) {
            section = result.section;
            [text appendFormat:@"\n%@\n", section];
        }
        [text appendFormat:@"%@ %@", PDTMark(result.verdict), result.title];
        if (result.state.length > 0) [text appendFormat:@" \u00b7 %@", result.state];
        if (result.detail.length > 0) [text appendFormat:@" \u00b7 %@", result.detail];
        if (result.evidence.length > 0) [text appendFormat:@" \u00b7 %@", result.evidence];
        [text appendString:@"\n"];
    }

    [text appendFormat:@"\n--- last check ---\n%@\n", [PDTProofJournal() componentsJoinedByString:@"\n"]];
    [text appendFormat:@"\n--- answers this launch ---\n%@\n", PDTCompatResponsesText()];
    NSString *units = PDTCompatFeedUnitsText();
    if (units.length > 0) [text appendFormat:@"\n--- feed cards no filter knows ---\n%@\n", units];
    NSString *home = PDTCompatHomeReturnText();
    if (home.length > 0) [text appendFormat:@"\n--- Home on return ---\n%@\n", home];
    [text appendString:PDTProbeReport()];
    [text appendFormat:@"\n--- counts ---\n%@", PDTProofCountsText()];
    NSString *log = PDTCompatLogText();
    if (log.length > 0) [text appendFormat:@"\n--- log ---\n%@\n", log];
    return text;
}

#endif
