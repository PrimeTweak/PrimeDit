#import "PDTProbe.h"

#if PRIMEDIT_DEBUG

#import <objc/message.h>
#import <objc/runtime.h>

static const NSUInteger kPDTProbeMostLines = 30;
static const NSUInteger kPDTProbeMostPosts = 600;
static const int kPDTProbeDeepest = 14;

static NSObject *gProbeLock;
static CFAbsoluteTime gProbeStart;
static NSMutableDictionary<NSString *, NSString *> *gExperiments;
static NSMutableDictionary<NSString *, NSNumber *> *gExperimentAnswers;
static NSMutableOrderedSet<NSString *> *gExperiences;
static NSMutableSet<NSString *> *gFollowed;
static NSMutableDictionary<NSString *, NSMutableDictionary *> *gFeeds;
static NSMutableArray<NSString *> *gFeedOrder;
static NSString *gLastFeed;
static CFAbsoluteTime gLastFeedTime;
static CFAbsoluteTime gTapTime;
static NSMutableArray<NSString *> *gCounts;
static NSMutableSet<NSString *> *gCountPlaces;
static NSMutableArray<NSString *> *gScreens;
static NSMutableSet<NSString *> *gScreenKeys;
static NSMutableArray<NSString *> *gViews;
static NSMutableArray<NSString *> *gHomeTabs;

// The experiments behind Home's bar and behind the new cards, pop-ups and counts.
static NSArray<NSString *> *PDTProbeExperiments(void) {
    return @[ @"ios_for_you_following", @"ios_home_popular_tab", @"ios_news_feed_home_tab", @"ios_following_feed_cuj",
              @"ios_share_nudge_v2_gate", @"ios_share_count_display", @"ios_devvit_home_daily_games",
              @"ios_devvit_up_next_enabled", @"ios_posting_from_top_feed", @"ios_comment_from_feed_cta",
              @"ios_incognito_nux" ];
}

#pragma mark - Words

static NSString *PDTProbeSince(void) {
    return [NSString stringWithFormat:@"+%.0f s", CFAbsoluteTimeGetCurrent() - gProbeStart];
}

static void PDTProbeAdd(NSMutableArray<NSString *> *lines, NSString *line) {
    @synchronized (gProbeLock) {
        if (lines.count < kPDTProbeMostLines) [lines addObject:line];
    }
}

static NSString *PDTProbeCut(NSString *text, NSUInteger longest) {
    return text.length > longest ? [[text substringToIndex:longest] stringByAppendingString:@"\u2026"] : text;
}

// A value in a few words: numbers and short strings as they are, containers by their keys.
static NSString *PDTProbeBrief(id value) {
    if ([value isKindOfClass:NSString.class]) return PDTProbeCut(value, 40);
    if ([value isKindOfClass:NSNumber.class]) return [value stringValue];
    if ([value isKindOfClass:NSArray.class]) return [NSString stringWithFormat:@"[%lu]", (unsigned long)[value count]];
    if ([value isKindOfClass:NSDictionary.class]) {
        NSArray *keys = [[(NSDictionary *)value allKeys] sortedArrayUsingSelector:@selector(compare:)];
        if (keys.count > 6) keys = [keys subarrayWithRange:NSMakeRange(0, 6)];
        return [NSString stringWithFormat:@"{%@}", [keys componentsJoinedByString:@","]];
    }
    return value == NSNull.null ? @"null" : @"?";
}

static NSString *PDTProbeCompact(id value) {
    if (![NSJSONSerialization isValidJSONObject:value]) return PDTProbeBrief(value);
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingSortedKeys error:nil];
    NSString *text = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
    return PDTProbeCut(text ?: @"?", 160);
}

static NSString *PDTProbeCommunity(NSString *name) {
    NSString *lower = name.lowercaseString;
    return [lower hasPrefix:@"r/"] ? [lower substringFromIndex:2] : lower;
}

static id PDTProbeParse(NSString *text) {
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    return data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
}

