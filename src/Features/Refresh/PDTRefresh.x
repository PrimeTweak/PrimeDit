#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <mach/mach.h>
#import "PDTPreferences.h"
#import "PDTCompatibility.h"
#import "PDTTabs.h"
#import "PDTRefresh.h"

// Refresh options (Reddit 2026.50): Home position, Home refresh and pull to refresh.

static BOOL gKeepHomeFeed;
static BOOL gConfirmHomeRefresh;
static BOOL gConfirmPullToRefresh;
static BOOL gHomeRefreshAllowOnce;
static BOOL gHomePromptVisible;
static BOOL gReplayingRefresh;
static CFAbsoluteTime gHomeReturnTime;
static CFAbsoluteTime gProgrammaticRefreshTime;
static NSMutableSet<NSString *> *gInstalledRefreshHooks;
static BOOL gHomeScreenWatched;
static char kPDTRefreshObserver;

static void PDTLoadRefreshPrefs(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    gKeepHomeFeed = [defaults boolForKey:kPrimeDitKeepFeedOnTabReturn];
    gConfirmHomeRefresh = [defaults boolForKey:kPrimeDitConfirmHomeRefresh];
    gConfirmPullToRefresh = [defaults boolForKey:kPrimeDitConfirmPullToRefresh];
}

#pragma mark - Home refresh and pull to refresh

#if PRIMEDIT_DEBUG
#pragma mark - Home on return

// What Reddit did in the 20 s after Home came back, by tab or from the background: which of
// its reload paths ran and whether Home's feed came again from the server.
static const CFTimeInterval kPDTHomeWatch = 20.0;
static const NSUInteger kPDTHomeMostLines = 30;
static NSMutableArray<NSString *> *gHomeLines;
static CFAbsoluteTime gHomeEventStart;
static NSString *gHomeEventHow;

static void PDTHomeReturned(NSString *how) {
    gHomeEventStart = CFAbsoluteTimeGetCurrent();
    gHomeEventHow = how;
}

static void PDTHomeEvent(NSString *what) {
    CFTimeInterval after = CFAbsoluteTimeGetCurrent() - gHomeEventStart;
    if (!gHomeEventHow || after > kPDTHomeWatch) return;
    NSString *line = [NSString stringWithFormat:@"%@ +%.1f s: %@", gHomeEventHow, after, what];
    @synchronized (gHomeLines) {
        [gHomeLines addObject:line];
        if (gHomeLines.count > kPDTHomeMostLines) [gHomeLines removeObjectAtIndex:0];
    }
}

void PDTCompatHomeFeedAnswered(NSString *operation, BOOL fromTop) {
    PDTHomeEvent([NSString stringWithFormat:@"%@ answered %@", operation,
                                            fromTop ? @"from the top of the feed" : @"one more page"]);
}

NSString *PDTCompatHomeReturnText(void) {
    NSString *watch = gHomeScreenWatched ? @"Home screen reload: watched" : @"Home screen reload: not found yet";
    @synchronized (gHomeLines) {
        return [[@[ watch ] arrayByAddingObjectsFromArray:gHomeLines] componentsJoinedByString:@"\n"];
    }
}

// Reddit's two other ways to reload Home, watched as they are, with what they were asked.
static void PDTWatchHomeTargets(UITabBarController *tbc) {
    Class cls = object_getClass(tbc);
    SEL stale = NSSelectorFromString(@"homeViewControllerDidChangeNeedsRefresh:");
    Method staleMethod = class_getInstanceMethod(cls, stale);
    if (staleMethod && !strcmp(method_getTypeEncoding(staleMethod), "v24@0:8@16")) {
        IMP original = method_getImplementation(staleMethod);
        method_setImplementation(staleMethod, imp_implementationWithBlock(^(id receiver, id home) {
            PDTHomeEvent(@"Home told the tab bar it needs a reload");
            ((void (*)(id, SEL, id))original)(receiver, stale, home);
        }));
    }
    SEL toHome = NSSelectorFromString(@"_switchToHomeWithForceMainFeed:refresh:animated:navigationCompletion:");
    Method toHomeMethod = class_getInstanceMethod(cls, toHome);
    if (toHomeMethod && !strcmp(method_getTypeEncoding(toHomeMethod), "v40@0:8B16@20B28@?32")) {
        IMP original = method_getImplementation(toHomeMethod);
        method_setImplementation(toHomeMethod, imp_implementationWithBlock(^(id receiver, BOOL main, id reason,
                                                                             BOOL animated, id completion) {
            PDTHomeEvent(reason ? @"The tab bar switched to Home with a reload reason"
                                : @"The tab bar switched to Home without reloading");
            ((void (*)(id, SEL, BOOL, id, BOOL, id))original)(receiver, toHome, main, reason, animated, completion);
        }));
    }
}
#endif

