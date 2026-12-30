#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <objc/runtime.h>
#import <CoreFoundation/CoreFoundation.h>
#import "PDTPreferences.h"
#import "PDTDataPaths.h"
#import "PDTCompatibility.h"
#import "PDTFilterPrefs.h"
#import "PDTHomeFeed.h"
#import "PDTTabs.h"
#import "PDTRefresh.h"
#import "PDTProbe.h"

// GraphQL operations that never carry feed content.
static NSSet<NSString *> *ignoredOperationsSet;

// Feed-unit type matching (recommendation carousels, suggestion cards, AI answer boxes,
// shopping and game cards), with type names as of Reddit 2026.50.
static BOOL PDTTypeNameContainsAny(NSString *typeName, NSArray<NSString *> *needles) {
    for (NSString *needle in needles)
        if ([typeName containsString:needle]) return YES;
    return NO;
}

static PDTCompatOption PDTFeedUnitDropReason(id nodeObj, PrimeDitPrefs prefs) {
    if (![nodeObj isKindOfClass:NSDictionary.class]) return PDTCompatOptionNone;
    NSString *typeName = ((NSDictionary *)nodeObj)[@"__typename"];
    if (![typeName isKindOfClass:NSString.class]) return PDTCompatOptionNone;

    if (prefs.recommendationCarousels &&
            PDTTypeNameContainsAny(typeName, @[ @"CommunityRecommendation", @"RecommendationCarousel",
                                               @"RelatedCommunit", @"CarouselCommunityRecommendations" ]))
        return PDTCompatCommunityRecs;
    if (prefs.extraFeedCards &&
            PDTTypeNameContainsAny(typeName, @[ @"RelatedPostsFeedUnit", @"SearchTrendingFeedUnit",
                                               @"OnboardingEntrypointFeedUnit",
                                               @"CommunityInspirationPromptFeedUnit", @"ChatChannelsFeedUnit",
                                               @"AmaCarouselFeedUnit", @"FeaturedCommunitiesFeedUnit",
                                               @"PostContributionGuidance", @"NewsTerminalCTA" ]))
        return PDTCompatSuggestionCards;
    if (prefs.aiBoxes &&
            PDTTypeNameContainsAny(typeName, @[ @"RelatedAnswers", @"AnswerClustersPDPComponent",
                                               @"RichEntitySentimentSummary", @"CommentPreviewWithSentiment" ]))
        return PDTCompatAIAnswers;
    // Reddit 2026.50's product cards, reviews and shopping categories.
    if (prefs.shopping &&
            PDTTypeNameContainsAny(typeName, @[ @"Shopping", @"ProductOverview", @"RichEntityConversation",
                                               @"RichEntityRelatedEntities", @"ReviewsConversations" ]))
        return PDTCompatShopping;
    // Daily games and the games played lately.
    if (prefs.gameCards &&
            PDTTypeNameContainsAny(typeName, @[ @"DevvitDailyCollection", @"DailyHabit", @"RecentGames",
                                               @"DevvitRecentlyPlayed" ]))
        return PDTCompatGameCards;
    return PDTCompatOptionNone;
}

