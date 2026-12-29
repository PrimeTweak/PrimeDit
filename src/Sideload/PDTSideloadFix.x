#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import "fishhook/fishhook.h"

// Fixes for a re-signed Reddit (sideloaded IPA, or a .deb injected into one): identity,
// keychain and app groups under the new signature, reCAPTCHA, and App Attest reported as
// unsupported. An App Store install, as on a jailbroken device, is left untouched.

static NSString *const kPDTRedditBundleID = @"com.reddit.Reddit";
static NSString *const kPDTRedditTeamID = @"2TDUX39LX8";
static NSString *const kPDTRedditGroup = @"group.com.reddit.Reddit";

static NSString *gSignedBundleID;
static NSString *gKeychainGroup;
static NSString *gRedditKeychainGroup;
static Class gRecaptchaMessageClass;

#if PRIMEDIT_DEBUG
#import <UIKit/UIKit.h>
static void PDTProbeNote(NSString *line);
// Keychain answers other than found, not found or already there.
#define PDTPROBE_KEYCHAIN(operation, status)                                                                \
    if ((status) != errSecSuccess && (status) != errSecItemNotFound && (status) != errSecDuplicateItem) \
        PDTProbeNote([NSString stringWithFormat:@"keychain %@ refused: %d", operation, (int)(status)])
#define PDTPROBE_NOTE(line) PDTProbeNote(line)
#else
#define PDTPROBE_KEYCHAIN(operation, status)
#define PDTPROBE_NOTE(line)
#endif

#pragma mark - Identity and app groups

%group SideloadHooks

// Code inside the app bundle reads Reddit's own identifier; system code reads the real one.
%hook NSBundle
- (NSString *)bundleIdentifier {
    NSArray<NSNumber *> *callers = NSThread.callStackReturnAddresses;
    Dl_info info;
    if (callers.count < 3 || !dladdr((void *)callers[2].unsignedLongValue, &info) || !info.dli_fname) return %orig;
    return [@(info.dli_fname) hasPrefix:NSBundle.mainBundle.bundlePath] ? kPDTRedditBundleID : %orig;
}

- (id)objectForInfoDictionaryKey:(NSString *)key {
    if ([key isEqualToString:@"CFBundleIdentifier"]) return kPDTRedditBundleID;
    if ([key isEqualToString:@"CFBundleDisplayName"] || [key isEqualToString:@"CFBundleName"]) return @"Reddit";
    return %orig;
}
%end

// Reddit's app group containers are out of reach; each one lives under Documents instead.
%hook NSFileManager
- (NSURL *)containerURLForSecurityApplicationGroupIdentifier:(NSString *)groupIdentifier {
    if (!groupIdentifier.length) return %orig;
    NSString *root = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/FakeGroupContainers"];
    NSURL *container = [NSURL fileURLWithPath:[root stringByAppendingPathComponent:groupIdentifier] isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:[container URLByAppendingPathComponent:@"Library/Caches"
                                                                                  isDirectory:YES]
                           withIntermediateDirectories:YES
                                            attributes:nil
                                                 error:nil];
    return container;
}
%end

%end

#pragma mark - Keychain

// A placeholder keychain item reveals the access group the new signature grants; the app
// still expects that group under Reddit's team identifier.
static void PDTLoadKeychainGroups(void) {
    NSDictionary *probe = @{
        (__bridge id)kSecClass : (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrAccount : @"dummyItem",
        (__bridge id)kSecAttrService : @"dummyService",
        (__bridge id)kSecReturnAttributes : @YES,
    };
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)probe, &result);
    if (status == errSecItemNotFound) status = SecItemAdd((__bridge CFDictionaryRef)probe, &result);
    if (status == errSecSuccess && result && CFGetTypeID(result) == CFDictionaryGetTypeID()) {
        NSString *group = ((__bridge NSDictionary *)result)[(__bridge id)kSecAttrAccessGroup];
        if (group.length > kPDTRedditTeamID.length) {
            gKeychainGroup = group;
            gRedditKeychainGroup = [group stringByReplacingCharactersInRange:NSMakeRange(0, kPDTRedditTeamID.length)
                                                                  withString:kPDTRedditTeamID];
        }
    }
    if (result) CFRelease(result);
}