void PDTNoteHomeTabSelection(UITabBarController *tbc, UIViewController *vc) {
    if (!tbc || !vc || vc == tbc.selectedViewController) return;
    if (PDTIsHomeTab(vc) && !PDTIsHomeTab(tbc.selectedViewController)) {
        gHomeReturnTime = CFAbsoluteTimeGetCurrent();
        if (!gHomeScreenWatched) PDTInstallRefreshHooksIfNeeded();
#if PRIMEDIT_DEBUG
        PDTHomeReturned(@"back on Home");
#endif
    }
}

// Reloads fired within 2.5 s of switching back to Home are dropped.
static BOOL PDTHomeJustReturned(void) {
    UITabBarController *tbc = gMainTabBar;
    if (!tbc || !PDTIsHomeTab(tbc.selectedViewController)) return NO;
    return CFAbsoluteTimeGetCurrent() - gHomeReturnTime < 2.5;
}

static BOOL PDTIsHomeReselect(UITabBarController *tbc, UIViewController *vc) {
    if (!tbc || !vc || tbc.selectedViewController != vc) return NO;
    if (!PDTTabIsAtRoot(vc) || !PDTIsHomeTab(vc)) return NO;
    SEL visibleSel = NSSelectorFromString(@"isHomeFeedVisible");
    if ([tbc respondsToSelector:visibleSel]) return ((BOOL (*)(id, SEL))objc_msgSend)(tbc, visibleSel);
    if ([vc respondsToSelector:visibleSel]) return ((BOOL (*)(id, SEL))objc_msgSend)(vc, visibleSel);
    return YES;
}

static UIScrollView *PDTScrollViewFor(id object) {
    if ([object isKindOfClass:UIScrollView.class]) return object;
    SEL scrollSel = NSSelectorFromString(@"scrollView");
    if ([object respondsToSelector:scrollSel]) {
        id scroll = ((id (*)(id, SEL))objc_msgSend)(object, scrollSel);
        if ([scroll isKindOfClass:UIScrollView.class]) return scroll;
    }
    if (![object isKindOfClass:UIView.class]) return nil;
    for (UIView *v = ((UIView *)object).superview; v; v = v.superview)
        if ([v isKindOfClass:UIScrollView.class]) return (UIScrollView *)v;
    return nil;
}

// A user pull: the list is pulled past its top while the finger is on it.
static BOOL PDTIsUserPull(id sender) {
    UIScrollView *scroll = PDTScrollViewFor(sender);
    if (!scroll) return NO;
    CGFloat pull = -(scroll.contentOffset.y + scroll.adjustedContentInset.top);
    UIGestureRecognizerState state = scroll.panGestureRecognizer.state;
    if ((scroll.isDragging || scroll.isTracking) && pull > 8.0) return YES;
    if ((state == UIGestureRecognizerStateBegan || state == UIGestureRecognizerStateChanged) && pull > 8.0) return YES;
    return state == UIGestureRecognizerStateEnded && pull > 20.0;
}

static void PDTEndRefreshing(id sender) {
    if ([sender respondsToSelector:@selector(endRefreshing)]) [sender endRefreshing];
}

static UIViewController *PDTTopPresenter(id sender) {
    UIWindow *window = [sender isKindOfClass:UIView.class] ? ((UIView *)sender).window : nil;
    if (!window) window = gMainTabBar.view.window;
    UIViewController *top = window.rootViewController;
    while (top.presentedViewController && !top.presentedViewController.isBeingDismissed)
        top = top.presentedViewController;
    return top;
}