// Every dictionary under a value, with its path, down to a depth.
static void PDTProbeWalk(id value, NSString *path, int depth, void (^visit)(NSDictionary *dict, NSString *path)) {
    if (depth > kPDTProbeDeepest) return;
    if ([value isKindOfClass:NSArray.class]) {
        for (id child in (NSArray *)value) PDTProbeWalk(child, [path stringByAppendingString:@"[]"], depth + 1, visit);
        return;
    }
    if (![value isKindOfClass:NSDictionary.class]) return;
    visit(value, path);
    [(NSDictionary *)value enumerateKeysAndObjectsUsingBlock:^(id key, id child, BOOL *stop) {
        if ([child isKindOfClass:NSDictionary.class] || [child isKindOfClass:NSArray.class])
            PDTProbeWalk(child, [NSString stringWithFormat:@"%@.%@", path, key], depth + 1, visit);
    }];
}

#pragma mark - Experiments and the communities followed

// An experiment of the list, as a key or as the name inside an entry, with what Reddit set.
static void PDTProbeFindExperiments(id root, NSString *operation) {
    NSArray<NSString *> *names = PDTProbeExperiments();
    PDTProbeWalk(root, @"", 0, ^(NSDictionary *dict, NSString *path) {
        [dict enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
            NSString *found = nil;
            NSString *what = nil;
            if ([names containsObject:key]) {
                found = key;
                what = PDTProbeCompact(value);
            } else if ([value isKindOfClass:NSString.class] && [names containsObject:value]) {
                found = value;
                NSMutableDictionary *rest = [dict mutableCopy];
                [rest removeObjectForKey:key];
                what = PDTProbeCompact(rest);
            }
            if (!found) return;
            @synchronized (gProbeLock) {
                gExperiments[found] = [NSString stringWithFormat:@"%@ \u00b7 %@ %@", what, operation, PDTProbeSince()];
            }
        }];
    });
}

// The names of the UX experiences Reddit says the account may see: its nudges and tutorials.
static void PDTProbeFindExperiences(id root) {
    PDTProbeWalk(root, @"", 0, ^(NSDictionary *dict, NSString *path) {
        for (NSString *key in @[ @"name", @"experienceName", @"experienceType", @"type" ]) {
            id value = dict[key];
            if (![value isKindOfClass:NSString.class] || [value length] == 0 || [value length] > 60) continue;
            @synchronized (gProbeLock) {
                if (gExperiences.count < 40) [gExperiences addObject:value];
            }
        }
    });
}

static void PDTProbeFindFollowed(id root, BOOL list) {
    PDTProbeWalk(root, @"", 0, ^(NSDictionary *dict, NSString *path) {
        id name = dict[@"name"];
        BOOL followed = [dict[@"isSubscribed"] isEqual:@YES] || (list && [dict[@"__typename"] isEqual:@"Subreddit"]);
        if (![name isKindOfClass:NSString.class] || !followed) return;
        @synchronized (gProbeLock) {
            [gFollowed addObject:PDTProbeCommunity(name)];
        }
    });
}

void PDTProbeIgnoredAnswer(NSString *operation, NSString *body, NSData *data) {
    BOOL experiments = [operation containsString:@"Experiment"] || [operation containsString:@"DynamicConfig"];
    BOOL experiences = [operation containsString:@"UXExperience"];
    BOOL followed = [operation isEqualToString:@"FetchSubscribedSubreddits"];
    if (!experiments && !experiences && !followed) return;
    id answer = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    @synchronized (gProbeLock) {
        gExperimentAnswers[operation] = @(gExperimentAnswers[operation].integerValue + 1);
    }
    if (followed) PDTProbeFindFollowed(answer, YES);
    if (experiences) PDTProbeFindExperiences(answer);
    if (!experiments) return;
    PDTProbeFindExperiments(answer, operation);
    id sent = PDTProbeParse(body);
    if (sent) PDTProbeFindExperiments(sent, [operation stringByAppendingString:@" (sent)"]);
}

#pragma mark - Feeds

static BOOL PDTProbeIsFeed(NSString *operation) {
    if (![operation containsString:@"Feed"]) return NO;
    for (NSString *other in @[ @"Details", @"Preference", @"Setting", @"Badge" ])
        if ([operation containsString:other]) return NO;
    return YES;
}

