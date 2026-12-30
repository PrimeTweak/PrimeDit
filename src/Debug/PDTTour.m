#import "PDTTour.h"

#if PRIMEDIT_DEBUG

#import "PDTCheckList.h"
#import "PDTCompatibility.h"
#import "PDTProbe.h"
#import "PDTProofs.h"
#import "PDTRefresh.h"
#import "PDTTabs.h"
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

// Outside the prefix of the settings, like the proofs. The step running is
// written down, so one that closes Reddit is known at the next launch.
static NSString *const kPDTStepKey = @"primedit_check_step";
static NSString *const kPDTPendingKey = @"primedit_check_pending";
static NSString *const kPDTClosed = @"Reddit closed on this screen, so the check skips it";

static NSString *const kPDTInboxClass = @"_TtC16MainTabBar_Inbox19InboxViewController";
static NSString *const kPDTDrawerName = @"CommunityDrawerViewController";
static NSString *const kPDTYouModel = @"_TtC30MainTabBar_ProfileTabItem_Impl29ProfileTabItemViewModelImplV2";
static NSArray<NSString *> *PDTPostAnswers(void) {
    return @[ @"PostInfoById", @"PostInfoByIdComments" ];
}
static NSArray<NSString *> *PDTPopularAnswers(void) {
    return @[ @"PopularFeedSdui" ];
}
static const NSTimeInterval kPDTSettle = 0.4;
static const NSTimeInterval kPDTPoll = 0.25;
// How long a screen gets to open, then to bring its proofs once it shows. A feed
// page gets the time to load the next one.
static const NSTimeInterval kPDTOpening = 6.0;
static const NSTimeInterval kPDTProving = 2.5;
static const NSTimeInterval kPDTPage = 1.0;
static const NSTimeInterval kPDTLaunchDelay = 4.0;
static const NSUInteger kPDTFeedPages = 6;
static const NSUInteger kPDTCommentPages = 4;

#pragma mark - What is on screen

static UITabBarController *PDTTabBar(void) {
    return gMainTabBar;
}

static UIWindow *PDTMainWindow(void) {
    UIWindow *window = PDTTabBar().view.window;
    if (window) return window;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *candidate in ((UIWindowScene *)scene).windows)
            if (candidate.isKeyWindow) return candidate;
    }
    return nil;
}

static BOOL PDTIsVisible(UIView *view) {
    return view.window != nil && !view.hidden && view.alpha > 0.01;
}

// The first visible controller in the window that matches.
static UIViewController *PDTControllerWhere(BOOL (^matches)(UIViewController *controller)) {
    NSMutableArray<UIViewController *> *queue = [NSMutableArray array];
    UIViewController *root = PDTMainWindow().rootViewController;
    if (root) [queue addObject:root];
    for (NSUInteger index = 0; index < queue.count && index < 400; index++) {
        UIViewController *controller = queue[index];
        if (matches(controller) && PDTIsVisible(controller.viewIfLoaded)) return controller;
        [queue addObjectsFromArray:controller.childViewControllers];
        if (controller.presentedViewController) [queue addObject:controller.presentedViewController];
    }
    return nil;
}

// By the readable class name, as "Module.Class".
static UIViewController *PDTControllerNamed(NSString *fragment) {
    return PDTControllerWhere(^BOOL(UIViewController *controller) {
        return [NSStringFromClass(controller.class) containsString:fragment];
    });
}

// By the class itself, looked up by its runtime name.
static UIViewController *PDTControllerOfClass(NSString *runtimeName) {
    Class cls = NSClassFromString(runtimeName);
    return cls ? PDTControllerWhere(^BOOL(UIViewController *controller) { return [controller isKindOfClass:cls]; })
               : nil;
}

// The controller on top: the last one presented, or the top of the selected tab. Reddit
// 2026.50 holds its tab bar inside a root container, so the tabs are what shows under it.
static UIViewController *PDTTopController(void) {
    UIViewController *top = PDTMainWindow().rootViewController;
    while (top.presentedViewController && !top.presentedViewController.isBeingDismissed)
        top = top.presentedViewController;
    for (UIViewController *holder = PDTTabBar(); holder; holder = holder.parentViewController)
        if (holder == top) top = PDTTabBar();
    if ([top isKindOfClass:UITabBarController.class]) top = ((UITabBarController *)top).selectedViewController;
    if ([top isKindOfClass:UINavigationController.class]) top = ((UINavigationController *)top).topViewController;
    return top;
}

// The largest list on screen under a view, which is the feed or the comments.
static UIScrollView *PDTMainList(UIView *root) {
    UIScrollView *best = nil;
    CGFloat bestArea = 0.0;
    NSMutableArray<UIView *> *stack = root ? [NSMutableArray arrayWithObject:root] : [NSMutableArray array];
    for (NSUInteger visited = 0; stack.count && visited < 4000; visited++) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        if (view.hidden || view.alpha < 0.01) continue;
        if ([view isKindOfClass:UIScrollView.class] && view.window &&
                ([view isKindOfClass:UICollectionView.class] || [view isKindOfClass:UITableView.class])) {
            CGRect visible = CGRectIntersection([view convertRect:view.bounds toView:nil], view.window.bounds);
            CGFloat area = CGRectIsNull(visible) ? 0.0 : visible.size.width * visible.size.height;
            if (area > bestArea) {
                bestArea = area;
                best = (UIScrollView *)view;
            }
        }
        [stack addObjectsFromArray:view.subviews];
    }
    return best;
}