// Holds a user pull behind a confirmation; `proceed` replays the original call.
static BOOL PDTInterceptPullToRefresh(id sender, void (^proceed)(void)) {
    if (CFAbsoluteTimeGetCurrent() - gProgrammaticRefreshTime < 1.0) return NO;
    if (!PDTIsUserPull(sender)) return NO;
    if (!gConfirmPullToRefresh) {
        PDTCOMPAT_READY(PDTCompatConfirmPullRefresh);
        return NO;
    }

    PDTEndRefreshing(sender);
    UIViewController *presenter = PDTTopPresenter(sender);
    if (!presenter || [presenter isKindOfClass:UIAlertController.class]) return YES;

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Refresh Feed?"
                                                                   message:@"Pulling down reloads this feed."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Not Now" style:UIAlertActionStyleCancel handler:nil]];
    void (^run)(void) = [proceed copy];
    [alert addAction:[UIAlertAction actionWithTitle:@"Refresh"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        gProgrammaticRefreshTime = CFAbsoluteTimeGetCurrent();
        run();
    }]];
    [presenter presentViewController:alert animated:YES completion:nil];
    PDTCOMPAT_ACTED(PDTCompatConfirmPullRefresh, @"Prompt shown");
    return YES;
}

static void PDTPerformHomeRefresh(UITabBarController *tbc, UIViewController *vc) {
    if (!PDTIsHomeReselect(tbc, vc)) return;
    gProgrammaticRefreshTime = CFAbsoluteTimeGetCurrent();
    gHomeRefreshAllowOnce = YES;
    id<UITabBarControllerDelegate> delegate = tbc.delegate;
    BOOL should = YES;
    if ([delegate respondsToSelector:@selector(tabBarController:shouldSelectViewController:)])
        should = [delegate tabBarController:tbc shouldSelectViewController:vc];
    if (should && [delegate respondsToSelector:@selector(tabBarController:didSelectViewController:)])
        [delegate tabBarController:tbc didSelectViewController:vc];
    gHomeRefreshAllowOnce = NO;
}

#if PRIMEDIT_DEBUG
static __weak UIAlertController *gHomePrompt;

void PDTDismissHomeRefreshPrompt(void) {
    UIAlertController *prompt = gHomePrompt;
    if (!prompt) return;
    [prompt.presentingViewController dismissViewControllerAnimated:NO completion:nil];
    gHomePromptVisible = NO;
}
#endif

static void PDTPresentHomeRefreshPrompt(UITabBarController *tbc, UIViewController *vc) {
    if (!tbc || gHomePromptVisible || tbc.presentedViewController) return;
    gHomePromptVisible = YES;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Refresh Home Feed?"
                                                                   message:@"Tapping Home again reloads your feed."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Not Now"
                                              style:UIAlertActionStyleCancel
                                            handler:^(UIAlertAction *action) { gHomePromptVisible = NO; }]];
    __weak UITabBarController *weakTab = tbc;
    __weak UIViewController *weakVC = vc;
    [alert addAction:[UIAlertAction actionWithTitle:@"Refresh"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        gHomePromptVisible = NO;
        PDTPerformHomeRefresh(weakTab, weakVC);
    }]];
    [tbc presentViewController:alert animated:YES completion:nil];
#if PRIMEDIT_DEBUG
    gHomePrompt = alert;
#endif
    PDTCOMPAT_ACTED(PDTCompatConfirmHomeRefresh, @"Prompt shown");
}

#pragma mark - Refresh method interception

typedef NS_ENUM(NSInteger, PDTRefreshHookKind) {
    PDTRefreshHookPull,
    PDTRefreshHookKeepFeed,
};

static BOOL PDTShouldHoldRefresh(id receiver, SEL sel, id argument, PDTRefreshHookKind kind, void (^proceed)(void)) {
    if (kind == PDTRefreshHookKeepFeed) {
#if PRIMEDIT_DEBUG
        BOOL held = gKeepHomeFeed && PDTHomeJustReturned() && !PDTIsUserPull(receiver);
        NSString *name = NSStringFromClass([receiver class]);
        PDTHomeEvent([NSString stringWithFormat:@"%@ %s%@", name, sel_getName(sel), held ? @" (held)" : @""]);
        PDTCOMPAT_REACHED(PDTCompatKeepHomeFeed, [name containsString:@"HomeScreen"] ? @"Home screen" : @"feeds");
#endif
        if (!PDTHomeJustReturned() || PDTIsUserPull(receiver)) return NO;
        if (!gKeepHomeFeed) {
            PDTCOMPAT_READY(PDTCompatKeepHomeFeed);
            return NO;
        }
        PDTCOMPAT_ACTED(PDTCompatKeepHomeFeed, @"Reload held (%s)", object_getClassName(receiver));
        return YES;
    }
    id subject = (argument && PDTScrollViewFor(argument)) ? argument : receiver;
    return PDTInterceptPullToRefresh(subject, proceed);
}