// The variables a request was sent with; cursors only by name.
static NSString *PDTProbeVariables(NSString *body) {
    id request = PDTProbeParse(body);
    NSDictionary *variables = [request isKindOfClass:NSDictionary.class] ? request[@"variables"] : nil;
    if (![variables isKindOfClass:NSDictionary.class]) return @"no variables";
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *key in [variables.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSString *lower = key.lowercaseString;
        BOOL cursor = [lower containsString:@"after"] || [lower containsString:@"cursor"];
        [parts addObject:[NSString stringWithFormat:@"%@=%@", key, cursor ? @"\u2026" : PDTProbeBrief(variables[key])]];
    }
    return [parts componentsJoinedByString:@" "];
}

// The first list of cards in an answer, with where it sits.
static NSArray *PDTProbeEdges(NSDictionary *json, NSMutableString *where) {
    NSMutableArray *queue = [NSMutableArray arrayWithObject:@[ json[@"data"] ?: json, @"data" ]];
    for (NSUInteger index = 0; index < queue.count && index < 400; index++) {
        id value = queue[index][0];
        NSString *path = queue[index][1];
        if (![value isKindOfClass:NSDictionary.class]) continue;
        if ([value[@"edges"] isKindOfClass:NSArray.class]) {
            [where setString:[path stringByAppendingString:@".edges"]];
            return value[@"edges"];
        }
        for (NSString *key in (NSDictionary *)value)
            if ([value[key] isKindOfClass:NSDictionary.class])
                [queue addObject:@[ value[key], [NSString stringWithFormat:@"%@.%@", path, key] ]];
    }
    return nil;
}

// The first post under a card, its community, and whether the account follows it.
static void PDTProbePostIn(id value, int depth, NSMutableDictionary *found) {
    if (depth > 8) return;
    if ([value isKindOfClass:NSArray.class]) {
        for (id child in (NSArray *)value) PDTProbePostIn(child, depth + 1, found);
        return;
    }
    if (![value isKindOfClass:NSDictionary.class]) return;
    NSDictionary *dict = value;
    id identifier = dict[@"id"];
    if (!found[@"post"] && [identifier isKindOfClass:NSString.class] && [identifier hasPrefix:@"t3_"])
        found[@"post"] = identifier;
    NSDictionary *subreddit = [dict[@"subreddit"] isKindOfClass:NSDictionary.class] ? dict[@"subreddit"] : nil;
    if (!found[@"community"] && [subreddit[@"name"] isKindOfClass:NSString.class])
        found[@"community"] = PDTProbeCommunity(subreddit[@"name"]);
    id followed = dict[@"isSubscribed"];
    if (!found[@"followed"] && [followed isKindOfClass:NSNumber.class]) found[@"followed"] = followed;
    for (id child in dict.allValues) PDTProbePostIn(child, depth + 1, found);
}

