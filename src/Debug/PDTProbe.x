#import "PDTProbe.h"
#import "PDTExperiments.h"
#import "PDTHomeFeed.h"

#if PRIMEDIT_DEBUG

#import <objc/message.h>
#import <objc/runtime.h>

static const NSUInteger kPDTProbeMostLines = 30;
static const int kPDTProbeDeepest = 14;

static NSObject *gProbeLock;
static CFAbsoluteTime gProbeStart;
static NSMutableDictionary<NSString *, NSString *> *gExperiments;
static NSMutableDictionary<NSString *, NSNumber *> *gExperimentAnswers;
static NSMutableOrderedSet<NSString *> *gExperiences;
static NSCountedSet<NSString *> *gFeedsAsked;
static NSCountedSet<NSString *> *gFeedsRead;
static NSMutableArray<NSString *> *gScreens;
static NSMutableSet<NSString *> *gScreenKeys;
static NSMutableArray<NSString *> *gViews;
static NSMutableArray<NSString *> *gHome;

// The experiments behind Home, its reloads and the pop-ups, as Reddit set them for the account.
static NSArray<NSString *> *PDTProbeExperiments(void) {
    return @[ @"ios_for_you_following", @"ios_home_feed_defer_query", @"ios_home_feed_cache_prefetch_infra",
              @"ios_home_feed_show_last_session_cache", @"ios_home_feed_show_bg_prefetch_cache",
              @"ios_ads_feed_refresh_timeouts", @"ios_disable_feed_refresh_on_appear", @"ios_share_nudge_save",
              @"ios_share_nudge_post_creation", @"ios_share_nudge_v2_gate", @"ios_incognito_nux" ];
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

#pragma mark - Experiments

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

void PDTProbeIgnoredAnswer(NSString *operation, NSString *body, NSData *data) {
    BOOL experiments = [operation containsString:@"Experiment"] || [operation containsString:@"DynamicConfig"];
    BOOL experiences = [operation containsString:@"UXExperience"];
    if (!experiments && !experiences) return;
    id answer = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    @synchronized (gProbeLock) {
        gExperimentAnswers[operation] = @(gExperimentAnswers[operation].integerValue + 1);
    }
    if (experiences) PDTProbeFindExperiences(answer);
    if (!experiments) return;
    PDTProbeFindExperiments(answer, operation);
    id sent = PDTProbeParse(body);
    if (sent) PDTProbeFindExperiments(sent, [operation stringByAppendingString:@" (sent)"]);
}

// Reddit names the answers of this experiment after its two delays, as in "10m_5m": its feeds
// first, then its ads. Without an answer it waits 30 minutes.
NSTimeInterval PDTProbeReloadDelay(void) {
    static const NSTimeInterval usual = 30.0 * 60.0;
    NSString *answer = nil;
    @synchronized (gProbeLock) {
        answer = gExperiments[@"ios_ads_feed_refresh_timeouts"];
    }
    NSRange named = [answer ?: @"" rangeOfString:@"\"[0-9]+[ms]_[0-9]+[ms]" options:NSRegularExpressionSearch];
    if (named.location == NSNotFound) return usual;
    NSString *delays = [answer substringWithRange:named];
    NSTimeInterval first = [delays substringFromIndex:1].doubleValue;
    BOOL minutes = [[delays componentsSeparatedByString:@"_"].firstObject hasSuffix:@"m"];
    return minutes ? first * 60.0 : first;
}

#pragma mark - Home's requests

// Every request for a feed of Home, whichever way Reddit sends it, against those whose answer
// the filters read: a difference is a page that reached Reddit as it came.
static NSString *PDTProbeHomeOperation(NSURLRequest *request) {
    if (![request.URL.host hasPrefix:@"gql"] || PDTIsFollowingRequest(request)) return nil;
    NSString *name = [request valueForHTTPHeaderField:@"X-APOLLO-OPERATION-NAME"];
    if (!name && request.HTTPBody) {
        NSDictionary *body = [NSJSONSerialization JSONObjectWithData:request.HTTPBody options:0 error:nil];
        name = [body isKindOfClass:NSDictionary.class] ? body[@"operationName"] : nil;
    }
    if (![name isKindOfClass:NSString.class]) return nil;
    return [name hasPrefix:@"HomeFeed"] || [name isEqualToString:@"FollowingFeed"] ? name : nil;
}

%hook NSURLSessionTask
- (void)resume {
    NSString *name = self.state == NSURLSessionTaskStateSuspended ? PDTProbeHomeOperation(self.originalRequest) : nil;
    if (name) {
        @synchronized (gProbeLock) {
            [gFeedsAsked addObject:name];
        }
    }
    %orig;
}
%end

void PDTProbeAnswer(NSString *operation) {
    @synchronized (gProbeLock) {
        [gFeedsRead addObject:operation];
    }
}

static NSString *PDTProbeRequestsText(void) {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *name in gFeedsAsked)
        [lines addObject:[NSString stringWithFormat:@"%@: asked %lu times, read %lu times", name,
                                                    (unsigned long)[gFeedsAsked countForObject:name],
                                                    (unsigned long)[gFeedsRead countForObject:name]]];
    return lines.count ? [lines componentsJoinedByString:@"\n"] : @"no page of Home was asked for";
}