// A copy of `dictionary` whose access group is `group`, or NULL when nothing changes.
static CFDictionaryRef PDTCopyWithAccessGroup(CFDictionaryRef dictionary, NSString *group) {
    if (!dictionary || !group || !CFDictionaryContainsKey(dictionary, kSecAttrAccessGroup)) return NULL;
    CFMutableDictionaryRef copy = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, dictionary);
    CFDictionarySetValue(copy, kSecAttrAccessGroup, (__bridge CFStringRef)group);
    return copy;
}

// A successful result goes back to the app with Reddit's group, as the app wrote it.
static void PDTRestoreAccessGroup(OSStatus status, CFTypeRef *result) {
    if (status != errSecSuccess || !result || !*result || CFGetTypeID(*result) != CFDictionaryGetTypeID()) return;
    CFDictionaryRef restored = PDTCopyWithAccessGroup((CFDictionaryRef)*result, gRedditKeychainGroup);
    if (!restored) return;
    CFRelease(*result);
    *result = restored;
}

static OSStatus (*orig_SecItemAdd)(CFDictionaryRef, CFTypeRef *);
static OSStatus PDTSecItemAdd(CFDictionaryRef attributes, CFTypeRef *result) {
    CFDictionaryRef translated = PDTCopyWithAccessGroup(attributes, gKeychainGroup);
    OSStatus status = orig_SecItemAdd(translated ?: attributes, result);
    if (translated) CFRelease(translated);
    PDTPROBE_KEYCHAIN(@"add", status);
    PDTRestoreAccessGroup(status, result);
    return status;
}

static OSStatus (*orig_SecItemCopyMatching)(CFDictionaryRef, CFTypeRef *);
static OSStatus PDTSecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) {
    CFDictionaryRef translated = PDTCopyWithAccessGroup(query, gKeychainGroup);
    OSStatus status = orig_SecItemCopyMatching(translated ?: query, result);
    if (translated) CFRelease(translated);
    PDTPROBE_KEYCHAIN(@"read", status);
    PDTRestoreAccessGroup(status, result);
    return status;
}

static OSStatus (*orig_SecItemDelete)(CFDictionaryRef);
static OSStatus PDTSecItemDelete(CFDictionaryRef query) {
    CFDictionaryRef translated = PDTCopyWithAccessGroup(query, gKeychainGroup);
    OSStatus status = orig_SecItemDelete(translated ?: query);
    if (translated) CFRelease(translated);
    PDTPROBE_KEYCHAIN(@"delete", status);
    return status;
}

static OSStatus (*orig_SecItemUpdate)(CFDictionaryRef, CFDictionaryRef);
static OSStatus PDTSecItemUpdate(CFDictionaryRef query, CFDictionaryRef changes) {
    CFDictionaryRef translated = PDTCopyWithAccessGroup(query, gKeychainGroup);
    OSStatus status = orig_SecItemUpdate(translated ?: query, changes);
    if (translated) CFRelease(translated);
    PDTPROBE_KEYCHAIN(@"update", status);
    return status;
}

#pragma mark - reCAPTCHA

// reCAPTCHA's protobuf messages (RCAx_GPBMessage subclasses) take the bundle identifier
// through one-object setters added at runtime; those setters receive Reddit's instead.
static void PDTRecaptchaSetter(id self, SEL _cmd, id value) {
    SEL original = NSSelectorFromString([@"orig_" stringByAppendingString:NSStringFromSelector(_cmd)]);
    Class cls = object_getClass(self);
    Method method = class_getInstanceMethod(cls, original);
    if (!method) {
        Method classMethod = class_getClassMethod(cls, original);
        if (classMethod) ((void (*)(id, SEL, id))method_getImplementation(classMethod))(self, original, value);
        return;
    }
    if ([value isKindOfClass:NSString.class] && [(NSString *)value isEqualToString:gSignedBundleID])
        value = kPDTRedditBundleID;
    ((void (*)(id, SEL, id))method_getImplementation(method))(self, original, value);
}

static BOOL (*orig_class_addMethod)(Class, SEL, IMP, const char *);
static BOOL PDTClassAddMethod(Class cls, SEL name, IMP imp, const char *types) {
    if (gRecaptchaMessageClass && types && class_getSuperclass(cls) == gRecaptchaMessageClass) {
        NSString *encoding = [@(types) stringByReplacingOccurrencesOfString:@"[0-9]+"
                                                                  withString:@""
                                                                     options:NSRegularExpressionSearch
                                                                       range:NSMakeRange(0, strlen(types))];
        if ([encoding isEqualToString:@"v@:@"]) {
            SEL original = NSSelectorFromString([@"orig_" stringByAppendingString:NSStringFromSelector(name)]);
            if (!orig_class_addMethod(cls, original, imp, types)) return orig_class_addMethod(cls, name, imp, types);
            imp = (IMP)PDTRecaptchaSetter;
        }
    }
    return orig_class_addMethod(cls, name, imp, types);
}