static void PDTProbeFeedAnswer(NSString *operation, NSString *body, NSDictionary *json) {
    NSMutableString *where = [NSMutableString string];
    NSArray *edges = PDTProbeEdges(json, where);
    NSString *variables = PDTProbeVariables(body);
    NSUInteger recommended = 0, yes = 0, no = 0;
    NSMutableDictionary<NSString *, NSNumber *> *types = [NSMutableDictionary dictionary];
    NSMutableArray<NSArray<NSString *> *> *posts = [NSMutableArray array];
    for (id edge in edges) {
        id node = [edge isKindOfClass:NSDictionary.class] ? ((NSDictionary *)edge)[@"node"] : nil;
        NSDictionary *card = [node isKindOfClass:NSDictionary.class] ? node : edge;
        if (![card isKindOfClass:NSDictionary.class]) continue;
        NSString *type = [card[@"__typename"] isKindOfClass:NSString.class] ? card[@"__typename"] : @"?";
        types[type] = @(types[type].integerValue + 1);
        if ([card[@"recommendationContext"] isKindOfClass:NSDictionary.class]) recommended++;
        NSMutableDictionary *found = [NSMutableDictionary dictionary];
        PDTProbePostIn(card, 0, found);
        if (found[@"post"]) [posts addObject:@[ found[@"post"], found[@"community"] ?: @"" ]];
        if (found[@"followed"]) [found[@"followed"] boolValue] ? yes++ : no++;
    }
    @synchronized (gProbeLock) {
        NSMutableDictionary *stats = gFeeds[operation];
        if (!stats) {
            stats = [@{@"answers" : @0, @"cards" : @0, @"recommended" : @0, @"yes" : @0, @"no" : @0,
                       @"types" : [NSMutableDictionary dictionary], @"variables" : [NSMutableOrderedSet orderedSet],
                       @"posts" : [NSMutableArray array], @"where" : where.length ? [where copy] : @"no list"}
                    mutableCopy];
            gFeeds[operation] = stats;
            [gFeedOrder addObject:operation];
        }
        stats[@"answers"] = @([stats[@"answers"] integerValue] + 1);
        stats[@"cards"] = @([stats[@"cards"] integerValue] + edges.count);
        stats[@"recommended"] = @([stats[@"recommended"] integerValue] + recommended);
        stats[@"yes"] = @([stats[@"yes"] integerValue] + yes);
        stats[@"no"] = @([stats[@"no"] integerValue] + no);
        NSMutableDictionary *allTypes = stats[@"types"];
        for (NSString *type in types) allTypes[type] = @([allTypes[type] integerValue] + types[type].integerValue);
        NSMutableOrderedSet *sent = stats[@"variables"];
        if (sent.count < 3) [sent addObject:variables];
        NSMutableArray *kept = stats[@"posts"];
        for (NSArray *post in posts)
            if (kept.count < kPDTProbeMostPosts) [kept addObject:post];
        gLastFeed = [NSString stringWithFormat:@"%@ (%@)", operation, variables];
        gLastFeedTime = CFAbsoluteTimeGetCurrent();
    }
}

// Where an answer carries views, shares or social proof, once per place.
static void PDTProbeNoteCount(NSString *operation, NSString *path, NSString *key, id value) {
    NSString *lower = key.lowercaseString;
    if (![lower containsString:@"socialproof"] && ![lower containsString:@"viewcount"] &&
            ![lower containsString:@"sharecount"])
        return;
    NSString *place = [NSString stringWithFormat:@"%@ %@.%@", operation, path, key];
    @synchronized (gProbeLock) {
        if ([gCountPlaces containsObject:place] || gCounts.count >= 40) return;
        [gCountPlaces addObject:place];
        [gCounts addObject:[NSString stringWithFormat:@"%@ = %@", place, PDTProbeBrief(value)]];
    }
}

void PDTProbeAnswer(NSString *operation, NSString *body, NSDictionary *json) {
    PDTProbeWalk(json, @"", 0, ^(NSDictionary *dict, NSString *path) {
        [dict enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
            if ([key isKindOfClass:NSString.class]) PDTProbeNoteCount(operation, path, key, value);
        }];
    });
    PDTProbeFindFollowed(json, NO);
    if (PDTProbeIsFeed(operation)) PDTProbeFeedAnswer(operation, body, json);
}

NSString *PDTProbeLastFeed(void) {
    @synchronized (gProbeLock) {
        return gLastFeed ?: @"none yet";
    }
}

#pragma mark - Home's bar

static NSString *PDTProbeTextOf(UIView *view) {
    if ([view isKindOfClass:UILabel.class]) return ((UILabel *)view).text;
    if ([view isKindOfClass:UIButton.class]) return ((UIButton *)view).currentTitle ?: view.accessibilityLabel;
    return view.isAccessibilityElement ? view.accessibilityLabel : nil;
}

// The visible views with words in the top of the window, where Home keeps its bar.
static NSArray<UIView *> *PDTProbeBarViews(UIView *root) {
    UIWindow *window = root.window;
    NSMutableArray<UIView *> *found = [NSMutableArray array];
    NSMutableArray<UIView *> *queue = window ? [NSMutableArray arrayWithObject:window] : [NSMutableArray array];
    for (NSUInteger index = 0; index < queue.count && index < 6000; index++) {
        UIView *view = queue[index];
        if (view.hidden || view.alpha < 0.01) continue;
        CGRect frame = [view convertRect:view.bounds toView:window];
        if (CGRectGetMinY(frame) > 260.0) continue;
        if (CGRectGetMaxY(frame) > 44.0 && PDTProbeTextOf(view).length) [found addObject:view];
        if ([view isKindOfClass:UISegmentedControl.class]) [found addObject:view];
        [queue addObjectsFromArray:view.subviews];
    }
    return found;
}

