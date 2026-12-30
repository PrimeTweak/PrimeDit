#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "PDTPreferences.h"
#import "PDTCompatibility.h"
#import "PDTSwift.h"

// View-level options (Reddit 2026.50): pop-ups and nudges, collapsed ad slots, AI summaries
// and the Ask button, and colored comment thread lines.

static BOOL gHideNags;
static BOOL gHidePromoted;
static BOOL gHideAIBoxes;
static BOOL gThreadLinesEnabled;
static BOOL gThreadRainbow;
static BOOL gThreadDepthCycling;
static CGFloat gThreadThickness;
static NSInteger gThreadThemeIndex;

static NSHashTable<UIView *> *gHiddenNagChildViews;

static char kPDTAdSlotStateKey;
static char kPDTSummaryStateKey;
static char kPDTAskStateKey;
static char kPDTNagStateKey;
static char kPDTThreadLineStateKey;
static char kPDTPromptHandledKey;
static char kPDTInterfaceObserver;

#if PRIMEDIT_DEBUG
// Compatibility check: the option a collapsed view belongs to.
static PDTCompatOption PDTCompatOptionForCollapseKey(const void *key) {
    if (key == &kPDTAdSlotStateKey) return PDTCompatPromoted;
    if (key == &kPDTSummaryStateKey || key == &kPDTAskStateKey) return PDTCompatAIAnswers;
    return PDTCompatNags;
}

// The place a pop-up or a nudge counts for, from its class; nil for a class of its own.
static NSString *PDTCompatNagPath(const char *name) {
    if (strstr(name, "AnswersPremiumPurchase")) return @"Answers offer";
    if (strstr(name, "IncognitoNUX")) return @"incognito tip";
    if (strstr(name, "RedditTooltips")) return @"tooltips";
    if (strstr(name, "ContributionKickstarting") || strstr(name, "NudgeToCrosspost") || strstr(name, "RedditProUpsell"))
        return @"nudges";
    return nil;
}

// The place a collapsed view counts for, for the options that act in several.
static NSString *PDTCompatPathForCollapseKey(const void *key, UIView *view) {
    if (key == &kPDTAdSlotStateKey) return @"ad slots";
    if (key == &kPDTSummaryStateKey) return @"summaries";
    if (key == &kPDTAskStateKey) return @"search";
    return PDTCompatNagPath(object_getClassName(view));
}
#endif

static void PDTLoadInterfacePrefs(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    gHideNags = [defaults boolForKey:kPrimeDitHideNags];
    gHidePromoted = PDTPrefBool(kPrimeDitPromoted, YES);
    gHideAIBoxes = [defaults boolForKey:kPrimeDitAIBoxes];
    gThreadLinesEnabled = [defaults boolForKey:kPrimeDitThreadLinesEnabled];
    gThreadRainbow = [defaults boolForKey:kPrimeDitThreadRainbowMode];
    gThreadDepthCycling = PDTPrefBool(kPrimeDitThreadDepthCycling, YES);
    gThreadThickness = [defaults objectForKey:kPrimeDitThreadLineThickness]
                           ? [defaults floatForKey:kPrimeDitThreadLineThickness]
                           : 0;
    gThreadThemeIndex = [defaults objectForKey:kPrimeDitThreadThemeIndex]
                            ? [defaults integerForKey:kPrimeDitThreadThemeIndex]
                            : -1;
}

#pragma mark - Class matching

// Reddit 2026.50 adds the Premium offer of Reddit Answers and the incognito tutorial.
static BOOL PDTCstringLooksLikeNag(const char *n) {
    if (!n) return NO;
    if (strstr(n, "RedditAppSettings") || strstr(n, "AccountSettings")) return NO;
    if (strstr(n, "ContributionKickstarting")) return strstr(n, "EntryPoint") && strstr(n, "SliceView");
    if (strstr(n, "NudgeToCrosspost") || strstr(n, "RedditProUpsell")) return strstr(n, "SliceView") != NULL;
    if (strstr(n, "AnswersPremiumPurchase")) return strstr(n, "PopupViewController") != NULL;
    if (strstr(n, "IncognitoNUXTutorialView")) return YES;
    return strstr(n, "RedditTooltips") && strstr(n, "TooltipView");
}