// Wraps a void method taking 0-2 object arguments that the class itself
// implements; anything else is left untouched. YES once the method is wrapped.
static BOOL PDTSwizzleRefreshMethod(Class cls, SEL sel, PDTRefreshHookKind kind) {
    if (!cls || !sel) return NO;
    Method method = class_getInstanceMethod(cls, sel);
    if (!method) return NO;
    Class superclass = class_getSuperclass(cls);
    Method inherited = superclass ? class_getInstanceMethod(superclass, sel) : NULL;
    if (inherited && method_getImplementation(inherited) == method_getImplementation(method)) return NO;

    const char *types = method_getTypeEncoding(method);
    unsigned argc = method_getNumberOfArguments(method);
    if (!types || types[0] != 'v' || argc < 2 || argc > 4) return NO;
    for (unsigned i = 2; i < argc; i++) {
        char *type = method_copyArgumentType(method, i);
        const char *p = type;
        while (p && *p && strchr("rnNoORV", *p)) p++;
        BOOL isObject = p && *p == '@';
        free(type);
        if (!isObject) return NO;
    }

    NSString *token = [NSString stringWithFormat:@"%s|%s", class_getName(cls), sel_getName(sel)];
    @synchronized(gInstalledRefreshHooks) {
        if ([gInstalledRefreshHooks containsObject:token]) return YES;
        [gInstalledRefreshHooks addObject:token];
    }

    IMP original = method_getImplementation(method);
    IMP replacement;
    if (argc == 2) {
        replacement = imp_implementationWithBlock(^(id receiver) {
            void (^call)(void) = ^{ ((void (*)(id, SEL))original)(receiver, sel); };
            if (!PDTShouldHoldRefresh(receiver, sel, nil, kind, call)) call();
        });
    } else if (argc == 3) {
        replacement = imp_implementationWithBlock(^(id receiver, id a) {
            void (^call)(void) = ^{ ((void (*)(id, SEL, id))original)(receiver, sel, a); };
            if (!PDTShouldHoldRefresh(receiver, sel, a, kind, call)) call();
        });
    } else {
        replacement = imp_implementationWithBlock(^(id receiver, id a, id b) {
            void (^call)(void) = ^{ ((void (*)(id, SEL, id, id))original)(receiver, sel, a, b); };
            if (!PDTShouldHoldRefresh(receiver, sel, a, kind, call)) call();
        });
    }
    method_setImplementation(method, replacement);
    return YES;
}

// The class that really implements a method, walking up from cls.
static Class PDTImplementer(Class cls, SEL sel) {
    Method method = cls ? class_getInstanceMethod(cls, sel) : NULL;
    if (!method) return Nil;
    IMP imp = method_getImplementation(method);
    while (class_getSuperclass(cls) && class_getMethodImplementation(class_getSuperclass(cls), sel) == imp)
        cls = class_getSuperclass(cls);
    return cls;
}

#pragma mark - Reloads when the app comes back

// Reddit 2026.50 reloads its feeds when the app was away for a while, 30 minutes unless it tries
// another delay. Each feed does it in a Swift method that only a table of its protocol names,
// so the method is replaced in that table.
typedef __attribute__((swiftcall)) void (*PDTFeedMethod)(const void *event, const void *type, const void *table,
                                                         __attribute__((swift_context)) void *feed);
static PDTFeedMethod orig_feedAppReturned;

#if PRIMEDIT_DEBUG
static const CFTimeInterval kPDTLongestDelay = 30.0 * 60.0;
static CFAbsoluteTime gAppLeftTime;