static NSString *PDTFront(void) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    UIViewController *controller = PDTMainWindow().rootViewController;
    while (controller) {
        [names addObject:NSStringFromClass(controller.class)];
        controller = controller.presentedViewController;
    }
    UIViewController *top = PDTTopController();
    if (top) [names addObject:[@"top " stringByAppendingString:NSStringFromClass(top.class)]];
    return names.count ? [names componentsJoinedByString:@" > "] : @"nothing";
}

static UIViewController *PDTHomeTab(void) {
    for (UIViewController *tab in PDTTabBar().viewControllers)
        if (PDTIsHomeTab(tab)) return tab;
    return nil;
}

static BOOL PDTTell(id owner, NSString *action) {
    SEL selector = NSSelectorFromString(action);
    if (![owner respondsToSelector:selector]) return NO;
    ((void (*)(id, SEL))objc_msgSend)(owner, selector);
    return YES;
}

// Home's own screen, the one that switches between its feeds.
static UIViewController *PDTHomeScreen(void) {
    SEL forYou = NSSelectorFromString(@"selectForYouFeed");
    NSMutableArray<UIViewController *> *queue = [NSMutableArray array];
    if (PDTHomeTab()) [queue addObject:PDTHomeTab()];
    for (NSUInteger index = 0; index < queue.count && index < 100; index++) {
        if ([queue[index] respondsToSelector:forYou]) return queue[index];
        [queue addObjectsFromArray:queue[index].childViewControllers];
    }
    return nil;
}

// Opens a reddit.com address the way Reddit opens a shared link; NO where it cannot.
static BOOL PDTOpenLink(NSString *path) {
    UIWindowScene *scene = PDTMainWindow().windowScene;
    id<UIWindowSceneDelegate> delegate = (id<UIWindowSceneDelegate>)scene.delegate;
    if (![delegate respondsToSelector:@selector(scene:continueUserActivity:)]) return NO;
    NSUserActivity *link = [[NSUserActivity alloc] initWithActivityType:NSUserActivityTypeBrowsingWeb];
    link.webpageURL = [NSURL URLWithString:[@"https://www.reddit.com" stringByAppendingString:path]];
    [delegate scene:scene continueUserActivity:link];
    return YES;
}

#pragma mark - The You tab

// A long press as Reddit receives one, begun on the You tab, without touching the screen.
@interface PDTTourPress : UILongPressGestureRecognizer
@property(nonatomic, weak) UIView *pressedView;
@end

@implementation PDTTourPress
- (UIGestureRecognizerState)state {
    return UIGestureRecognizerStateBegan;
}

- (UIView *)view {
    return self.pressedView;
}

- (CGPoint)locationInView:(UIView *)view {
    UIView *pressed = self.pressedView;
    return [pressed convertPoint:CGPointMake(CGRectGetMidX(pressed.bounds), CGRectGetMidY(pressed.bounds)) toView:view];
}
@end

// The objects a gesture reports to, read from UIKit's own list.
static NSArray *PDTGestureTargets(UIGestureRecognizer *gesture) {
    NSMutableArray *objects = [NSMutableArray array];
    @try {
        Ivar list = class_getInstanceVariable(UIGestureRecognizer.class, "_targets");
        id entries = list ? object_getIvar(gesture, list) : nil;
        if (![entries isKindOfClass:NSArray.class]) return objects;
        for (id entry in (NSArray *)entries) {
            Ivar target = class_getInstanceVariable(object_getClass(entry), "_target");
            id object = target ? object_getIvar(entry, target) : nil;
            if (object) [objects addObject:object];
        }
    } @catch (NSException *problem) {
    }
    return objects;
}

// Finds the long press Reddit put on its You tab and hands it a press; NO when not found.
static BOOL PDTPressYouTab(void) {
    Class model = NSClassFromString(kPDTYouModel);
    SEL handle = NSSelectorFromString(@"handleLongPress:");
    NSMutableArray<UIView *> *stack = [NSMutableArray array];
    if (PDTTabBar().view) [stack addObject:PDTTabBar().view];
    for (NSUInteger visited = 0; model && stack.count && visited < 3000; visited++) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        for (UIGestureRecognizer *gesture in view.gestureRecognizers) {
            if (![gesture isKindOfClass:UILongPressGestureRecognizer.class]) continue;
            for (id target in PDTGestureTargets(gesture)) {
                if (![target isKindOfClass:model] || ![target respondsToSelector:handle]) continue;
                PDTTourPress *press = [[PDTTourPress alloc] initWithTarget:nil action:NULL];
                press.pressedView = view;
                ((void (*)(id, SEL, id))objc_msgSend)(target, handle, press);
                return YES;
            }
        }
        [stack addObjectsFromArray:view.subviews];
    }
    return NO;
}

#pragma mark - The cover

@interface PDTTourWindow : UIWindow
@end

@implementation PDTTourWindow

// It covers Reddit while the check runs; the keyboard and the alerts stay with Reddit.
- (BOOL)canBecomeKeyWindow {
    return NO;
}

@end

static UIWindow *gCover = nil;

static UIFont *PDTFont(CGFloat size, BOOL bold) {
    UIFont *font = [UIFont fontWithName:bold ? @"RedditSans-Bold" : @"RedditSans-Regular" size:size];
    return font ?: [UIFont systemFontOfSize:size weight:bold ? UIFontWeightBold : UIFontWeightRegular];
}

static UIColor *PDTShade(UIColor *light, UIColor *dark) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark ? dark : light;
    }];
}

