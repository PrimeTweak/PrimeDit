// Swift methods no Objective-C call reaches: Reddit finds them in the table a class keeps for
// each protocol it follows, so that is where they are replaced.

#import <Foundation/Foundation.h>

// The table of a class of Reddit for a protocol, by its name; NULL where it has none.
// It reads through every table of the app, so it is called away from the main thread.
FOUNDATION_EXPORT const void **PDTProtocolTable(Class cls, const char *protocol);

// Puts a function in the place of one of the table's methods, counted from 1. Reddit's own is
// there to call before the first call comes in.
FOUNDATION_EXPORT BOOL PDTReplaceInTable(const void **table, NSUInteger method, const void *function,
                                         const void **original);
