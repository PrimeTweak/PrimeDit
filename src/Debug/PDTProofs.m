#import "PDTProofs.h"

#if PRIMEDIT_DEBUG

#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>

// Outside the prefix of the settings, so a backup or a reset leaves it alone.
static NSString *const kPDTStore = @"primedit_proofs";

// How long new counts wait before they are written.
static const NSTimeInterval kPDTSaveDelay = 5.0;

static NSMutableDictionary<NSString *, id> *gStore = nil;
static BOOL gSaving = NO;
static NSSet<NSString *> *gChanged = nil;
static BOOL gAllChanged = NO;

#pragma mark - What this is

// The identity the linker gives a binary, the same however it is signed.
static NSString *PDTBinaryIdentity(const struct mach_header *header) {
    if (header == NULL || header->magic != MH_MAGIC_64) return @"?";
    const uint8_t *next = (const uint8_t *)header + sizeof(struct mach_header_64);
    for (uint32_t index = 0; index < header->ncmds; index++) {
        const struct load_command *command = (const struct load_command *)next;
        if (command->cmd == LC_UUID) {
            const uint8_t *uuid = ((const struct uuid_command *)command)->uuid;
            return [[NSUUID alloc] initWithUUIDBytes:uuid].UUIDString;
        }
        next += command->cmdsize;
    }
    return @"?";
}

// Reddit's own code is in its main executable, always the first image.
static NSString *PDTRedditIdentity(void) {
    return PDTBinaryIdentity(_dyld_get_image_header(0));
}

static NSString *PDTBuildIdentity(void) {
    Dl_info info = {0};
    if (dladdr((const void *)&PDTProofNote, &info) == 0) return @"?";
    return PDTBinaryIdentity((const struct mach_header *)info.dli_fbase);
}

// A mark of what each source file holds, written by the build.
static NSDictionary<NSString *, NSString *> *PDTSourcePrints(void) {
    return @{
#if __has_include("PDTSourcePrints.inc")
#include "PDTSourcePrints.inc"
#endif
    };
}

#pragma mark - The store

static NSMutableDictionary *PDTCopy(id stored) {
    return [stored isKindOfClass:[NSDictionary class]] ? [stored mutableCopy] : [NSMutableDictionary dictionary];
}

// Reads what was kept, and starts over on another version of Reddit.
static void PDTLoad(void) {
    if (gStore != nil) return;
    NSMutableDictionary *store = PDTCopy([[NSUserDefaults standardUserDefaults] dictionaryForKey:kPDTStore]);
    NSString *reddit = PDTRedditIdentity();
    NSString *build = PDTBuildIdentity();

    if (![store[@"reddit"] isEqual:reddit]) {
        store = [@{@"reddit": reddit, @"build": build, @"since": [NSDate date], @"due": @YES} mutableCopy];
    } else if (![store[@"build"] isEqual:build]) {
        NSDictionary *before = store[@"prints"];
        NSDictionary *now = PDTSourcePrints();
        NSMutableSet<NSString *> *changed = [NSMutableSet set];
        for (NSString *file in now) {
            if (![before[file] isEqual:now[file]]) [changed addObject:file];
        }
        gChanged = changed;
        gAllChanged = now.count == 0;
        store[@"build"] = build;
        store[@"build since"] = [NSDate date];
        [store removeObjectForKey:@"screens"];
    }
    store[@"prints"] = PDTSourcePrints();
    store[@"counts"] = PDTCopy(store[@"counts"]);
    // Counts kept by earlier builds had an unused first slot: ready and acted stay as they were.
    for (NSString *name in [store[@"counts"] allKeys]) {
        NSArray *count = store[@"counts"][name];
        if ([count isKindOfClass:NSArray.class] && count.count == 3)
            store[@"counts"][name] = [count subarrayWithRange:NSMakeRange(1, 2)];
    }
    store[@"failures"] = PDTCopy(store[@"failures"]);
    store[@"screens"] = PDTCopy(store[@"screens"]);
    gStore = store;
}

// Every use of the store goes through here, whatever the thread.
static void PDTWithStore(void (^work)(NSMutableDictionary *store)) {
    static NSObject *guard = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ guard = [[NSObject alloc] init]; });
    @synchronized (guard) {
        PDTLoad();
        work(gStore);
    }
}

// Written outside the store's guard: Reddit hears about the write, and what
// it does then may come back here from another thread.
void PDTProofSave(void) {
    __block NSMutableDictionary *kept = nil;
    PDTWithStore(^(NSMutableDictionary *store) {
        gSaving = NO;
        kept = [store mutableCopy];
        for (NSString *part in @[@"counts", @"failures", @"screens"]) kept[part] = [store[part] copy];
    });
    [[NSUserDefaults standardUserDefaults] setObject:kept forKey:kPDTStore];
}

// One write for a burst of changes.
static void PDTSaveSoon(void) {
    if (gSaving) return;
    gSaving = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kPDTSaveDelay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ PDTProofSave(); });
}