static CGFloat PDTWidth(NSString *text, UIFont *font) {
    return ceil([text sizeWithAttributes:@{NSFontAttributeName : font}].width);
}

// Slides a message in from the top or back out, the way Reddit moves its toast at the bottom.
static void PDTSlide(UIView *message, BOOL enters, void (^done)(BOOL finished)) {
    dispatch_block_t away = ^{
        message.alpha = 0.0;
        message.transform = CGAffineTransformMakeTranslation(0.0, -message.bounds.size.height);
    };
    if (enters) away();
    [UIView animateWithDuration:0.25 delay:0.0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        if (!enters) {
            away();
            return;
        }
        message.alpha = 1.0;
        message.transform = CGAffineTransformIdentity;
    } completion:done];
}

#pragma mark - Reddit's toast

// The part of Reddit's own toasts the check asks for, by the names Reddit gives them.
@protocol PDTToastContent <NSObject>
+ (id<PDTToastContent>)configurationWithMessage:(NSString *)message toastType:(NSInteger)type;
@property(nonatomic) NSTimeInterval autoDismissDelay;
@property(nonatomic, strong) id rightButtonAction;
@end

@protocol PDTToastButton <NSObject>
+ (id)actionWithTitle:(NSString *)title handler:(dispatch_block_t)handler;
@end

@protocol PDTToastController <NSObject>
+ (id<PDTToastController>)defaultController;
- (void)showToastWithConfiguration:(id<PDTToastContent>)content;
- (void)dismissToast:(BOOL)animated;
@end

// Reddit's number for the toast of its current design.
static const NSInteger kPDTToastType = 4;
// Holds Reddit's version while Reddit makes a toast. Still there the next time, Reddit closed
// doing so, and the check shows its own message instead.
static NSString *const kPDTToastKey = @"primedit_check_toast";

static id<PDTToastController> PDTToasts(void) {
    Class<PDTToastController> toasts = NSClassFromString(@"_TtC8RedditUI18RUIToastController");
    return [(id)toasts respondsToSelector:@selector(defaultController)] ? [toasts defaultController] : nil;
}

// Has Reddit show its toast, then returns it; nil where this Reddit makes them another way.
static UIView *PDTRedditToast(NSString *text, NSString *button, dispatch_block_t tapped) {
    Class kind = NSClassFromString(@"_TtC8RedditUI15RPLToastWrapper");
    Class<PDTToastContent> contents = NSClassFromString(@"_TtC8RedditUI21RUIToastConfiguration");
    Class<PDTToastButton> buttons = NSClassFromString(@"_TtC8RedditUI14RUIToastAction");
    id<PDTToastController> toasts = PDTToasts();
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([[defaults stringForKey:kPDTToastKey] isEqualToString:PDTRedditVersion()]) return nil;
    if (!kind || ![(id)contents respondsToSelector:@selector(configurationWithMessage:toastType:)] ||
            ![(id)buttons respondsToSelector:@selector(actionWithTitle:handler:)] ||
            ![toasts respondsToSelector:@selector(showToastWithConfiguration:)])
        return nil;
    [defaults setObject:PDTRedditVersion() forKey:kPDTToastKey];
    id<PDTToastContent> content = [contents configurationWithMessage:text toastType:kPDTToastType];
    // Without a delay, Reddit leaves the toast up.
    content.autoDismissDelay = 0.0;
    content.rightButtonAction = [buttons actionWithTitle:button handler:tapped];
    [toasts showToastWithConfiguration:content];
    [defaults removeObjectForKey:kPDTToastKey];

    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithArray:PDTMainWindow().windowScene.windows ?: @[]];
    for (NSUInteger index = 0; index < queue.count && index < 6000; index++) {
        if ([queue[index] isKindOfClass:kind]) return queue[index];
        [queue addObjectsFromArray:queue[index].subviews];
    }
    [toasts dismissToast:NO];
    return nil;
}

// What Reddit made of the toast, for the copied report.
static NSString *PDTToastText(UIView *toast) {
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithObject:NSStringFromCGRect(toast.frame)];
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:toast];
    for (NSUInteger index = 0; index < queue.count && index < 200; index++) {
        UIView *view = queue[index];
        if (view.hidden || view.alpha < 0.01) continue;
        if ([view isKindOfClass:UILabel.class] && ((UILabel *)view).text.length) {
            UILabel *label = (UILabel *)view;
            [parts addObject:[NSString stringWithFormat:@"\u201c%@\u201d %@ %.0f %@", label.text, label.font.fontName,
                                                        label.font.pointSize,
                                                        NSStringFromCGRect([label convertRect:label.bounds toView:toast])]];
        }
        [queue addObjectsFromArray:view.subviews];
    }
    return [@"toast " stringByAppendingString:[parts componentsJoinedByString:@" \u00b7 "]];
}

// Rounded to 5 seconds, since what Reddit loads makes it vary.
static NSString *PDTSeconds(NSTimeInterval seconds) {
    return [NSString stringWithFormat:@"%ld s", (long)MAX((NSInteger)round(seconds / 5.0) * 5, 5)];
}

#pragma mark - Steps

@interface PDTTourStep : NSObject
@property(nonatomic, copy) NSString *screen;
@property(nonatomic, copy) NSString *label;
@property(nonatomic) NSTimeInterval patience;
// About how long the screen takes, for the time the check announces.
@property(nonatomic) NSTimeInterval estimate;
// Opens the screen, then says so with nil, or with the reason it could not.
@property(nonatomic, copy) void (^open)(void (^opened)(NSString *reason));
@property(nonatomic, copy) BOOL (^shows)(void);
@property(nonatomic, copy) dispatch_block_t close;
@end