// Only an absence that every delay Reddit tries is shorter than proves something.
static void PDTNoteAppReturn(void) {
    CFTimeInterval away = gAppLeftTime ? CFAbsoluteTimeGetCurrent() - gAppLeftTime : 0;
    PDTHomeEvent([NSString stringWithFormat:@"a feed heard of the return, %.0f min away%@", away / 60.0,
                                            gKeepHomeFeed ? @" (held)" : @""]);
    PDTCOMPAT_REACHED(PDTCompatKeepHomeFeed, @"app return");
    if (away < kPDTLongestDelay) return;
    if (gKeepHomeFeed) {
        PDTCOMPAT_ACTED(PDTCompatKeepHomeFeed, @"Reload held after %.0f min away", away / 60.0);
    } else {
        PDTCOMPAT_READY(PDTCompatKeepHomeFeed);
    }
}
#endif

static __attribute__((swiftcall)) void PDTFeedAppReturned(const void *event, const void *type, const void *table,
                                                          __attribute__((swift_context)) void *feed) {
#if PRIMEDIT_DEBUG
    PDTNoteAppReturn();
#endif
    if (!gKeepHomeFeed) orig_feedAppReturned(event, type, table, feed);
}

static BOOL PDTIsRedditCode(const void *address) {
    Dl_info info;
    return address && dladdr(address, &info) && info.dli_fname &&
           [@(info.dli_fname) hasPrefix:NSBundle.mainBundle.bundlePath];
}

static void PDTReplaceFeedAppReturn(void) {
    const void *protocol = dlsym(RTLD_DEFAULT, "$s17AppEventResponder0a15DidBecomeActiveC0Mp");
    const void *const *(*tableFor)(const void *, const void *) =
            (const void *const *(*)(const void *, const void *))dlsym(RTLD_DEFAULT, "swift_conformsToProtocol");
    Class feed = NSClassFromString(@"_TtC12FeedKit_Core17FeedListViewModel");
    const void **table = protocol && tableFor && feed ? (const void **)tableFor((__bridge const void *)feed, protocol)
                                                      : NULL;
    // The table starts with its own description; the protocol's one method follows.
    if (!table || !PDTIsRedditCode(table[1])) {
        PDTCOMPAT_FAIL(PDTCompatKeepHomeFeed, @"The reload when the app comes back was not found");
        return;
    }
    vm_address_t page = (vm_address_t)&table[1] & ~(vm_address_t)(vm_page_size - 1);
    if (vm_protect(mach_task_self(), page, vm_page_size, false, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY)) return;
    orig_feedAppReturned = (PDTFeedMethod)table[1];
    table[1] = (const void *)PDTFeedAppReturned;
}

static void PDTInstallKeepFeedHooks(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        PDTReplaceFeedAppReturn();
        // Reddit 2026.50's FeedPresenter inherits fetchData: the class that implements it is wrapped.
        SEL fetch = NSSelectorFromString(@"fetchData");
        PDTSwizzleRefreshMethod(PDTImplementer(NSClassFromString(@"FeedPresenter"), fetch), fetch, PDTRefreshHookKeepFeed);
        Class bridged = NSClassFromString(@"_TtC20FeedKit_LegacyBridge25BridgedFeedViewController");
        PDTSwizzleRefreshMethod(bridged, fetch, PDTRefreshHookKeepFeed);
        PDTSwizzleRefreshMethod(bridged, NSSelectorFromString(@"triggerRefreshWithReason:"), PDTRefreshHookKeepFeed);
    });
    // Home's own screen may only be ready once Home has shown, so it is tried until wrapped.
    if (!gHomeScreenWatched)
        gHomeScreenWatched = PDTSwizzleRefreshMethod(NSClassFromString(@"_TtC9Home_Impl24HomeScreenViewController"),
                                                     NSSelectorFromString(@"refreshActiveFeedWithReason:"),
                                                     PDTRefreshHookKeepFeed);
}

