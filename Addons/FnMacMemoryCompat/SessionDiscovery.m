#import "SessionDiscovery.h"
#include <notify.h>
#include <sys/stat.h>
#include <unistd.h>
#include <stdlib.h>

static BOOL channelOK(NSString *s) {
    const char *c=s.UTF8String;
    return c && strlen(c)==12 && strspn(c,"0123456789abcdef")==12;
}
static NSString *name(NSString *channel,pid_t pid,int word) {
    return [NSString stringWithFormat:@"local.fnmacinstaller.session.%@.%d.home.%d",channel,pid,word];
}
// Some macOS versions use the fixed bundle-ID directory rather than a UUID.
// Announce only this whitelisted name, never an arbitrary filesystem path.
static NSString * const namedContainer=@"com.epicgames.FortniteGame";
static const uint64_t namedWord0=UINT64_C(0x464d4e414d454431), namedWord1=UINT64_C(0x464d464f52544e31);
static uint64_t seal(uint64_t a,uint64_t b) { return a ^ (b<<1 | b>>63) ^ UINT64_C(0x464d484f4d450001); }
void FnMacSessionPublishHome(void) { @autoreleasepool {
    static dispatch_once_t once;
    dispatch_once(&once,^{
        const char *value=getenv("FNMAC_SESSION_CHANNEL");
        if(!value || !channelOK(@(value)))return;
        NSURL *home=[NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES];
        NSURL *container=home.URLByDeletingLastPathComponent;
        if(![home.lastPathComponent isEqual:@"Data"] || ![container.URLByDeletingLastPathComponent.lastPathComponent isEqual:@"Containers"])return;
        uint64_t words[3]={0};
        if([container.lastPathComponent isEqualToString:namedContainer]) {
            words[0]=namedWord0;words[1]=namedWord1;
        } else {
            NSUUID *uuid=[[NSUUID alloc] initWithUUIDString:container.lastPathComponent];
            if(!uuid)return;
            uuid_t bytes;[uuid getUUIDBytes:bytes];
            memcpy(&words[0],bytes,8);memcpy(&words[1],bytes+8,8);
        }
        words[2]=seal(words[0],words[1]);
        // Keep registrations alive until the client exits; the native host may
        // register after the client's constructors have already completed.
        static int tokens[3];
        for(int i=0;i<3;i++) {
            if(notify_register_check(name(@(value),getpid(),i).UTF8String,&tokens[i])!=NOTIFY_STATUS_OK)return;
            if(notify_set_state(tokens[i],words[i])!=NOTIFY_STATUS_OK)return;
        }
    });
}}
NSURL *FnMacSessionDiscoverHome(NSString *channel,pid_t pid) { @autoreleasepool {
    if(!channelOK(channel) || pid<=0)return nil;
    uint64_t words[3]={0};
    for(int i=0;i<3;i++) {
        int token=0;
        if(notify_register_check(name(channel,pid,i).UTF8String,&token)!=NOTIFY_STATUS_OK)return nil;
        uint32_t status=notify_get_state(token,&words[i]);notify_cancel(token);
        if(status!=NOTIFY_STATUS_OK)return nil;
    }
    if((words[0]==0 && words[1]==0) || words[2]!=seal(words[0],words[1]))return nil;
    uuid_t bytes;memcpy(bytes,&words[0],8);memcpy(bytes+8,&words[1],8);
    NSString *uuid=(words[0]==namedWord0 && words[1]==namedWord1) ? namedContainer :
        [[NSUUID alloc]initWithUUIDBytes:bytes].UUIDString;
    NSURL *root=[NSFileManager.defaultManager.homeDirectoryForCurrentUser URLByAppendingPathComponent:@"Library/Containers" isDirectory:YES];
    NSURL *container=[root URLByAppendingPathComponent:uuid isDirectory:YES];
    NSURL *home=[container URLByAppendingPathComponent:@"Data" isDirectory:YES];
    // Never accept a supplied arbitrary path or follow a replacement symlink.
    // Announcements confer no authorization: the socket still authenticates
    // the exact child PID/current UID before any keychain operation.
    for(NSURL *url in @[root,container,home]) {
        struct stat s;
        if(lstat(url.fileSystemRepresentation,&s)!=0 || !S_ISDIR(s.st_mode) || s.st_uid!=getuid())return nil;
    }
    return home;
}}