@implementation PDTTourStep
@end

@interface PDTTour : NSObject
@end

@implementation PDTTour {
    NSArray<PDTTourStep *> *_steps;
    BOOL _everything;
    NSUInteger _index;
    // Raised between screens, so what was still waiting on the last one does nothing.
    NSUInteger _generation;
    NSDate *_started;
    NSMutableArray<NSString *> *_journal;
    // The message on screen: Reddit's toast, or the check's own pill and its line of text.
    UIView *_message;
    UILabel *_line;
}

+ (PDTTour *)shared {
    static PDTTour *tour = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ tour = [[PDTTour alloc] init]; });
    return tour;
}

- (BOOL)running {
    return _journal != nil;
}

- (void)after:(NSTimeInterval)delay do:(dispatch_block_t)work {
    NSUInteger mine = _generation;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (mine != self->_generation) return;
        // What Reddit refuses with an exception ends the screen, not the check.
        @try {
            work();
        } @catch (NSException *problem) {
            [self conclude:[@"Stopped by Reddit: " stringByAppendingString:problem.name]];
        }
    });
}

// Looks again and again until something is true or the time is up.
- (void)wait:(NSTimeInterval)longest until:(BOOL (^)(void))ready then:(void (^)(BOOL ready))next {
    if (ready() || longest <= 0.0) {
        next(ready());
        return;
    }
    [self after:kPDTPoll do:^{ [self wait:longest - kPDTPoll until:ready then:next]; }];
}

- (void)note:(NSString *)line {
    if (line.length) [_journal addObject:[@"  " stringByAppendingString:line]];
}

// The check's window over Reddit, which holds its message at the top of the screen.
- (void)showCover {
    UIWindowScene *scene = PDTMainWindow().windowScene;
    if (scene == nil) return;
    gCover = [[PDTTourWindow alloc] initWithWindowScene:scene];
    gCover.windowLevel = UIWindowLevelAlert + 1.0;
    gCover.backgroundColor = UIColor.clearColor;
    gCover.hidden = NO;
}

// Says what the check is doing. Reddit makes a new toast for each line, set in the place of
// the last one; the pill only changes its words.
- (void)say:(NSString *)text {
    if (gCover == nil) return;
    BOOL first = _message == nil;
    CGFloat height = _message.bounds.size.height;
    if (_line == nil) {
        [_message removeFromSuperview];
        __weak PDTTour *tour = self;
        NSString *line = [@"Checking options \u00b7 " stringByAppendingString:text];
        _message = PDTRedditToast(line, @"Cancel", ^{ [tour cancelTapped]; });
        if (_message) {
            [self holdToast];
        } else {
            [self makePill];
            [self note:@"Reddit's toast was not found, the check shows its own message"];
        }
    }
    _line.text = text;
    [gCover layoutIfNeeded];
    if (_line == nil && _message.bounds.size.height != height) [self note:PDTToastText(_message)];
    if (first) PDTSlide(_message, YES, nil);
}

// Moves Reddit's toast from the bottom of its window to the top of the check's, where a swipe
// no longer closes it.
- (void)holdToast {
    UIView *toast = _message;
    [toast removeFromSuperview];
    [toast.layer removeAllAnimations];
    toast.alpha = 1.0;
    toast.transform = CGAffineTransformIdentity;
    for (UIGestureRecognizer *swipe in toast.gestureRecognizers) swipe.enabled = NO;
    toast.translatesAutoresizingMaskIntoConstraints = NO;
    [gCover addSubview:toast];
    // Reddit's own margins; on an iPad its toast keeps the width Reddit gave it.
    NSLayoutConstraint *left = [toast.leadingAnchor constraintEqualToAnchor:gCover.leadingAnchor constant:16.0];
    left.priority = UILayoutPriorityRequired - 1.0;
    [NSLayoutConstraint activateConstraints:@[
        left,
        [toast.centerXAnchor constraintEqualToAnchor:gCover.centerXAnchor],
        [toast.topAnchor constraintEqualToAnchor:gCover.safeAreaLayoutGuide.topAnchor constant:8.0],
    ]];
}

