#import <Foundation/Foundation.h>
// Nonsecret rendezvous only. Password data stays on the UID/PID-checked socket.
FOUNDATION_EXPORT void FnMacSessionPublishHome(void);
FOUNDATION_EXPORT NSURL * _Nullable FnMacSessionDiscoverHome(NSString * _Nonnull channel, pid_t gamePID);
