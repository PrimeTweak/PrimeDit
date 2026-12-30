#import "PDTHomeFeed.h"
#import "PDTCompatibility.h"
#import "PDTExperiments.h"
#import "PDTPreferences.h"
#import <dlfcn.h>

// Reddit 2026.50 asks for Home and for Following with the same variables and gets the same cards.
// For each page of Home, a page of Following is asked for as well, and its posts are shuffled
// with Home's own, up to one for one, and posts of the same community are kept apart.

static NSString *const kPDTHomeName = @"HomeFeedSdui";
static NSString *const kPDTHomeAheadName = @"HomeFeedSduiBg"; // fetched while Reddit is in the background
static NSString *const kPDTFollowingName = @"FollowingFeed";
static NSString *const kPDTFollowingMark = @"primedit_following";
static NSString *const kPDTRequestHeader = @"X-Reddit-GQL-Request-ID";
static NSString *const kPDTFeedsKey = @"primedit_home_feeds";
static NSString *const kPDTShownKey = @"primedit_home_shown";

// How long a page of Home waits for Following once it is there itself.
static const NSTimeInterval kPDTLongestWait = 2.5;
static const NSTimeInterval kPDTRequestTimeout = 10.0;
// A page of Home holds about this many cards: fewer posts of Following waiting, and more are asked for.
static const NSUInteger kPDTEnoughPosts = 30;
static const NSUInteger kPDTMostRemembered = 400;
static const NSUInteger kPDTMostFailures = 3;

#pragma mark - One feed or two

BOOL PDTHomeIsOneFeed(void) {
    static BOOL one = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ one = PDTPrefBool(kPrimeDitHomeTabsDisabled, YES) && !PDTExperimentsHeldBack(); });
    return one;
}

BOOL PDTHomeChangedFeeds(void) {
    static BOOL changed = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        NSInteger feeds = PDTHomeIsOneFeed() ? 1 : 2;
        changed = [defaults integerForKey:kPDTFeedsKey] != feeds;
        if (changed) [defaults setInteger:feeds forKey:kPDTFeedsKey];
    });
    return changed;
}

#pragma mark - Reddit's request, asked for Following

// Following's query, by the fingerprint Reddit's servers know it under. It is read in Reddit, so
// it stays right after an update.
static NSString *PDTFollowingFingerprint(void) {
    static NSString *fingerprint = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // A Swift string in two words, the length and the letters, then the text of the query.
        typedef struct { uint64_t length, letters, text[3]; } PDTQueryDocument;
        PDTQueryDocument (*document)(void) = (PDTQueryDocument(*)(void))dlsym(
                RTLD_DEFAULT, "$s14FeedKit_Apollo09FollowingA5QueryV17operationDocument0C3API09OperationG0VvgZ");
        if (!document) return;
        PDTQueryDocument query = document();
        const char *letters = (const char *)(uintptr_t)(query.letters & 0x0FFFFFFFFFFFFFFF) + 32;
        if ((query.length & 0xFFFFFFFFFFFF) != 64 || query.letters >> 60 != 0x8) return;
        fingerprint = [[NSString alloc] initWithBytes:letters length:64 encoding:NSASCIIStringEncoding];
    });
    return fingerprint;
}

static BOOL PDTIsFingerprint(NSString *text) {
    static NSCharacterSet *others = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        others = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"].invertedSet;
    });
    return text.length == 64 && [text rangeOfCharacterFromSet:others].location == NSNotFound;
}

