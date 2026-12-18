#import "FramePacing.h"
#import "ProcessScope.h"
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <errno.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

static void pacingError(NSError **error, NSInteger code) {
    if(error)*error=[NSError errorWithDomain:@"FnMacFramePacing" code:code userInfo:nil];
}
NSData *FnMacPacedConfiguration(NSData *original, NSError **error) {
    if(!original || original.length>1024*1024){pacingError(error,1);return nil;}
    NSString *text=[[NSString alloc]initWithData:original encoding:NSUTF8StringEncoding];
    if(!text || (original.length && memchr(original.bytes,0,original.length))){pacingError(error,2);return nil;}
    NSString *section=@"[/Script/FortniteGame.FortGameUserSettings]";
    NSString *cr=[text containsString:@"\r\n"]?@"\r":@"";
    NSMutableArray<NSString *> *lines=[[text componentsSeparatedByString:@"\n"]mutableCopy];
    NSCharacterSet *space=NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSUInteger sections=0, start=NSNotFound, end=lines.count;
    for(NSUInteger i=0;i<lines.count;i++) {
        NSString *line=[lines[i] stringByTrimmingCharactersInSet:space];
        if([line isEqualToString:section]){sections++;start=i;end=lines.count;}
        else if(start!=NSNotFound && end==lines.count && [line hasPrefix:@"["])end=i;
    }
    if(sections>1){pacingError(error,3);return nil;}
    if(!sections) {
        if(text.length && ![text hasSuffix:@"\n"])[lines addObject:@""];
        start=lines.count;[lines addObject:[section stringByAppendingString:cr]];end=lines.count;
    }
    NSMutableSet<NSString *> *seen=NSMutableSet.new;
    for(NSUInteger i=start+1;i<end;i++) {
        NSString *line=lines[i];NSRange eq=[line rangeOfString:@"="];
        if(eq.location==NSNotFound)continue;
        NSString *key=[[line substringToIndex:eq.location]stringByTrimmingCharactersInSet:space];
        if(![key isEqualToString:@"bUseVSync"] && ![key isEqualToString:@"FrontendFrameRateLimit"])continue;
        if([seen containsObject:key]){pacingError(error,4);return nil;}[seen addObject:key];
        NSString *value=[[line substringFromIndex:eq.location+1]stringByTrimmingCharactersInSet:space];
        NSString *replacement=nil;
        if([key isEqualToString:@"bUseVSync"]) {
            if([value caseInsensitiveCompare:@"True"] && [value caseInsensitiveCompare:@"False"]){pacingError(error,5);return nil;}
            replacement=@"True";
        } else {
            NSScanner *scanner=[NSScanner scannerWithString:value];double limit=0;
            if(![scanner scanDouble:&limit] || !scanner.isAtEnd || !isfinite(limit)){pacingError(error,6);return nil;}
            // Preserve a user's lower lobby cap; zero/unlimited must not bypass pacing.
            if(limit>0 && limit<=60)continue;
            replacement=@"60";
        }
        if(![value isEqualToString:replacement])lines[i]=[NSString stringWithFormat:@"%@%@%@",[line substringToIndex:eq.location+1],replacement,[line hasSuffix:@"\r"]?@"\r":@""];
    }
    for(NSString *key in @[@"bUseVSync",@"FrontendFrameRateLimit"])if(![seen containsObject:key]) {
        NSString *value=[key isEqualToString:@"bUseVSync"]?@"True":@"60";
        [lines insertObject:[NSString stringWithFormat:@"%@=%@%@",key,value,cr] atIndex:++start];
    }
    NSString *result=[lines componentsJoinedByString:@"\n"];
    if(![result hasSuffix:@"\n"])result=[result stringByAppendingString:@"\n"];
    return [result dataUsingEncoding:NSUTF8StringEncoding];
}
static BOOL writeAll(int fd, NSData *bytes) {
    NSUInteger offset=0;
    while(offset<bytes.length) {
        ssize_t n=write(fd,(const char *)bytes.bytes+offset,bytes.length-offset);
        if(n<0 && errno==EINTR)continue;
        if(n<=0)return NO;offset+=(NSUInteger)n;
    }
    return fsync(fd)==0;
}
NSInteger FnMacPrepareFramePacing(NSURL *url, NSError **error) {
    struct stat before;
    int fd=open(url.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK);
    // A fresh profile is left to the game. Retry after the game creates its INI.
    if(fd<0){if(errno==ENOENT)return 0;pacingError(error,10);return -1;}
    if(fstat(fd,&before)!=0 || !S_ISREG(before.st_mode) || before.st_uid!=getuid() || before.st_size<0 || before.st_size>1024*1024){close(fd);pacingError(error,11);return -1;}
    NSFileHandle *file=[[NSFileHandle alloc]initWithFileDescriptor:fd closeOnDealloc:YES];
    NSData *original=nil;
    @try{original=[file readDataOfLength:1024*1024+1];[file closeFile];}@catch(NSException *e){pacingError(error,12);return -1;}
    NSData *modified=FnMacPacedConfiguration(original,error);if(!modified)return -1;
    if([modified isEqualToData:original])return 0;
    NSURL *backup=[url.URLByDeletingLastPathComponent URLByAppendingPathComponent:@".fnmac-pacing-v1.original"];
    int saved=open(backup.fileSystemRepresentation,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
    if(saved>=0){BOOL ok=writeAll(saved,original);close(saved);if(!ok){unlink(backup.fileSystemRepresentation);pacingError(error,13);return -1;}}
    else {
        struct stat savedInfo;
        if(errno!=EEXIST || lstat(backup.fileSystemRepresentation,&savedInfo)!=0 || !S_ISREG(savedInfo.st_mode) || savedInfo.st_uid!=getuid()) {pacingError(error,14);return -1;}
    }
    NSString *templatePath=[url.URLByDeletingLastPathComponent.path stringByAppendingPathComponent:@".fnmac-pacing-XXXXXX"];
    char *temp=strdup(templatePath.fileSystemRepresentation);int output=mkstemp(temp);
    if(output<0){free(temp);pacingError(error,15);return -1;}
    BOOL ok=fchmod(output,before.st_mode&0777)==0 && writeAll(output,modified);close(output);
    struct stat now;
    // Do not replace a file another writer changed while we prepared the update.
    ok=ok && lstat(url.fileSystemRepresentation,&now)==0 && now.st_dev==before.st_dev && now.st_ino==before.st_ino && now.st_size==before.st_size && now.st_mtimespec.tv_sec==before.st_mtimespec.tv_sec && now.st_mtimespec.tv_nsec==before.st_mtimespec.tv_nsec;
    if(ok)ok=rename(temp,url.fileSystemRepresentation)==0;
    if(!ok)unlink(temp);free(temp);
    if(!ok){pacingError(error,16);return -1;}return 1;
}
BOOL FnMacFramePacingEnabled(NSString *identifier, const char *option) {
    (void)identifier;(void)option;
    return NO;
}