static NSString *PDTTrimmedLowercase(NSString *s) {
    return [[s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
}

// Truthiness helpers: numbers use boolValue; strings are
// trimmed and lower-cased, with a small set of falsey literals.
static BOOL PDTDictTruthy(id v) {
    if (!v || v == NSNull.null) return NO;
    if ([v isKindOfClass:NSNumber.class]) return [(NSNumber *)v boolValue];
    if ([v isKindOfClass:NSString.class]) {
        NSString *s = PDTTrimmedLowercase(v);
        if (s.length == 0) return NO;
        if ([s isEqualToString:@"0"] || [s isEqualToString:@"false"] ||
                [s isEqualToString:@"no"] || [s isEqualToString:@"null"]) return NO;
        return YES;
    }
    return NO;
}

// removedByCategory carries a reason string; only false/null/none/empty mean "not removed".
static BOOL PDTRemovalValueTruthy(id v) {
    if ([v isKindOfClass:NSNumber.class]) return [(NSNumber *)v boolValue];
    if ([v isKindOfClass:NSString.class]) {
        NSString *s = PDTTrimmedLowercase(v);
        if (s.length == 0) return NO;
        if ([s isEqualToString:@"false"] || [s isEqualToString:@"null"] || [s isEqualToString:@"none"]) return NO;
        return YES;
    }
    return NO;
}

static NSString *PDTNormalizedUsername(id v) {
    if (![v isKindOfClass:NSString.class]) return nil;
    NSString *s = PDTTrimmedLowercase(v);
    if ([s hasPrefix:@"/"]) s = [s substringFromIndex:1];
    if ([s hasPrefix:@"@"]) s = [s substringFromIndex:1];
    if ([s hasPrefix:@"u/"]) s = [s substringFromIndex:2];
    s = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return s.length ? s : nil;
}

static NSString *PDTNormalizedSubredditName(id v) {
    if (![v isKindOfClass:NSString.class]) return nil;
    NSString *s = PDTTrimmedLowercase(v);
    if ([s hasPrefix:@"/"]) s = [s substringFromIndex:1];
    if ([s hasPrefix:@"r/"]) s = [s substringFromIndex:2];
    s = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return s.length ? s : nil;
}

static BOOL PDTStringMatchesKeyword(id v) {
    if (![v isKindOfClass:NSString.class] || [(NSString *)v length] == 0) return NO;
    NSArray *words = [NSUserDefaults.standardUserDefaults arrayForKey:kPrimeDitKeywords];
    if (![words isKindOfClass:NSArray.class]) return NO;
    NSString *hay = [(NSString *)v lowercaseString];
    for (id w in words) {
        if (![w isKindOfClass:NSString.class] || [(NSString *)w length] == 0) continue;
        if ([hay containsString:[(NSString *)w lowercaseString]]) return YES;
    }
    return NO;
}

static BOOL PDTValueMatchesKeyword(id v, int depth) {
    if (depth > 6 || v == nil) return NO;
    if ([v isKindOfClass:NSString.class]) return PDTStringMatchesKeyword(v);
    if ([v isKindOfClass:NSArray.class]) {
        for (id e in (NSArray *)v) if (PDTValueMatchesKeyword(e, depth + 1)) return YES;
        return NO;
    }
    if ([v isKindOfClass:NSDictionary.class]) {
        for (id e in ((NSDictionary *)v).allValues) if (PDTValueMatchesKeyword(e, depth + 1)) return YES;
        return NO;
    }
    return NO;
}

static BOOL PDTKeywordNodeShouldDrop(NSDictionary *node) {
    NSString *t = node[@"__typename"];
    if (![t isKindOfClass:NSString.class]) return NO;
    BOOL isPost = [t hasSuffix:@"Post"] || [t isEqualToString:@"PostInfo"];
    BOOL isComment = [t hasSuffix:@"Comment"] || [t isEqualToString:@"CommentInfo"];
    if (!isPost && !isComment) return NO;
    NSArray *fields = @[ @"content", @"authorInfo", @"subreddit", @"title", @"body",
                         @"selftext", @"selfText", @"domain", @"markdown", @"richtext",
                         @"displayName", @"name", @"prefixedName" ];
    for (NSString *k in fields)
        if (PDTValueMatchesKeyword(node[k], 0)) return YES;
    return NO;
}

static BOOL PDTSubredditNameIsBlocked(id name) {
    NSString *n = PDTNormalizedSubredditName(name);
    if (!n) return NO;
    NSArray *list = [NSUserDefaults.standardUserDefaults arrayForKey:kPrimeDitSubreddits];
    if (![list isKindOfClass:NSArray.class]) return NO;
    for (id e in list) {
        NSString *b = PDTNormalizedSubredditName(e);
        if (b && [n isEqualToString:b]) return YES;
    }
    return NO;
}

static BOOL PDTNodeMatchesBlockedSubreddit(NSDictionary *node) {
    if (PDTSubredditNameIsBlocked(node[@"prefixedName"])) return YES;
    id sr = node[@"subreddit"];
    if ([sr isKindOfClass:NSDictionary.class]) {
        if (PDTSubredditNameIsBlocked(((NSDictionary *)sr)[@"name"])) return YES;
        if (PDTSubredditNameIsBlocked(((NSDictionary *)sr)[@"prefixedName"])) return YES;
    }
    return NO;
}

static BOOL PDTUsernameIsMuted(id name) {
    NSString *n = PDTNormalizedUsername(name);
    if (!n) return NO;
    NSArray *list = [NSUserDefaults.standardUserDefaults arrayForKey:kPrimeDitMutedUsers];
    if (![list isKindOfClass:NSArray.class]) return NO;
    for (id e in list) {
        NSString *m = PDTNormalizedUsername(e);
        if (m && [n isEqualToString:m]) return YES;
    }
    return NO;
}

static BOOL PDTJSONNodeAuthorIsMuted(NSDictionary *node) {
    NSString *t = node[@"__typename"];
    if (![t isKindOfClass:NSString.class]) return NO;
    if (!([t hasSuffix:@"Post"] || [t hasSuffix:@"Comment"] || [t isEqualToString:@"CommentInfo"])) return NO;
    id ai = node[@"authorInfo"];
    if ([ai isKindOfClass:NSDictionary.class]) {
        if (PDTUsernameIsMuted(((NSDictionary *)ai)[@"displayName"])) return YES;
        if (PDTUsernameIsMuted(((NSDictionary *)ai)[@"prefixedName"])) return YES;
    }
    return NO;
}

static BOOL PDTJSONNodeIsNSFW(NSDictionary *node) {
    static NSString *const keys[] = { @"isNsfw", @"over18", @"over_18", @"isAdultContent", @"isNSFW" };
    for (size_t i = 0; i < sizeof(keys) / sizeof(keys[0]); i++)
        if (PDTDictTruthy(node[keys[i]])) return YES;
    return NO;
}

// Why Reddit adds a card, when it comes from a community the account does not follow; nil for
// the others and in the Popular feed, where every post is of that kind.
static NSDictionary *PDTRecommendation(NSDictionary *node) {
    NSDictionary *context = node[@"recommendationContext"];
    if (![context isKindOfClass:NSDictionary.class] || [context[@"isSubscribed"] isEqual:@YES]) return nil;
    id type = context[@"typeName"];
    id identifier = context[@"typeIdentifier"];
    if (![type isKindOfClass:NSString.class] || ![identifier isKindOfClass:NSString.class]) return nil;
    BOOL popular = [type isEqualToString:@"PopularRecommendationContext"] || [identifier hasPrefix:@"global_popular"];
    return popular ? nil : context;
}

// Option that removes one JSON object, or PDTCompatOptionNone (Reddit 2026.50); visited
// posts only apply to Home feed requests.
static PDTCompatOption PDTDropReasonForNode(NSDictionary *node, PrimeDitPrefs prefs, BOOL homeFeed) {
    NSString *t = node[@"__typename"];
    if (![t isKindOfClass:NSString.class]) t = @"";

    if (prefs.promoted) {
        if ([t containsString:@"AdPost"] || [t containsString:@"ConversationAd"]) return PDTCompatPromoted;
        if (PDTDictTruthy(node[@"isAdPost"]) || PDTDictTruthy(node[@"isCommercial"]) ||
                PDTDictTruthy(node[@"isPromoted"]) || PDTDictTruthy(node[@"isCreatedFromAdsUi"]))
            return PDTCompatPromoted;
        if ([node[@"adPayload"] isKindOfClass:NSDictionary.class] ||
                [node[@"promotedCommunityPost"] isKindOfClass:NSDictionary.class] ||
                [node[@"promotedUserPost"] isKindOfClass:NSDictionary.class])
            return PDTCompatPromoted;
    }
    if (prefs.recommended && [t isEqualToString:@"PostPreviewComponent"] && PDTRecommendation(node))
        return PDTCompatRecommended;
    if (prefs.nsfw && PDTJSONNodeIsNSFW(node)) return PDTCompatNSFW;
    PDTCompatOption unit = PDTFeedUnitDropReason(node, prefs);
    if (unit != PDTCompatOptionNone) return unit;
    if (prefs.spoilers && PDTDictTruthy(node[@"isSpoiler"])) return PDTCompatSpoilers;

    if (homeFeed && prefs.hideVisitedPosts &&
            ([t isEqualToString:@"SubredditPost"] || [t isEqualToString:@"ProfilePost"]) &&
            PDTDictTruthy(node[@"isVisited"]))
        return PDTCompatVisitedPosts;

    if (prefs.removedComments && ([t hasSuffix:@"Comment"] || [t isEqualToString:@"CommentInfo"])) {
        if ([t isEqualToString:@"DeletedComment"] ||
                PDTDictTruthy(node[@"isRemoved"]) || PDTDictTruthy(node[@"isDeleted"]) ||
                PDTDictTruthy(node[@"isAdminTakedown"]) || PDTRemovalValueTruthy(node[@"removedByCategory"]))
            return PDTCompatRemovedComments;
    }

    if (prefs.keywordsEnabled && PDTKeywordNodeShouldDrop(node)) return PDTCompatKeywords;
    if (prefs.subredditsEnabled && PDTNodeMatchesBlockedSubreddit(node)) return PDTCompatSubreddits;
    if (prefs.mutedUsers && PDTJSONNodeAuthorIsMuted(node)) return PDTCompatMutedUsers;
    return PDTCompatOptionNone;
}

// A filtered post or comment nested under one of these keys removes its container.
static NSString *const kPDTPropagationKeys[] = { @"node", @"comment", @"post", @"postInfo", @"commentInfo" };
static NSString *const kPDTAdArrayKeys[] = { @"commentsPageAds", @"commentTreeAds", @"pdpCommentsAds",
                                            @"PdpCommentsAds", @"blankAdPosts" };

static PDTCompatOption PDTSubtreeDropReason(id obj, PrimeDitPrefs prefs, BOOL homeFeed, int depth) {
    if (depth > 3 || ![obj isKindOfClass:NSDictionary.class]) return PDTCompatOptionNone;
    NSDictionary *dict = obj;
    PDTCompatOption reason = PDTDropReasonForNode(dict, prefs, homeFeed);
    size_t count = sizeof(kPDTPropagationKeys) / sizeof(kPDTPropagationKeys[0]);
    for (size_t i = 0; reason == PDTCompatOptionNone && i < count; i++)
        reason = PDTSubtreeDropReason(dict[kPDTPropagationKeys[i]], prefs, homeFeed, depth + 1);
    return reason;
}

static NSString *PDTNormalizedCommentID(id v) {
    if (![v isKindOfClass:NSString.class]) return nil;
    NSString *s = [(NSString *)v lowercaseString];
    if ([s hasPrefix:@"t1_"]) s = [s substringFromIndex:3];
    return s.length ? s : nil;
}

static BOOL PDTAnyDropEnabled(PrimeDitPrefs prefs) {
    return prefs.promoted || prefs.recommended || prefs.nsfw || prefs.recommendationCarousels || prefs.extraFeedCards ||
           prefs.aiBoxes || prefs.shopping || prefs.gameCards || prefs.spoilers || prefs.hideVisitedPosts ||
           prefs.removedComments || prefs.keywordsEnabled || prefs.subredditsEnabled || prefs.mutedUsers;
}

static BOOL PDTIsHomeFeedRequest(NSString *operationName, NSString *body) {
    static NSString *const names[] = { @"HomeFeedElements", @"HomeFeedSdui", @"HomeFeedSduiQuery",
                                       @"HomeFeedSduiBgQuery", @"HomeFeedWithDefer",
                                       @"HomeFeedWithDeferQuery", @"ios_home_feed_defer_query" };
    for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
        if ([operationName isEqualToString:names[i]]) return YES;
        if (body && [body containsString:names[i]]) return YES;
    }
    return NO;
}

// Where the big feeds keep their cards: Home, also fetched ahead, its Following tab, and Popular.
static NSString *PDTFeedList(NSString *operation) {
    if ([@[ @"HomeFeedSdui", @"HomeFeedSduiBg", @"FollowingFeed" ] containsObject:operation])
        return @"data.homeV3.elements.edges";
    return [operation isEqualToString:@"PopularFeedSdui"] ? @"data.popularV3.elements.edges" : nil;
}

// Where an answer shows: on a post's page, in the left menu, or in a feed.
static NSString *PDTPlaceOf(NSString *operation) {
    for (NSString *mark in @[ @"PostInfoById", @"Pdp", @"PDP", @"PostDetail" ])
        if ([operation containsString:mark]) return @"post page";
    return [operation containsString:@"Drawer"] ? @"drawer" : @"feed";
}

// The pages a product card opens, which Shopping leaves whole.
static BOOL PDTIsShoppingPage(NSString *operation) {
    for (NSString *page in @[ @"ReviewsConversationsFeed", @"RichEntityCategoryPage", @"ProductOverviewCommunities" ])
        if ([operation isEqualToString:page]) return YES;
    return NO;
}

#if PRIMEDIT_DEBUG
// Compatibility check: type name of a list item, looking through its "node" wrapper.
static NSString *PDTCompatItemType(NSDictionary *item) {
    id node = item[@"node"];
    NSDictionary *inner = [node isKindOfClass:NSDictionary.class] ? node : item;
    NSString *type = inner[@"__typename"];
    return [type isKindOfClass:NSString.class] ? type : @"item";
}
#endif

// Recursive walk over the whole response: filtered array
// elements are removed in place (containers are mutable), ad arrays emptied,
// and direct replies to muted users' comments dropped with them.
static void PDTWalkJSON(id value, PrimeDitPrefs prefs, BOOL homeFeed, NSString *place, int depth) {
    if (depth > 48) return;

    if ([value isKindOfClass:NSMutableDictionary.class]) {
        NSMutableDictionary *dict = value;
        for (size_t i = 0; i < sizeof(kPDTAdArrayKeys) / sizeof(kPDTAdArrayKeys[0]); i++) {
            NSArray *ads = dict[kPDTAdArrayKeys[i]];
            if (![ads isKindOfClass:NSArray.class]) continue;
            NSString *adPlace = [kPDTAdArrayKeys[i] isEqualToString:@"blankAdPosts"] ? @"feed" : @"post page";
            if (!prefs.promoted) {
                if (ads.count) PDTCOMPAT_READY_ON(PDTCompatPromoted, adPlace);
                continue;
            }
            if (ads.count) PDTCOMPAT_ACTED_ON(PDTCompatPromoted, adPlace, @"%@ cleared", kPDTAdArrayKeys[i]);
            dict[kPDTAdArrayKeys[i]] = [NSMutableArray array];
        }
        for (id child in dict.allValues) PDTWalkJSON(child, prefs, homeFeed, place, depth + 1);
        return;
    }
    if (![value isKindOfClass:NSMutableArray.class]) return;
    NSMutableArray *array = value;

    NSMutableSet *mutedIDs = nil;
    if (prefs.mutedUsers) {
        for (id el in array) {
            if (![el isKindOfClass:NSDictionary.class]) continue;
            id node = ((NSDictionary *)el)[@"node"];
            NSDictionary *comment = [node isKindOfClass:NSDictionary.class] ? node : el;
            if (!PDTJSONNodeAuthorIsMuted(comment)) continue;
            NSString *cid = PDTNormalizedCommentID(comment[@"id"]);
            if (!cid) continue;
            if (!mutedIDs) mutedIDs = [NSMutableSet set];
            [mutedIDs addObject:cid];
        }
    }

    [array filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(id el, NSDictionary *bindings) {
        if (![el isKindOfClass:NSDictionary.class]) return YES;
        PDTCompatOption reason = PDTSubtreeDropReason(el, prefs, homeFeed, 0);
        if (reason != PDTCompatOptionNone) {
            PDTCOMPAT_ACTED_ON(reason, place, @"%@", PDTCompatItemType(el));
            return NO;
        }
        if (mutedIDs.count) {
            NSDictionary *entry = el;
            id node = entry[@"node"];
            NSDictionary *comment = [node isKindOfClass:NSDictionary.class] ? node : entry;
            NSString *parent = PDTNormalizedCommentID(entry[@"parentId"]) ?: PDTNormalizedCommentID(comment[@"parentId"]);
            if (parent && [mutedIDs containsObject:parent]) {
                PDTCOMPAT_ACTED(PDTCompatMutedUsers, @"Reply to a muted user");
                return NO;
            }
        }
        return YES;
    }]];

    for (id child in array) PDTWalkJSON(child, prefs, homeFeed, place, depth + 1);
}