#pragma mark - Home's bar

static NSString *PDTProbeTextOf(UIView *view) {
    if ([view isKindOfClass:UILabel.class]) return ((UILabel *)view).text;
    if ([view isKindOfClass:UIButton.class]) return ((UIButton *)view).currentTitle ?: view.accessibilityLabel;
    return view.isAccessibilityElement ? view.accessibilityLabel : nil;
}

// The feeds Home's bar offers, by the names of its tabs.
static NSString *PDTProbeTabs(UIWindow *window) {
    Class tab = NSClassFromString(@"_TtC13RPLComponents6RPLTab");
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSMutableArray<UIView *> *queue = window ? [NSMutableArray arrayWithObject:window] : [NSMutableArray array];
    for (NSUInteger index = 0; tab && index < queue.count && index < 6000; index++) {
        UIView *view = queue[index];
        if (view.hidden || view.alpha < 0.01) continue;
        if (CGRectGetMinY([view convertRect:view.bounds toView:window]) > 260.0) continue;
        if ([view isKindOfClass:tab]) [names addObject:view.accessibilityLabel ?: @"unnamed"];
        [queue addObjectsFromArray:view.subviews];
    }
    return names.count ? [names componentsJoinedByString:@" \u00b7 "] : @"none";
}

void PDTProbeNoteHome(UIWindow *window) {
    PDTProbeAdd(gHome, [NSString stringWithFormat:@"%@ \u00b7 tabs in Home's bar: %@", PDTProbeSince(),
                                                  PDTProbeTabs(window)]);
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

NSString *PDTProbeReport(void) {
    NSMutableString *text = [NSMutableString string];
    @synchronized (gProbeLock) {
        [text appendFormat:@"\n--- Home feed ---\n%@\n%@\n%@\n", PDTHomeFeedText(), PDTProbeRequestsText(),
                           gHome.count ? [gHome componentsJoinedByString:@"\n"] : @"not checked yet"];
        [text appendFormat:@"\n--- experiments read as off ---\n%@\n", PDTExperimentsText()];
        [text appendString:@"\n--- probe: experiments ---\n"];
        for (NSString *name in PDTProbeExperiments())
            [text appendFormat:@"%@: %@\n", name, gExperiments[name] ?: @"not seen"];
        for (NSString *operation in gExperimentAnswers)
            [text appendFormat:@"read %@ \u00d7%@\n", operation, gExperimentAnswers[operation]];
        if (gExperiences.count)
            [text appendFormat:@"UX experiences: %@\n", [gExperiences.array componentsJoinedByString:@", "]];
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
    gFeedsAsked = [NSCountedSet set];
    gFeedsRead = [NSCountedSet set];
    gScreens = [NSMutableArray array];
    gScreenKeys = [NSMutableSet set];
    gViews = [NSMutableArray array];
    gHome = [NSMutableArray array];
    %init;
}

#endif
