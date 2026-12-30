#import "PDTCompatibility.h"

#if PRIMEDIT_DEBUG

#import "PDTCheckList.h"
#import "PDTPreferences.h"
#import "PDTProofs.h"
#import "PDTTabs.h"
#import "PDTTour.h"

BOOL PDTCompatRecording;

// How many notes of one kind an option writes per launch; the rest only cost time.
static const int kPDTMostNotes = 60;
// How many posts or comments without a field it takes to call the field gone.
static const NSInteger kPDTFieldMinimum = 10;
static const NSUInteger kPDTMostDistinct = 40;
static const NSUInteger kPDTMostLogLines = 4000;

static NSObject *gLock;
static int gNotes[PDTCompatOptionCount][2];
static NSMutableDictionary<NSString *, NSNumber *> *gResponses;
static NSMutableDictionary<NSString *, NSNumber *> *gFeedUnits;
static NSMutableDictionary<NSString *, NSNumber *> *gFieldSeen;
static NSMutableDictionary<NSString *, NSNumber *> *gFieldPresent;
static NSMutableDictionary<NSNumber *, NSNumber *> *gTabs;
static NSString *gBestPost;
static NSInteger gBestComments = -1;
static NSMutableArray<NSString *> *gLog;
static NSMutableSet<NSString *> *gPathsNoted;

#pragma mark - Proofs

NSString *PDTCompatProof(PDTCompatOption option) {
    static NSString *const names[PDTCompatOptionCount] = {
        @"promoted", @"recommended", @"nsfw", @"spoilers", @"community recommendations", @"suggestion cards",
        @"ai answers", @"visited posts", @"keywords", @"subreddits", @"muted users", @"awards", @"counts",
        @"automod", @"removed comments", @"chat tab", @"games tab", @"launch tab", @"account switcher",
        @"compact tab bar", @"home position", @"home refresh", @"pull to refresh", @"nags", @"thread lines",
        @"left menu", @"backup", @"settings button", @"shopping", @"game cards", @"home tabs",
    };
    return option > PDTCompatOptionNone && option < PDTCompatOptionCount ? names[option] : @"";
}

void PDTCompatNote(PDTCompatOption option, BOOL acted) {
    if (option <= PDTCompatOptionNone || option >= PDTCompatOptionCount) return;
    int *noted = &gNotes[option][acted ? 1 : 0];
    if (*noted >= kPDTMostNotes) return;
    (*noted)++;
    PDTProofNote(acted ? PDTProofActed : PDTProofReady, PDTCompatProof(option));
}

void PDTCompatFail(PDTCompatOption option, NSString *detail) {
    if (option <= PDTCompatOptionNone || option >= PDTCompatOptionCount) return;
    PDTProofFail(PDTCompatProof(option), detail);
    if (PDTCompatRecording) PDTCompatLog(@"%@ failed: %@", PDTCompatProof(option), detail);
}

void PDTCompatPass(PDTCompatOption option) {
    if (option <= PDTCompatOptionNone || option >= PDTCompatOptionCount) return;
    PDTProofUnfail(PDTCompatProof(option));
}

#pragma mark - Paths

NSArray<NSString *> *PDTCompatPaths(PDTCompatOption option) {
    switch (option) {
        case PDTCompatPromoted: return @[ @"feed", @"post page", @"ad slots" ];
        case PDTCompatAIAnswers: return @[ @"feed", @"post page", @"summaries", @"search" ];
        case PDTCompatAwards: return @[ @"posts", @"comments", @"models" ];
        case PDTCompatCounts: return @[ @"posts", @"comments", @"action cells", @"shares & reposts", @"models" ];
        case PDTCompatAutoMod: return @[ @"comments", @"models" ];
        case PDTCompatKeywords:
        case PDTCompatSubreddits:
        case PDTCompatMutedUsers: return @[ @"feed", @"post page" ];
        case PDTCompatNags:
            return @[ @"notification prompts", @"upvote prompt", @"prompt dates", @"Inbox banner", @"join offer",
                      @"tooltips", @"nudges", @"share nudges", @"Answers offer", @"incognito tip" ];
        case PDTCompatChatTab: return @[ @"tab bar", @"tab counts", @"Inbox screen" ];
        case PDTCompatKeepHomeFeed: return @[ @"Home screen", @"app return" ];
        case PDTCompatHomeTabs: return @[ @"one feed", @"first page", @"next pages" ];
        case PDTCompatShopping: return @[ @"feed", @"post page" ];
        case PDTCompatGameCards: return @[ @"feed", @"drawer" ];
        default: return @[];
    }
}