// Awards on one post or comment: the list and the award button. Proven only where there were some.
static void PDTApplyAwards(NSMutableDictionary *node, PrimeDitPrefs prefs, NSString *path) {
    PDTCOMPAT_REACHED(PDTCompatAwards, path);
    id awardings = node[@"awardings"];
    BOOL some = ([awardings isKindOfClass:NSArray.class] && [(NSArray *)awardings count] > 0) ||
                PDTDictTruthy(node[@"isGildable"]);
    if (!prefs.awards) {
        if (some) PDTCOMPAT_READY_ON(PDTCompatAwards, path);
        return;
    }
    node[@"awardings"] = @[];
    node[@"isGildable"] = @NO;
    if (some) PDTCOMPAT_ACTED_ON(PDTCompatAwards, path, @"%@", node[@"__typename"]);
}

// Votes on one post, one comment or the buttons under a post, with the shares and reposts
// Reddit writes next to them.
static void PDTApplyCounts(NSMutableDictionary *node, PrimeDitPrefs prefs, NSString *path) {
    PDTCOMPAT_REACHED(PDTCompatCounts, path);
    NSArray<NSString *> *written = @[ @"shareCount", @"repostCount" ];
#if PRIMEDIT_DEBUG
    for (NSString *key in written)
        if ([node[key] isKindOfClass:NSNumber.class]) PDTCOMPAT_REACHED(PDTCompatCounts, @"shares & reposts");
#endif
    if (!prefs.scores) {
        PDTCOMPAT_READY(PDTCompatCounts);
        return;
    }
    node[@"isScoreHidden"] = @YES;
    for (NSString *key in written)
        if (node[key]) node[key] = NSNull.null;
    PDTCOMPAT_ACTED(PDTCompatCounts, @"%@", node[@"__typename"]);
}