enum {
    kPDTFlagComputed = 1 << 0,
    kPDTFlagAdSlot = 1 << 1,
    kPDTFlagThreadLine = 1 << 2,
    kPDTFlagPromptView = 1 << 3,
    kPDTFlagSummary = 1 << 4,
    kPDTFlagNag = 1 << 5,
    kPDTFlagAskButton = 1 << 6,
};

// Per-class flags, computed once; only called on the main thread.
static NSUInteger PDTClassFlags(Class cls) {
    static CFMutableDictionaryRef cache;
    if (!cache) cache = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
    uintptr_t cached = (uintptr_t)CFDictionaryGetValue(cache, (__bridge const void *)cls);
    if (cached) return cached;

    NSUInteger flags = kPDTFlagComputed;
    const char *n = class_getName(cls);
    if (n) {
        if (strstr(n, "HiddenAdPostReplacementSliceView") || strstr(n, "AdFeedBlankUnitSliceView"))
            flags |= kPDTFlagAdSlot;
        if (strstr(n, "VerticalDivider") || strstr(n, "ThreadLine")) flags |= kPDTFlagThreadLine;
        if (strstr(n, "Notifications_NotificationsPrompting") &&
                (strstr(n, "RequestPermission") || strstr(n, "PrePrompt")))
            flags |= kPDTFlagPromptView;
        if (strstr(n, "ConversationSummarySliceView")) flags |= kPDTFlagSummary;
        if (strstr(n, "SearchBarAskAnswersButton")) flags |= kPDTFlagAskButton;
        if (PDTCstringLooksLikeNag(n)) flags |= kPDTFlagNag;
    }
    CFDictionarySetValue(cache, (__bridge const void *)cls, (const void *)(uintptr_t)flags);
    return flags;
}

#pragma mark - Collapsing

static void PDTInvalidateEnclosingList(UIView *view) {
    [view invalidateIntrinsicContentSize];
    UIView *superview = view.superview;
    [superview invalidateIntrinsicContentSize];
    [superview setNeedsLayout];
    for (UIView *v = superview; v; v = v.superview) {
        if ([v isKindOfClass:UITableView.class]) {
            UITableView *table = (UITableView *)v;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!table.window) return;
                [table beginUpdates];
                [table endUpdates];
            });
            return;
        }
        if ([v isKindOfClass:UICollectionView.class]) {
            UICollectionView *collection = (UICollectionView *)v;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!collection.window) return;
                [collection.collectionViewLayout invalidateLayout];
                [collection performBatchUpdates:nil completion:nil];
            });
            return;
        }
    }
}