NSString *PDTProbeHomeBar(UIView *root) {
    NSMutableOrderedSet<NSString *> *words = [NSMutableOrderedSet orderedSet];
    for (UIView *view in PDTProbeBarViews(root)) {
        if ([view isKindOfClass:UISegmentedControl.class]) {
            UISegmentedControl *segments = (UISegmentedControl *)view;
            for (NSUInteger index = 0; index < segments.numberOfSegments; index++)
                [words addObject:[segments titleForSegmentAtIndex:index] ?: @"?"];
        } else {
            [words addObject:[NSString stringWithFormat:@"%@ (%@)", PDTProbeTextOf(view),
                                                        NSStringFromClass(view.class)]];
        }
        if (words.count >= 14) break;
    }
    return words.count ? [words.array componentsJoinedByString:@" \u00b7 "] : @"nothing readable";
}

// A tap as Reddit receives one, ended on the view that was tapped.
@interface PDTProbeTap : UITapGestureRecognizer
@property(nonatomic, weak) UIView *tappedView;
@end

@implementation PDTProbeTap
- (UIGestureRecognizerState)state {
    return UIGestureRecognizerStateEnded;
}

- (UIView *)view {
    return self.tappedView;
}

- (CGPoint)locationInView:(UIView *)view {
    UIView *tapped = self.tappedView;
    return [tapped convertPoint:CGPointMake(CGRectGetMidX(tapped.bounds), CGRectGetMidY(tapped.bounds)) toView:view];
}
@end

// Hands a tap to every target of a tap gesture, read from UIKit's own list.
static BOOL PDTProbeFireTap(UIGestureRecognizer *gesture, UIView *view) {
    BOOL fired = NO;
    @try {
        Ivar list = class_getInstanceVariable(UIGestureRecognizer.class, "_targets");
        id entries = list ? object_getIvar(gesture, list) : nil;
        if (![entries isKindOfClass:NSArray.class]) return NO;
        for (id entry in (NSArray *)entries) {
            Ivar targetIvar = class_getInstanceVariable(object_getClass(entry), "_target");
            Ivar actionIvar = class_getInstanceVariable(object_getClass(entry), "_action");
            id target = targetIvar ? object_getIvar(entry, targetIvar) : nil;
            if (!target || !actionIvar) continue;
            SEL action = *(SEL *)((uint8_t *)(__bridge void *)entry + ivar_getOffset(actionIvar));
            if (!action || ![target respondsToSelector:action]) continue;
            PDTProbeTap *tap = [[PDTProbeTap alloc] initWithTarget:nil action:NULL];
            tap.tappedView = view;
            ((void (*)(id, SEL, id))objc_msgSend)(target, action, tap);
            fired = YES;
        }
    } @catch (NSException *problem) {
        return fired;
    }
    return fired;
}

