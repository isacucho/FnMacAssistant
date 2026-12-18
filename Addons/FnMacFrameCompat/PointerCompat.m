#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "PointerCompat.h"
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <time.h>
#include <string.h>

static FnMacPointerEngineState target(FnMacPointerEngineState p,bool capture) {
    p.known=true;p.capture=capture && !p.frontend;return p;
}
FnMacPointerEngineState FnMacPointerObserveLine(FnMacPointerEngineState p,const char *line,bool rightHeld) {
    const char *value=NULL;
    if(strstr(line,"]LogLoad: LoadMap:") || strstr(line,"]LogWorld: Bringing World ")) {
        p.frontend=strstr(line,"/Game/Maps/Frontend")!=NULL;
        p.known=p.frontend;p.capture=false;return p;
    }
    if(strstr(line,"]LogUIActionRouter: Display:") && (value=strstr(line,"New (ECommonInputMode::"))) {
        value+=strlen("New (ECommonInputMode::");
        if(!strncmp(value,"Game)",5))return target(p,true);
        if(!strncmp(value,"Menu)",5))return target(p,false);
        if(!strncmp(value,"All)",4) && !rightHeld)return target(p,false);
    }
    if(strstr(line,"]LogViewport: Display:")) {
        if(strstr(line,"Viewport MouseCaptureMode Changed,") && (value=strstr(line," -> "))) {
            value+=4;
            if(!strncmp(value,"CapturePermanently",18))return target(p,true);
            if(!strncmp(value,"NoCapture",9))return target(p,false);
            if(!strncmp(value,"CaptureDuring",13) && !rightHeld)return target(p,false);
        }
        if(strstr(line,"Player bShowMouseCursor Changed,")) {
            if(strstr(line," -> False"))return target(p,true);
            if(strstr(line," -> True") && !rightHeld)return target(p,false);
        }
    }
    return p;
}