// Hides a view (hidden, transparent, zero height) and restores it from the
// saved state later. The enclosing list is re-laid out only on the first
// collapse, so a list that resets frames cannot loop.
static void PDTSetCollapsed(UIView *view, BOOL collapse, const void *key, BOOL relayoutList) {
    NSMutableDictionary *saved = objc_getAssociatedObject(view, key);
    if (collapse) {
        BOOL first = (saved == nil);
        if (first) saved = [NSMutableDictionary dictionary];
        CGRect frame = view.frame;
        if (first || frame.size.height > 0) saved[@"height"] = @(frame.size.height);
        if (first || !view.hidden) saved[@"hidden"] = @(view.hidden);
        if (first || view.alpha > 0) saved[@"alpha"] = @(view.alpha);
        objc_setAssociatedObject(view, key, saved, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

        BOOL changed = NO;
        if (!view.hidden) {
            view.hidden = YES;
            changed = YES;
        }
        if (view.alpha > 0) {
            view.alpha = 0;
            changed = YES;
        }
        if (frame.size.height > 0) {
            frame.size.height = 0;
            view.frame = frame;
            changed = YES;
        }
        if (changed && first && relayoutList) PDTInvalidateEnclosingList(view);
        if (first)
            PDTCOMPAT_ACTED_ON(PDTCompatOptionForCollapseKey(key), PDTCompatPathForCollapseKey(key, view), @"%s",
                               object_getClassName(view));
        return;
    }

    if (!saved) return;
    view.hidden = [saved[@"hidden"] boolValue];
    view.alpha = [saved[@"alpha"] doubleValue];
    CGRect frame = view.frame;
    frame.size.height = [saved[@"height"] doubleValue];
    view.frame = frame;
    objc_setAssociatedObject(view, key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (relayoutList) {
        PDTInvalidateEnclosingList(view);
    } else {
        [view setNeedsLayout];
        [view.superview setNeedsLayout];
    }
}

static void PDTApplyNagView(UIView *view) {
    if (!gHideNags) PDTCOMPAT_READY_ON(PDTCompatNags, PDTCompatPathForCollapseKey(&kPDTNagStateKey, view));
    PDTSetCollapsed(view, gHideNags, &kPDTNagStateKey, YES);
    if (![view respondsToSelector:NSSelectorFromString(@"dismissOverlay")]) return;
    id overlay = nil;
    @try {
        overlay = [view valueForKey:@"dismissOverlay"];
    } @catch (NSException *exception) {
        overlay = nil;
    }
    if ([overlay isKindOfClass:UIView.class]) PDTSetCollapsed(overlay, gHideNags, &kPDTNagStateKey, YES);
}

#pragma mark - Thread lines

// Palettes in stored index order, so exported settings stay compatible;
// the settings page draws them as swatches.
NSArray<UIColor *> *PDTPaletteColors(NSInteger index) {
    static NSArray<NSArray<UIColor *> *> *palettes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        static const uint32_t hexes[15][7] = {
            {0xff4500, 0xff8700, 0xffd700, 0xff69b4, 0x9370db, 0x00ced1},
            {0x00ffff, 0xff007f, 0x7928ca, 0xff0055, 0x00ffcc, 0xffe600},
            {0xf72585, 0x7209b7, 0x3a0ca3, 0x4361ee, 0x4cc9f0},
            {0x00ff41, 0x008f11, 0x003b00, 0x0d0208, 0x00ff66},
            {0x88c0d0, 0x81a1c1, 0x5e81ac, 0xbf616a, 0xebcb8b, 0xa3be8c},
            {0xbd93f9, 0x8be9fd, 0x50fa7b, 0xffb86c, 0xff79c6, 0xff5555},
            {0x83a598, 0x8ec07c, 0xfabd2f, 0xfe8019, 0xfb4934, 0xb8bb26},
            {0x7aa2f7, 0xbb9af7, 0x7dcfff, 0x9ece6a, 0xe0af68, 0xf7768e},
            {0xc4a7e7, 0xebbcba, 0xf6c177, 0x31748f, 0x9ccfd8, 0xeb6f92},
            {0x268bd2, 0x2aa198, 0x859900, 0xb58900, 0xcb4b16, 0xdc322f},
            {0xff00ff, 0x00ffff, 0x39ff14, 0xffff00, 0xff0000},
            {0x0074d9, 0x7fdbff, 0x39cccc, 0x001f3f},
            {0xffd1dc, 0xd1ffd1, 0xd1d1ff, 0xfffdd1},
            {0xeeeeee, 0xcccccc, 0x999999, 0x666666},
            {0xff0000, 0xff7f00, 0xffff00, 0x00ff00, 0x0000ff, 0x4b0082, 0x9400d3},
        };
        static const int counts[15] = {6, 6, 5, 5, 6, 6, 6, 6, 6, 6, 5, 4, 4, 4, 7};
        NSMutableArray *all = [NSMutableArray array];
        for (int p = 0; p < 15; p++) {
            NSMutableArray *colors = [NSMutableArray array];
            for (int i = 0; i < counts[p]; i++) {
                uint32_t h = hexes[p][i];
                [colors addObject:[UIColor colorWithRed:((h >> 16) & 0xFF) / 255.0
                                                  green:((h >> 8) & 0xFF) / 255.0
                                                   blue:(h & 0xFF) / 255.0
                                                  alpha:1.0]];
            }
            [all addObject:colors];
        }
        palettes = all;
    });
    return (index >= 0 && index < (NSInteger)palettes.count) ? palettes[index] : nil;
}