// Chooses the item by that name the way its kind of view is chosen; says how, or nil.
static NSString *PDTProbeChoose(UIView *view, NSString *name) {
    if ([view isKindOfClass:UISegmentedControl.class]) {
        UISegmentedControl *segments = (UISegmentedControl *)view;
        for (NSUInteger index = 0; index < segments.numberOfSegments; index++) {
            if ([[segments titleForSegmentAtIndex:index] caseInsensitiveCompare:name] != NSOrderedSame) continue;
            segments.selectedSegmentIndex = (NSInteger)index;
            [segments sendActionsForControlEvents:UIControlEventValueChanged];
            return [@"segmented control " stringByAppendingString:NSStringFromClass(view.class)];
        }
        return nil;
    }
    if ([PDTProbeTextOf(view) caseInsensitiveCompare:name] != NSOrderedSame) return nil;
    NSUInteger hops = 0;
    for (UIView *up = view; up && hops < 6; up = up.superview, hops++) {
        NSString *kind = NSStringFromClass(up.class);
        if ([up isKindOfClass:UIControl.class]) {
            UIControl *control = (UIControl *)up;
            BOOL primary = (control.allControlEvents & UIControlEventPrimaryActionTriggered) != 0;
            [control sendActionsForControlEvents:primary ? UIControlEventPrimaryActionTriggered
                                                         : UIControlEventTouchUpInside];
            return [@"control " stringByAppendingString:kind];
        }
        if ([up isKindOfClass:UICollectionViewCell.class]) {
            UIView *list = up.superview;
            while (list && ![list isKindOfClass:UICollectionView.class]) list = list.superview;
            UICollectionView *collection = (UICollectionView *)list;
            NSIndexPath *item = [collection indexPathForCell:(UICollectionViewCell *)up];
            SEL pick = @selector(collectionView:didSelectItemAtIndexPath:);
            if (!item || ![collection.delegate respondsToSelector:pick]) continue;
            [collection selectItemAtIndexPath:item animated:NO scrollPosition:UICollectionViewScrollPositionNone];
            [collection.delegate collectionView:collection didSelectItemAtIndexPath:item];
            return [@"collection cell " stringByAppendingString:kind];
        }
        for (UIGestureRecognizer *gesture in up.gestureRecognizers)
            if ([gesture isKindOfClass:UITapGestureRecognizer.class] && PDTProbeFireTap(gesture, up))
                return [@"tap gesture on " stringByAppendingString:kind];
    }
    return [view accessibilityActivate] ? [@"accessibility on " stringByAppendingString:NSStringFromClass(view.class)]
                                        : nil;
}

NSString *PDTProbeTapHomeTab(UIView *root, NSString *name) {
    for (UIView *view in PDTProbeBarViews(root)) {
        NSString *how = PDTProbeChoose(view, name);
        if (!how) continue;
        gTapTime = CFAbsoluteTimeGetCurrent();
        return how;
    }
    return nil;
}

void PDTProbeNoteHomeTabs(NSString *line) {
    PDTProbeAdd(gHomeTabs, [NSString stringWithFormat:@"%@ \u00b7 %@", PDTProbeSince(), line]);
}

BOOL PDTProbeHomeTabsDone(void) {
    @synchronized (gProbeLock) {
        return gTapTime > 0 && gLastFeedTime > gTapTime;
    }
}

#pragma mark - Screens and views

// The first words a view shows, from its labels and buttons.
static NSString *PDTProbeWords(UIView *root, NSUInteger most) {
    NSMutableOrderedSet<NSString *> *words = [NSMutableOrderedSet orderedSet];
    NSMutableArray<UIView *> *queue = root ? [NSMutableArray arrayWithObject:root] : [NSMutableArray array];
    for (NSUInteger index = 0; index < queue.count && index < 3000 && words.count < most; index++) {
        UIView *view = queue[index];
        if (view.hidden || view.alpha < 0.01) continue;
        NSString *text = [view isKindOfClass:UILabel.class] || [view isKindOfClass:UIButton.class]
                             ? PDTProbeTextOf(view) : nil;
        if (text.length) [words addObject:[NSString stringWithFormat:@"\u201c%@\u201d", PDTProbeCut(text, 50)]];
        [queue addObjectsFromArray:view.subviews];
    }
    return words.count ? [@" \u00b7 " stringByAppendingString:[words.array componentsJoinedByString:@" \u00b7 "]] : @"";
}

static void PDTProbeScreen(UIViewController *presented) {
    NSString *name = NSStringFromClass(presented.class);
    if ([name hasPrefix:@"PDT"] || [name hasPrefix:@"FLEX"]) return;
    NSString *since = PDTProbeSince();
    __weak UIViewController *weak = presented;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIViewController *shown = weak;
        NSMutableArray<NSString *> *chain = [NSMutableArray arrayWithObject:name];
        UIViewController *inner = [shown isKindOfClass:UINavigationController.class]
                                      ? ((UINavigationController *)shown).topViewController : nil;
        if (inner) [chain addObject:NSStringFromClass(inner.class)];
        for (UIViewController *child in shown.childViewControllers)
            if (chain.count < 5) [chain addObject:NSStringFromClass(child.class)];
        NSString *words = PDTProbeWords(shown.viewIfLoaded, 3);
        NSString *key = [[chain componentsJoinedByString:@">"] stringByAppendingString:words];
        @synchronized (gProbeLock) {
            if ([gScreenKeys containsObject:key]) return;
            [gScreenKeys addObject:key];
        }
        NSString *names = [chain componentsJoinedByString:@" > "];
        PDTProbeAdd(gScreens, [NSString stringWithFormat:@"%@ \u00b7 %@%@", since, names, words]);
    });
}

