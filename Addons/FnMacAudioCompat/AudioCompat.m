#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>

static NSString * const Playback=@"AVAudioSessionCategoryPlayback";
static NSString * const DefaultMode=@"AVAudioSessionModeDefault";
static BOOL isInputCategory(NSString *category) {
    return [category isEqualToString:@"AVAudioSessionCategoryPlayAndRecord"] ||
           [category isEqualToString:@"AVAudioSessionCategoryRecord"];
}
static void record(NSString *message) {
    NSLog(@"FNAUDIO %@",message);
    // Only app-local diagnostics: no account, authentication or microphone data.
    NSString *path=[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/FnMacAudio.log"];
    NSData *data=[[message stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) [data writeToFile:path atomically:YES];
    else {
        NSFileHandle *file=[NSFileHandle fileHandleForWritingAtPath:path];
        @try { [file seekToEndOfFile]; [file writeData:data]; [file closeFile]; }
        @catch (NSException *exception) { /* Diagnostics never alter the method result. */ }
    }
}
static BOOL (*oldSimple)(id,SEL,NSString *,NSError **);
static BOOL (*oldOptions)(id,SEL,NSString *,NSUInteger,NSError **);
static BOOL (*oldModeOptions)(id,SEL,NSString *,NSString *,NSUInteger,NSError **);
static BOOL (*oldPolicy)(id,SEL,NSString *,NSString *,NSUInteger,NSUInteger,NSError **);
static BOOL (*oldMode)(id,SEL,NSString *,NSError **);
static BOOL simple(id self,SEL cmd,NSString *category,NSError **error) {
    return oldSimple(self,cmd,isInputCategory(category)?Playback:category,error);
}
static BOOL options(id self,SEL cmd,NSString *category,NSUInteger flags,NSError **error) {
    BOOL change=isInputCategory(category);
    return oldOptions(self,cmd,change?Playback:category,change?(flags&3UL):flags,error);
}
static BOOL modeOptions(id self,SEL cmd,NSString *category,NSString *mode,NSUInteger flags,NSError **error) {
    BOOL change=isInputCategory(category);
    if (change) record(@"PlayAndRecord/Record → Playback; microphone remains disabled.");
    return oldModeOptions(self,cmd,change?Playback:category,change?DefaultMode:mode,change?(flags&3UL):flags,error);
}
static BOOL policy(id self,SEL cmd,NSString *category,NSString *mode,NSUInteger route,NSUInteger flags,NSError **error) {
    BOOL change=isInputCategory(category);
    return oldPolicy(self,cmd,change?Playback:category,change?DefaultMode:mode,route,change?(flags&3UL):flags,error);
}
static BOOL sessionMode(id self,SEL cmd,NSString *mode,NSError **error) {
    NSString *category=((id(*)(id,SEL))objc_msgSend)(self,sel_registerName("category"));
    BOOL voice=[mode isEqualToString:@"AVAudioSessionModeVoiceChat"] ||
               [mode isEqualToString:@"AVAudioSessionModeGameChat"] ||
               [mode isEqualToString:@"AVAudioSessionModeVideoChat"];
    return oldMode(self,cmd,[category isEqualToString:Playback]&&voice?DefaultMode:mode,error);
}
static BOOL installed=NO;
static void installAdapter(void) {
    if(installed)return;
    Class cls=NSClassFromString(@"AVAudioSession");
    if(!cls)return;
#define HOOK(selector,replacement,storage) do { \
    Method method=class_getInstanceMethod(cls,sel_registerName(selector)); \
    if(method)storage=(__typeof__(storage))method_setImplementation(method,(IMP)replacement); \
} while(0)
    HOOK("setCategory:error:",simple,oldSimple);
    HOOK("setCategory:withOptions:error:",options,oldOptions);
    HOOK("setCategory:mode:options:error:",modeOptions,oldModeOptions);
    HOOK("setCategory:mode:routeSharingPolicy:options:error:",policy,oldPolicy);
    HOOK("setMode:error:",sessionMode,oldMode);
    installed=YES;
    record(@"Output-only session adapter installed. Real API results are preserved.");
}
static void activatePlayback(void) {
    installAdapter();
    if(!installed)return;
    id session=((id(*)(id,SEL))objc_msgSend)(NSClassFromString(@"AVAudioSession"),sel_registerName("sharedInstance"));
    NSError *error=nil;
    SEL category=sel_registerName("setCategory:mode:options:error:");
    if([session respondsToSelector:category]) {
        BOOL ok=((BOOL(*)(id,SEL,id,id,NSUInteger,NSError **))objc_msgSend)(
            session,category,Playback,DefaultMode,0,&error);
        record([NSString stringWithFormat:@"Playback category result=%d error=%@",ok,error.localizedDescription?:@"none"]);
    }
    error=nil;
    SEL active=sel_registerName("setActive:error:");
    if([session respondsToSelector:active]) {
        BOOL ok=((BOOL(*)(id,SEL,BOOL,NSError **))objc_msgSend)(session,active,YES,&error);
        record([NSString stringWithFormat:@"Activate playback result=%d error=%@",ok,error.localizedDescription?:@"none"]);
    }
    SEL route=sel_registerName("currentRoute");
    if([session respondsToSelector:route])
        record([NSString stringWithFormat:@"Current route: %@",((id(*)(id,SEL))objc_msgSend)(session,route)]);
}
__attribute__((constructor)) static void loadAudioAdapter(void) {
    @autoreleasepool { installAdapter(); }
    dispatch_async(dispatch_get_main_queue(), ^{
        activatePlayback();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(),^{ activatePlayback(); });
    });
}