// Reply depth = number of sibling thread lines to the left of this one.
static NSUInteger PDTDividerDepth(UIView *view) {
    NSUInteger depth = 0;
    CGFloat x = view.frame.origin.x;
    for (UIView *sibling in view.superview.subviews) {
        if (sibling == view) continue;
        if (!(PDTClassFlags(object_getClass(sibling)) & kPDTFlagThreadLine)) continue;
        if (sibling.frame.origin.x < x) depth++;
    }
    return depth;
}

static void PDTApplyThreadLine(UIView *view) {
    NSMutableDictionary *saved = objc_getAssociatedObject(view, &kPDTThreadLineStateKey);

    if (!gThreadLinesEnabled) {
        PDTCOMPAT_READY(PDTCompatThreadLines);
        if (!saved) return;
        id original = saved[@"color"];
        view.backgroundColor = [original isKindOfClass:UIColor.class] ? original : nil;
        CGFloat width = [saved[@"width"] doubleValue];
        CGRect frame = view.frame;
        if (width > 0 && fabs(frame.size.width - width) > 0.01) {
            frame.origin.x -= (width - frame.size.width) / 2.0;
            frame.size.width = width;
            view.frame = frame;
        }
        objc_setAssociatedObject(view, &kPDTThreadLineStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }

    if (!saved) {
        saved = [NSMutableDictionary dictionary];
        saved[@"width"] = @(view.frame.size.width);
        saved[@"color"] = view.backgroundColor ?: (id)NSNull.null;
        objc_setAssociatedObject(view, &kPDTThreadLineStateKey, saved, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        PDTCOMPAT_ACTED(PDTCompatThreadLines, @"Depth %lu", (unsigned long)PDTDividerDepth(view));
    }

    CGFloat target = gThreadThickness > 0.01 ? gThreadThickness : [saved[@"width"] doubleValue];
    CGRect frame = view.frame;
    if (target > 0 && fabs(frame.size.width - target) > 0.01) {
        frame.origin.x += (frame.size.width - target) / 2.0;
        frame.size.width = target;
        view.frame = frame;
    }

    UIColor *color = nil;
    if (gThreadRainbow) {
        color = [UIColor colorWithHue:(CGFloat)(view.hash % 1000) / 1000.0
                           saturation:0.8
                           brightness:0.9
                                alpha:1.0];
    } else {
        NSArray<UIColor *> *colors = PDTPaletteColors(gThreadThemeIndex);
        if (colors.count)
            color = gThreadDepthCycling ? colors[PDTDividerDepth(view) % colors.count] : colors[0];
    }
    if (!color) {
        id original = saved[@"color"];
        color = [original isKindOfClass:UIColor.class] ? original : nil;
    }
    if (![view.backgroundColor isEqual:color]) view.backgroundColor = color;
#if PRIMEDIT_DEBUG
    saved[@"applied"] = color ?: (id)NSNull.null;
#endif
}

#pragma mark - Notification prompts and nag controllers

static BOOL PDTClassNameLooksLikeNotificationPrompt(NSString *name) {
    if (![name containsString:@"Notifications_NotificationsPrompting"]) return NO;
    for (NSString *needle in @[ @"RequestPermission", @"PrePrompt", @"PromptPresenter", @"FiveSessions",
                                @"RePrompt", @"ReEnablement", @"InitialPush" ])
        if ([name containsString:needle]) return YES;
    return NO;
}

static BOOL PDTStringLooksLikeNotificationPrompt(NSString *text) {
    if (![text isKindOfClass:NSString.class] || text.length == 0) return NO;
    NSString *lower = text.lowercaseString;
    for (NSString *needle in @[ @"turn on notification", @"allow reddit notification",
                                @"enable push notification", @"be the first to know",
                                @"get what you need, in a tap", @"stay up to date" ])
        if ([lower containsString:needle]) return YES;
    return NO;
}

static BOOL PDTIsNotificationPermissionPrompt(UIViewController *vc) {
    if (!vc) return NO;
    if ([vc isKindOfClass:UINavigationController.class])
        return PDTIsNotificationPermissionPrompt(((UINavigationController *)vc).topViewController);
    if (PDTClassNameLooksLikeNotificationPrompt(NSStringFromClass(vc.class))) return YES;
    if ([vc isKindOfClass:UIAlertController.class]) {
        UIAlertController *alert = (UIAlertController *)vc;
        return PDTStringLooksLikeNotificationPrompt(alert.title) ||
               PDTStringLooksLikeNotificationPrompt(alert.message);
    }
    return NO;
}

static BOOL PDTObjectLooksLikeNag(id object) {
    return object && PDTCstringLooksLikeNag(object_getClassName(object));
}

static BOOL PDTShouldSuppressNagController(UIViewController *vc) {
    if (!gHideNags || !vc) return NO;
    if ([vc.tabBarController.viewControllers containsObject:vc]) return NO;
    if (PDTObjectLooksLikeNag(vc)) return YES;
    if ([vc isKindOfClass:UINavigationController.class])
        return PDTObjectLooksLikeNag(((UINavigationController *)vc).topViewController);
    return NO;
}

#if PRIMEDIT_DEBUG
// The place a blocked controller counts for: a pop-up of its own, or a notification prompt.
static NSString *PDTCompatPathForController(UIViewController *vc) {
    if ([vc isKindOfClass:UINavigationController.class]) vc = ((UINavigationController *)vc).topViewController ?: vc;
    return PDTCompatNagPath(object_getClassName(vc)) ?: @"notification prompts";
}
#endif

static UIViewController *PDTOwningViewController(UIView *view) {
    for (UIResponder *r = view.nextResponder; r; r = r.nextResponder)
        if ([r isKindOfClass:UIViewController.class]) return (UIViewController *)r;
    return nil;
}

static void PDTHandlePromptView(UIView *view) {
    if (objc_getAssociatedObject(view, &kPDTPromptHandledKey)) return;
    UIViewController *owner = PDTOwningViewController(view);
    NSString *name = owner ? NSStringFromClass(owner.class) : @"";
    if (!(PDTIsNotificationPermissionPrompt(owner) ||
                [name containsString:@"RPLBottomSheetPanModalWrapperViewController"] ||
                [name containsString:@"Notifications_NotificationsPrompting"]))
        return;
    if (!gHideNags) {
        PDTCOMPAT_READY_ON(PDTCompatNags, @"notification prompts");
        return;
    }
    objc_setAssociatedObject(view, &kPDTPromptHandledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    owner.view.hidden = YES;
    if (owner.presentingViewController) [owner dismissViewControllerAnimated:NO completion:nil];
    view.hidden = YES;
    PDTCOMPAT_ACTED_ON(PDTCompatNags, @"notification prompts", @"Notification prompt hidden");
}

#pragma mark - Refresh after a settings change

static void PDTRefreshVisibleViews(void) {
    NSMutableArray<UIView *> *stack = [NSMutableArray array];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class])
            [stack addObjectsFromArray:((UIWindowScene *)scene).windows];
    }
    NSUInteger visited = 0;
    while (stack.count && visited < 20000) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        visited++;
        if (PDTClassFlags(object_getClass(view)) != kPDTFlagComputed) [view setNeedsLayout];
        [stack addObjectsFromArray:view.subviews];
    }
}