// Views whose names say they nudge, teach, count or offer: their first showing of each kind.
static BOOL PDTProbeWatches(Class cls) {
    static CFMutableDictionaryRef seen;
    if (!seen) seen = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
    if (CFDictionaryContainsKey(seen, (__bridge const void *)cls)) return NO;
    CFDictionarySetValue(seen, (__bridge const void *)cls, kCFBooleanTrue);
    static const char *const marks[] = { "Coachmark", "Tooltip", "NUX", "Nudge", "Upsell", "Intervention", "Tutorial",
                                         "SocialProof", "ShareCount", "UpNext", "DailyHabit", "PostEntry", "Toast",
                                         "AskAnswers" };
    const char *name = class_getName(cls);
    if (!name || !strncmp(name, "PDT", 3)) return NO;
    for (size_t index = 0; index < sizeof(marks) / sizeof(marks[0]); index++)
        if (strstr(name, marks[index])) return YES;
    return NO;
}

static void PDTProbeView(UIView *view) {
    NSString *since = PDTProbeSince();
    NSString *owner = @"";
    for (UIResponder *next = view.nextResponder; next; next = next.nextResponder) {
        if (![next isKindOfClass:UIViewController.class]) continue;
        owner = [@" in " stringByAppendingString:NSStringFromClass(next.class)];
        break;
    }
    __weak UIView *weak = view;
    NSString *name = NSStringFromClass(view.class);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        PDTProbeAdd(gViews, [NSString stringWithFormat:@"%@ \u00b7 %@%@%@", since, name, owner,
                                                       PDTProbeWords(weak, 2)]);
    });
}

%hook UIViewController
- (void)presentViewController:(UIViewController *)vc animated:(BOOL)animated completion:(void (^)(void))completion {
    if (vc) PDTProbeScreen(vc);
    %orig;
}
%end

%hook UIView
- (void)didMoveToWindow {
    %orig;
    if (self.window && NSThread.isMainThread && PDTProbeWatches(object_getClass(self))) PDTProbeView(self);
}
%end

#pragma mark - Report

static NSString *PDTProbeFeedText(NSString *operation, NSDictionary *stats, NSSet<NSString *> *followed) {
    NSDictionary<NSString *, NSNumber *> *types = stats[@"types"];
    NSArray<NSString *> *order = [types keysSortedByValueUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
        return [b compare:a];
    }];
    NSMutableArray<NSString *> *kinds = [NSMutableArray array];
    for (NSString *type in order)
        if (kinds.count < 6) [kinds addObject:[NSString stringWithFormat:@"%@ \u00d7%@", type, types[type]]];
    NSArray<NSArray<NSString *> *> *posts = stats[@"posts"];
    NSUInteger fromFollowed = 0;
    for (NSArray<NSString *> *post in posts)
        if ([followed containsObject:post[1]]) fromFollowed++;
    NSString *mine = [NSString stringWithFormat:@"%lu posts", (unsigned long)posts.count];
    if (followed.count)
        mine = [NSString stringWithFormat:@"%lu of %lu posts from followed communities", (unsigned long)fromFollowed,
                                          (unsigned long)posts.count];
    NSString *flags = [NSString stringWithFormat:@"isSubscribed yes %@ / no %@", stats[@"yes"], stats[@"no"]];
    NSMutableString *text = [NSMutableString stringWithFormat:@"%@ \u00d7%@ at %@", operation, stats[@"answers"],
                                                              stats[@"where"]];
    [text appendFormat:@" \u00b7 %@ cards (%@) \u00b7 %@ tagged recommended \u00b7 %@ \u00b7 %@", stats[@"cards"],
                       [kinds componentsJoinedByString:@", "], stats[@"recommended"], mine, flags];
    for (NSString *sent in (NSOrderedSet *)stats[@"variables"]) [text appendFormat:@"\n    sent %@", sent];
    return text;
}

