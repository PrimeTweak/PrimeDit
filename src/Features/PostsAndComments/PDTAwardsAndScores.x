#import <Comment.h>
#import <Post.h>
#import "PDTFilterPrefs.h"
#import "PDTClasses.h"
#import "PDTCompatibility.h"

// Reddit's post and comment models: awards and vote counts.
%group AwardsAndScores

%hook Post
- (NSArray *)awardingTotals {
    if (globalPrefs.awards) {
        PDTCOMPAT_ACTED(PDTCompatAwards, @"Post awards");
        return nil;
    }
    PDTCOMPAT_READY(PDTCompatAwards);
    return %orig;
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
    if (globalPrefs.awards) {
        PDTCOMPAT_ACTED(PDTCompatAwards, @"Comment awards");
        return nil;
    }
    PDTCOMPAT_READY(PDTCompatAwards);
    return %orig;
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