NSString *PDTCompatPathProof(PDTCompatOption option, NSString *path) {
    return [NSString stringWithFormat:@"%@ \u00b7 %@", PDTCompatProof(option), path];
}

// Each place is written once per launch; the rest only cost time.
void PDTCompatNotePath(PDTCompatOption option, NSString *path) {
    if (!path || ![PDTCompatPaths(option) containsObject:path]) return;
    NSString *name = PDTCompatPathProof(option, path);
    @synchronized (gLock) {
        if ([gPathsNoted containsObject:name]) return;
        [gPathsNoted addObject:name];
    }
    PDTProofNote(PDTProofActed, name);
}

#pragma mark - The log of Record activity

void PDTCompatLog(NSString *format, ...) {
    if (!PDTCompatRecording) return;
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSTimeInterval stamp = fmod([NSDate timeIntervalSinceReferenceDate], 1000.0);
    @synchronized (gLock) {
        [gLog addObject:[NSString stringWithFormat:@"%8.3f  %@", stamp, line]];
        if (gLog.count > kPDTMostLogLines) [gLog removeObjectsInRange:NSMakeRange(0, gLog.count - kPDTMostLogLines)];
    }
}

NSString *PDTCompatLogText(void) {
    @synchronized (gLock) {
        return [gLog componentsJoinedByString:@"\n"];
    }
}

#pragma mark - What Reddit sent

// Distinct entries are capped, so a long session cannot grow without bound.
static void PDTBump(NSMutableDictionary<NSString *, NSNumber *> *counts, NSString *key) {
    if (!counts[key] && counts.count >= kPDTMostDistinct) key = @"other";
    counts[key] = @(counts[key].integerValue + 1);
}

static NSString *PDTTop(NSDictionary<NSString *, NSNumber *> *counts) {
    NSArray<NSString *> *keys = [counts keysSortedByValueUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
        return [b compare:a];
    }];
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *key in keys) [parts addObject:[NSString stringWithFormat:@"%@ \u00d7%@", key, counts[key]]];
    return [parts componentsJoinedByString:@" \u00b7 "];
}

void PDTCompatRecordResponse(NSString *operation) {
    @synchronized (gLock) {
        PDTBump(gResponses, operation.length ? operation : @"Unknown");
    }
    PDTProofNote(PDTProofActed, @"traffic");
}

NSUInteger PDTCompatResponseCount(NSArray<NSString *> *operations) {
    NSUInteger total = 0;
    @synchronized (gLock) {
        for (NSString *operation in operations) total += gResponses[operation].unsignedIntegerValue;
    }
    return total;
}

NSString *PDTCompatResponsesText(void) {
    @synchronized (gLock) {
        return PDTTop(gResponses);
    }
}

void PDTCompatRecordFeedUnit(NSString *typeName) {
    if (!typeName.length) return;
    @synchronized (gLock) {
        PDTBump(gFeedUnits, typeName);
    }
}

NSString *PDTCompatFeedUnitsText(void) {
    @synchronized (gLock) {
        return PDTTop(gFeedUnits);
    }
}