// The same value with Home's name and fingerprint replaced by Following's.
static id PDTForFollowing(id value, BOOL *found) {
    if ([value isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *copy = [NSMutableDictionary dictionary];
        for (NSString *key in (NSDictionary *)value) copy[key] = PDTForFollowing(value[key], found);
        return copy;
    }
    if (![value isKindOfClass:NSString.class]) return value;
    if ([value isEqualToString:kPDTHomeName] || [value isEqualToString:kPDTHomeAheadName]) return kPDTFollowingName;
    if (!PDTIsFingerprint(value)) return value;
    *found = YES;
    return PDTFollowingFingerprint();
}

// What a request asks for, when it is a page of Home as one feed for an account; nil otherwise.
static NSDictionary *PDTHomeRequestBody(NSURLRequest *request) {
    NSData *body = request.HTTPBody;
    NSData *name = [kPDTHomeName dataUsingEncoding:NSUTF8StringEncoding];
    if (!body || [body rangeOfData:name options:0 range:NSMakeRange(0, body.length)].location == NSNotFound) return nil;
    NSDictionary *json = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
    if (![json isKindOfClass:NSDictionary.class]) return nil;
    if (![@[ kPDTHomeName, kPDTHomeAheadName ] containsObject:json[@"operationName"] ?: @""]) return nil;
    NSDictionary *variables = json[@"variables"];
    if (![variables isKindOfClass:NSDictionary.class] || [variables[@"isLoggedIn"] isEqual:@NO]) return nil;
    // Reddit names the feed it wants when Home has two of them.
    NSDictionary *context = variables[@"feedContextInput"];
    if (![context isKindOfClass:NSDictionary.class]) return nil;
    return [context[@"homeVariant"] isKindOfClass:NSString.class] ? nil : json;
}

static NSURLRequest *PDTFollowingRequest(NSURLRequest *home, NSDictionary *body, NSString *after) {
    BOOL found = NO;
    if (!PDTFollowingFingerprint()) return nil;
    NSMutableDictionary *asked = [NSMutableDictionary dictionary];
    for (NSString *key in body)
        if (![key isEqualToString:@"variables"]) asked[key] = PDTForFollowing(body[key], &found);
    if (!found) return nil;

    // The variables Reddit sends for its own Following tab.
    NSMutableDictionary *variables = [body[@"variables"] mutableCopy];
    NSMutableDictionary *context = [variables[@"feedContextInput"] mutableCopy];
    context[@"homeVariant"] = @"FOLLOWING";
    variables[@"feedContextInput"] = context;
    variables[@"after"] = after;
    for (NSString *key in @[ @"includeContentForwardCommunityRecommendations", @"includeFeedCollectionComponent",
                             @"includeVideoRecommendationsCarousel" ])
        if (variables[key]) variables[key] = @NO;
    [variables removeObjectsForKeys:@[ @"includeDailyHabit", @"includeDailyHabitStreaks" ]];
    asked[@"variables"] = variables;

    NSMutableURLRequest *request = [home mutableCopy];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:asked options:0 error:nil];
    request.timeoutInterval = kPDTRequestTimeout;
    [home.allHTTPHeaderFields enumerateKeysAndObjectsUsingBlock:^(NSString *field, NSString *value, BOOL *stop) {
        BOOL ignored = NO;
        NSString *replaced = PDTForFollowing(value, &ignored);
        if (![replaced isEqualToString:value]) [request setValue:replaced forHTTPHeaderField:field];
    }];
    // A request of its own, not Home's sent twice.
    if ([request valueForHTTPHeaderField:kPDTRequestHeader])
        [request setValue:NSUUID.UUID.UUIDString forHTTPHeaderField:kPDTRequestHeader];
    [request setValue:nil forHTTPHeaderField:@"Content-Length"];
    [NSURLProtocol setProperty:@YES forKey:kPDTFollowingMark inRequest:request];
    return request;
}

BOOL PDTIsFollowingRequest(NSURLRequest *request) {
    return [NSURLProtocol propertyForKey:kPDTFollowingMark inRequest:request] != nil;
}

// Sent beside Reddit's own session, with its settings, so Reddit's session never meets them.
static NSURLSession *PDTFollowingSession(NSURLSession *reddit) {
    static NSURLSession *session = nil;
    static __weak NSURLSession *source = nil;
    static NSObject *lock = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [[NSObject alloc] init]; });
    @synchronized (lock) {
        if (session && source == reddit) return session;
        [session finishTasksAndInvalidate];
        NSURLSessionConfiguration *settings = reddit.configuration;
        if (!settings || settings.identifier) settings = NSURLSessionConfiguration.defaultSessionConfiguration;
        session = [NSURLSession sessionWithConfiguration:settings];
        source = reddit;
        return session;
    }
}