// The check's own message, for a Reddit whose toast it cannot reach.
- (void)makePill {
    UILabel *title = [[UILabel alloc] init];
    title.text = @"Checking options";
    title.font = PDTFont(14.0, YES);
    _line = [[UILabel alloc] init];
    _line.font = PDTFont(14.0, NO);
    UIStackView *words = [[UIStackView alloc] initWithArrangedSubviews:@[ title, _line ]];
    words.axis = UILayoutConstraintAxisVertical;
    words.spacing = 3.0;

    UIButton *cancel = [UIButton buttonWithType:UIButtonTypeSystem];
    [cancel setTitle:@"Cancel" forState:UIControlStateNormal];
    cancel.titleLabel.font = PDTFont(15.0, YES);
    cancel.tintColor = UIColor.labelColor;
    cancel.backgroundColor = PDTShade([UIColor colorWithWhite:0.0 alpha:0.05], [UIColor colorWithWhite:1.0 alpha:0.19]);
    cancel.layer.cornerRadius = 16.0;
    [cancel addTarget:self action:@selector(cancelTapped) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[ words, cancel ]];
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 11.0;
    row.translatesAutoresizingMaskIntoConstraints = NO;

    _message = [[UIView alloc] init];
    _message.backgroundColor = PDTShade(UIColor.whiteColor, [UIColor colorWithWhite:48.0 / 255.0 alpha:1.0]);
    _message.layer.cornerRadius = 26.0;
    _message.layer.shadowColor = UIColor.blackColor.CGColor;
    _message.layer.shadowOpacity = 0.08;
    _message.layer.shadowRadius = 14.0;
    _message.layer.shadowOffset = CGSizeMake(0.0, 4.0);
    _message.translatesAutoresizingMaskIntoConstraints = NO;
    [_message addSubview:row];
    [gCover addSubview:_message];

    // As wide as its longest line from the start, so it keeps still between screens.
    CGFloat widest = 0.0;
    for (NSUInteger index = 0; index < _steps.count; index++) widest = MAX(widest, PDTWidth([self lineAt:index], _line.font));
    [NSLayoutConstraint activateConstraints:@[
        [_message.centerXAnchor constraintEqualToAnchor:gCover.centerXAnchor],
        [_message.topAnchor constraintEqualToAnchor:gCover.safeAreaLayoutGuide.topAnchor constant:8.0],
        [_message.leadingAnchor constraintGreaterThanOrEqualToAnchor:gCover.leadingAnchor constant:16.0],
        [row.topAnchor constraintEqualToAnchor:_message.topAnchor constant:10.0],
        [row.bottomAnchor constraintEqualToAnchor:_message.bottomAnchor constant:-10.0],
        [row.leadingAnchor constraintEqualToAnchor:_message.leadingAnchor constant:20.0],
        [row.trailingAnchor constraintEqualToAnchor:_message.trailingAnchor constant:-10.0],
        [_line.widthAnchor constraintGreaterThanOrEqualToConstant:widest],
        [cancel.widthAnchor constraintEqualToConstant:PDTWidth(@"Cancel", cancel.titleLabel.font) + 24.0],
        [cancel.heightAnchor constraintEqualToConstant:32.0],
    ]];
}

- (void)hideCover {
    UIWindow *cover = gCover;
    UIView *message = _message;
    BOOL toast = _line == nil;
    gCover = nil;
    _message = nil;
    _line = nil;
    cover.userInteractionEnabled = NO;
    PDTSlide(message, NO, ^(BOOL finished) {
        cover.hidden = YES;
        if (toast) [PDTToasts() dismissToast:NO];
    });
}

- (NSString *)lineAt:(NSUInteger)index {
    return [NSString stringWithFormat:@"%@ \u00b7 %lu of %lu", _steps[index].label, (unsigned long)index + 1,
                                      (unsigned long)_steps.count];
}

#pragma mark - Home

// Closes what is open over the tabs and comes back to the top of Home.
- (void)goHome {
    UIViewController *root = PDTMainWindow().rootViewController;
    if (root.presentedViewController) [root dismissViewControllerAnimated:NO completion:nil];
    UITabBarController *tabs = PDTTabBar();
    UIViewController *home = PDTHomeTab();
    if (home && tabs.selectedViewController != home) tabs.selectedViewController = home;
    UINavigationController *navigation = [home isKindOfClass:UINavigationController.class]
                                              ? (UINavigationController *)home
                                              : home.navigationController;
    [navigation popToRootViewControllerAnimated:NO];
}

- (void)goHomeThen:(dispatch_block_t)next {
    [self goHome];
    [self wait:3.0
         until:^BOOL { return PDTTabBar().selectedViewController == PDTHomeTab() && PDTMainList(PDTHomeTab().view); }
          then:^(BOOL ready) { [self after:kPDTSettle do:next]; }];
}

// Pages down a list so Reddit loads what comes next, then back to its top.
- (void)page:(UIScrollView *)list left:(NSUInteger)left wait:(NSTimeInterval)wait then:(dispatch_block_t)next {
    CGFloat top = -list.adjustedContentInset.top;
    if (list == nil || left == 0) {
        [list setContentOffset:CGPointMake(list.contentOffset.x, top) animated:NO];
        [self after:kPDTSettle do:next];
        return;
    }
    CGFloat bottom = list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.size.height;
    CGFloat target = MIN(list.contentOffset.y + list.bounds.size.height * 0.9, MAX(bottom, top));
    [list setContentOffset:CGPointMake(list.contentOffset.x, target) animated:NO];
    [self after:wait do:^{ [self page:list left:left - 1 wait:wait then:next]; }];
}

#pragma mark - The screens

- (PDTTourStep *)step:(NSString *)screen label:(NSString *)label estimate:(NSTimeInterval)estimate {
    PDTTourStep *step = [[PDTTourStep alloc] init];
    step.screen = screen;
    step.label = label;
    step.patience = kPDTProving;
    step.estimate = estimate;
    step.close = ^{};
    return step;
}

// Home's feed, paged down and back, then Home tapped again as a person would.
- (PDTTourStep *)homeStep {
    PDTTourStep *step = [self step:PDTScreenHome label:@"Home feed" estimate:12.0];
    __weak PDTTour *tour = self;
    step.open = ^(void (^opened)(NSString *)) {
        [tour goHomeThen:^{
            UIScrollView *feed = PDTMainList(PDTHomeTab().view);
            if (!feed) {
                opened(@"Home showed no feed");
                return;
            }
            PDTProbeNoteHome(PDTMainWindow());
            [tour page:feed left:kPDTFeedPages wait:kPDTPage then:^{
                UITabBarController *tabs = PDTTabBar();
                UIViewController *home = PDTHomeTab();
                SEL reselect = @selector(tabBarController:shouldSelectViewController:);
                if (home && [tabs respondsToSelector:reselect])
                    ((BOOL (*)(id, SEL, id, id))objc_msgSend)(tabs, reselect, tabs, home);
                [tour after:2.0 * kPDTSettle do:^{
                    PDTDismissHomeRefreshPrompt();
                    opened(nil);
                }];
            }];
        }];
    };
    step.shows = ^BOOL { return PDTTabBar().selectedViewController == PDTHomeTab() && PDTMainList(PDTHomeTab().view); };
    return step;
}