#pragma mark - App Attest

static NSError *PDTUnsupportedError(NSString *message) {
    return [NSError errorWithDomain:@"DCErrorDomain" code:1 userInfo:@{NSLocalizedDescriptionKey : message}];
}

static void PDTReplaceMethod(Class cls, SEL selector, id block) {
    Method method = class_getInstanceMethod(cls, selector);
    if (method) method_setImplementation(method, imp_implementationWithBlock(block));
}

// Without App Attest and DeviceCheck, Reddit falls back to its regular password sign-in.
static void PDTInstallAppAttestFix(void) {
    dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0);
    Class appAttest = objc_getClass("DCAppAttestService");
    if (appAttest) {
        PDTReplaceMethod(appAttest, @selector(isSupported), ^BOOL(id _self) {
            PDTPROBE_NOTE(@"Reddit asked whether App Attest is supported: no");
            return NO;
        });
        PDTReplaceMethod(appAttest, @selector(generateKeyWithCompletionHandler:),
                         ^(id _self, void (^handler)(NSString *, NSError *)) {
            PDTPROBE_NOTE(@"Reddit asked App Attest for a key: refused");
            dispatch_async(queue, ^{
                handler(nil, PDTUnsupportedError(@"App Attest not supported"));
            });
        });
        PDTReplaceMethod(appAttest, @selector(attestKey:clientDataHash:completionHandler:),
                         ^(id _self, NSString *keyId, NSData *hash, void (^handler)(NSData *, NSError *)) {
            dispatch_async(queue, ^{
                handler(nil, PDTUnsupportedError(@"App Attest not supported"));
            });
        });
        PDTReplaceMethod(appAttest, @selector(generateAssertion:clientDataHash:completionHandler:),
                         ^(id _self, NSString *keyId, NSData *hash, void (^handler)(NSData *, NSError *)) {
            dispatch_async(queue, ^{
                handler(nil, PDTUnsupportedError(@"App Attest not supported"));
            });
        });
    }
    Class device = objc_getClass("DCDevice");
    if (device) {
        PDTReplaceMethod(device, @selector(isSupported), ^BOOL(id _self) {
            PDTPROBE_NOTE(@"Reddit asked whether DeviceCheck is supported: no");
            return NO;
        });
        PDTReplaceMethod(device, @selector(generateTokenWithCompletionHandler:),
                         ^(id _self, void (^handler)(NSData *, NSError *)) {
            dispatch_async(queue, ^{
                handler(nil, PDTUnsupportedError(@"DeviceCheck not supported"));
            });
        });
    }
}

#pragma mark - Setup

// A re-signed app carries a provisioning profile, or at least can't reach Reddit's own app
// group; an App Store install, as on a jailbroken device, reaches it and has no profile.
static BOOL PDTAppIsResigned(void) {
    if ([NSBundle.mainBundle pathForResource:@"embedded" ofType:@"mobileprovision"]) return YES;
    return ![NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:kPDTRedditGroup];
}

#if PRIMEDIT_DEBUG
#pragma mark - Probe

// Probe for Reddit 2026.50 sign-in: the fixes at launch, keychain refusals, App Attest questions
// and every sign-in request. Shown on screen when Reddit comes forward, and in the copied report.
static NSString *const kPDTProbeKey = @"primedit_probe_sideload";
static NSMutableOrderedSet<NSString *> *gProbeLines;
static const void *kPDTProbeSeen = &kPDTProbeSeen;

// A crash report names every thread, so a line also becomes the names of idle threads,
// 52 characters at a time: the report carries it even if Reddit closes.
static void PDTProbeThreads(NSString *line, NSUInteger number) {
    NSUInteger part = 0;
    for (NSUInteger start = 0; start < line.length; start += 52, part++) {
        NSString *piece = [line substringWithRange:NSMakeRange(start, MIN(52, line.length - start))];
        NSString *name = [NSString stringWithFormat:@"PDT%02lu.%lu %@", (unsigned long)number, (unsigned long)part, piece];
        NSThread *thread = [[NSThread alloc] initWithBlock:^{
            for (;;) [NSThread sleepForTimeInterval:3600.0];
        }];
        thread.name = name;
        thread.stackSize = 16384;
        [thread start];
    }
}

