// Home tabs: Home as one feed again, with the posts of Following mixed in.

#import <Foundation/Foundation.h>

typedef void (^PDTAnswerHandler)(NSData *data, NSURLResponse *response, NSError *error);

// Whether Home is one feed since this launch; the switch counts from the next one.
FOUNDATION_EXPORT BOOL PDTHomeIsOneFeed(void);
// Whether Home went from one feed to two, or back, since the last launch.
FOUNDATION_EXPORT BOOL PDTHomeChangedFeeds(void);

// A request the tweak sends for Following, which no filter needs to read.
FOUNDATION_EXPORT BOOL PDTIsFollowingRequest(NSURLRequest *request);
// The handler for an answer Reddit waits for: for a page of Home it mixes Following in first.
FOUNDATION_EXPORT PDTAnswerHandler PDTMixFollowing(NSURLSession *session, NSURLRequest *request,
                                                   PDTAnswerHandler handler);

#if PRIMEDIT_DEBUG
// The pages of Home mixed this launch, for the copied report.
FOUNDATION_EXPORT NSString *PDTHomeFeedText(void);
#endif