// The post with the most comments seen in the feed, opened by its link as Reddit
// opens a shared post, then its comments paged down.
- (PDTTourStep *)postStep {
    PDTTourStep *step = [self step:PDTScreenPost label:@"A post" estimate:9.0];
    __weak PDTTour *tour = self;
    __block NSUInteger before = 0;
    __block UIViewController *under = nil;
    step.open = ^(void (^opened)(NSString *)) {
        [tour goHomeThen:^{
            NSString *permalink = PDTCompatBestPost();
            if (!permalink) {
                opened(@"No post came by in the feed");
                return;
            }
            before = PDTCompatResponseCount(PDTPostAnswers());
            under = PDTTopController();
            if (!PDTOpenLink(permalink)) {
                opened(@"Reddit does not open links here");
                return;
            }
            [tour note:[@"post " stringByAppendingString:permalink]];
            [tour wait:kPDTOpening
                 until:^BOOL { return PDTCompatResponseCount(PDTPostAnswers()) > before && PDTTopController() != under; }
                  then:^(BOOL ready) {
                if (!ready) {
                    opened(@"The post did not open");
                    return;
                }
                [tour after:kPDTPage do:^{
                    [tour page:PDTMainList(PDTTopController().view) left:kPDTCommentPages wait:kPDTPage then:^{
                        [tour note:PDTCompatCheckThreadLines()];
                        opened(nil);
                    }];
                }];
            }];
        }];
    };
    step.shows = ^BOOL { return PDTCompatResponseCount(PDTPostAnswers()) > before && PDTTopController() != under; };
    step.close = ^{ [tour goHome]; };
    return step;
}

// The Inbox, then Chat when it has a tab of its own.
- (PDTTourStep *)inboxStep {
    BOOL split = PDTSplitTab(0) != nil;
    PDTTourStep *step = [self step:PDTScreenInbox label:split ? @"Inbox and Chat" : @"Inbox" estimate:split ? 6.0 : 4.0];
    __weak PDTTour *tour = self;
    step.open = ^(void (^opened)(NSString *)) {
        [tour goHomeThen:^{
            UITabBarController *tabs = PDTTabBar();
            UIViewController *inbox = PDTSplitTab(0);
            if (inbox) {
                tabs.selectedViewController = inbox;
            } else if (!PDTTell(tabs, @"switchToInboxTab")) {
                opened(@"Reddit has no Inbox tab here");
                return;
            }
            [tour wait:kPDTOpening
                 until:^BOOL { return PDTControllerOfClass(kPDTInboxClass) != nil; }
                  then:^(BOOL ready) {
                UIViewController *chat = PDTSplitTab(1);
                if (!ready || !chat) {
                    opened(ready ? nil : @"Inbox did not open");
                    return;
                }
                [tour after:kPDTProving do:^{
                    tabs.selectedViewController = chat;
                    [tour wait:kPDTOpening until:^BOOL { return PDTControllerOfClass(kPDTInboxClass) != nil; }
                          then:^(BOOL shown) { opened(shown ? nil : @"Chat did not open"); }];
                }];
            }];
        }];
    };
    step.shows = ^BOOL { return PDTControllerOfClass(kPDTInboxClass) != nil; };
    step.close = ^{ [tour goHome]; };
    return step;
}

// Reddit's left menu, opened the way Home's menu button opens it.
- (PDTTourStep *)menuStep {
    PDTTourStep *step = [self step:PDTScreenMenu label:@"Left menu" estimate:4.0];
    __weak PDTTour *tour = self;
    step.open = ^(void (^opened)(NSString *)) {
        [tour goHomeThen:^{
            if (!PDTTell(PDTTabBar(), @"presentCommunityDrawer")) {
                opened(@"This Reddit opens its menu another way");
                return;
            }
            [tour wait:kPDTOpening until:^BOOL { return PDTControllerNamed(kPDTDrawerName) != nil; } then:^(BOOL ready) {
                [tour after:kPDTSettle do:^{ opened(ready ? nil : @"The menu did not open"); }];
            }];
        }];
    };
    step.shows = ^BOOL { return PDTControllerNamed(kPDTDrawerName) != nil; };
    step.close = ^{
        [tour note:PDTCompatLeftMenuSeen()];
        UIViewController *menu = PDTControllerNamed(kPDTDrawerName);
        UIViewController *shown = menu;
        while (shown.parentViewController) shown = shown.parentViewController;
        if (shown.presentingViewController) [shown.presentingViewController dismissViewControllerAnimated:NO completion:nil];
        [tour goHome];
    };
    return step;
}