// Kept on disk at once, in case Reddit closes right after.
static void PDTProbeNote(NSString *line) {
    @synchronized (kPDTProbeKey) {
        if (!gProbeLines) gProbeLines = [NSMutableOrderedSet orderedSet];
        if ([gProbeLines containsObject:line]) return;
        [gProbeLines addObject:line];
        [NSUserDefaults.standardUserDefaults setObject:[gProbeLines.array componentsJoinedByString:@"\n"]
                                                forKey:kPDTProbeKey];
        [NSUserDefaults.standardUserDefaults synchronize];
        PDTProbeThreads(line, gProbeLines.count);
    }
}

// What the app is before any fix: signature, profile and Reddit's app group.
static void PDTProbeLaunch(BOOL resigned) {
    BOOL profile = [NSBundle.mainBundle pathForResource:@"embedded" ofType:@"mobileprovision"] != nil;
    NSFileManager *manager = NSFileManager.defaultManager;
    BOOL group = [manager containerURLForSecurityApplicationGroupIdentifier:kPDTRedditGroup] != nil;
    [gProbeLines removeAllObjects];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:kPDTProbeKey];
    PDTProbeNote([NSString stringWithFormat:@"iOS %@, Reddit %@, signed as %@, profile %@, app group %@, resigned %@",
                                            NSProcessInfo.processInfo.operatingSystemVersionString,
                                            [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"],
                                            NSBundle.mainBundle.bundleIdentifier, profile ? @"in bundle" : @"missing",
                                            group ? @"reachable" : @"unreachable", resigned ? @"yes" : @"no"]);
}

// Sign-in answers, by status, with the error fields only: no token or password is kept.
static BOOL PDTProbeIsSignIn(NSURL *url) {
    NSString *where = [NSString stringWithFormat:@"%@%@", url.host ?: @"", url.path ?: @""].lowercaseString;
    for (NSString *word in @[ @"accounts.", @"login", @"auth", @"attest", @"token", @"recaptcha", @"challenge",
                              @"verify" ])
        if ([where containsString:word]) return YES;
    return NO;
}

static NSString *PDTProbeErrorFields(NSData *data) {
    id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![json isKindOfClass:NSDictionary.class]) return data.length ? @"not JSON" : @"empty";
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *key in [(NSDictionary *)json allKeys]) {
        NSString *lower = key.lowercaseString;
        BOOL error = [lower containsString:@"error"] || [lower containsString:@"message"] ||
                     [lower containsString:@"reason"] || [lower containsString:@"code"] ||
                     [lower containsString:@"explanation"];
        NSString *value = error ? [[json[key] description] substringToIndex:MIN(160, [[json[key] description] length])]
                                : @"\u2026";
        [parts addObject:[NSString stringWithFormat:@"%@=%@", key, value]];
    }
    return [[parts componentsJoinedByString:@", "] stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
}

static void PDTProbeAnswer(NSURLRequest *request, NSURLResponse *response, NSData *data, NSError *error) {
    NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
    NSString *what = error ? [NSString stringWithFormat:@"error %@ %ld", error.domain, (long)error.code]
                           : [NSString stringWithFormat:@"%ld", (long)status];
    NSString *fields = status >= 400 || error ? [@" " stringByAppendingString:PDTProbeErrorFields(data)] : @"";
    PDTProbeNote([NSString stringWithFormat:@"%@ %@%@ -> %@%@", request.HTTPMethod ?: @"GET", request.URL.host,
                                            request.URL.path, what, fields]);
}

%group SignInProbe

%hook NSURLSession
- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request
                            completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))handler {
    if (!handler || !PDTProbeIsSignIn(request.URL)) return %orig;
    NSURLSessionDataTask *task = %orig(request, ^(NSData *data, NSURLResponse *response, NSError *error) {
        PDTProbeAnswer(request, response, data, error);
        handler(data, response, error);
    });
    if (task) objc_setAssociatedObject(task, kPDTProbeSeen, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return task;
}
%end

%end

// Any other request to Reddit, however it was made: read once it had time to finish, and kept
// when it is a sign-in request or when it failed.
static void PDTProbeTask(NSURLSessionTask *task) {
    NSURLRequest *request = task.originalRequest;
    BOOL signIn = PDTProbeIsSignIn(request.URL);
    if (!request.URL || (!signIn && ![request.URL.host hasSuffix:@"reddit.com"])) return;
    if (objc_getAssociatedObject(task, kPDTProbeSeen)) return;
    objc_setAssociatedObject(task, kPDTProbeSeen, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        NSString *method = request.HTTPMethod ?: @"GET";
        if (task.state != NSURLSessionTaskStateCompleted) {
            if (signIn)
                PDTProbeNote([NSString stringWithFormat:@"%@ %@%@ -> still running", method, request.URL.host,
                                                        request.URL.path]);
            return;
        }
        NSInteger status = [task.response isKindOfClass:NSHTTPURLResponse.class]
                                   ? ((NSHTTPURLResponse *)task.response).statusCode
                                   : 0;
        BOOL failed = (task.error && task.error.code != NSURLErrorCancelled) || status >= 400;
        if (signIn || failed) PDTProbeAnswer(request, task.response, nil, task.error);
    });
}

