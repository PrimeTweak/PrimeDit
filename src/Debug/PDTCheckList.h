// Every option of PrimeDit with what proves it, and the verdict that follows on
// this version of Reddit.

#import <UIKit/UIKit.h>

#if PRIMEDIT_DEBUG

// The screens the check opens, in its order.
FOUNDATION_EXPORT NSString *const PDTScreenHome;
FOUNDATION_EXPORT NSString *const PDTScreenPost;
FOUNDATION_EXPORT NSString *const PDTScreenInbox;
FOUNDATION_EXPORT NSString *const PDTScreenMenu;
FOUNDATION_EXPORT NSString *const PDTScreenReturn;
FOUNDATION_EXPORT NSString *const PDTScreenPopular;
FOUNDATION_EXPORT NSString *const PDTScreenYou;

// The section of the rows about Reddit's data rather than an option.
FOUNDATION_EXPORT NSString *const PDTDataSection;

typedef NS_ENUM(NSInteger, PDTVerdict) {
    PDTVerdictBroken,
    PDTVerdictNotTested,
    PDTVerdictWorking,
};

@interface PDTCheckResult : NSObject
@property(nonatomic, copy) NSString *section;
@property(nonatomic, copy) NSString *title;
@property(nonatomic) PDTVerdict verdict;
// What the setting shows, as "On", "Off" or "Always on"; empty for Reddit's data.
@property(nonatomic, copy) NSString *state;
// What is missing or still to be seen, nil when there is nothing to add.
@property(nonatomic, copy) NSString *detail;
// What was seen, for the copied report.
@property(nonatomic, copy) NSString *evidence;
// What the row's button copies, under that title, when Reddit moved its data.
@property(nonatomic, copy) NSString *clipboardText;
@property(nonatomic, copy) NSString *clipboardTitle;
@end

FOUNDATION_EXPORT NSArray<PDTCheckResult *> *PDTCheckResults(void);
FOUNDATION_EXPORT NSUInteger PDTCheckCount(NSArray<PDTCheckResult *> *results, PDTVerdict verdict);
FOUNDATION_EXPORT NSUInteger PDTCheckOptionCount(NSArray<PDTCheckResult *> *results);

// The options without a proof that a screen can bring.
FOUNDATION_EXPORT NSArray<NSString *> *PDTCheckOwed(NSString *screen);

// Drops the proofs of the options whose code changed since they were recorded.
FOUNDATION_EXPORT void PDTCheckArm(void);

FOUNDATION_EXPORT NSString *PDTRedditVersion(void);
FOUNDATION_EXPORT NSString *PDTCheckReport(void);

// What the settings show next to the page's name: "Compatible", "3 not tested",
// "Not checked yet" or "2 problems", and its color.
FOUNDATION_EXPORT NSString *PDTCompatStatusText(void);
FOUNDATION_EXPORT UIColor *PDTCompatStatusColor(void);
FOUNDATION_EXPORT NSString *PDTCompatProblemsText(NSUInteger count);

#endif