#pragma mark - Cards

static NSDictionary *PDTDictionaryAt(NSDictionary *json, NSString *path) {
    id value = json;
    for (NSString *key in [path componentsSeparatedByString:@"."]) {
        if (![value isKindOfClass:NSDictionary.class]) return nil;
        value = value[key];
    }
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

// The post a card shows, by its name at Reddit, or the card's own name when it says no post.
static NSString *PDTCardName(NSDictionary *card) {
    NSDictionary *node = [card isKindOfClass:NSDictionary.class] ? PDTDictionaryAt(card, @"node") : nil;
    for (id text in @[ PDTDictionaryAt(node, @"post")[@"id"] ?: @"", node[@"groupId"] ?: @"", node[@"id"] ?: @"" ]) {
        if (![text isKindOfClass:NSString.class]) continue;
        NSRange post = [text rangeOfString:@"t3_[0-9a-z]+" options:NSRegularExpressionSearch];
        if (post.location != NSNotFound) return [text substringWithRange:post];
    }
    id own = node[@"id"];
    return [own isKindOfClass:NSString.class] && [own length] ? own : nil;
}

static BOOL PDTNamesPost(NSString *name) {
    return [name hasPrefix:@"t3_"];
}

static BOOL PDTIsAdCard(NSDictionary *card) {
    NSDictionary *node = PDTDictionaryAt(card, @"node");
    if ([node[@"adPayload"] isKindOfClass:NSDictionary.class]) return YES;
    id post = PDTDictionaryAt(node, @"post")[@"__typename"];
    return [post isKindOfClass:NSString.class] && [post containsString:@"AdPost"];
}

// The two kinds of card Reddit draws a post with.
static BOOL PDTIsPostCard(NSDictionary *card) {
    id type = PDTDictionaryAt(card, @"node")[@"__typename"];
    return [@[ @"CellGroup", @"PostPreviewComponent" ] containsObject:type ?: @""] && !PDTIsAdCard(card);
}

// The community of a card's post, from the post's address.
static NSString *PDTCommunity(NSDictionary *card) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:card options:NSJSONWritingWithoutEscapingSlashes error:nil];
    NSString *text = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
    if (!text) return nil;
    NSMutableArray<NSString *> *looks = [NSMutableArray arrayWithObjects:@"r/[A-Za-z0-9_]+(?=/comments/)",
                                                                         @"(?<=\")r/[A-Za-z0-9_]+",
                                                                         @"u/[A-Za-z0-9_-]+", nil];
    // A card can hold the address of another post, the one it shares: its own comes first.
    NSString *name = PDTCardName(card);
    if (PDTNamesPost(name))
        [looks insertObject:[NSString stringWithFormat:@"r/[A-Za-z0-9_]+(?=/comments/%@/)", [name substringFromIndex:3]]
                    atIndex:0];
    for (NSString *look in looks) {
        NSRange found = [text rangeOfString:look options:NSRegularExpressionSearch];
        if (found.location != NSNotFound) return [text substringWithRange:found];
    }
    return nil;
}

// Two lists in one with no pattern: each place goes to one of them at random, by how many it has
// left. Both keep their own order, so what Reddit ranks first stays near the top.
static NSMutableArray *PDTShuffled(NSArray *one, NSArray *other) {
    NSMutableArray *all = [NSMutableArray arrayWithCapacity:one.count + other.count];
    NSUInteger first = 0, second = 0;
    while (first < one.count || second < other.count) {
        NSUInteger left = one.count - first;
        uint32_t both = (uint32_t)(left + other.count - second);
        [all addObject:arc4random_uniform(both) < left ? one[first++] : other[second++]];
    }
    return all;
}