// Every request starts with resume: each task class that runs its own is watched.
static void PDTProbeWatchRequests(void) {
    NSURLSessionTask *sample = [NSURLSession.sharedSession dataTaskWithURL:[NSURL URLWithString:@"https://localhost/"]];
    SEL resume = @selector(resume);
    for (Class cls = object_getClass(sample); cls && cls != NSObject.class; cls = class_getSuperclass(cls)) {
        Method method = class_getInstanceMethod(cls, resume);
        IMP original = method ? method_getImplementation(method) : NULL;
        Class parent = class_getSuperclass(cls);
        if (!original || (parent && class_getMethodImplementation(parent, resume) == original)) continue;
        method_setImplementation(method, imp_implementationWithBlock(^(NSURLSessionTask *task) {
            PDTProbeTask(task);
            ((void (*)(id, SEL))original)(task, resume);
        }));
    }
    [sample cancel];
}

// The findings on screen when Reddit comes forward with new ones, with a button that copies them.
static void PDTProbeShow(void) {
    static NSString *shown;
    NSString *text = nil;
    @synchronized (kPDTProbeKey) {
        text = [gProbeLines.array componentsJoinedByString:@"\n"];
    }
    if ([text isEqualToString:shown]) return;
    UIViewController *front = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows)
            if (window.isKeyWindow) front = window.rootViewController;
    }
    while (front.presentedViewController) front = front.presentedViewController;
    if (!front || [front isKindOfClass:UIAlertController.class] || !text.length) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"PrimeDit probe"
                                                                   message:text
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Close" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Copy"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        UIPasteboard.generalPasteboard.string = text;
    }]];
    [front presentViewController:alert animated:YES completion:nil];
    shown = text;
}
#endif

// Runs before PrimeDit's other constructors, so every fix is in place first.
__attribute__((constructor(101))) static void PDTSideloadInit(void) {
    BOOL resigned = PDTAppIsResigned();
#if PRIMEDIT_DEBUG
    PDTProbeLaunch(resigned);
    %init(SignInProbe);
    dispatch_async(dispatch_get_main_queue(), ^{
        PDTProbeWatchRequests();
    });
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                                                    object:nil
                                                     queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *note) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(),
                       ^{ PDTProbeShow(); });
    }];
    if (!resigned) PDTProbeNote(@"sideload fixes off");
#endif
    if (!resigned) return;
    gSignedBundleID = NSBundle.mainBundle.bundleIdentifier;
    gRecaptchaMessageClass = objc_getClass("RCAx_GPBMessage");
    %init(SideloadHooks);
    PDTLoadKeychainGroups();
    rebind_symbols((struct rebinding[]){
                       {"SecItemAdd", (void *)PDTSecItemAdd, (void **)&orig_SecItemAdd},
                       {"SecItemCopyMatching", (void *)PDTSecItemCopyMatching, (void **)&orig_SecItemCopyMatching},
                       {"SecItemDelete", (void *)PDTSecItemDelete, (void **)&orig_SecItemDelete},
                       {"SecItemUpdate", (void *)PDTSecItemUpdate, (void **)&orig_SecItemUpdate},
                       {"class_addMethod", (void *)PDTClassAddMethod, (void **)&orig_class_addMethod},
                   },
                   5);
    PDTInstallAppAttestFix();
#if PRIMEDIT_DEBUG
    PDTProbeNote([NSString stringWithFormat:@"sideload fixes on, keychain group %@ for %@, reCAPTCHA %@",
                                            gKeychainGroup ?: @"not found", gRedditKeychainGroup ?: @"-",
                                            gRecaptchaMessageClass ? @"found" : @"not found"]);
#endif
}
