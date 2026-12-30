#import <Comment.h>
#import "PDTFilterPrefs.h"
#import "PDTClasses.h"
#import "PDTCompatibility.h"

// Reddit's comment model: AutoMod comments start collapsed.
%group AutoModCollapse

%hook Comment
- (BOOL)shouldAutoCollapse {
    PDTCOMPAT_REACHED(PDTCompatAutoMod, @"models");
    if (![((Comment *)self).authorPk isEqualToString:@"t2_6l4z3"]) return %orig;
    if (!gFilterPrefs.automod) {
        PDTCOMPAT_READY(PDTCompatAutoMod);
        return %orig;
    }
    PDTCOMPAT_ACTED(PDTCompatAutoMod, @"AutoMod comment collapsed");
    return YES;
}
%end

%end

%ctor {
    %init(AutoModCollapse, Comment = PDTCoreClass(@"Comment"));
}