static void PDTInterfacePrefsChanged(CFNotificationCenterRef center, void *observer, CFStringRef name,
                                     const void *object, CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        PDTLoadInterfacePrefs();
        if (!gHideNags) {
            for (UIView *view in gHiddenNagChildViews.allObjects) view.hidden = NO;
            [gHiddenNagChildViews removeAllObjects];
        }
        PDTRefreshVisibleViews();
    });
}

#pragma mark - Hooks

#if PRIMEDIT_DEBUG
// Compatibility check: the thread-line views on screen, whether they were styled and
// still show the applied color, plus other thin app views that may be the lines.
static void PDTCompatScanLines(UIView *view, int depth, NSCountedSet<NSString *> *lines, NSCountedSet<NSString *> *thin,
                               NSInteger *styled, NSInteger *recolored, CGFloat *minWidth, CGFloat *maxWidth) {
    if (depth > 80 || view.hidden || view.alpha < 0.01) return;
    Class cls = object_getClass(view);
    NSString *name = [NSStringFromClass(cls) componentsSeparatedByString:@"."].lastObject;
    if (PDTClassFlags(cls) & kPDTFlagThreadLine) {
        [lines addObject:name];
        NSDictionary *saved = objc_getAssociatedObject(view, &kPDTThreadLineStateKey);
        if (saved) (*styled)++;
        id applied = saved[@"applied"];
        if ([applied isKindOfClass:UIColor.class] && ![view.backgroundColor isEqual:applied]) (*recolored)++;
        *minWidth = MIN(*minWidth, view.bounds.size.width);
        *maxWidth = MAX(*maxWidth, view.bounds.size.width);
    } else if (view.bounds.size.width <= 3.0 && view.bounds.size.height >= 12.0 && !view.subviews.count) {
        const char *image = class_getImageName(cls);
        if (image && strncmp(image, "/System/", 8) && strncmp(image, "/usr/", 5)) [thin addObject:name];
    }
    for (UIView *subview in view.subviews)
        PDTCompatScanLines(subview, depth + 1, lines, thin, styled, recolored, minWidth, maxWidth);
}

