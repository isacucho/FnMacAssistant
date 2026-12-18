#import "ProcessScope.h"
#include <mach-o/dyld.h>
#include <stdlib.h>
#include <string.h>

// A supplied tweak can override NSBundle.bundleIdentifier. Identify only our
// known game/test processes from the executable's actual adjacent Info.plist.
BOOL FnMacIsCompatibilityProcess(void) {
    static BOOL allowed;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        uint32_t length=0;
        _NSGetExecutablePath(NULL,&length);
        if(!length || length>65536)return;
        char *buffer=calloc(1,length);
        if(!buffer)return;
        if(_NSGetExecutablePath(buffer,&length)!=0){free(buffer);return;}
        NSString *path=[NSFileManager.defaultManager stringWithFileSystemRepresentation:buffer length:strlen(buffer)];
        free(buffer);
        NSURL *directory=[[NSURL fileURLWithPath:path] URLByDeletingLastPathComponent];
        NSArray *candidates=@[[directory URLByAppendingPathComponent:@"Info.plist"],
            [[directory URLByDeletingLastPathComponent] URLByAppendingPathComponent:@"Info.plist"]];
        for(NSURL *file in candidates) {
            NSData *data=[NSData dataWithContentsOfURL:file];
            if(!data || data.length>1024*1024)continue;
            id plist=[NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:NULL];
            if(![plist isKindOfClass:NSDictionary.class])continue;
            if(![plist[@"CFBundleExecutable"] isEqual:path.lastPathComponent])continue;
            NSString *identifier=plist[@"CFBundleIdentifier"];
            if([identifier isEqual:@"com.epicgames.FortniteGame"] ||
               [identifier isEqual:@"local.fnmacinstaller.storeprobe"] ||
               [identifier isEqual:@"local.fnmacinstaller.sessionprobe"]) {allowed=YES;return;}
        }
    });
    return allowed;
}