// Reddit's refresh controls first, then every app class implementing a
// pull-to-refresh callback (scanned off the main thread).
static void PDTInstallPullToRefreshHooks(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray<NSString *> *classes = @[
            @"_TtC21RedditUI_LoadingState17RUIRefreshControl", @"_TtC8SliceKit23BuiltInUIRefreshControl",
            @"_TtC13RPLComponents16RPLPullToRefresh", @"_TtC24RedditSliceKit_RPLSlices23RefreshControlSliceView",
            @"ListingViewController"
          ];
        NSArray<NSString *> *selectors = @[
            @"beginRefreshing", @"forcePullToRefresh", @"refreshControlValueChangedWithSender:",
            @"onRefreshWithSender:", @"forcePullToRefreshWithRefreshHandler:"
          ];
        for (NSString *name in classes) {
            Class cls = NSClassFromString(name);
            for (NSString *selector in selectors)
                PDTSwizzleRefreshMethod(cls, NSSelectorFromString(selector), PDTRefreshHookPull);
        }

        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            SEL didPull = NSSelectorFromString(@"refreshControlDidPullToRefresh:");
            SEL valueChanged = NSSelectorFromString(@"refreshControlValueChangedWithSender:");
            SEL listing = NSSelectorFromString(@"listingStateController:didPullToRefresh:");
            unsigned count = 0;
            Class __unsafe_unretained *all = objc_copyClassList(&count);
            for (unsigned i = 0; i < count; i++) {
                const char *image = class_getImageName(all[i]);
                if (!image || !strncmp(image, "/System/", 8) || !strncmp(image, "/usr/", 5)) continue;
                PDTSwizzleRefreshMethod(all[i], didPull, PDTRefreshHookPull);
                PDTSwizzleRefreshMethod(all[i], valueChanged, PDTRefreshHookPull);
                const char *name = class_getName(all[i]);
                if (strstr(name, "Listing") || strstr(name, "Feed") || strstr(name, "Refresh"))
                    PDTSwizzleRefreshMethod(all[i], listing, PDTRefreshHookPull);
            }
            free(all);
        });
    });
}

// Debug builds hook in either way, so the check sees an option off as well.
void PDTInstallRefreshHooksIfNeeded(void) {
    if (gKeepHomeFeed || PRIMEDIT_DEBUG) PDTInstallKeepFeedHooks();
    if (gConfirmPullToRefresh || PRIMEDIT_DEBUG) PDTInstallPullToRefreshHooks();
#if PRIMEDIT_DEBUG
    static dispatch_once_t once;
    if (gMainTabBar) dispatch_once(&once, ^{ PDTWatchHomeTargets(gMainTabBar); });
#endif
}

// Holds a second tap on Home until the refresh is confirmed; YES when held.
BOOL PDTHoldHomeReselect(UITabBarController *tbc, UIViewController *vc) {
    if (gHomeRefreshAllowOnce || !PDTIsHomeReselect(tbc, vc)) return NO;
    if (!gConfirmHomeRefresh) {
        PDTCOMPAT_READY(PDTCompatConfirmHomeRefresh);
        return NO;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        PDTPresentHomeRefreshPrompt(tbc, vc);
    });
    return YES;
}

static void PDTRefreshPrefsChanged(CFNotificationCenterRef center, void *observer, CFStringRef name,
                                   const void *object, CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        PDTLoadRefreshPrefs();
        PDTInstallRefreshHooksIfNeeded();
    });
}

%hook UIRefreshControl
- (void)sendActionsForControlEvents:(UIControlEvents)events {
    if (!gReplayingRefresh && (events & UIControlEventValueChanged)) {
        __weak UIRefreshControl *weakSelf = self;
        BOOL held = PDTInterceptPullToRefresh(self, ^{
            gReplayingRefresh = YES;
            [weakSelf sendActionsForControlEvents:events];
            gReplayingRefresh = NO;
        });
        if (held) return;
    }
    %orig;
}
%end

%ctor {
    gInstalledRefreshHooks = [NSMutableSet set];
    PDTLoadRefreshPrefs();
#if PRIMEDIT_DEBUG
    gHomeLines = [NSMutableArray array];
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillEnterForegroundNotification
                                                    object:nil
                                                     queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *note) {
        PDTHomeReturned(@"Reddit back on screen");
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification
                                                    object:nil
                                                     queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *note) {
        gAppLeftTime = CFAbsoluteTimeGetCurrent();
    }];
#endif
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), &kPDTRefreshObserver,
                                    PDTRefreshPrefsChanged, CFSTR(kPrimeDitPrefsNotification), NULL,
                                    CFNotificationSuspensionBehaviorCoalesce);
    %init;
}