static NSString *PDTCompatCountedText(NSCountedSet<NSString *> *set, NSUInteger limit) {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *name in set) {
        if (parts.count == limit) break;
        [parts addObject:[NSString stringWithFormat:@"%@ \u00d7%lu", name, (unsigned long)[set countForObject:name]]];
    }
    return [parts componentsJoinedByString:@", "];
}

// The thread lines on screen, styled or not, and whether Reddit colored them again
// afterwards; the check reads them once a post's comments show.
NSString *PDTCompatCheckThreadLines(void) {
    NSCountedSet<NSString *> *lines = [NSCountedSet set];
    NSCountedSet<NSString *> *thin = [NSCountedSet set];
    NSInteger styled = 0, recolored = 0;
    CGFloat minWidth = CGFLOAT_MAX, maxWidth = 0;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows)
            if (![NSStringFromClass(window.class) hasPrefix:@"PDT"])
                PDTCompatScanLines(window, 0, lines, thin, &styled, &recolored, &minWidth, &maxWidth);
    }
    NSUInteger total = 0;
    for (NSString *name in lines) total += [lines countForObject:name];
    if (total && gThreadLinesEnabled && !styled) {
        PDTCOMPAT_FAIL(PDTCompatThreadLines, @"Lines on screen were never styled");
    } else if (total && gThreadLinesEnabled && styled && recolored == styled) {
        PDTCOMPAT_FAIL(PDTCompatThreadLines, @"Reddit colors every line again after it is styled");
    } else if (total) {
        PDTCOMPAT_PASS(PDTCompatThreadLines);
    }
    NSString *text = @"thread lines: none on screen";
    if (total)
        text = [NSString stringWithFormat:@"thread lines: %@ \u00b7 %ld styled \u00b7 %ld colored again \u00b7 "
                                          @"width %.1f-%.1f pt",
                                          PDTCompatCountedText(lines, 3), (long)styled, (long)recolored,
                                          minWidth, maxWidth];
    if (thin.count)
        text = [text stringByAppendingFormat:@" \u00b7 other thin views: %@", PDTCompatCountedText(thin, 4)];
    return text;
}
#endif

