#import <Foundation/Foundation.h>

// Only two presentation settings in FortGameUserSettings are migrated.
// Other sections, quality settings, input and the match FPS cap remain untouched.
NSData *FnMacPacedConfiguration(NSData *original, NSError **error);
NSInteger FnMacPrepareFramePacing(NSURL *configuration, NSError **error);
BOOL FnMacFramePacingEnabled(NSString *identifier, const char *option);