#pragma mark - Counts

void PDTProofNote(PDTProofKind kind, NSString *name) {
    if (name.length == 0) return;
    PDTWithStore(^(NSMutableDictionary *store) {
        NSMutableDictionary *counts = store[@"counts"];
        NSMutableArray<NSNumber *> *count = [counts[name] mutableCopy] ?: [@[@0, @0] mutableCopy];
        count[(NSUInteger)kind] = @(count[(NSUInteger)kind].unsignedIntegerValue + 1);
        counts[name] = count;
        PDTSaveSoon();
    });
}

void PDTProofFail(NSString *name, NSString *detail) {
    if (name.length == 0) return;
    PDTWithStore(^(NSMutableDictionary *store) {
        if ([store[@"failures"][name] isEqual:detail]) return;
        store[@"failures"][name] = detail ?: @"Failed";
        PDTSaveSoon();
    });
}

void PDTProofUnfail(NSString *name) {
    if (name.length == 0) return;
    PDTWithStore(^(NSMutableDictionary *store) {
        if (store[@"failures"][name] == nil) return;
        [store[@"failures"] removeObjectForKey:name];
        PDTSaveSoon();
    });
}

NSUInteger PDTProofCount(PDTProofKind kind, NSArray<NSString *> *names) {
    __block NSUInteger total = 0;
    PDTWithStore(^(NSMutableDictionary *store) {
        for (NSString *name in names) {
            NSArray<NSNumber *> *count = store[@"counts"][name];
            if (count.count == 2) total += count[(NSUInteger)kind].unsignedIntegerValue;
        }
    });
    return total;
}

NSString *PDTProofFailure(NSArray<NSString *> *names) {
    __block NSString *failure = nil;
    PDTWithStore(^(NSMutableDictionary *store) {
        for (NSString *name in names) failure = failure ?: store[@"failures"][name];
    });
    return failure;
}

NSString *PDTProofCountsText(void) {
    NSMutableString *text = [NSMutableString string];
    PDTWithStore(^(NSMutableDictionary *store) {
        NSDictionary<NSString *, NSArray<NSNumber *> *> *counts = store[@"counts"];
        for (NSString *name in [counts.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            NSArray<NSNumber *> *count = counts[name];
            if (count.count != 2) continue;
            [text appendFormat:@"%@  ready %@, acted %@\n", name, count[0], count[1]];
        }
    });
    return text;
}

#pragma mark - A new build

BOOL PDTProofSourcesChanged(NSArray<NSString *> *files) {
    __block BOOL changed = NO;
    PDTWithStore(^(NSMutableDictionary *store) {
        changed = gAllChanged || [gChanged intersectsSet:[NSSet setWithArray:files]];
    });
    return changed;
}

void PDTProofForget(BOOL (^matches)(NSString *name)) {
    PDTWithStore(^(NSMutableDictionary *store) {
        for (NSString *part in @[@"counts", @"failures"]) {
            NSMutableDictionary *kept = store[part];
            for (NSString *name in kept.allKeys) if (matches(name)) [kept removeObjectForKey:name];
        }
        PDTSaveSoon();
    });
}

#pragma mark - The check

void PDTProofSetScreen(NSString *screen, NSString *outcome) {
    PDTWithStore(^(NSMutableDictionary *store) {
        store[@"screens"][screen] = outcome ?: @"";
        PDTSaveSoon();
    });
}

NSString *PDTProofScreen(NSString *screen) {
    __block NSString *outcome = nil;
    PDTWithStore(^(NSMutableDictionary *store) { outcome = store[@"screens"][screen]; });
    return outcome;
}

void PDTProofSetJournal(NSArray<NSString *> *lines) {
    PDTWithStore(^(NSMutableDictionary *store) {
        store[@"journal"] = [lines copy];
        PDTSaveSoon();
    });
}

NSArray<NSString *> *PDTProofJournal(void) {
    __block NSArray<NSString *> *lines = nil;
    PDTWithStore(^(NSMutableDictionary *store) { lines = store[@"journal"]; });
    return lines ?: @[];
}

BOOL PDTProofCheckIsDue(void) {
    __block BOOL due = NO;
    PDTWithStore(^(NSMutableDictionary *store) { due = [store[@"due"] boolValue]; });
    return due;
}

void PDTProofCheckDone(void) {
    PDTWithStore(^(NSMutableDictionary *store) {
        [store removeObjectForKey:@"due"];
        PDTSaveSoon();
    });
}

NSDate *PDTProofSince(BOOL build) {
    __block NSDate *since = nil;
    PDTWithStore(^(NSMutableDictionary *store) {
        since = store[build ? @"build since" : @"since"] ?: store[@"since"];
    });
    return since;
}

void PDTProofClear(void) {
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:kPDTStore];
    PDTWithStore(^(NSMutableDictionary *store) {
        gStore = nil;
        PDTLoad();
    });
    PDTProofSave();
}

#endif