%hook UIView
- (void)layoutSubviews {
    %orig;
    if (!NSThread.isMainThread) return;
    NSUInteger flags = PDTClassFlags(object_getClass(self));
    if (flags == kPDTFlagComputed) return;
    if (flags & kPDTFlagAdSlot) {
        if (!gHidePromoted) PDTCOMPAT_READY_ON(PDTCompatPromoted, @"ad slots");
        PDTSetCollapsed(self, gHidePromoted, &kPDTAdSlotStateKey, NO);
    }
    if (flags & kPDTFlagThreadLine) PDTApplyThreadLine(self);
    if (flags & kPDTFlagPromptView) PDTHandlePromptView(self);
    if (flags & kPDTFlagSummary) {
        if (!gHideAIBoxes) PDTCOMPAT_READY_ON(PDTCompatAIAnswers, @"summaries");
        PDTSetCollapsed(self, gHideAIBoxes, &kPDTSummaryStateKey, YES);
    }
    if (flags & kPDTFlagAskButton) {
        if (!gHideAIBoxes) PDTCOMPAT_READY_ON(PDTCompatAIAnswers, @"search");
        PDTSetCollapsed(self, gHideAIBoxes, &kPDTAskStateKey, NO);
    }
    if (flags & kPDTFlagNag) PDTApplyNagView(self);
}
%end

%hook UIViewController
- (void)presentViewController:(UIViewController *)vc animated:(BOOL)animated completion:(void (^)(void))completion {
    if (gHideNags && (PDTIsNotificationPermissionPrompt(vc) || PDTShouldSuppressNagController(vc))) {
        PDTCOMPAT_ACTED_ON(PDTCompatNags, PDTCompatPathForController(vc), @"Blocked %s", object_getClassName(vc));
        if (completion) completion();
        return;
    }
#if PRIMEDIT_DEBUG
    if (!gHideNags && (PDTIsNotificationPermissionPrompt(vc) || PDTObjectLooksLikeNag(vc)))
        PDTCOMPAT_READY_ON(PDTCompatNags, PDTCompatPathForController(vc));
#endif
    %orig;
}

- (void)addChildViewController:(UIViewController *)child {
    if (gHideNags && PDTIsNotificationPermissionPrompt(child)) {
        PDTCOMPAT_ACTED_ON(PDTCompatNags, PDTCompatPathForController(child), @"Blocked %s", object_getClassName(child));
        return;
    }
    %orig;
    if (gHideNags && ![child isKindOfClass:UINavigationController.class] &&
            PDTShouldSuppressNagController(child)) {
        child.view.hidden = YES;
        PDTCOMPAT_ACTED_ON(PDTCompatNags, PDTCompatPathForController(child), @"Hid %s", object_getClassName(child));
        if (!gHiddenNagChildViews) gHiddenNagChildViews = [NSHashTable weakObjectsHashTable];
        [gHiddenNagChildViews addObject:child.view];
    }
}
%end

%hook UIWindow
- (void)setRootViewController:(UIViewController *)root {
    if (gHideNags && PDTIsNotificationPermissionPrompt(root)) {
        PDTCOMPAT_ACTED_ON(PDTCompatNags, PDTCompatPathForController(root), @"Blocked %s", object_getClassName(root));
        return;
    }
    %orig;
}
%end