static void filterNode(NSMutableDictionary *node, PrimeDitPrefs prefs, NSString *place) {
    if (![node isKindOfClass:NSMutableDictionary.class]) return;

    // Only dictionaries with a string __typename are handled.
    NSString *typeName = node[@"__typename"];
    if (![typeName isKindOfClass:NSString.class]) return;

    if ([typeName isEqualToString:@"SubredditPost"] || [typeName isEqualToString:@"ProfilePost"]) {
        PDTApplyAwards(node, prefs, @"posts");
        PDTApplyCounts(node, prefs, @"posts");
        if (prefs.nsfw && [node[@"isNsfw"] boolValue]) node[@"isHidden"] = @YES;
    }
    else if ([typeName isEqualToString:@"PostPreviewComponent"]) {
        // Reddit 2026.50's other card for a post, which holds the post itself.
        if (PDTRecommendation(node)) PDTCOMPAT_READY(PDTCompatRecommended);
        filterNode(node[@"post"], prefs, place);
    }
    else if ([typeName isEqualToString:@"Comment"]) {
        PDTApplyAwards(node, prefs, @"comments");
        PDTApplyCounts(node, prefs, @"comments");
        PDTCOMPAT_REACHED(PDTCompatAutoMod, @"comments");
        NSDictionary *authorInfo = node[@"authorInfo"];
        id authorId = [authorInfo isKindOfClass:NSDictionary.class] ? authorInfo[@"id"] : nil;
        if ([authorId isKindOfClass:NSString.class] && [authorId isEqualToString:@"t2_6l4z3"]) {
            if (prefs.automod) {
                node[@"isInitiallyCollapsed"] = @YES;
                PDTCOMPAT_ACTED(PDTCompatAutoMod, @"AutoMod comment collapsed");
            } else {
                PDTCOMPAT_READY(PDTCompatAutoMod);
            }
        }
    }
    else if ([typeName isEqualToString:@"CellGroup"]) {
        // Promoted: a cell group carrying an ad payload is emptied.
        if ([node[@"adPayload"] isKindOfClass:NSDictionary.class]) {
            if (prefs.promoted) {
                node[@"cells"] = @[];
                PDTCOMPAT_ACTED_ON(PDTCompatPromoted, place, @"Ad cell group emptied");
                return;
            }
            PDTCOMPAT_READY_ON(PDTCompatPromoted, place);
        }

        // Recommended: the group is emptied.
        NSDictionary *recommendation = PDTRecommendation(node);
        if (recommendation && prefs.recommended) {
            node[@"cells"] = @[];
            PDTCOMPAT_ACTED(PDTCompatRecommended, @"%@", recommendation[@"typeName"]);
            return;
        }
        if (recommendation) PDTCOMPAT_READY(PDTCompatRecommended);

        // Counts under the group's posts; Reddit 2026.50 reads no awards there.
        NSMutableArray *cells = node[@"cells"];
        if ([cells isKindOfClass:NSMutableArray.class]) {
            for (NSMutableDictionary *cell in cells) {
                if (![cell isKindOfClass:NSMutableDictionary.class]) continue;
                if ([@[ @"ActionCell", @"MetricCell" ] containsObject:cell[@"__typename"] ?: @""])
                    PDTApplyCounts(cell, prefs, @"action cells");
            }
        }
    }
    else if ([typeName isEqualToString:@"AdPost"]) {
        if (prefs.promoted) {
            node[@"isHidden"] = @YES;
            PDTCOMPAT_ACTED_ON(PDTCompatPromoted, place, @"AdPost hidden");
        } else {
            PDTCOMPAT_READY_ON(PDTCompatPromoted, place);
        }
    }
}

