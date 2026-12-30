#import <Comment.h>
#import <Post.h>
#import "PDTFilterPrefs.h"
#import "PDTClasses.h"
#import "PDTCompatibility.h"

// Reddit's post and comment models: awards and vote counts.
%group AwardsAndScores

%hook Post
- (NSArray *)awardingTotals {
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
    if (globalPrefs.scores) {
        PDTCOMPAT_ACTED(PDTCompatVoteCounts, @"Post score");
        return YES;
    }
    PDTCOMPAT_READY(PDTCompatVoteCounts);
    return %orig;
}
%end

%hook Comment
- (NSArray *)awardingTotals {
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
    if (globalPrefs.scores) {
        PDTCOMPAT_ACTED(PDTCompatVoteCounts, @"Comment score");
        return YES;
    }
    PDTCOMPAT_READY(PDTCompatVoteCounts);
    return %orig;
}
%end

%end

%ctor {
    %init(AwardsAndScores, Comment = PDTCoreClass(@"Comment"), Post = PDTCoreClass(@"Post"));
}