// Reddit 2026.50 asks for its notification prompts through one Swift method, with what led to
// it: a post, a comment, a follow, an upvote or a chat. The prompts of its settings and of its
// launch come the same way and stay.
typedef __attribute__((swiftcall)) void (*PDTPromptMethod)(uint64_t reason, uint64_t detail, uint64_t kind,
                                                           const void *type, const void *table,
                                                           __attribute__((swift_context)) void *manager);
static PDTPromptMethod orig_askForNotifications;
static const uint8_t kPDTPlainReason = 2;
static const uint64_t kPDTUpvoteReason = 4;
static const uint64_t kPDTLastActionReason = 6;

static __attribute__((swiftcall)) void PDTAskForNotifications(uint64_t reason, uint64_t detail, uint64_t kind,
                                                              const void *type, const void *table,
                                                              __attribute__((swift_context)) void *manager) {
    if ((uint8_t)kind == kPDTPlainReason && reason <= kPDTLastActionReason) {
#if PRIMEDIT_DEBUG
        NSString *path = reason == kPDTUpvoteReason ? @"upvote prompt" : @"notification prompts";
        if (!gHideNags) PDTCOMPAT_READY_ON(PDTCompatNags, path);
        if (gHideNags) PDTCOMPAT_ACTED_ON(PDTCompatNags, path, @"Notification prompt skipped");
#endif
        if (gHideNags) return;
    }
    orig_askForNotifications(reason, detail, kind, type, table, manager);
}

static void PDTReplacePromptMethod(void) {
    Class manager = NSClassFromString(
            @"_TtC45Notifications_NotificationsPrompting_Internal36PushNotificationPromptingManagerImpl");
    const void **table = PDTProtocolTable(manager, "PushNotificationPromptingManager");
    if (!PDTReplaceInTable(table, 1, (const void *)PDTAskForNotifications, (const void **)&orig_askForNotifications))
        PDTCOMPAT_FAIL(PDTCompatNags, @"Reddit's notification prompts were not found");
}

%group PromptBridge
%hook PushNotificationPromptingManagerObjC
- (void)showUpvotePromptIfNeeded {
    if (gHideNags) {
        PDTCOMPAT_ACTED_ON(PDTCompatNags, @"upvote prompt", @"Upvote notification prompt skipped");
        return;
    }
    PDTCOMPAT_READY_ON(PDTCompatNags, @"upvote prompt");
    %orig;
}
%end
%end

// After an upvote Reddit can offer to join the community of the post, until that was turned down
// three times. It only reads how often that was when an offer is next.
static const NSInteger kPDTEnoughRefusals = 3;

%group JoinOffer
%hook AppSettings
- (NSInteger)triggeredInviteRejectCount {
    NSInteger refusals = %orig;
    if (refusals >= kPDTEnoughRefusals) return refusals;
    if (!gHideNags) {
        PDTCOMPAT_READY_ON(PDTCompatNags, @"join offer");
        return refusals;
    }
    PDTCOMPAT_ACTED_ON(PDTCompatNags, @"join offer", @"Offer to join a community skipped");
    return kPDTEnoughRefusals;
}
%end
%end

%ctor {
    PDTLoadInterfacePrefs();
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), &kPDTInterfaceObserver,
                                    PDTInterfacePrefsChanged, CFSTR(kPrimeDitPrefsNotification),
                                    NULL, CFNotificationSuspensionBehaviorCoalesce);
    %init;
    %init(PromptBridge,
                PushNotificationPromptingManagerObjC = objc_getClass(
                        "_TtC47Notifications_NotificationsPrompting_ObjCBridge36PushNotificationPromptingManagerObjC"));
    %init(JoinOffer, AppSettings = objc_getClass("_TtC11AppSettings11AppSettings"));
    // Once Reddit is up, since the table takes a moment to find and no prompt comes that early.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0),
                   ^{ PDTReplacePromptMethod(); });
}