// A filter goes blind when Reddit stops sending the one field it reads.
void PDTCompatRecordField(PDTCompatOption option, NSString *field, BOOL present) {
    if (option <= PDTCompatOptionNone || option >= PDTCompatOptionCount) return;
    NSString *name = [PDTCompatProof(option) stringByAppendingString:@" data"];
    NSInteger seen = 0, found = 0;
    @synchronized (gLock) {
        seen = gFieldSeen[name].integerValue + 1;
        found = gFieldPresent[name].integerValue + (present ? 1 : 0);
        gFieldSeen[name] = @(seen);
        gFieldPresent[name] = @(found);
    }
    if (present && found == 1) PDTProofUnfail(name);
    if (!present && found == 0 && seen == kPDTFieldMinimum)
        PDTProofFail(name, [NSString stringWithFormat:@"Reddit no longer sends %@ (%ld checked)", field, (long)seen]);
}

void PDTCompatRecordFieldNow(PDTCompatOption option, BOOL present, NSString *missing) {
    if (option <= PDTCompatOptionNone || option >= PDTCompatOptionCount) return;
    NSString *name = [PDTCompatProof(option) stringByAppendingString:@" data"];
    if (present) PDTProofUnfail(name);
    else PDTProofFail(name, missing);
}

void PDTCompatRecordTab(PDTCompatOption option, BOOL present) {
    @synchronized (gLock) {
        gTabs[@(option)] = @(present);
    }
}

NSNumber *PDTCompatTabSeen(PDTCompatOption option) {
    @synchronized (gLock) {
        return gTabs[@(option)];
    }
}

void PDTCompatNotePost(NSString *permalink, NSInteger comments) {
    if (![permalink isKindOfClass:NSString.class] || ![permalink hasPrefix:@"/r/"]) return;
    @synchronized (gLock) {
        if (comments <= gBestComments) return;
        gBestComments = comments;
        gBestPost = [permalink copy];
    }
}

NSString *PDTCompatBestPost(void) {
    @synchronized (gLock) {
        return gBestPost;
    }
}

#pragma mark - The stethoscope

// The diameter of the button, the size of its icon as a share of it, and its room
// from the right edge and above the tab bar.
static const CGFloat kPDTButtonSize = 50.0;
static const CGFloat kPDTGlyphRatio = 0.38;
static const CGFloat kPDTEdgeInset = 16.0;
static const CGFloat kPDTTabBarGap = 16.0;
static const CGFloat kPDTTabBarHeight = 49.0;
// How long a dragged button stays put, and how close to the edge it may come.
static const NSTimeInterval kPDTReturnDelay = 4.0;
static const CGFloat kPDTDragEdgeInset = 4.0;

// Only the button and the page take touches; everything else reaches Reddit.
@interface PDTButtonWindow : UIWindow
@end

@implementation PDTButtonWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return (hit == self || hit == self.rootViewController.view) ? nil : hit;
}

// The keyboard and the alerts stay with Reddit's own window.
- (BOOL)canBecomeKeyWindow {
    return NO;
}

@end

static PDTButtonWindow *gButtonWindow;
static UIButton *gButton;
static CGPoint gOffset;
static NSUInteger gReturnGeneration;
static BOOL gKeyboardUp;

@interface PDTCompatButton : NSObject
@end

@implementation PDTCompatButton

+ (UIWindow *)redditWindow {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows)
            if (window.isKeyWindow) return window;
    }
    return gMainTabBar.view.window;
}

// Above the tab bar, on the right, where Reddit's own floating buttons sit.
+ (CGRect)slotInWindow:(UIWindow *)window {
    CGRect bounds = window.bounds;
    CGFloat bottom = bounds.size.height - window.safeAreaInsets.bottom - kPDTTabBarHeight;
    UITabBar *bar = gMainTabBar.tabBar;
    if (bar.window && !bar.hidden && bar.alpha > 0.01)
        bottom = CGRectGetMinY([bar convertRect:bar.bounds toView:nil]);
    CGFloat left = bounds.size.width - window.safeAreaInsets.right - kPDTEdgeInset - kPDTButtonSize;
    return CGRectMake(left, bottom - kPDTTabBarGap - kPDTButtonSize, kPDTButtonSize, kPDTButtonSize);
}