// Leaves no two posts in a row from one community, the way Reddit orders its own Home, and returns
// the last community. Ads do not count, since they can be hidden.
static NSString *PDTSpaceOut(NSMutableArray *cards, NSString *last) {
    NSMutableArray<NSString *> *communities = [NSMutableArray arrayWithCapacity:cards.count];
    NSCountedSet<NSString *> *left = [NSCountedSet set];
    NSUInteger posts = 0;
    for (NSDictionary *card in cards) {
        NSString *community = (PDTIsAdCard(card) ? nil : PDTCommunity(card)) ?: @"";
        [communities addObject:community];
        if (!community.length) continue;
        [left addObject:community];
        posts++;
    }
    for (NSUInteger place = 0; place < cards.count; place++) {
        if (!communities[place].length) continue;
        // The community with more than half of the posts left goes first, or its last ones would meet.
        NSString *most = nil;
        for (NSString *community in left)
            if ([left countForObject:community] * 2 > posts) most = community;
        if ([most isEqualToString:last]) most = nil;
        NSIndexSet *rest = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(place, cards.count - place)];
        NSUInteger next = [communities indexOfObjectAtIndexes:rest
                                                      options:0
                                                  passingTest:^BOOL(NSString *community, NSUInteger index, BOOL *stop) {
            if (!community.length) return NO;
            return most ? [community isEqualToString:most] : ![community isEqualToString:last];
        }];
        if (next != NSNotFound && next != place)
            for (NSMutableArray *list in @[ cards, communities ]) {
                id moved = list[next];
                [list removeObjectAtIndex:next];
                [list insertObject:moved atIndex:place];
            }
        last = communities[place];
        [left removeObject:last];
        posts--;
    }
    return last;
}

#pragma mark - The posts of Following

// One run of Home from its top: the posts of Following waiting for a place, and those that have one.
@interface PDTFollowingPosts : NSObject
@end

@implementation PDTFollowingPosts {
    NSMutableArray<NSDictionary *> *_waiting;
    NSMutableOrderedSet<NSString *> *_placed;
    NSMutableOrderedSet<NSString *> *_home;
    NSString *_after;
    NSString *_lastCommunity;
    dispatch_group_t _coming;
    BOOL _asking;
    BOOL _ended;
    NSUInteger _failures;
}

- (instancetype)initWithRemembered:(NSDictionary *)remembered {
    self = [super init];
    if (self) {
        _waiting = [NSMutableArray array];
        _placed = [NSMutableOrderedSet orderedSetWithArray:remembered[@"placed"] ?: @[]];
        _home = [NSMutableOrderedSet orderedSetWithArray:remembered[@"home"] ?: @[]];
        _coming = dispatch_group_create();
    }
    return self;
}

- (void)askLike:(NSURLRequest *)home body:(NSDictionary *)body session:(NSURLSession *)session {
    NSURLRequest *request = nil;
    @synchronized (self) {
        if (_asking || _ended || _waiting.count >= kPDTEnoughPosts) return;
        request = PDTFollowingRequest(home, body, _after);
        if (request) {
            _asking = YES;
            dispatch_group_enter(_coming);
        }
    }
    if (!request) {
        PDTCOMPAT_FAIL(PDTCompatHomeTabs, @"Following could not be asked for (%@)",
                       PDTFollowingFingerprint() ? @"Home\u2019s request changed" : @"its query was not found");
        return;
    }
    [[PDTFollowingSession(session) dataTaskWithRequest:request
                                     completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        PDTCOMPAT_RESPONSE(kPDTFollowingName);
        [self take:error ? nil : data];
        dispatch_group_leave(self->_coming);
    }] resume];
}

