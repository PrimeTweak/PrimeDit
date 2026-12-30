#import <Comment.h>
#import <Post.h>
#import "PDTFilterPrefs.h"
#import "PDTClasses.h"
#import "PDTCompatibility.h"

// Reddit's post and comment models: awards and vote counts.
%group AwardsAndScores

%hook Post
- (NSArray *)awardingTotals {
    PDTCOMPAT_REACHED(PDTCompatAwards, @"models");
    NSArray *awards = %orig;
    BOOL some = [awards isKindOfClass:NSArray.class] && awards.count > 0;
    if (!globalPrefs.awards) {
        if (some) PDTCOMPAT_READY_ON(PDTCompatAwards, @"models");
        return awards;
    }
    if (some) PDTCOMPAT_ACTED_ON(PDTCompatAwards, @"models", @"Post awards");
    return nil;
}
- (NSUInteger)totalAwardsReceived {
    return globalPrefs.awards ? 0 : %orig;
}
- (BOOL)canAward {
    return globalPrefs.awards ? NO : %orig;
}
- (BOOL)isScoreHidden {
    PDTCOMPAT_REACHED(PDTCompatCounts, @"models");
    if (globalPrefs.scores) {
        PDTCOMPAT_ACTED(PDTCompatCounts, @"Post score");
        return YES;
    }
    PDTCOMPAT_READY(PDTCompatCounts);
    return %orig;
}
%end

%hook Comment
- (NSArray *)awardingTotals {
    PDTCOMPAT_REACHED(PDTCompatAwards, @"models");
    NSArray *awards = %orig;
    BOOL some = [awards isKindOfClass:NSArray.class] && awards.count > 0;
    if (!globalPrefs.awards) {
        if (some) PDTCOMPAT_READY_ON(PDTCompatAwards, @"models");
        return awards;
    }
    if (some) PDTCOMPAT_ACTED_ON(PDTCompatAwards, @"models", @"Comment awards");
    return nil;
}
- (NSUInteger)totalAwardsReceived {
    return globalPrefs.awards ? 0 : %orig;
}
- (BOOL)canAward {
    return globalPrefs.awards ? NO : %orig;
}
- (BOOL)isScoreHidden {
    PDTCOMPAT_REACHED(PDTCompatCounts, @"models");
    if (globalPrefs.scores) {
        PDTCOMPAT_ACTED(PDTCompatCounts, @"Comment score");
        return YES;
    }
    PDTCOMPAT_READY(PDTCompatCounts);
    return %orig;
}
%end

%end

%ctor {
    %init(AwardsAndScores, Comment = PDTCoreClass(@"Comment"), Post = PDTCoreClass(@"Post"));
}
