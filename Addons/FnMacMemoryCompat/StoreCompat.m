// This locally signed build cannot refresh an Apple App Store receipt.
// Return an ordinary StoreKit failure instead of starting automatic sign-in.
// No receipt, entitlement, product or successful transaction is synthesized.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <StoreKit/SKError.h>
#import "ProcessScope.h"
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>

static char requestState;
static BOOL installed;
static unsigned records;
static void recordStore(NSString *message) {
    if (records++>=24) return;
    NSString *line=[@"FNSTORE: " stringByAppendingString:[message stringByAppendingString:@"\n"]];
    NSData *data=[line dataUsingEncoding:NSUTF8StringEncoding];
    write(STDERR_FILENO,data.bytes,data.length);
    const char *flag=getenv("FNMAC_SESSION_DIAGNOSTICS");
    if (flag && strcmp(flag,"1")==0) {
        NSLog(@"%@",[line stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet]);
        NSString *path=[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/FnMacStore.log"];
        int fd=open(path.fileSystemRepresentation,O_WRONLY|O_CREAT|O_APPEND|O_NOFOLLOW|O_CLOEXEC,0600);
        if (fd>=0) {struct stat s;if(fstat(fd,&s)==0 && S_ISREG(s.st_mode) && s.st_size<32768)write(fd,data.bytes,data.length);close(fd);}
    }
}
static BOOL paymentsUnavailable(id object,SEL selector) { return NO; }
static void receiptStart(id request,SEL selector) {
    @synchronized(request) {
        if (objc_getAssociatedObject(request,&requestState)) return;
        objc_setAssociatedObject(request,&requestState,@1,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    recordStore(@"Automatic receipt refresh declined: SKErrorPaymentNotAllowed; no Apple authentication requested.");
    dispatch_async(dispatch_get_main_queue(),^{
        @synchronized(request) {
            if (![objc_getAssociatedObject(request,&requestState) isEqual:@1]) return;
            objc_setAssociatedObject(request,&requestState,@2,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        id delegate=((id(*)(id,SEL))objc_msgSend)(request,sel_registerName("delegate"));
        SEL failed=sel_registerName("request:didFailWithError:");
        if ([delegate respondsToSelector:failed]) {
            NSError *error=[NSError errorWithDomain:@"SKErrorDomain" code:SKErrorPaymentNotAllowed
                userInfo:@{NSLocalizedDescriptionKey:@"Apple App Store receipt refresh is unavailable in this locally signed Mac installation."}];
            ((void(*)(id,SEL,id,id))objc_msgSend)(delegate,failed,request,error);
        }
    });
}
static void receiptCancel(id request,SEL selector) {
    @synchronized(request) {objc_setAssociatedObject(request,&requestState,@3,OBJC_ASSOCIATION_RETAIN_NONATOMIC);}
}
static BOOL overrideMethod(Class cls,SEL selector,IMP replacement) {
    Method method=class_getInstanceMethod(cls,selector);
    if (!method) return NO;
    // Add a subclass override; never mutate an inherited SKRequest method.
    class_replaceMethod(cls,selector,replacement,method_getTypeEncoding(method));return YES;
}
static void installStore(void) {
    if (installed) return;
    Class receipt=NSClassFromString(@"SKReceiptRefreshRequest"),queue=NSClassFromString(@"SKPaymentQueue");
    if (!receipt || !queue) return;
    BOOL start=overrideMethod(receipt,sel_registerName("start"),(IMP)receiptStart);
    BOOL cancel=overrideMethod(receipt,sel_registerName("cancel"),(IMP)receiptCancel);
    BOOL available=overrideMethod(object_getClass(queue),sel_registerName("canMakePayments"),(IMP)paymentsUnavailable);
    installed=start && cancel && available;
    if (installed) recordStore(@"Local-build receipt adapter installed; Apple IAP unavailable, Epic sign-in unchanged.");
}
__attribute__((constructor)) static void loadStore(void) {
    @autoreleasepool {
        NSString *identifier=NSBundle.mainBundle.bundleIdentifier;
        recordStore([NSString stringWithFormat:@"Bootstrap bundle=%@ receiptClass=%d queueClass=%d",identifier?:@"nil",NSClassFromString(@"SKReceiptRefreshRequest")!=Nil,NSClassFromString(@"SKPaymentQueue")!=Nil]);
        if (!FnMacIsCompatibilityProcess()) return;
        installStore();dispatch_async(dispatch_get_main_queue(),^{
            recordStore([NSString stringWithFormat:@"Main-queue receiptClass=%d queueClass=%d",NSClassFromString(@"SKReceiptRefreshRequest")!=Nil,NSClassFromString(@"SKPaymentQueue")!=Nil]);
            installStore();
        });
    }
}