+ (void)place {
    if (!gButtonWindow) return;
    gButton.frame = CGRectOffset([self slotInWindow:gButtonWindow], gOffset.x, gOffset.y);
}

// White on near-black, above any page. Holding it turns FLEX on or off.
+ (UIButton *)makeButton {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.bounds = CGRectMake(0, 0, kPDTButtonSize, kPDTButtonSize);
    button.layer.cornerRadius = kPDTButtonSize / 2.0;
    button.backgroundColor = [UIColor colorWithWhite:0.09 alpha:0.82];
    button.tintColor = UIColor.whiteColor;
    button.layer.borderWidth = 1.0;
    button.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;
    UIImageSymbolConfiguration *size =
            [UIImageSymbolConfiguration configurationWithPointSize:kPDTButtonSize * kPDTGlyphRatio
                                                            weight:UIImageSymbolWeightSemibold];
    [button setImage:[UIImage systemImageNamed:@"stethoscope" withConfiguration:size] forState:UIControlStateNormal];
    button.accessibilityLabel = @"Compatibility";
    [button addTarget:self action:@selector(openPage) forControlEvents:UIControlEventTouchUpInside];
    [button addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)]];
    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                                                     action:@selector(hold:)];
    hold.minimumPressDuration = 0.6;
    [button addGestureRecognizer:hold];
    return button;
}

+ (void)update {
    UIWindow *reddit = [self redditWindow];
    if (!PDTCompatRecording || !reddit.windowScene) {
        gButtonWindow.hidden = YES;
        gButtonWindow = nil;
        gButton = nil;
        return;
    }
    if (gButtonWindow.windowScene != reddit.windowScene) {
        gButtonWindow.hidden = YES;
        PDTButtonWindow *window = [[PDTButtonWindow alloc] initWithWindowScene:reddit.windowScene];
        window.windowLevel = UIWindowLevelAlert;
        window.backgroundColor = UIColor.clearColor;
        UIViewController *root = [[UIViewController alloc] init];
        root.view.backgroundColor = UIColor.clearColor;
        window.rootViewController = root;
        gButton = [self makeButton];
        [root.view addSubview:gButton];
        gButtonWindow = window;
    }
    gButtonWindow.frame = reddit.windowScene.coordinateSpace.bounds;
    gButtonWindow.hidden = NO;
    [self place];
    gButton.alpha = gKeyboardUp ? 0.0 : 1.0;
}

+ (void)openPage {
    PDTCompatOpenPage();
}

+ (void)hold:(UILongPressGestureRecognizer *)hold {
    if (hold.state != UIGestureRecognizerStateBegan) return;
    BOOL on = !PDTPrefBool(kPrimeDitFlexExplorer, NO);
    [NSUserDefaults.standardUserDefaults setBool:on forKey:kPrimeDitFlexExplorer];
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         CFSTR(kPrimeDitPrefsNotification), NULL, NULL, true);
}

// The button glides back to its place a few seconds after the last drag.
+ (void)drag:(UIPanGestureRecognizer *)pan {
    UIWindow *window = pan.view.window;
    if (!window) return;
    if (pan.state == UIGestureRecognizerStateBegan) gReturnGeneration++;
    CGPoint delta = [pan translationInView:window];
    [pan setTranslation:CGPointZero inView:window];
    CGRect rest = [self slotInWindow:window];
    CGRect area = CGRectInset(window.bounds, kPDTDragEdgeInset, kPDTDragEdgeInset);
    gOffset.x = MAX(CGRectGetMinX(area) - CGRectGetMinX(rest),
                    MIN(CGRectGetMaxX(area) - CGRectGetMaxX(rest), gOffset.x + delta.x));
    gOffset.y = MAX(CGRectGetMinY(area) - CGRectGetMinY(rest),
                    MIN(CGRectGetMaxY(area) - CGRectGetMaxY(rest), gOffset.y + delta.y));
    [self place];

    if (pan.state != UIGestureRecognizerStateEnded && pan.state != UIGestureRecognizerStateCancelled) return;
    NSUInteger mine = ++gReturnGeneration;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kPDTReturnDelay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (mine == gReturnGeneration) [self returnToSlot];
    });
}