// Away from Home and back, as when someone comes back to the feed.
- (PDTTourStep *)returnStep {
    PDTTourStep *step = [self step:PDTScreenReturn label:@"Back to Home" estimate:5.0];
    step.patience = 3.5;
    __weak PDTTour *tour = self;
    step.open = ^(void (^opened)(NSString *)) {
        [tour goHomeThen:^{
            UITabBarController *tabs = PDTTabBar();
            UIViewController *away = PDTSplitTab(0);
            for (UIViewController *tab in tabs.viewControllers)
                if (!away && tab != PDTHomeTab()) away = tab;
            if (!away) {
                opened(@"Reddit has a single tab");
                return;
            }
            tabs.selectedViewController = away;
            [tour after:2.0 * kPDTSettle do:^{
                tabs.selectedViewController = PDTHomeTab();
                opened(nil);
            }];
        }];
    };
    step.shows = ^BOOL { return PDTTabBar().selectedViewController == PDTHomeTab(); };
    return step;
}

// Popular, chosen on Home's own screen or opened by its link, paged down, then Home back on
// the feed it showed.
- (PDTTourStep *)popularStep {
    PDTTourStep *step = [self step:PDTScreenPopular label:@"Popular feed" estimate:6.0];
    __weak PDTTour *tour = self;
    __block NSUInteger before = 0;
    __block BOOL switched = NO;
    step.open = ^(void (^opened)(NSString *)) {
        [tour goHomeThen:^{
            before = PDTCompatResponseCount(PDTPopularAnswers());
            UIViewController *home = PDTHomeScreen();
            SEL popular = NSSelectorFromString(@"selectPopularFeedWithDeeplinkURL:");
            NSURL *url = [NSURL URLWithString:@"https://www.reddit.com/r/popular"];
            switched = [home respondsToSelector:popular] && ((BOOL (*)(id, SEL, id))objc_msgSend)(home, popular, url);
            if (!switched && !PDTOpenLink(@"/r/popular")) {
                opened(@"Reddit does not open Popular here");
                return;
            }
            [tour note:switched ? @"popular from Home" : @"popular by its link"];
            [tour wait:kPDTOpening
                 until:^BOOL { return PDTCompatResponseCount(PDTPopularAnswers()) > before; }
                  then:^(BOOL ready) {
                if (!ready) {
                    opened(@"Popular did not open");
                    return;
                }
                [tour page:PDTMainList(PDTTopController().view) left:2 wait:kPDTPage then:^{ opened(nil); }];
            }];
        }];
    };
    step.shows = ^BOOL { return PDTCompatResponseCount(PDTPopularAnswers()) > before; };
    step.close = ^{
        if (switched) PDTTell(PDTHomeScreen(), @"selectForYouFeed");
        [tour goHome];
    };
    return step;
}

// A long press on the You tab as Reddit receives one; what it opens is closed after.
- (PDTTourStep *)youStep {
    PDTTourStep *step = [self step:PDTScreenYou label:@"You tab" estimate:3.0];
    __weak PDTTour *tour = self;
    __block BOOL pressed = NO;
    step.open = ^(void (^opened)(NSString *)) {
        [tour goHomeThen:^{
            pressed = PDTPressYouTab();
            if (!pressed) {
                opened(@"The You tab's long press was not found");
                return;
            }
            [tour after:2.0 * kPDTSettle do:^{ opened(nil); }];
        }];
    };
    step.shows = ^BOOL { return pressed; };
    step.close = ^{ [tour goHome]; };
    return step;
}

- (NSArray<PDTTourStep *> *)steps:(BOOL)everything {
    NSArray<PDTTourStep *> *all = @[ [self homeStep], [self postStep], [self inboxStep], [self menuStep],
                                     [self returnStep], [self popularStep], [self youStep] ];
    NSMutableArray<PDTTourStep *> *kept = [NSMutableArray array];
    for (PDTTourStep *step in all) {
        if ([PDTProofScreen(step.screen) isEqualToString:kPDTClosed]) continue;
        if (everything || PDTCheckOwed(step.screen).count > 0) [kept addObject:step];
    }
    return kept;
}

#pragma mark - Running

- (void)start:(BOOL)everything {
    if ([self running] || !PDTTabBar()) return;
    NSArray<PDTTourStep *> *steps = [self steps:everything];
    if (steps.count == 0) return;
    _steps = steps;
    _everything = everything;
    _index = 0;
    _generation++;
    _journal = [NSMutableArray arrayWithObject:everything ? @"every screen" : @"the screens left"];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(left)
                                               name:UIApplicationDidEnterBackgroundNotification
                                             object:nil];

    UIViewController *root = PDTMainWindow().rootViewController;
    dispatch_block_t begin = ^{
        [self showCover];
        [self after:0.0 do:^{ [self runStep]; }];
    };
    if (root.presentedViewController) [root dismissViewControllerAnimated:YES completion:begin];
    else begin();
}

- (void)runStep {
    if (_index >= _steps.count) {
        [self finish];
        return;
    }
    PDTTourStep *step = _steps[_index];
    [self say:[self lineAt:_index]];
    [NSUserDefaults.standardUserDefaults setObject:step.screen forKey:kPDTStepKey];
    _started = [NSDate date];
    step.open(^(NSString *reason) {
        if (reason != nil) [self conclude:reason];
        else [self watch:NO until:[NSDate dateWithTimeIntervalSinceNow:kPDTOpening]];
    });
}

// Done once the screen shows and owes nothing, or when its time is up.
- (void)watch:(BOOL)before until:(NSDate *)end {
    PDTTourStep *step = _steps[_index];
    BOOL shown = before || step.shows();
    if (shown && !before) end = [NSDate dateWithTimeIntervalSinceNow:step.patience];
    BOOL done = shown && PDTCheckOwed(step.screen).count == 0;
    if (!done && end.timeIntervalSinceNow > 0.0) {
        [self after:kPDTPoll do:^{ [self watch:shown until:end]; }];
        return;
    }
    NSString *reason = shown ? nil : [step.label stringByAppendingString:@" did not open"];
    [self after:kPDTSettle do:^{ [self conclude:reason]; }];
}