// Keeps the posts of a page of Following and where the next one starts.
- (void)take:(NSData *)data {
    NSDictionary *json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    NSDictionary *page = PDTDictionaryAt(json, @"data.homeV3.elements");
    NSArray *cards = page[@"edges"];
    @synchronized (self) {
        _asking = NO;
        if (![cards isKindOfClass:NSArray.class]) {
            // An answer without an error is one Reddit moved the posts in; the rest is worth another try.
            if (PDTDictionaryAt(json, @"data") && !json[@"errors"])
                PDTCOMPAT_FAIL(PDTCompatHomeTabs, @"Following answered without its posts");
            if (++_failures >= kPDTMostFailures) _ended = YES;
            return;
        }
        _failures = 0;
        for (id card in cards)
            if (PDTIsPostCard(card) && PDTCardName(card)) [_waiting addObject:card];
        id next = PDTDictionaryAt(page, @"pageInfo")[@"endCursor"];
        BOOL more = [PDTDictionaryAt(page, @"pageInfo")[@"hasNextPage"] isEqual:@YES];
        _after = [next isKindOfClass:NSString.class] && [next length] ? next : nil;
        if (!more || !_after) _ended = YES;
    }
}

- (NSDictionary *)nextPost {
    while (_waiting.count) {
        NSDictionary *card = _waiting.firstObject;
        [_waiting removeObjectAtIndex:0];
        NSString *name = PDTCardName(card);
        if ([_placed containsObject:name] || [_home containsObject:name]) continue;
        [_placed addObject:name];
        return card;
    }
    return nil;
}

// Whether Following brought the post of one of Home's cards on an earlier page.
- (BOOL)alreadyBrought:(NSDictionary *)card {
    NSString *name = PDTCardName(card);
    return PDTNamesPost(name) && [_placed containsObject:name];
}

// A page of Home shuffled with as many posts of Following; nil to leave it as it is.
- (NSData *)mixInto:(NSData *)data place:(NSString *)place {
    NSMutableDictionary *json = [NSJSONSerialization JSONObjectWithData:data
                                                                options:NSJSONReadingMutableContainers
                                                                  error:nil];
    NSMutableArray *cards = (NSMutableArray *)PDTDictionaryAt(json, @"data.homeV3.elements")[@"edges"];
    if (![cards isKindOfClass:NSMutableArray.class]) return nil;
    NSMutableArray *own = [NSMutableArray array];
    NSMutableArray *brought = [NSMutableArray array];
    @synchronized (self) {
        NSUInteger places = 0;
        for (NSDictionary *card in cards) {
            if (!PDTIsAdCard(card)) places++;
            if ([self alreadyBrought:card]) continue;
            [own addObject:card];
            NSString *name = PDTCardName(card);
            if (name) [_home addObject:name];
        }
        for (NSDictionary *post = nil; brought.count < places && (post = [self nextPost]);) [brought addObject:post];
    }
    if (!brought.count && own.count == cards.count) return nil;
    if (brought.count) {
        PDTCOMPAT_PASS(PDTCompatHomeTabs);
        PDTCOMPAT_ACTED_ON(PDTCompatHomeTabs, place, @"%lu posts of Following", (unsigned long)brought.count);
    }
    NSMutableArray *mixed = PDTShuffled(brought, own);
    @synchronized (self) {
        _lastCommunity = PDTSpaceOut(mixed, _lastCommunity);
    }
#if PRIMEDIT_DEBUG
    [self note:mixed brought:brought repeated:cards.count - own.count place:place];
#endif
    [cards setArray:mixed];
    [self remember];
    return [NSJSONSerialization dataWithJSONObject:json options:0 error:nil];
}

// Home can open on a page kept from the last launch: its posts are not brought twice.
- (void)remember {
    NSMutableDictionary *shown = [NSMutableDictionary dictionary];
    @synchronized (self) {
        for (NSMutableOrderedSet *names in @[ _placed, _home ])
            if (names.count > kPDTMostRemembered)
                [names removeObjectsInRange:NSMakeRange(0, names.count - kPDTMostRemembered)];
        shown[@"placed"] = _placed.array;
        shown[@"home"] = _home.array;
    }
    [NSUserDefaults.standardUserDefaults setObject:shown forKey:kPDTShownKey];
}

- (dispatch_group_t)coming {
    return _coming;
}

#if PRIMEDIT_DEBUG
static NSMutableArray<NSString *> *gPages;
static const NSUInteger kPDTMostLines = 120;

