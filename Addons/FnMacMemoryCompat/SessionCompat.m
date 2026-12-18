// Local generic-password storage for the ad-hoc Catalyst game.
// Only failed SecItem requests are adapted; native successes and protected,
// synchronizable, certificate/key and broad queries remain untouched.
// Requests go over a private PID-checked socket to the native bootstrap.
// No legacy keychain authorization is requested from the modified game process.
#import <Foundation/Foundation.h>
#import "ProcessScope.h"
#import "SessionDiscovery.h"
#import <Security/Security.h>
#import <CommonCrypto/CommonDigest.h>
#include <pthread.h>
#include <stdatomic.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <errno.h>
#include <stdlib.h>
#include <limits.h>
#include <arpa/inet.h>
#include <time.h>

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static atomic_uint messages;
// Grace is per process startup, not per read/write. A vanished listener must not
// cost five seconds on every later query (a read + add can otherwise cost ten).
static double sessionConnectDeadline;
static double sessionMonotonicSeconds(void) {
    struct timespec t;
    if(clock_gettime(CLOCK_MONOTONIC,&t)!=0)return 0;
    return (double)t.tv_sec+(double)t.tv_nsec/1e9;
}

static BOOL host(void) {
    return FnMacIsCompatibilityProcess();
}
static NSArray *attributeKeys(void) {
    return @[(__bridge id)kSecClass, (__bridge id)kSecAttrService,
             (__bridge id)kSecAttrAccount, (__bridge id)kSecAttrAccessGroup,
             (__bridge id)kSecAttrAccessible, (__bridge id)kSecAttrLabel,
             (__bridge id)kSecAttrDescription, (__bridge id)kSecAttrComment,
             (__bridge id)kSecAttrGeneric, (__bridge id)kSecAttrCreator,
             (__bridge id)kSecAttrType, (__bridge id)kSecAttrIsInvisible,
             (__bridge id)kSecAttrIsNegative, (__bridge id)kSecAttrCreationDate,
             (__bridge id)kSecAttrModificationDate, (__bridge id)kSecValueData];
}
// The client also supplies UTF-8 NSData for account/service identities.
// Normalize those for matching without logging or exposing their contents.
static BOOL identifier(id value) { return [value isKindOfClass:NSString.class] || [value isKindOfClass:NSData.class]; }
static id canonical(id value) {
    if ([value isKindOfClass:NSData.class]) return [[NSString alloc] initWithData:value encoding:NSUTF8StringEncoding] ?: value;
    return value;
}
static BOOL explicitFalse(id value) {
    return value && CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID() && ![value boolValue];
}
static const char *rejection(NSDictionary *q) {
    if (!host()) return "OTHER_HOST";
    if (![q[(__bridge id)kSecClass] isEqual:(__bridge id)kSecClassGenericPassword]) return "OTHER_CLASS";
    if (!identifier(q[(__bridge id)kSecAttrService]) ||
        !identifier(q[(__bridge id)kSecAttrAccount])) return "UNSUPPORTED_IDENTITY";
    // Explicit local-only opt-outs are equivalent to absent flags. True/Any
    // synchronization and explicit protected-keychain requirements are not adapted.
    id sync=q[(__bridge id)kSecAttrSynchronizable], dp=q[(__bridge id)kSecUseDataProtectionKeychain];
    if (sync && !explicitFalse(sync)) return "UNSUPPORTED_SYNCHRONIZABLE";
    if (dp && !explicitFalse(dp)) return "UNSUPPORTED_DATA_PROTECTION";
    // Recognize legacy query constants without issuing deprecated requests.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    NSArray *unsupported = @[(__bridge id)kSecAttrAccessControl,
        (__bridge id)kSecUseAuthenticationContext, (__bridge id)kSecUseAuthenticationUI,
        (__bridge id)kSecUseOperationPrompt, (__bridge id)kSecMatchSearchList,
        (__bridge id)kSecMatchItemList, (__bridge id)kSecUseKeychain];
    for (id key in unsupported) if (q[key]) return "UNSUPPORTED_PROTECTION_OR_SCOPE";
    if ([q[(__bridge id)kSecReturnRef] boolValue] ||
        [q[(__bridge id)kSecReturnPersistentRef] boolValue]) return "UNSUPPORTED_REFERENCE";
    id accessible=q[(__bridge id)kSecAttrAccessible];
    if (accessible && ![@[(__bridge id)kSecAttrAccessibleWhenUnlocked,
        (__bridge id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        (__bridge id)kSecAttrAccessibleAfterFirstUnlock,
        (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        (__bridge id)kSecAttrAccessibleAlways,
        (__bridge id)kSecAttrAccessibleAlwaysThisDeviceOnly] containsObject:accessible]) return "UNSUPPORTED_ACCESSIBILITY";
#pragma clang diagnostic pop
    NSMutableSet *allowed=[NSMutableSet setWithArray:attributeKeys()];
    [allowed addObjectsFromArray:@[(__bridge id)kSecReturnData,(__bridge id)kSecReturnAttributes,
        (__bridge id)kSecReturnRef,(__bridge id)kSecReturnPersistentRef,(__bridge id)kSecMatchLimit,
        (__bridge id)kSecAttrSynchronizable,(__bridge id)kSecUseDataProtectionKeychain]];
    for (id key in q) if (![allowed containsObject:key]) return "UNSUPPORTED_QUERY_KEY";
    id limit=q[(__bridge id)kSecMatchLimit];
    if (limit && ![limit isEqual:(__bridge id)kSecMatchLimitOne] &&
        ![limit isEqual:(__bridge id)kSecMatchLimitAll]) return "UNSUPPORTED_MATCH_LIMIT";
    if ([limit isEqual:(__bridge id)kSecMatchLimitAll] && [q[(__bridge id)kSecReturnData] boolValue]) return "UNSUPPORTED_ALL_DATA";
    return [NSPropertyListSerialization propertyList:q isValidForFormat:NSPropertyListBinaryFormat_v1_0] ? NULL : "UNSUPPORTED_PLIST_VALUE";
}
static BOOL supported(NSDictionary *q) { return rejection(q)==NULL; }
static NSString *itemAccount(NSDictionary *q) {
    NSArray *primary = @[q[(__bridge id)kSecClass], canonical(q[(__bridge id)kSecAttrService]),
                        canonical(q[(__bridge id)kSecAttrAccount]), q[(__bridge id)kSecAttrAccessGroup] ?: @""];
    NSData *bytes = [NSPropertyListSerialization dataWithPropertyList:primary
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes.bytes, (CC_LONG)bytes.length, digest);
    NSMutableString *result = [NSMutableString stringWithCapacity:64];
    for (unsigned i=0; i<sizeof(digest); i++) [result appendFormat:@"%02x",digest[i]];
    return result;
}
static NSMutableDictionary *attributes(NSDictionary *q) {
    NSMutableDictionary *a = [NSMutableDictionary dictionary];
    for (id key in attributeKeys()) if (q[key]) a[key]=q[key];
    return a;
}
static BOOL transfer(int fd, void *bytes, size_t length, BOOL writing) {
    size_t offset=0;
    while(offset<length) {
        ssize_t n=writing ? write(fd,(char *)bytes+offset,length-offset) : read(fd,(char *)bytes+offset,length-offset);
        if(n<0 && errno==EINTR)continue;
        if(n<=0)return NO;
        offset+=(size_t)n;
    }
    return YES;
}
static OSStatus broker(NSString *op, NSDictionary *q, NSData *data, NSData *expected, NSData **out) {
    FnMacSessionPublishHome();
    const char *channel=getenv("FNMAC_SESSION_CHANNEL"),*hostPID=getenv("FNMAC_SESSION_HOST_PID");
    if(!channel || strlen(channel)!=12 || strspn(channel,"0123456789abcdef")!=12 || !hostPID)return errSecNotAvailable;
    char *end=NULL;long expectedPID=strtol(hostPID,&end,10);
    if(!end || *end || expectedPID<=0 || expectedPID>INT_MAX)return errSecNotAvailable;
    NSString *path=[NSHomeDirectory() stringByAppendingPathComponent:[@".fm-" stringByAppendingString:@(channel)]];
    struct sockaddr_un address={.sun_family=AF_UNIX,.sun_len=sizeof(struct sockaddr_un)};
    if([path lengthOfBytesUsingEncoding:NSUTF8StringEncoding]>=sizeof(address.sun_path))return errSecNotAvailable;
    strlcpy(address.sun_path,path.fileSystemRepresentation,sizeof(address.sun_path));
    int fd=socket(AF_UNIX,SOCK_STREAM,0);if(fd<0)return errSecNotAvailable;
    fcntl(fd,F_SETFD,FD_CLOEXEC);int yes=1;
    setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,sizeof(yes));
    struct timeval timeout={.tv_sec=180}; // leave time for a real user authorization
    setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof(timeout));
    timeout.tv_sec=5;setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&timeout,sizeof(timeout));
    BOOL connected=NO;
    for(int attempt=0;attempt<100;attempt++) {
        if(connect(fd,(const struct sockaddr *)&address,sizeof(address))==0){connected=YES;break;}
        if(errno!=ENOENT && errno!=ECONNREFUSED && errno!=EINTR)break;
        double remaining=sessionConnectDeadline-sessionMonotonicSeconds();
        if(remaining<=0)break;
        usleep((useconds_t)MIN(50000.0,remaining*1000000.0));
    }
    uid_t uid=0;gid_t gid=0;pid_t peer=0;socklen_t length=sizeof(peer);
    if(!connected || getpeereid(fd,&uid,&gid)!=0 || uid!=getuid() ||
       getsockopt(fd,SOL_LOCAL,LOCAL_PEERPID,&peer,&length)!=0 || peer!=expectedPID) { close(fd);return errSecNotAvailable; }
    NSMutableDictionary *message=[@{@"schema":@1,@"op":op,@"account":itemAccount(q)} mutableCopy];
    if(data)message[@"data"]=data;if(expected)message[@"expected"]=expected;
    NSData *request=[NSPropertyListSerialization dataWithPropertyList:message format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    if(!request || request.length>600*1024){close(fd);return errSecParam;}
    uint32_t size=htonl((uint32_t)request.length);
    BOOL sent=transfer(fd,&size,sizeof(size),YES) && transfer(fd,(void *)request.bytes,request.length,YES);
    if(!sent || !transfer(fd,&size,sizeof(size),NO)){close(fd);return errSecNotAvailable;}
    size=ntohl(size);if(!size || size>300*1024){close(fd);return errSecDecode;}
    NSMutableData *response=[NSMutableData dataWithLength:size];
    BOOL received=transfer(fd,response.mutableBytes,size,NO);close(fd);
    if(!received)return errSecNotAvailable;
    id reply=[NSPropertyListSerialization propertyListWithData:response options:NSPropertyListImmutable format:NULL error:NULL];
    if(![reply isKindOfClass:NSDictionary.class] || ![reply[@"schema"] isEqual:@1] || ![reply[@"status"] isKindOfClass:NSNumber.class])return errSecDecode;
    OSStatus status=[reply[@"status"] intValue];
    if(status==errSecSuccess && out) {
        if(![reply[@"data"] isKindOfClass:NSData.class])return errSecDecode;
        *out=reply[@"data"];
    }
    return status;
}
static OSStatus find(NSDictionary *q, NSData **raw, NSDictionary **a) {
    NSData *data=nil;OSStatus status=broker(@"read",q,nil,nil,&data);
    if(status!=errSecSuccess)return status;
    NSDictionary *envelope=[NSPropertyListSerialization propertyListWithData:data
        options:NSPropertyListImmutable format:nil error:nil];
    if (![envelope isKindOfClass:NSDictionary.class] || ![envelope[@"schema"] isEqual:@1] ||
        ![envelope[@"attributes"] isKindOfClass:NSDictionary.class]) return errSecDecode;
    NSDictionary *stored=envelope[@"attributes"];
    for (id key in attributeKeys()) {
        if ([key isEqual:(__bridge id)kSecValueData]) continue;
        id value=stored[key];
        if (!value && ([key isEqual:(__bridge id)kSecAttrIsNegative] ||
                       [key isEqual:(__bridge id)kSecAttrIsInvisible])) value=@NO;
        id expected=q[key];
        if ([key isEqual:(__bridge id)kSecAttrService] || [key isEqual:(__bridge id)kSecAttrAccount]) {
            expected=canonical(expected);value=canonical(value);
        }
        if (expected && ![expected isEqual:value]) return errSecItemNotFound;
    }
    if (raw) *raw=data;
    if (a) *a=stored;
    return errSecSuccess;
}
static NSData *encode(NSDictionary *a) {
    if (![a[(__bridge id)kSecValueData] isKindOfClass:NSData.class]) return nil;
    NSData *data=[NSPropertyListSerialization dataWithPropertyList:@{@"schema":@1,@"attributes":a}
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    return data.length<=256*1024 ? data : nil;
}
static void result(NSDictionary *q, NSDictionary *a, CFTypeRef *out) {
    if (!out) return;
    *out=NULL;
    BOOL data=[q[(__bridge id)kSecReturnData] boolValue];
    BOOL attrs=[q[(__bridge id)kSecReturnAttributes] boolValue];
    id value=nil;
    if (attrs) {
        NSMutableDictionary *returned=[a mutableCopy];
        if (!data) [returned removeObjectForKey:(__bridge id)kSecValueData];
        value=returned;
    } else if (data) value=a[(__bridge id)kSecValueData];
    if (value && [q[(__bridge id)kSecMatchLimit] isEqual:(__bridge id)kSecMatchLimitAll]) value=@[value];
    if (value) *out=CFBridgingRetain(value);
}
static void record(const char *op, OSStatus status) {
    if (atomic_fetch_add(&messages,1)>=64) return;
    char line[160];int size=snprintf(line,sizeof(line),"FNSESSION: %s status=%d backend=native-launcher-keychain (no credential data logged).\n",op,(int)status);
    if (size<=0 || size>=(int)sizeof(line)) return;
    write(STDERR_FILENO,line,(size_t)size);
    // Optional, bounded diagnostics: operation/status only, never query/value data.
    const char *enabled=getenv("FNMAC_SESSION_DIAGNOSTICS");
    if (enabled && strcmp(enabled,"1")==0) {
        NSString *path=[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/FnMacSession.log"];
        int fd=open(path.fileSystemRepresentation,O_WRONLY|O_CREAT|O_APPEND|O_NOFOLLOW|O_CLOEXEC,0600);
        if (fd>=0) { struct stat s;if (fstat(fd,&s)==0 && S_ISREG(s.st_mode) && s.st_size<65536) write(fd,line,(size_t)size);close(fd); }
    }
}
static BOOL eligible(NSDictionary *q,OSStatus status) {
    const char *why=rejection(q);
    const char *diagnostics=getenv("FNMAC_SESSION_DIAGNOSTICS");
    if (why && diagnostics && strcmp(diagnostics,"1")==0 && host() &&
        [q[(__bridge id)kSecClass] isEqual:(__bridge id)kSecClassGenericPassword]) record(why,status);
    if (!why && diagnostics && strcmp(diagnostics,"1")==0 &&
        ([q[(__bridge id)kSecAttrService] isKindOfClass:NSData.class] ||
         [q[(__bridge id)kSecAttrAccount] isKindOfClass:NSData.class])) record("BINARY_IDENTITY",status);
    return why==NULL;
}
static BOOL fallback(OSStatus status, NSDictionary *q) {
    return (status==errSecMissingEntitlement || status==errSecItemNotFound) && eligible(q,status);
}
static OSStatus add(CFDictionaryRef query, CFTypeRef *out) {
    OSStatus original=SecItemAdd(query,out);
    if (original!=errSecMissingEntitlement || !query) return original;
    @autoreleasepool {
        NSDictionary *q=(__bridge NSDictionary *)query;
        if (!eligible(q,original)) return original;
        NSDictionary *a=attributes(q);NSData *data=encode(a);
        if (!data) return errSecParam;
        pthread_mutex_lock(&lock);
        OSStatus status=broker(@"add",q,data,nil,NULL);
        pthread_mutex_unlock(&lock);
        if (status==errSecSuccess) result(q,a,out);
        record("ADD",status);return status;
    }
}
static OSStatus copy(CFDictionaryRef query, CFTypeRef *out) {
    OSStatus original=SecItemCopyMatching(query,out);
    if (!query) return original;
    @autoreleasepool {
        NSDictionary *q=(__bridge NSDictionary *)query;
        if (!fallback(original,q)) return original;
        NSDictionary *a=nil;
        pthread_mutex_lock(&lock);
        OSStatus status=find(q,NULL,&a);
        if (status==errSecSuccess) result(q,a,out);
        pthread_mutex_unlock(&lock);
        record("READ",status);return status;
    }
}
static OSStatus update(CFDictionaryRef query, CFDictionaryRef changes) {
    OSStatus original=SecItemUpdate(query,changes);
    if (!query || !changes) return original;
    @autoreleasepool {
        NSDictionary *q=(__bridge NSDictionary *)query,*patch=(__bridge NSDictionary *)changes;
        if (!fallback(original,q)) return original;
        // Primary-key changes and protected access rules are not translated.
        NSMutableSet *allowed=[NSMutableSet setWithArray:attributeKeys()];
        [allowed addObjectsFromArray:@[(__bridge id)kSecAttrSynchronizable,(__bridge id)kSecUseDataProtectionKeychain]];
        for (id flag in @[(__bridge id)kSecAttrSynchronizable,(__bridge id)kSecUseDataProtectionKeychain])
            if (patch[flag] && !explicitFalse(patch[flag])) return original;
        NSArray *primary=@[(__bridge id)kSecClass,(__bridge id)kSecAttrService,
            (__bridge id)kSecAttrAccount,(__bridge id)kSecAttrAccessGroup];
        for (id key in patch) if (![allowed containsObject:key]) return original;
        for (id key in primary) if (patch[key] && ![canonical(patch[key]) isEqual:canonical(q[key])]) return original;
        if (![NSPropertyListSerialization propertyList:patch isValidForFormat:NSPropertyListBinaryFormat_v1_0]) return original;
        NSDictionary *stored=nil;NSData *raw=nil;
        pthread_mutex_lock(&lock);
        OSStatus status=find(q,&raw,&stored);
        if (status==errSecSuccess) {
            NSMutableDictionary *a=[stored mutableCopy];[a addEntriesFromDictionary:attributes(patch)];
            NSData *data=supported(a) ? encode(a) : nil;
            status=data ? broker(@"update",q,data,raw,NULL) : errSecParam;
        }
        pthread_mutex_unlock(&lock);
        record("UPDATE",status);return status;
    }
}
static OSStatus removeItem(CFDictionaryRef query) {
    OSStatus original=SecItemDelete(query);
    if (!query) return original;
    @autoreleasepool {
        NSDictionary *q=(__bridge NSDictionary *)query;
        if (!fallback(original,q)) return original;
        NSData *raw=nil;
        pthread_mutex_lock(&lock);
        OSStatus status=find(q,&raw,NULL);
        if (status==errSecSuccess) status=broker(@"delete",q,nil,raw,NULL);
        pthread_mutex_unlock(&lock);
        record("DELETE",status);return status;
    }
}
#define HOOK(replacement,original) \
 __attribute__((used)) static struct { const void *new; const void *old; } hook_##replacement \
 __attribute__((section("__DATA,__interpose")))={(const void *)&replacement,(const void *)&original};
HOOK(add,SecItemAdd)
HOOK(copy,SecItemCopyMatching)
HOOK(update,SecItemUpdate)
HOOK(removeItem,SecItemDelete)

__attribute__((constructor)) static void publishSessionHome(void) { @autoreleasepool {
    sessionConnectDeadline=sessionMonotonicSeconds()+5.0;
    if(host())FnMacSessionPublishHome();
}}