// Writes down how the screen went, nil when it opened, and moves on.
- (void)conclude:(NSString *)reason {
    if (_index >= _steps.count) {
        [self stop:reason ?: @"finished"];
        return;
    }
    PDTTourStep *step = _steps[_index];
    _generation++;
    PDTProofSetScreen(step.screen, reason ?: @"");
    NSArray<NSString *> *owed = PDTCheckOwed(step.screen);
    NSString *missed = owed.count == 0 ? @"" : [@" \u00b7 not seen: " stringByAppendingString:[owed componentsJoinedByString:@", "]];
    [_journal addObject:[NSString stringWithFormat:@"%@ \u00b7 %@ \u00b7 %.1f s%@", step.label, reason ?: @"opened",
                                                   -_started.timeIntervalSinceNow, missed]];
    if (reason != nil) [self note:[@"on screen: " stringByAppendingString:PDTFront()]];
    [self closeStep:step];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:kPDTStepKey];
    _index++;
    [self after:2.0 * kPDTSettle do:^{ [self runStep]; }];
}

- (void)closeStep:(PDTTourStep *)step {
    @try {
        step.close();
    } @catch (NSException *problem) {
        [self note:[@"closing stopped by Reddit: " stringByAppendingString:problem.name]];
    }
}

- (void)finish {
    [self goHome];
    if (_everything) PDTProofCheckDone();
    [self stop:@"finished"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kPDTSettle * NSEC_PER_SEC)), dispatch_get_main_queue(),
                   ^{ PDTCompatOpenPage(); });
}

- (void)cancelTapped {
    if (_index < _steps.count) [self closeStep:_steps[_index]];
    [self goHome];
    [self stop:@"canceled"];
}

- (void)left {
    [self stop:@"stopped, Reddit left the screen"];
}

- (void)stop:(NSString *)how {
    if (![self running]) return;
    _generation++;
    [_journal addObject:how];
    PDTProofSetJournal(_journal);
    PDTProofSave();
    _journal = nil;
    _steps = nil;
    [self hideCover];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:kPDTStepKey];
    [NSNotificationCenter.defaultCenter removeObserver:self name:UIApplicationDidEnterBackgroundNotification object:nil];
}

- (NSTimeInterval)length:(NSArray<PDTTourStep *> *)steps {
    NSTimeInterval total = 0.0;
    for (PDTTourStep *step in steps) total += step.estimate;
    return total;
}

#pragma mark - At launch

- (void)launched {
    [NSNotificationCenter.defaultCenter removeObserver:self name:UIApplicationDidBecomeActiveNotification object:nil];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *step = [defaults stringForKey:kPDTStepKey];
    if (step != nil) PDTProofSetScreen(step, kPDTClosed);
    [defaults removeObjectForKey:kPDTStepKey];
    BOOL asked = [defaults boolForKey:kPDTPendingKey];
    [defaults removeObjectForKey:kPDTPendingKey];
    if (asked || PDTProofCheckIsDue()) [self offer:asked tries:3];
}

// Waits for the tabs, which show once an account is signed in.
- (void)offer:(BOOL)asked tries:(NSUInteger)tries {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kPDTLaunchDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIViewController *root = PDTMainWindow().rootViewController;
        if ([self running]) return;
        if (root.presentedViewController || !PDTTabBar().view.window) {
            if (tries > 1) [self offer:asked tries:tries - 1];
            return;
        }
        if (asked) [self start:YES];
        else [self askFrom:root];
    });
}

- (void)askFrom:(UIViewController *)root {
    NSArray<PDTTourStep *> *steps = [self steps:YES];
    UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:[@"Check Reddit " stringByAppendingString:PDTRedditVersion()]
                             message:[NSString stringWithFormat:@"Check every option on this version. The check opens "
                                                                @"%lu screens on its own, about %@. Cancel stops it "
                                                                @"at any time.",
                                                                (unsigned long)steps.count, PDTSeconds([self length:steps])]
                      preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Later" style:UIAlertActionStyleCancel handler:nil]];
    UIAlertAction *now = [UIAlertAction actionWithTitle:@"Check now"
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *action) { [self start:YES]; }];
    [alert addAction:now];
    alert.preferredAction = now;
    [root presentViewController:alert animated:YES completion:nil];
}

@end

void PDTTourStart(BOOL everything) {
    [[PDTTour shared] start:everything];
}

NSUInteger PDTTourScreens(BOOL everything) {
    return [[PDTTour shared] steps:everything].count;
}

NSString *PDTTourLength(BOOL everything) {
    NSArray *steps = [[PDTTour shared] steps:everything];
    return [NSString stringWithFormat:@"%lu screen%@, about %@", (unsigned long)steps.count, steps.count == 1 ? @"" : @"s",
                                      PDTSeconds([[PDTTour shared] length:steps])];
}

void PDTTourSchedule(void) {
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:kPDTPendingKey];
}

void PDTTourArm(void) {
    [NSNotificationCenter.defaultCenter addObserver:[PDTTour shared]
                                           selector:@selector(launched)
                                               name:UIApplicationDidBecomeActiveNotification
                                             object:nil];
}

#endif