// Schema-agnostic filtering for unknown operations, and the fallback when a known
// operation's fixed address no longer resolves after a Reddit update.
static void filterGenericResponse(NSMutableDictionary *json, PrimeDitPrefs prefs, NSString *place) {
    if (![json[@"data"] isKindOfClass:NSDictionary.class]) return;

    NSDictionary *dataDict = json[@"data"];
    id root = dataDict.allValues.firstObject;

    if ([root isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *rootDict = (NSMutableDictionary *)root;

        for (id child in rootDict.allValues) {
            id edges = [child isKindOfClass:NSDictionary.class] ? ((NSDictionary *)child)[@"edges"] : nil;
            if (![edges isKindOfClass:NSArray.class]) continue;
            for (NSMutableDictionary *edge in (NSArray *)edges)
                if ([edge isKindOfClass:NSDictionary.class]) filterNode(edge[@"node"], prefs, place);
        }

        id commentForest = rootDict[@"commentForest"];
        if ([commentForest isKindOfClass:NSDictionary.class]) {
            id trees = ((NSDictionary *)commentForest)[@"trees"];
            if ([trees isKindOfClass:NSArray.class]) {
                for (NSMutableDictionary *tree in (NSArray *)trees)
                    if ([tree isKindOfClass:NSDictionary.class])
                        filterNode(tree[@"node"], prefs, place);
            }
        }

        if (prefs.promoted && rootDict[@"commentsPageAds"])
            rootDict[@"commentsPageAds"] = @[];

        if (prefs.promoted && rootDict[@"commentTreeAds"])
            rootDict[@"commentTreeAds"] = @[];

        if (prefs.promoted && rootDict[@"pdpCommentsAds"])
            rootDict[@"pdpCommentsAds"] = @[];

        if (rootDict[@"recommendations"] && prefs.recommended) {
            rootDict[@"recommendations"] = @[];
            PDTCOMPAT_ACTED(PDTCompatRecommended, @"Recommendations list cleared");
        } else if ([rootDict[@"recommendations"] isKindOfClass:NSArray.class] &&
                   [(NSArray *)rootDict[@"recommendations"] count]) {
            PDTCOMPAT_READY(PDTCompatRecommended);
        }

    } else if ([root isKindOfClass:NSArray.class]) {
        for (NSMutableDictionary *node in (NSArray *)root)
            filterNode(node, prefs, place);
    }
}

#if PRIMEDIT_DEBUG
// Whether the user's options remove what an option stands for.
static BOOL PDTPrefsHave(PrimeDitPrefs prefs, PDTCompatOption option) {
    switch (option) {
        case PDTCompatPromoted: return prefs.promoted;
        case PDTCompatRecommended: return prefs.recommended;
        case PDTCompatNSFW: return prefs.nsfw;
        case PDTCompatSpoilers: return prefs.spoilers;
        case PDTCompatCommunityRecs: return prefs.recommendationCarousels;
        case PDTCompatSuggestionCards: return prefs.extraFeedCards;
        case PDTCompatAIAnswers: return prefs.aiBoxes;
        case PDTCompatShopping: return prefs.shopping;
        case PDTCompatGameCards: return prefs.gameCards;
        case PDTCompatVisitedPosts: return prefs.hideVisitedPosts;
        case PDTCompatRemovedComments: return prefs.removedComments;
        case PDTCompatKeywords: return prefs.keywordsEnabled;
        case PDTCompatSubreddits: return prefs.subredditsEnabled;
        case PDTCompatMutedUsers: return prefs.mutedUsers;
        default: return NO;
    }
}

// Every removing option on, as the check reads what reaches the app; a list
// filter only with something in its list.
static PrimeDitPrefs PDTAllRemoving(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    PrimeDitPrefs all = {0};
    all.promoted = all.recommended = all.nsfw = all.spoilers = YES;
    all.recommendationCarousels = all.extraFeedCards = all.aiBoxes = all.shopping = all.gameCards = YES;
    all.hideVisitedPosts = all.removedComments = YES;
    all.keywordsEnabled = [defaults arrayForKey:kPrimeDitKeywords].count > 0;
    all.subredditsEnabled = [defaults arrayForKey:kPrimeDitSubreddits].count > 0;
    all.mutedUsers = [defaults arrayForKey:kPrimeDitMutedUsers].count > 0;
    return all;
}

// The check, on what reaches the app: the fields each filter reads, the feed
// cards no filter knows, and the post with the most comments for the check to open.
static void PDTCompatInspectNode(NSDictionary *node, NSString *type, PrimeDitPrefs all, BOOL homeFeed) {
    if ([type hasSuffix:@"FeedUnit"]) {
        if (PDTFeedUnitDropReason(node, all) == PDTCompatOptionNone) PDTCompatRecordFeedUnit(type);
        return;
    }
    BOOL isPost = [type isEqualToString:@"SubredditPost"] || [type isEqualToString:@"ProfilePost"];
    BOOL isComment = [type isEqualToString:@"Comment"];
    if (!isPost && !isComment) return;
    NSDictionary *author = [node[@"authorInfo"] isKindOfClass:NSDictionary.class] ? node[@"authorInfo"] : nil;
    PDTCompatRecordField(PDTCompatMutedUsers, @"authorInfo.displayName",
                         author[@"displayName"] != nil || author[@"prefixedName"] != nil);
    if (isComment) {
        PDTCompatRecordField(PDTCompatAutoMod, @"authorInfo.id", author[@"id"] != nil);
        return;
    }
    PDTCompatRecordField(PDTCompatNSFW, @"isNsfw", node[@"isNsfw"] != nil || node[@"over18"] != nil ||
                                                       node[@"over_18"] != nil || node[@"isAdultContent"] != nil ||
                                                       node[@"isNSFW"] != nil);
    PDTCompatRecordField(PDTCompatSpoilers, @"isSpoiler", node[@"isSpoiler"] != nil);
    NSDictionary *subreddit = [node[@"subreddit"] isKindOfClass:NSDictionary.class] ? node[@"subreddit"] : nil;
    PDTCompatRecordField(PDTCompatSubreddits, @"subreddit.name", node[@"prefixedName"] != nil ||
                                                                     subreddit[@"name"] != nil ||
                                                                     subreddit[@"prefixedName"] != nil);
    if (homeFeed) PDTCompatRecordField(PDTCompatVisitedPosts, @"isVisited", node[@"isVisited"] != nil);
    id comments = node[@"commentCount"];
    if ([comments isKindOfClass:NSNumber.class] && !PDTDictTruthy(node[@"isNsfw"]))
        PDTCompatNotePost(node[@"permalink"], [comments integerValue]);
}

// Feed cards of a type no filter knows: any element of a feed list that is neither a post,
// a comment, an ad nor a group of cells, and that no option would remove.
static void PDTCompatInspectFeedCards(id edges, PrimeDitPrefs all, BOOL homeFeed) {
    if (![edges isKindOfClass:NSArray.class]) return;
    NSSet<NSString *> *known = [NSSet setWithArray:@[ @"SubredditPost", @"ProfilePost", @"AdPost", @"Comment",
                                                      @"DeletedComment", @"CellGroup", @"PostPreviewComponent" ]];
    for (id edge in (NSArray *)edges) {
        id card = [edge isKindOfClass:NSDictionary.class] ? ((NSDictionary *)edge)[@"node"] : nil;
        NSString *type = [card isKindOfClass:NSDictionary.class] ? ((NSDictionary *)card)[@"__typename"] : nil;
        if (![type isKindOfClass:NSString.class] || [known containsObject:type]) continue;
        if ([type hasSuffix:@"FeedUnit"]) continue;
        if (PDTSubtreeDropReason(card, all, homeFeed, 0) == PDTCompatOptionNone) PDTCompatRecordFeedUnit(type);
    }
}

// An item left in a list that an option on should have removed is a failure; one
// that an option off would have removed proves that option ready. Shopping leaves the
// product pages, which have no place, whole: what they hold proves nothing.
static void PDTCompatInspectJSON(id value, PrimeDitPrefs prefs, PrimeDitPrefs all, BOOL homeFeed, NSString *place,
                                 int depth) {
    if (depth > 48) return;
    if ([value isKindOfClass:NSArray.class]) {
        for (id child in (NSArray *)value) {
            if ([child isKindOfClass:NSDictionary.class]) {
                PDTCompatOption match = PDTSubtreeDropReason(child, all, homeFeed, 0);
                if (match != PDTCompatOptionNone && PDTPrefsHave(prefs, match))
                    PDTCOMPAT_FAIL(match, @"An item it should remove reached the app (%@)", PDTCompatItemType(child));
                else if (match != PDTCompatOptionNone && (place || match != PDTCompatShopping))
                    PDTCOMPAT_READY_ON(match, place);
            }
            PDTCompatInspectJSON(child, prefs, all, homeFeed, place, depth + 1);
        }
        return;
    }
    if (![value isKindOfClass:NSDictionary.class]) return;
    NSDictionary *node = value;
    NSString *type = node[@"__typename"];
    if ([type isKindOfClass:NSString.class]) PDTCompatInspectNode(node, type, all, homeFeed);
    PDTCompatInspectFeedCards(node[@"edges"], all, homeFeed);
    for (id child in node.allValues) PDTCompatInspectJSON(child, prefs, all, homeFeed, place, depth + 1);
}

// Whether an answer carries what the filters read: a post, a comment, an ad, a group of
// cells or a feed card.
static BOOL PDTCompatHoldsCards(id value, int depth) {
    if (depth > 48) return NO;
    if ([value isKindOfClass:NSArray.class]) {
        for (id child in (NSArray *)value)
            if (PDTCompatHoldsCards(child, depth + 1)) return YES;
        return NO;
    }
    if (![value isKindOfClass:NSDictionary.class]) return NO;
    NSString *type = ((NSDictionary *)value)[@"__typename"];
    if ([type isKindOfClass:NSString.class])
        for (NSString *end in @[ @"Post", @"Comment", @"CellGroup", @"FeedUnit" ])
            if ([type hasSuffix:end]) return YES;
    for (id child in ((NSDictionary *)value).allValues)
        if (PDTCompatHoldsCards(child, depth + 1)) return YES;
    return NO;
}

// Every filter reads every answer: its place is seen for each option that acts there, on
// or off. A product page is no such place.
static void PDTCompatInspectAnswer(NSString *operation, id json, PrimeDitPrefs prefs, BOOL homeFeed, NSString *place) {
    if (PDTIsShoppingPage(operation)) place = nil;
    if ([place isEqualToString:@"drawer"] || (place && PDTCompatHoldsCards(json, 0))) {
        for (NSNumber *option in @[ @(PDTCompatPromoted), @(PDTCompatAIAnswers), @(PDTCompatShopping),
                                    @(PDTCompatGameCards), @(PDTCompatKeywords), @(PDTCompatSubreddits),
                                    @(PDTCompatMutedUsers) ])
            PDTCOMPAT_REACHED(option.integerValue, place);
    }
    PDTCompatInspectJSON(json, prefs, PDTAllRemoving(), homeFeed, place, 0);
}

#define PDTCOMPAT_INSPECT(operation, json, prefs, homeFeed, place) \
    PDTCompatInspectAnswer((operation), (json), (prefs), (homeFeed), (place))
#else
#define PDTCOMPAT_INSPECT(operation, json, prefs, homeFeed, place) \
    do {                                                    \
    } while (0)
#endif

%hook NSURLSession
- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request
                            completionHandler:(void (^)(NSData *data, NSURLResponse *response,
                                                        NSError *error))completionHandler {
    if (![request.URL.host hasPrefix:@"gql"] &&
            ![request.URL.host hasPrefix:@"oauth"])
        return %orig;
    if (PDTIsFollowingRequest(request)) return %orig;

    // Prevent crashes if the underlying method passed a nil completion handler
    if (!completionHandler) {
        return %orig;
    }

    void (^newCompletionHandler)(NSData *, NSURLResponse *, NSError *) =
            ^(NSData *data, NSURLResponse *response, NSError *error) {
                // Errors and empty payloads pass through untouched.
                if (error || !data || data.length == 0) return completionHandler(data, response, error);

                // Operation name, from the request body or the URL query.
                NSString *operationName = @"Unknown";

                NSString *bodyString = nil;
                if (request.HTTPBody) {
                    bodyString = [[NSString alloc] initWithData:request.HTTPBody encoding:NSUTF8StringEncoding];
                    if (bodyString) {
                        // A regex reads the name without parsing the whole body.
                        NSRegularExpression *regex =
                            [NSRegularExpression regularExpressionWithPattern:@"\"(?:operationName|id)\"\\s*:\\s*\"([^\"]+)\""
                                                                      options:0
                                                                        error:nil];
                        NSTextCheckingResult *match = [regex firstMatchInString:bodyString
                                                                        options:0
                                                                          range:NSMakeRange(0, bodyString.length)];
                        if (match && match.numberOfRanges > 1) {
                            operationName = [bodyString substringWithRange:[match rangeAtIndex:1]];
                        }
                    }
                } else if ([request.URL.query containsString:@"operationName="]) {
                    NSArray *components = [request.URL.query componentsSeparatedByString:@"&"];
                    for (NSString *param in components) {
                        if ([param hasPrefix:@"operationName="]) {
                            operationName = [param substringFromIndex:14];
                            break;
                        }
                    }
                }

#if PRIMEDIT_DEBUG
                PDTProbeIgnoredAnswer(operationName, bodyString, data);
#endif
                // Operations that never carry feed content skip parsing.
                if ([ignoredOperationsSet containsObject:operationName]) {
                    return completionHandler(data, response, error);
                }

                NSError *jsonError = nil;
                id jsonObject = [NSJSONSerialization JSONObjectWithData:data
                                                                options:NSJSONReadingMutableContainers
                                                                  error:&jsonError];

                if (jsonError || !jsonObject || ![jsonObject isKindOfClass:NSDictionary.class]) {
                    return completionHandler(data, response, error);
                }

                NSMutableDictionary *json = (NSMutableDictionary *)jsonObject;
                if ([operationName isEqualToString:@"BadgeCountsV2"])
                        PDTApplySplitTabBadges([json valueForKeyPath:@"data.badgeIndicators"]);

                PrimeDitPrefs prefs = globalPrefs;
                if (PDTIsShoppingPage(operationName)) prefs.shopping = NO;
                BOOL homeFeed = PDTIsHomeFeedRequest(operationName, bodyString);
                PDTCOMPAT_RESPONSE(operationName);
                NSString *place = PDTPlaceOf(operationName);
#if PRIMEDIT_DEBUG
                PDTProbeAnswer(operationName);
                // A Home feed answer without a page cursor starts the feed again from its top.
                if (homeFeed) {
                    NSRange cursor = [bodyString rangeOfString:@"\"after\"\\s*:\\s*\""
                                                       options:NSRegularExpressionSearch];
                    PDTCompatHomeFeedAnswered(operationName, cursor.location == NSNotFound);
                }
#endif

                // Fast path based on known schemas.
                NSString *feedList = PDTFeedList(operationName);
                if (feedList) {
                    id edges = [json valueForKeyPath:feedList];
                    BOOL resolved = [edges isKindOfClass:NSArray.class];
                    PDT_RECORD_DATA_PATH([feedList containsString:@"popular"] ? @"PopularFeedSdui" : @"HomeFeedSdui",
                                         feedList, resolved, json, PDTDataShapeEdges);

                    if (resolved) {
                        for (NSMutableDictionary *edge in (NSArray *)edges)
                            filterNode(edge[@"node"], prefs, place);
                    } else {
                        filterGenericResponse(json, prefs, place);
                    }
                } else if ([operationName isEqualToString:@"FeedPostDetailsByIds"]) {
                    id nodes = [json valueForKeyPath:@"data.postsInfoByIds"];
                    BOOL resolved = [nodes isKindOfClass:NSArray.class];
                    PDT_RECORD_DATA_PATH(@"FeedPostDetailsByIds", @"data.postsInfoByIds", resolved, json,
                                         PDTDataShapeNodeArray);

                    if (resolved) {
                        for (NSMutableDictionary *node in (NSArray *)nodes)
                            filterNode(node, prefs, place);
                    } else {
                        filterGenericResponse(json, prefs, place);
                    }
                } else if ([operationName isEqualToString:@"PostInfoByIdComments"] ||
                           [operationName isEqualToString:@"PostInfoById"]) {
                    NSMutableDictionary *postInfo = [json valueForKeyPath:@"data.postInfoById"];
                    id trees = [postInfo valueForKeyPath:@"commentForest.trees"];
                    // A post without comments has no commentForest; that still counts as resolved.
                    BOOL resolved = [trees isKindOfClass:NSArray.class] ||
                                    ([postInfo isKindOfClass:NSDictionary.class] && postInfo[@"commentForest"] == nil);
                    PDT_RECORD_DATA_PATH(@"PostInfoById", @"data.postInfoById.commentForest.trees", resolved, json,
                                         PDTDataShapeTrees);

                    if (resolved) {
                        if ([trees isKindOfClass:NSArray.class]) {
                            for (NSMutableDictionary *tree in (NSArray *)trees)
                                filterNode(tree[@"node"], prefs, place);
                        }
                    } else {
                        filterGenericResponse(json, prefs, place);
                    }
                    if ([postInfo isKindOfClass:NSDictionary.class]) {
                        filterNode(postInfo, prefs, place);
                    }
                } else if ([operationName isEqualToString:@"PdpCommentsAds"]) {
                    // Locate the comment-ads container, then clear it if Promoted filtering is on.
                    NSMutableDictionary *adContainer = nil;
                    if ([json[@"data"] isKindOfClass:NSDictionary.class]) {
                        NSMutableDictionary *dataDict = json[@"data"];
                        id container = dataDict.allValues.firstObject;
                        if ([container isKindOfClass:NSMutableDictionary.class] &&
                            ((NSMutableDictionary *)container)[@"pdpCommentsAds"]) {
                            adContainer = (NSMutableDictionary *)container;
                        }
                    }
                    BOOL resolved = (adContainer != nil);
                    PDT_RECORD_DATA_PATH(@"PdpCommentsAds", @"data.*.pdpCommentsAds", resolved, json, PDTDataShapeCommentsAds);

                    BOOL hasAds = [adContainer[@"pdpCommentsAds"] isKindOfClass:NSArray.class] &&
                                  [(NSArray *)adContainer[@"pdpCommentsAds"] count] > 0;
                    if (prefs.promoted) {
                        if (resolved) {
                            if (hasAds) PDTCOMPAT_ACTED_ON(PDTCompatPromoted, place, @"Comment ads cleared");
                            adContainer[@"pdpCommentsAds"] = @[];
                        } else {
                            filterGenericResponse(json, prefs, place);
                        }
                    } else if (hasAds) {
                        PDTCOMPAT_READY_ON(PDTCompatPromoted, place);
                    }
                } else {
                    // Unknown operation (e.g. ProfileFeedSdui): use the generic filter.
                    filterGenericResponse(json, prefs, place);
                }

                if (PDTAnyDropEnabled(prefs))
                        PDTWalkJSON(json, prefs, homeFeed, place, 0);
                PDTCOMPAT_INSPECT(operationName, json, prefs, homeFeed, place);

                NSData *modifiedData = [NSJSONSerialization dataWithJSONObject:json options:0 error:nil];
                completionHandler(modifiedData ?: data, response, error);
            };
    return %orig(request, PDTMixFollowing(self, request, newCompletionHandler));
}
%end

%ctor {
    ignoredOperationsSet = [[NSSet alloc] initWithObjects:
            @"GetAccount", @"FetchIdentityPreferences", @"DynamicConfigsByNames",
            @"GetAllExperimentVariantsAndProperties", @"GetFirstLaunchExperimentVariantsAndProperties",
            @"UserLocation", @"CookiePreferences", @"FetchSubscribedSubreddits", @"AdsOffRedditPreferences", @"Age",
            @"RecommendedPrompts", @"EnrollInGamification", @"GetEligibleUXExperiencesAndTriggers",
            @"GetUserAdEligibility",
            @"GoldBalances", @"PaymentSubscriptions", @"FeaturedDevvitGame", @"ModQueueNewItemCount",
            @"LastModeratedSubredditName", @"AwardProductOffers", @"BlockedRedditors", @"GamesPreferences",
            @"GetRedditUsersByIds", @"SubredditsForNames", @"SubredditsForIds", @"ExposeExperimentBatch",
            @"GetProfilePostFlairTemplates", @"GetRedditorByNameApollo", @"GetActiveSubreddits",
            @"UserPublicTrophies", @"BrandToolsStatus", nil];
    %init;
}