bool FnMacPointerShouldRefresh(FnMacPointerSnapshot p, FnMacPointerSnapshot c) {
    if (!c.eligible || !c.root || !c.owner || (c.preferred && c.locked)) return false;
    bool changed=p.root!=c.root || p.owner!=c.owner || p.preferred!=c.preferred || !p.eligible;
    return changed && (c.preferred || c.locked);
}
static FnMacPointerSnapshot previous;
static unsigned records;
static FnMacPointerEngineState engine;
static bool pending, managed;
static volatile uint8_t *kbmLocked,*kbmPopup;
static struct timespec started;
__attribute__((constructor)) static void pointerStart(void) { clock_gettime(CLOCK_REALTIME,&started); }
static void pointerRecord(NSString *message) {
    const char *flag=getenv("FNMAC_SESSION_DIAGNOSTICS");
    if (!flag || strcmp(flag,"1") || records++>=100) return;
    NSData *d=[[@"FNPTR: " stringByAppendingString:[message stringByAppendingString:@"\n"]] dataUsingEncoding:NSUTF8StringEncoding];
    NSString *path=[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/FnMacPointer.log"];
    int fd=open(path.fileSystemRepresentation,O_WRONLY|O_CREAT|O_APPEND|O_NOFOLLOW|O_CLOEXEC,0600);
    if(fd>=0){struct stat s;if(fstat(fd,&s)==0 && S_ISREG(s.st_mode) && s.st_size<32768)write(fd,d.bytes,d.length);close(fd);}
}
static id get(id object,const char *selector) {
    SEL s=sel_registerName(selector);
    return [object respondsToSelector:s] ? ((id(*)(id,SEL))objc_msgSend)(object,s) : nil;
}
static BOOL boolean(id object,const char *selector) {
    SEL s=sel_registerName(selector);
    return [object respondsToSelector:s] && ((BOOL(*)(id,SEL))objc_msgSend)(object,s);
}
volatile uint8_t *FnMacPointerFlagFromModule(void *module,const char *name) {
    // Resolve only the existing input module's two Boolean exports, not a
    // process-wide symbol or an instruction address. Never change page rights.
    if(!module || !name || (strcmp(name,"isMouseLocked") && strcmp(name,"isPopupVisible")))return NULL;
    void *symbol=dlsym(module,name);if(!symbol)return NULL;
    mach_vm_address_t address=(mach_vm_address_t)symbol,start=address;
    mach_vm_size_t length=0;vm_region_basic_info_data_64_t info={0};
    mach_msg_type_number_t count=VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object=MACH_PORT_NULL;
    kern_return_t result=mach_vm_region(mach_task_self(),&start,&length,VM_REGION_BASIC_INFO_64,(vm_region_info_t)&info,&count,&object);
    if(object!=MACH_PORT_NULL)mach_port_deallocate(mach_task_self(),object);
    if(result!=KERN_SUCCESS || address<start || address-start>=length ||
       !(info.protection&VM_PROT_READ) || !(info.protection&VM_PROT_WRITE))return NULL;
    volatile uint8_t *flag=symbol;
    return *flag<=1 ? flag : NULL;
}
static volatile uint8_t *kbmFlag(const char *name) {
    static void *module;
    if(!module) {
        uint32_t length=0;_NSGetExecutablePath(NULL,&length);
        if(!length || length>65536)return NULL;
        char *buffer=calloc(1,length);if(!buffer)return NULL;
        if(_NSGetExecutablePath(buffer,&length)!=0){free(buffer);return NULL;}
        NSString *path=[NSFileManager.defaultManager stringWithFileSystemRepresentation:buffer length:strlen(buffer)];free(buffer);
        if(!path.length)return NULL;
        NSString *frameworks=[path.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"Frameworks"];
        for(NSString *name in @[@"FnMacTweak-KBM.dylib",@"FnMacTweak.dylib"]) {
            // NOLOAD: no extra library or initializer is executed by this lookup.
            module=dlopen([frameworks stringByAppendingPathComponent:name].fileSystemRepresentation,RTLD_LAZY|RTLD_NOLOAD);
            if(module)break;
        }
    }
    return FnMacPointerFlagFromModule(module,name);
}
static Class preferenceClass;
static BOOL (*originalPreference)(id,SEL);
static BOOL linkedPreference(id object,SEL selector) {
    if(managed && engine.known && kbmLocked && *kbmLocked<=1)
        return !engine.frontend && *kbmLocked!=0;
    return originalPreference ? originalPreference(object,selector) : NO;
}
static void repairPreferenceIfNeeded(id root) {
    if(preferenceClass || !managed || !engine.known || !kbmLocked || *kbmLocked>1)return;
    Class gameClass=NSClassFromString(@"IOSViewController");
    if(!gameClass || ![root isKindOfClass:gameClass] || boolean(root,"prefersPointerLocked")==(*kbmLocked!=0))return;
    Class cls=object_getClass(root);SEL selector=sel_registerName("prefersPointerLocked");
    Method method=class_getInstanceMethod(cls,selector);char type[16]={0};
    if(!method || method_getNumberOfArguments(method)!=2)return;
    method_getReturnType(method,type,sizeof(type));
    if(type[0]!='B' && type[0]!='c')return;
    originalPreference=(BOOL(*)(id,SEL))method_getImplementation(method);
    // Add/replace only this game-controller class, never its UIKit base class.
    class_replaceMethod(cls,selector,(IMP)linkedPreference,method_getTypeEncoding(method));
    preferenceClass=cls;
    pointerRecord(@"Connected the game controller's pointer preference to KBM capture state.");
}
static bool recentLine(const char *line) {
    int y,m,d,h,n,s,ms;
    if(sscanf(line,"[%d.%d.%d-%d.%d.%d:%d]",&y,&m,&d,&h,&n,&s,&ms)!=7)return false;
    if(y<2020 || m<1 || m>12 || d<1 || d>31 || h<0 || h>23 || n<0 || n>59 || s<0 || s>60 || ms<0 || ms>999)return false;
    struct tm t={.tm_year=y-1900,.tm_mon=m-1,.tm_mday=d,.tm_hour=h,.tm_min=n,.tm_sec=s};
    double stamp=(double)timegm(&t)+ms/1000.0;
    return stamp>=started.tv_sec+started.tv_nsec/1e9-1.0 && stamp<=time(NULL)+5.0;
}
static void observeEngineLog(void) {
    static int fd=-1;static off_t offset;static NSMutableData *partial;
    NSString *path=[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/FortniteGame/Saved/Logs/FortniteGame.log"];
    struct stat pathInfo={0},info={0};
    if(lstat(path.fileSystemRepresentation,&pathInfo)!=0 || !S_ISREG(pathInfo.st_mode))return;
    if(fd>=0 && (fstat(fd,&info)!=0 || info.st_ino!=pathInfo.st_ino || info.st_dev!=pathInfo.st_dev)) {close(fd);fd=-1;}
    if(fd<0) {
        fd=open(path.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW|O_CLOEXEC);offset=0;partial=[NSMutableData data];
        if(fd<0)return;
        if(engine.known){engine=(FnMacPointerEngineState){0};pending=true;}
    }
    if(pathInfo.st_size<offset){offset=0;[partial setLength:0];engine=(FnMacPointerEngineState){0};pending=true;}
    const size_t limit=256*1024;
    if(pathInfo.st_size-offset>(off_t)limit){offset=pathInfo.st_size-limit;[partial setLength:0];}
    uint8_t *buffer=malloc(limit);if(!buffer)return;
    ssize_t count=pread(fd,buffer,limit,offset);
    if(count<=0){free(buffer);return;}
    offset+=count;[partial appendBytes:buffer length:(NSUInteger)count];free(buffer);
    const uint8_t *bytes=partial.bytes;size_t consumed=0;
    bool rightHeld=(NSEvent.pressedMouseButtons & (1UL<<1))!=0;
    for(size_t i=0;i<partial.length;i++)if(bytes[i]=='\n') {
        size_t length=i-consumed;
        if(length>0 && length<4096) {
            char line[4096];memcpy(line,bytes+consumed,length);line[length]=0;
            if((strstr(line,"]LogUIActionRouter: Display:") || strstr(line,"]LogViewport: Display:") || strstr(line,"]LogLoad: LoadMap:") || strstr(line,"]LogWorld: Bringing World ")) && recentLine(line)) {
                FnMacPointerEngineState next=FnMacPointerObserveLine(engine,line,rightHeld);
                if(next.known!=engine.known || next.capture!=engine.capture || next.frontend!=engine.frontend){engine=next;pending=true;pointerRecord(engine.capture?@"Engine requests gameplay capture.":@"Engine requests UI cursor.");}
            }
        }
        consumed=i+1;
    }
    if(consumed)[partial replaceBytesInRange:NSMakeRange(0,consumed) withBytes:NULL length:0];
    if(partial.length>4096)[partial setLength:0];
}
void FnMacUpdatePointerLock(void) {
    // Respect UIKit's requested preference and the OS foreground/click policy.
    // Never warp/hide the cursor, synthesize keys or force an inactive window.
    if(!NSThread.isMainThread)return;
    id app=get(NSClassFromString(@"UIApplication"),"sharedApplication");
    if(!app)return;
    observeEngineLog();
    static unsigned lookupTick;static bool reportedMissing;
    if(!kbmLocked && lookupTick++%20==0) {
        kbmLocked=kbmFlag("isMouseLocked");kbmPopup=kbmFlag("isPopupVisible");
        if(kbmLocked){pointerRecord(@"Resolved KBM writable capture-state export.");reportedMissing=false;}
        else if(!reportedMissing){pointerRecord(@"KBM capture-state export unavailable; no state changed.");reportedMissing=true;}
    }
    if(kbmLocked && *kbmLocked<=1 && managed && (!NSApp.isActive || !NSApp.keyWindow || [NSApp.keyWindow isKindOfClass:NSPanel.class] || NSApp.modalWindow!=nil) && *kbmLocked) {
        *kbmLocked=0;pending=true;
        pointerRecord(@"Released KBM capture while the game is inactive.");
    }
    for(id scene in get(app,"connectedScenes")) {
        id state=get(scene,"pointerLockState");
        if(!state)continue;
        for(id window in get(scene,"windows")) {
            if(!boolean(window,"isKeyWindow"))continue;
            id root=get(window,"rootViewController"),owner=root;
            for(unsigned i=0;i<16;i++) {
                id next=get(owner,"presentedViewController")?:get(owner,"childViewControllerForPointerLock");
                if(!next || next==owner)break;owner=next;
            }
            SEL activation=sel_registerName("activationState");
            BOOL active=[scene respondsToSelector:activation] && ((NSInteger(*)(id,SEL))objc_msgSend)(scene,activation)==0;
            FnMacPointerSnapshot current={(uintptr_t)(__bridge void*)root,(uintptr_t)(__bridge void*)owner,
                boolean(owner,"prefersPointerLocked"),boolean(state,"isLocked"),active && NSApp.isActive && NSApp.keyWindow!=nil && ![NSApp.keyWindow isKindOfClass:NSPanel.class] && NSApp.modalWindow==nil};
            if(kbmLocked && *kbmLocked<=1) {
                if(!current.eligible && managed && *kbmLocked) {
                    *kbmLocked=0;pending=true;
                    pointerRecord(@"Released KBM capture while the game is inactive.");
                } else if(current.eligible && pending && engine.known && (!engine.capture || ((!kbmPopup || !*kbmPopup) && !get(root,"presentedViewController")))) {
                    *kbmLocked=engine.capture?1:0;pending=false;managed=true;
                    pointerRecord(engine.capture?@"Applied KBM gameplay capture preference.":@"Applied KBM UI cursor preference.");
                }
                current.preferred=boolean(owner,"prefersPointerLocked");
            }
            repairPreferenceIfNeeded(root);
            current.preferred=boolean(owner,"prefersPointerLocked");
            BOOL changed=previous.root!=current.root || previous.owner!=current.owner || previous.preferred!=current.preferred || previous.locked!=current.locked || previous.eligible!=current.eligible;
            if(changed)pointerRecord([NSString stringWithFormat:@"root=%@ owner=%@ prefers=%d locked=%d eligible=%d",NSStringFromClass([root class]),NSStringFromClass([owner class]),current.preferred,current.locked,current.eligible]);
            if(FnMacPointerShouldRefresh(previous,current)) {
                SEL update=sel_registerName("setNeedsUpdateOfPrefersPointerLocked");
                if([root respondsToSelector:update])((void(*)(id,SEL))objc_msgSend)(root,update);
                if(owner!=root && [owner respondsToSelector:update])((void(*)(id,SEL))objc_msgSend)(owner,update);
                pointerRecord(@"Requested preference refresh; UIKit determines the resulting lock.");
            }
            previous=current;return;
        }
    }
    previous.eligible=false;
}