// Nothing is stored: a move is temporary, and a relaunch starts from the slot.
+ (void)returnToSlot {
    if (CGPointEqualToPoint(gOffset, CGPointZero)) return;
    gOffset = CGPointZero;
    gReturnGeneration++;
    [UIView animateWithDuration:0.28
                          delay:0.0
         usingSpringWithDamping:0.82
          initialSpringVelocity:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ [self place]; }
                     completion:nil];
}

+ (void)keyboardChanged:(NSNotification *)note {
    CGRect final = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    BOOL up = CGRectGetMinY(final) < UIScreen.mainScreen.bounds.size.height - 1.0 && final.size.height > 0.0;
    if (up == gKeyboardUp) return;
    gKeyboardUp = up;
    [UIView animateWithDuration:0.2 animations:^{ gButton.alpha = up ? 0.0 : 1.0; }];
}

@end

static UIViewController *PDTCompatFrontController(void) {
    UIViewController *front = [PDTCompatButton redditWindow].rootViewController;
    while (front.presentedViewController && !front.presentedViewController.isBeingDismissed)
        front = front.presentedViewController;
    return front;
}

void PDTCompatOpenPage(void) {
    UIViewController *front = PDTCompatFrontController();
    if (!front) return;
    UIViewController *top = [front isKindOfClass:UINavigationController.class]
                                ? ((UINavigationController *)front).topViewController
                                : front;
    if ([top isKindOfClass:PDTCompatibilityViewController.class]) return;
    PDTCompatibilityViewController *page =
            [[PDTCompatibilityViewController alloc] initWithStyle:UITableViewStyleGrouped];
    [front presentViewController:[[UINavigationController alloc] initWithRootViewController:page]
                        animated:YES
                      completion:nil];
}

#pragma mark - At launch

static void PDTCompatPrefsChanged(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object,
                                  CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        BOOL recording = PDTPrefBool(kPrimeDitRecordActivity, NO);
        if (recording && !PDTCompatRecording) PDTCompatLog(@"Record activity on");
        PDTCompatRecording = recording;
        [PDTCompatButton update];
    });
}

__attribute__((constructor)) static void PDTCompatInit(void) {
    gLock = [[NSObject alloc] init];
    gResponses = [NSMutableDictionary dictionary];
    gFeedUnits = [NSMutableDictionary dictionary];
    gFieldSeen = [NSMutableDictionary dictionary];
    gFieldPresent = [NSMutableDictionary dictionary];
    gTabs = [NSMutableDictionary dictionary];
    gLog = [NSMutableArray array];
    gPathsNoted = [NSMutableSet set];
    PDTCompatRecording = PDTPrefBool(kPrimeDitRecordActivity, NO);

    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), &gLock, PDTCompatPrefsChanged,
                                    CFSTR(kPrimeDitPrefsNotification), NULL,
                                    CFNotificationSuspensionBehaviorCoalesce);
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    NSOperationQueue *main = NSOperationQueue.mainQueue;
    // Reddit's window exists a moment after it becomes active.
    [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:main
                    usingBlock:^(NSNotification *note) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(),
                       ^{ [PDTCompatButton update]; });
    }];
    [center addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:main
                    usingBlock:^(NSNotification *note) { [PDTCompatButton returnToSlot]; }];
    [center addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:main
                    usingBlock:^(NSNotification *note) { PDTProofSave(); }];
    [center addObserver:PDTCompatButton.class selector:@selector(keyboardChanged:)
                   name:UIKeyboardWillChangeFrameNotification object:nil];
    [center addObserver:PDTCompatButton.class selector:@selector(keyboardChanged:)
                   name:UIKeyboardDidHideNotification object:nil];
    PDTCheckArm();
    PDTTourArm();
}

#endif
