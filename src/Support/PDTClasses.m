#import "PDTClasses.h"

Class PDTCoreClass(NSString *name) {
    return NSClassFromString([@"RedditCore_RedditCoreModels." stringByAppendingString:name]);
}