// The page as it goes on screen, each card with the feed it comes from.
- (void)note:(NSArray *)mixed brought:(NSArray *)brought repeated:(NSUInteger)repeated place:(NSString *)place {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    __block NSString *last = nil;
    __block NSUInteger repeats = 0;
    [mixed enumerateObjectsUsingBlock:^(NSDictionary *card, NSUInteger index, BOOL *stop) {
        NSString *feed = [brought indexOfObjectIdenticalTo:card] != NSNotFound ? @"Following" : @"For You";
        NSString *community = PDTIsAdCard(card) ? nil : PDTCommunity(card);
        if (community && [community isEqualToString:last]) repeats++;
        if (community) last = community;
        [lines addObject:[NSString stringWithFormat:@"  %lu. %@ \u00b7 %@", (unsigned long)index + 1, feed,
                                                    PDTIsAdCard(card) ? @"an ad" : community ?: @"no community named"]];
    }];
    [lines insertObject:[NSString stringWithFormat:@"%@: %lu from For You, %lu from Following, %lu already brought "
                                                   @"\u00b7 %lu waiting%@ \u00b7 same community twice in a row: %lu",
                                                   place, (unsigned long)(mixed.count - brought.count),
                                                   (unsigned long)brought.count, (unsigned long)repeated,
                                                   (unsigned long)_waiting.count,
                                                   _ended ? @", no more pages" : _asking ? @", still asking" : @"",
                                                   (unsigned long)repeats]
                atIndex:0];
    static dispatch_once_t once;
    dispatch_once(&once, ^{ gPages = [NSMutableArray array]; });
    @synchronized (gPages) {
        if (gPages.count < kPDTMostLines) [gPages addObjectsFromArray:lines];
    }
}
#endif

@end

#pragma mark - Reddit's answer

// The run of Home a request belongs to: a new one from the top, or the last one for a next page.
static PDTFollowingPosts *PDTPostsFor(NSDictionary *body, BOOL fromTop) {
    static PDTFollowingPosts *current = nil;
    static NSObject *lock = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [[NSObject alloc] init]; });
    // A page fetched ahead is shown at the next launch; the feed on screen goes on without it.
    if ([body[@"operationName"] isEqual:kPDTHomeAheadName] && fromTop)
        return [[PDTFollowingPosts alloc] initWithRemembered:nil];
    @synchronized (lock) {
        if (fromTop) {
            current = [[PDTFollowingPosts alloc] initWithRemembered:nil];
        } else if (!current) {
            NSDictionary *shown = [NSUserDefaults.standardUserDefaults dictionaryForKey:kPDTShownKey];
            current = [[PDTFollowingPosts alloc] initWithRemembered:shown];
        }
        return current;
    }
}

PDTAnswerHandler PDTMixFollowing(NSURLSession *session, NSURLRequest *request, PDTAnswerHandler handler) {
    NSDictionary *body = PDTHomeIsOneFeed() ? PDTHomeRequestBody(request) : nil;
    if (!body) return handler;
    BOOL fromTop = ![body[@"variables"][@"after"] isKindOfClass:NSString.class];
    PDTFollowingPosts *posts = PDTPostsFor(body, fromTop);
    [posts askLike:request body:body session:session];
    return ^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error || !data.length) return handler(data, response, error);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            dispatch_group_wait([posts coming],
                                dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kPDTLongestWait * NSEC_PER_SEC)));
            NSData *mixed = [posts mixInto:data place:fromTop ? @"first page" : @"next pages"];
            void (^give)(void) = ^{ handler(mixed ?: data, response, error); };
            // Reddit gets its answer where its session gives all of them.
            session.delegateQueue ? [session.delegateQueue addOperationWithBlock:give] : give();
        });
    };
}

#if PRIMEDIT_DEBUG
NSString *PDTHomeFeedText(void) {
    NSString *feeds = PDTHomeIsOneFeed() ? @"one feed since this launch" : @"For You and Following since this launch";
    if (!gPages) return feeds;
    @synchronized (gPages) {
        return [[@[ feeds ] arrayByAddingObjectsFromArray:gPages] componentsJoinedByString:@"\n"];
    }
}
#endif