// Posts that two feeds both brought, for each pair with Home's own feed.
static NSString *PDTProbeOverlaps(NSDictionary<NSString *, NSMutableDictionary *> *feeds, NSArray<NSString *> *order) {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    NSMutableSet<NSString *> *home = [NSMutableSet set];
    for (NSArray *post in feeds[@"HomeFeedSdui"][@"posts"]) [home addObject:post[0]];
    for (NSString *operation in order) {
        if ([operation isEqualToString:@"HomeFeedSdui"] || !home.count) continue;
        NSMutableSet<NSString *> *mine = [NSMutableSet set];
        for (NSArray *post in feeds[operation][@"posts"]) [mine addObject:post[0]];
        if (!mine.count) continue;
        NSUInteger total = mine.count;
        [mine intersectSet:home];
        [lines addObject:[NSString stringWithFormat:@"%@: %lu of its %lu posts also came in HomeFeedSdui", operation,
                                                    (unsigned long)mine.count, (unsigned long)total]];
    }
    return [lines componentsJoinedByString:@"\n"];
}

NSString *PDTProbeReport(void) {
    NSMutableString *text = [NSMutableString string];
    @synchronized (gProbeLock) {
        [text appendString:@"\n--- probe: Home feeds ---\n"];
        for (NSString *operation in gFeedOrder)
            [text appendFormat:@"%@\n", PDTProbeFeedText(operation, gFeeds[operation], gFollowed)];
        NSString *overlaps = PDTProbeOverlaps(gFeeds, gFeedOrder);
        if (overlaps.length) [text appendFormat:@"%@\n", overlaps];
        [text appendFormat:@"followed communities known: %lu\n", (unsigned long)gFollowed.count];
        NSString *tabs = gHomeTabs.count ? [gHomeTabs componentsJoinedByString:@"\n"] : @"not visited yet";
        [text appendFormat:@"\n--- probe: Home tabs ---\n%@\n", tabs];
        [text appendString:@"\n--- probe: experiments ---\n"];
        for (NSString *name in PDTProbeExperiments())
            [text appendFormat:@"%@: %@\n", name, gExperiments[name] ?: @"not seen"];
        for (NSString *operation in gExperimentAnswers)
            [text appendFormat:@"read %@ \u00d7%@\n", operation, gExperimentAnswers[operation]];
        if (gExperiences.count)
            [text appendFormat:@"UX experiences: %@\n", [gExperiences.array componentsJoinedByString:@", "]];
        [text appendFormat:@"\n--- probe: counts in answers ---\n%@\n",
                           gCounts.count ? [gCounts componentsJoinedByString:@"\n"] : @"none seen"];
        [text appendFormat:@"\n--- probe: screens presented ---\n%@\n",
                           gScreens.count ? [gScreens componentsJoinedByString:@"\n"] : @"none"];
        [text appendFormat:@"\n--- probe: views ---\n%@\n",
                           gViews.count ? [gViews componentsJoinedByString:@"\n"] : @"none"];
    }
    return text;
}

%ctor {
    gProbeLock = [[NSObject alloc] init];
    gProbeStart = CFAbsoluteTimeGetCurrent();
    gExperiments = [NSMutableDictionary dictionary];
    gExperimentAnswers = [NSMutableDictionary dictionary];
    gExperiences = [NSMutableOrderedSet orderedSet];
    gFollowed = [NSMutableSet set];
    gFeeds = [NSMutableDictionary dictionary];
    gFeedOrder = [NSMutableArray array];
    gCounts = [NSMutableArray array];
    gCountPlaces = [NSMutableSet set];
    gScreens = [NSMutableArray array];
    gScreenKeys = [NSMutableSet set];
    gViews = [NSMutableArray array];
    gHomeTabs = [NSMutableArray array];
    %init;
}

#endif
