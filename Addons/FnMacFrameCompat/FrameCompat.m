#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>
#import "PointerCompat.h"
#include <stdatomic.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

// Temporary 1.6.1–1.6.4 profiles retain unconditional drawable refresh on window events.
// An unchanged window at a periodic chrome check is not a window event.
// Read once before the first UI callback; no per-frame environment lookups.
static BOOL legacyWindowRefresh;

// Catalyst can keep reporting a portrait interfaceOrientation even when its scene
// coordinate space is landscape. Correct that getter in this process only, so the
// existing Unreal resize path receives the orientation matching the actual scene.
static NSInteger (*originalOrientation)(id,SEL);
static NSInteger sceneOrientation(id scene, SEL cmd) {
    NSInteger orientation=originalOrientation(scene,cmd);
    SEL coordinate=sel_registerName("coordinateSpace");
    if([scene respondsToSelector:coordinate]) {
        id space=((id(*)(id,SEL))objc_msgSend)(scene,coordinate);
        if([space respondsToSelector:sel_registerName("bounds")]) {
            CGRect bounds=((CGRect(*)(id,SEL))objc_msgSend)(space,sel_registerName("bounds"));
            if(bounds.size.width>bounds.size.height && bounds.size.height>0 && orientation!=3 && orientation!=4) return 3;
            if(bounds.size.height>bounds.size.width && bounds.size.width>0 && orientation!=1 && orientation!=2) return 1;
        }
    }
    return orientation;
}
static void installOrientationAdapter(void) {
    if(originalOrientation)return;
    Class cls=NSClassFromString(@"UIWindowScene");
    SEL selector=sel_registerName("interfaceOrientation");
    Method method=class_getInstanceMethod(cls,selector);
    if(!method || method_getNumberOfArguments(method)!=2)return;
    char type[16]={0};method_getReturnType(method,type,sizeof(type));
    if(type[0]!='q' && type[0]!='Q')return;
    originalOrientation=(NSInteger(*)(id,SEL))method_getImplementation(method);
    if(!class_addMethod(cls,selector,(IMP)sceneOrientation,method_getTypeEncoding(method)))
        method_setImplementation(method,(IMP)sceneOrientation);
}
// Diagnostic I/O never runs on the game's main/render thread. Bound both the
// queued work and file size, and reject links/special files before writing.
static atomic_uint displayReports;
static dispatch_queue_t displayQueue;
static void displayLog(NSString *message) {
    if (atomic_fetch_add_explicit(&displayReports,1,memory_order_relaxed)>=64) return;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        displayQueue=dispatch_queue_create("local.fnmacinstaller.frame-diagnostics",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_UTILITY,0));
    });
    NSString *line=[message copy];
    dispatch_async(displayQueue,^{ @autoreleasepool {
        NSLog(@"FNDISPLAY %@",line);
        NSString *path=[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/FnMacDisplay.log"];
        NSData *data=[[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
        int fd=open(path.fileSystemRepresentation,O_WRONLY|O_CREAT|O_APPEND|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK,0600);
        if(fd<0)return;
        struct stat info;
        if(fstat(fd,&info)!=0 || !S_ISREG(info.st_mode) || info.st_size<0 ||
           (uint64_t)info.st_size+data.length>65536) {close(fd);return;}
        NSFileHandle *file=[[NSFileHandle alloc]initWithFileDescriptor:fd closeOnDealloc:YES];
        @try {[file writeData:data];} @catch(NSException *e){}
        @try {[file closeFile];} @catch(NSException *e){}
    }});
}
// Cache only successful layout requests for this particular view/layer. This
// does not set a resolution, render scale, frame limit or graphics preference.
@interface FnMacDrawableState:NSObject
@property CGSize size;
@property CGFloat scale;
@property(nonatomic,weak)id layer;
@end
@implementation FnMacDrawableState
@end
static char DrawableStateKey;
static BOOL renderViewLocated;
static NSUInteger rendererStartupAttempts;
static char AspectPendingKey;
static void preserveDrawableAspect(id view) {
    id layer=((id(*)(id,SEL))objc_msgSend)(view,sel_registerName("layer"));
    Class metal=NSClassFromString(@"CAMetalLayer");
    if(!metal || ![layer isKindOfClass:metal])return;
    CALayer *surface=layer;
    CAMetalLayer *swapchain=layer;
    if(swapchain.maximumDrawableCount==3) {
        swapchain.maximumDrawableCount=2;
        displayLog([NSString stringWithFormat:@"Metal drawable count: %lu",(unsigned long)swapchain.maximumDrawableCount]);
    }
    CGColorRef black=CGColorGetConstantColor(kCGColorBlack);
    BOOL gravityChanged=![surface.contentsGravity isEqualToString:kCAGravityResizeAspect];
    BOOL backgroundChanged=!surface.backgroundColor || !CGColorEqualToColor(surface.backgroundColor,black);
    if(!gravityChanged && !backgroundChanged)return;
    [CATransaction begin];[CATransaction setDisableActions:YES];
    if(gravityChanged)surface.contentsGravity=kCAGravityResizeAspect;
    if(backgroundChanged)surface.backgroundColor=black;
    [CATransaction commit];
    CGSize drawable=((CGSize(*)(id,SEL))objc_msgSend)(layer,sel_registerName("drawableSize"));
    displayLog([NSString stringWithFormat:@"aspect fit: surface %.0fx%.0f drawable %.0fx%.0f",surface.bounds.size.width,surface.bounds.size.height,drawable.width,drawable.height]);
}
static void (*originalRenderDimensions)(id,SEL,unsigned int,unsigned int);
static void renderDimensions(id view,SEL cmd,unsigned int width,unsigned int height) {
    originalRenderDimensions(view,cmd,width,height);
    if(NSThread.isMainThread) {preserveDrawableAspect(view);return;}
    @synchronized(view) {
        if(objc_getAssociatedObject(view,&AspectPendingKey))return;
        objc_setAssociatedObject(view,&AspectPendingKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    __weak id weakView=view;
    dispatch_async(dispatch_get_main_queue(),^{
        id live=weakView;if(!live)return;
        @synchronized(live){objc_setAssociatedObject(live,&AspectPendingKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);}
        preserveDrawableAspect(live);
    });
}
static void installDrawableAspectAdapter(void) {
    if(originalRenderDimensions)return;
    Class cls=NSClassFromString(@"FIOSView");SEL selector=sel_registerName("UpdateRenderWidth:andHeight:");
    Method method=class_getInstanceMethod(cls,selector);if(!method || method_getNumberOfArguments(method)!=4)return;
    char result[16]={0},width[16]={0},height[16]={0};method_getReturnType(method,result,sizeof(result));method_getArgumentType(method,2,width,sizeof(width));method_getArgumentType(method,3,height,sizeof(height));
    if(result[0]!='v' || width[0]!='I' || height[0]!='I')return;
    originalRenderDimensions=(void(*)(id,SEL,unsigned int,unsigned int))method_getImplementation(method);
    if(!class_addMethod(cls,selector,(IMP)renderDimensions,method_getTypeEncoding(method)))method_setImplementation(method,(IMP)renderDimensions);
}

static BOOL aspectFitRect(id view,CGRect *bounds,CGRect *fit) {
    Class cls=NSClassFromString(@"FIOSView");
    if(!cls || ![view isKindOfClass:cls] || ![view respondsToSelector:sel_registerName("bounds")] || ![view respondsToSelector:sel_registerName("layer")])return NO;
    id layer=((id(*)(id,SEL))objc_msgSend)(view,sel_registerName("layer"));
    Class metal=NSClassFromString(@"CAMetalLayer");
    if(!metal || ![layer isKindOfClass:metal] || ![((CALayer*)layer).contentsGravity isEqualToString:kCAGravityResizeAspect])return NO;
    CGRect b=((CGRect(*)(id,SEL))objc_msgSend)(view,sel_registerName("bounds"));
    CGSize d=((CGSize(*)(id,SEL))objc_msgSend)(layer,sel_registerName("drawableSize"));
    if(!isfinite(b.size.width) || !isfinite(b.size.height) || !isfinite(d.width) || !isfinite(d.height) || b.size.width<=0 || b.size.height<=0 || d.width<=0 || d.height<=0)return NO;
    CGFloat scale=MIN(b.size.width/d.width,b.size.height/d.height);
    CGRect area=CGRectMake(b.origin.x+(b.size.width-d.width*scale)/2,b.origin.y+(b.size.height-d.height*scale)/2,d.width*scale,d.height*scale);
    if(fabs(area.size.width-b.size.width)<0.5 && fabs(area.size.height-b.size.height)<0.5)return NO;
    *bounds=b;*fit=area;return YES;
}
static atomic_flag inputAspectLogged=ATOMIC_FLAG_INIT;
static CGPoint mapAspectPoint(CGPoint point,id view) {
    CGRect bounds,fit;if(!aspectFitRect(view,&bounds,&fit))return point;
    if(!atomic_flag_test_and_set_explicit(&inputAspectLogged,memory_order_relaxed))displayLog(@"Aspect-fit input coordinates enabled for the game render view.");
    return CGPointMake(bounds.origin.x+(point.x-fit.origin.x)*bounds.size.width/fit.size.width,
                       bounds.origin.y+(point.y-fit.origin.y)*bounds.size.height/fit.size.height);
}
static CGPoint (*originalTouchLocation)(id,SEL,id),(*originalPreviousTouchLocation)(id,SEL,id);
static BOOL (*originalRenderPointInside)(id,SEL,CGPoint,id);
static _Thread_local NSUInteger touchMappingDepth;
static CGPoint mappedTouchLocation(id touch,SEL cmd,id view) {
    BOOL nested=touchMappingDepth++>0;CGPoint point=originalTouchLocation(touch,cmd,view);touchMappingDepth--;
    return nested ? point:mapAspectPoint(point,view);
}
static CGPoint mappedPreviousTouchLocation(id touch,SEL cmd,id view) {
    BOOL nested=touchMappingDepth++>0;CGPoint point=originalPreviousTouchLocation(touch,cmd,view);touchMappingDepth--;
    return nested ? point:mapAspectPoint(point,view);
}
static BOOL renderPointInside(id view,SEL cmd,CGPoint point,id event) {
    CGRect bounds,fit;if(aspectFitRect(view,&bounds,&fit) && !CGRectContainsPoint(fit,point))return NO;
    return originalRenderPointInside(view,cmd,point,event);
}
static void installAspectInputAdapter(void) {
    Class touch=NSClassFromString(@"UITouch");
    for(NSUInteger i=0;i<2;i++) {
        if(i==0 ? originalTouchLocation!=NULL:originalPreviousTouchLocation!=NULL)continue;
        SEL selector=sel_registerName(i==0 ? "locationInView:":"previousLocationInView:");
        Method method=class_getInstanceMethod(touch,selector);if(!method || method_getNumberOfArguments(method)!=3)continue;
        char type[64]={0};method_getReturnType(method,type,sizeof(type));if(strncmp(type,"{CGPoint=",9))continue;
        IMP replacement=i==0 ? (IMP)mappedTouchLocation:(IMP)mappedPreviousTouchLocation;
        if(i==0)originalTouchLocation=(CGPoint(*)(id,SEL,id))method_getImplementation(method);
        else originalPreviousTouchLocation=(CGPoint(*)(id,SEL,id))method_getImplementation(method);
        if(!class_addMethod(touch,selector,replacement,method_getTypeEncoding(method)))method_setImplementation(method,replacement);
    }
    if(originalRenderPointInside)return;
    Class view=NSClassFromString(@"FIOSView");SEL selector=sel_registerName("pointInside:withEvent:");
    Method method=class_getInstanceMethod(view,selector);if(!method || method_getNumberOfArguments(method)!=4)return;
    char type[16]={0};method_getReturnType(method,type,sizeof(type));if(type[0]!='B' && type[0]!='c')return;
    originalRenderPointInside=(BOOL(*)(id,SEL,CGPoint,id))method_getImplementation(method);
    if(!class_addMethod(view,selector,(IMP)renderPointInside,method_getTypeEncoding(method)))method_setImplementation(method,(IMP)renderPointInside);
}
static const void *WindowConfigured = &WindowConfigured;
static char WindowTransitionKey;
static BOOL gameWindow(NSWindow *window) {
    return [window isKindOfClass:NSWindow.class] && ![window isKindOfClass:NSPanel.class] && window.isVisible &&
        window.contentView && window.contentView.bounds.size.width>=300 && window.contentView.bounds.size.height>=250 &&
        window.level==NSNormalWindowLevel && window.alphaValue>0.5 && !window.ignoresMouseEvents;
}
static BOOL windowTransitioning(NSWindow *window) {
    NSNumber *until=objc_getAssociatedObject(window,&WindowTransitionKey);
    return until && until.doubleValue>NSDate.timeIntervalSinceReferenceDate;
}
static BOOL usesScreenGeometry(NSWindow *window) {
    if(window.styleMask & NSWindowStyleMaskFullScreen)return YES;
    NSRect screen=(window.screen ?: NSScreen.mainScreen).frame,frame=window.frame;
    return screen.size.width>0 && screen.size.height>0 &&
        fabs(frame.origin.x-screen.origin.x)<=1 && fabs(frame.origin.y-screen.origin.y)<=1 &&
        fabs(frame.size.width-screen.size.width)<=1 && fabs(frame.size.height-screen.size.height)<=1;
}
static void requestLandscape(void) {
    Class appClass=NSClassFromString(@"UIApplication");
    if (!appClass) return;
    id app=((id(*)(id,SEL))objc_msgSend)(appClass,sel_registerName("sharedApplication"));
    SEL connected=sel_registerName("connectedScenes");
    if (![app respondsToSelector:connected]) return;
    NSSet *scenes=((id(*)(id,SEL))objc_msgSend)(app,connected);
    Class preferencesClass=NSClassFromString(@"UIWindowSceneGeometryPreferencesIOS");
    if (!preferencesClass) return;
    for (id scene in scenes) {
        SEL initializer=sel_registerName("initWithInterfaceOrientations:");
        id prefs=[preferencesClass alloc];
        if (![prefs respondsToSelector:initializer]) continue;
        prefs=((id(*)(id,SEL,NSUInteger))objc_msgSend)(prefs,initializer,(1UL<<3)|(1UL<<4));
        SEL request=sel_registerName("requestGeometryUpdateWithPreferences:errorHandler:");
        if ([scene respondsToSelector:request]) {
            void (^handler)(NSError *)=^(NSError *error) {
                NSLog(@"FNDISPLAY geometry: %@",error.localizedDescription);
            };
            ((void(*)(id,SEL,id,id))objc_msgSend)(scene,request,prefs,handler);
        }
    }
}
// The retargeted iOS renderer does not always rebuild its drawable on a Catalyst resize.
// Ask the game's existing forced-layout entry point to refresh the framebuffer; never
// simulate background/foreground, hide a window, or change authentication/lifecycle state.
static void refreshRenderView(id view, NSUInteger depth, BOOL forceRefresh) {
    if (depth > 24) return;
    Class renderClass=NSClassFromString(@"FIOSView");
    SEL force=sel_registerName("forceLayoutSubviews");
    if(renderClass && [view isKindOfClass:renderClass] && [view respondsToSelector:force]) {
        renderViewLocated=YES;
        Method method=class_getInstanceMethod([view class],force);
        char result[16]={0};method_getReturnType(method,result,sizeof(result));
        if(method_getNumberOfArguments(method)==2 && result[0]=='v') {
            CGRect bounds=((CGRect(*)(id,SEL))objc_msgSend)(view,sel_registerName("bounds"));
            preserveDrawableAspect(view);
            id layer=((id(*)(id,SEL))objc_msgSend)(view,sel_registerName("layer"));
            SEL scaleSelector=sel_registerName("contentsScale"),drawableSelector=sel_registerName("drawableSize");
            CGFloat scale=[layer respondsToSelector:scaleSelector] ? ((CGFloat(*)(id,SEL))objc_msgSend)(layer,scaleSelector) : 1;
            if(!isfinite(scale) || scale<=0)scale=1;
            BOOL invalid=NO;
            if([layer respondsToSelector:drawableSelector]) {
                CGSize drawable=((CGSize(*)(id,SEL))objc_msgSend)(layer,drawableSelector);
                invalid=!isfinite(drawable.width) || !isfinite(drawable.height) || drawable.width<=0 || drawable.height<=0;
            }
            FnMacDrawableState *previous=objc_getAssociatedObject(view,&DrawableStateKey);
            BOOL changed=!previous || previous.layer!=layer || !CGSizeEqualToSize(previous.size,bounds.size) || previous.scale!=scale;
            if(legacyWindowRefresh || forceRefresh || changed || invalid) {
                ((void(*)(id,SEL))objc_msgSend)(view,sel_registerName("setNeedsLayout"));
                ((void(*)(id,SEL))objc_msgSend)(view,sel_registerName("layoutIfNeeded"));
                ((void(*)(id,SEL))objc_msgSend)(view,force);
                bounds=((CGRect(*)(id,SEL))objc_msgSend)(view,sel_registerName("bounds"));
                FnMacDrawableState *state=FnMacDrawableState.new;
                state.size=bounds.size;state.scale=scale;state.layer=layer;
                objc_setAssociatedObject(view,&DrawableStateKey,state,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                CGSize drawable=CGSizeZero;
                if([layer respondsToSelector:drawableSelector])drawable=((CGSize(*)(id,SEL))objc_msgSend)(layer,drawableSelector);
                displayLog([NSString stringWithFormat:@"resize refreshed: view %.0fx%.0f drawable %.0fx%.0f",bounds.size.width,bounds.size.height,drawable.width,drawable.height]);
            }
        }
    }
    SEL children=sel_registerName("subviews");
    if([view respondsToSelector:children])for(id child in ((id(*)(id,SEL))objc_msgSend)(view,children))refreshRenderView(child,depth+1,forceRefresh);
}
static void refreshSceneDrawables(BOOL forceRefresh) {
    installOrientationAdapter();installDrawableAspectAdapter();installAspectInputAdapter();
    Class cls = NSClassFromString(@"UIApplication");
    if (!cls) return;
    id app=((id(*)(id,SEL))objc_msgSend)(cls,sel_registerName("sharedApplication"));
    SEL connected=sel_registerName("connectedScenes");
    if(![app respondsToSelector:connected])return;
    for(id scene in ((id(*)(id,SEL))objc_msgSend)(app,connected)) {
        SEL windows=sel_registerName("windows");
        if([scene respondsToSelector:windows])for(id window in ((id(*)(id,SEL))objc_msgSend)(scene,windows)) refreshRenderView(window,0,forceRefresh);
    }
}
static dispatch_source_t resizeTimer;
static BOOL pendingDrawableForce;
static BOOL finishDrawableTransition;
static BOOL deferredDrawableRefresh;
static __weak NSWindow *transitioningSurface;
static CFTimeInterval surfaceDeadline;
static BOOL shouldDeferDrawableRefresh(void) {
    if(!renderViewLocated)return NO;
    if(transitioningSurface && CACurrentMediaTime()<surfaceDeadline)return YES;
    if(NSApp.active)return NO;
    BOOL found=NO;
    for(NSWindow *window in NSApp.windows) {
        if(!gameWindow(window))continue;
        if(!(window.styleMask & NSWindowStyleMaskFullScreen) || (window.occlusionState & NSWindowOcclusionStateVisible))return NO;
        found=YES;
    }
    return found;
}
static void scheduleDrawableRefresh(BOOL forceRefresh) {
    pendingDrawableForce |= forceRefresh;
    if(!resizeTimer) {
        resizeTimer=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,dispatch_get_main_queue());
        dispatch_source_set_event_handler(resizeTimer,^{
            finishDrawableTransition=NO;
            deferredDrawableRefresh=shouldDeferDrawableRefresh();
            if(deferredDrawableRefresh)return;
            BOOL force=pendingDrawableForce;
            pendingDrawableForce=NO;
            refreshSceneDrawables(force);
        });
        dispatch_activate(resizeTimer);
    }
    dispatch_time_t when=finishDrawableTransition ? DISPATCH_TIME_NOW:dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC);
    dispatch_source_set_timer(resizeTimer,when,DISPATCH_TIME_FOREVER,NSEC_PER_MSEC);
}
static void resumeDrawableRefresh(void) {
    if(!deferredDrawableRefresh || shouldDeferDrawableRefresh())return;
    deferredDrawableRefresh=NO;
    finishDrawableTransition=YES;
    scheduleDrawableRefresh(NO);
}
static void configureApplicationMenu(void) {
    NSMenuItem *applicationItem=NSApp.mainMenu.itemArray.firstObject;
    if(!applicationItem)return;
    if(![applicationItem.title isEqualToString:@"Fortnite"])applicationItem.title=@"Fortnite";
    for(NSMenuItem *item in applicationItem.submenu.itemArray) {
        NSString *title=item.title;
        title=[title stringByReplacingOccurrencesOfString:@"FortniteClient-IOS-Shipping" withString:@"Fortnite"];
        if([title isEqualToString:@"Game"])title=@"Fortnite";
        if(![item.title isEqualToString:title])item.title=title;
    }
}
static void configureWindows(void) {
    installDrawableAspectAdapter();installAspectInputAdapter();
    if(!renderViewLocated && rendererStartupAttempts<20) {
        rendererStartupAttempts++;scheduleDrawableRefresh(NO);
        if(rendererStartupAttempts==3)displayLog([NSString stringWithFormat:@"renderer discovery: application=%@ renderer=%@",NSClassFromString(@"UIApplication")?@"present":@"pending",NSClassFromString(@"FIOSView")?@"present":@"pending"]);
    }
    configureApplicationMenu();
    for (NSWindow *window in [NSApplication sharedApplication].windows) {
        if (!gameWindow(window) || windowTransitioning(window)) continue;
        // Resize increments and aspect ratios are mutually exclusive in AppKit.
        // Clear both frame/content ratio constraints without replacing the delegate.
        // Preserve the scene delegate and all functional window style flags.
        if(!NSEqualSizes(window.resizeIncrements, NSMakeSize(1,1)) || window.aspectRatio.width>0)
            window.resizeIncrements=NSMakeSize(1,1);
        if(!NSEqualSizes(window.contentResizeIncrements, NSMakeSize(1,1)) || window.contentAspectRatio.width>0)
            window.contentResizeIncrements=NSMakeSize(1,1);
        if(objc_getAssociatedObject(window,WindowConfigured))continue;
        objc_setAssociatedObject(window,WindowConfigured,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSRect screen=(window.screen ?: NSScreen.mainScreen).visibleFrame;
        BOOL screenGeometry=usesScreenGeometry(window);
        if(!screenGeometry && !NSIsEmptyRect(screen)) {
            window.contentMinSize=NSMakeSize(480,320);
            NSRect frame=window.frame;
            if(!NSContainsRect(screen,frame)) {
                NSRect fitted=[window constrainFrameRect:frame toScreen:window.screen ?: NSScreen.mainScreen];
                if(!NSIntersectsRect(screen,fitted)) [window center];
                else if(!NSEqualRects(frame,fitted)) [window setFrame:fitted display:YES];
            }
        }
        NSLog(@"FNDISPLAY content %.0fx%.0f; scale %.2f",window.contentView.bounds.size.width,
              window.contentView.bounds.size.height,window.backingScaleFactor);
        requestLandscape();
        scheduleDrawableRefresh(screenGeometry);
    }
}
@protocol FnMacSceneRestrictions <NSObject>
@property(nonatomic) BOOL allowsFullScreen;
@end
@protocol FnMacLaunchScene <NSObject>
@property(nonatomic,readonly) id<FnMacSceneRestrictions> sizeRestrictions;
@end
static __weak id<FnMacLaunchScene> launchScene;
static __weak id<FnMacSceneRestrictions> launchRestrictions;
static BOOL initialSceneSeen;
static id windowInteraction;
static id windowMenu;
static void finishWindowedLaunch(id scene) {
    if(!scene || scene!=launchScene || !NSThread.isMainThread)return;
    id<FnMacSceneRestrictions> limits=launchRestrictions;
    launchScene=nil;launchRestrictions=nil;
    if(windowInteraction)[NSEvent removeMonitor:windowInteraction];
    if(windowMenu)[NSNotificationCenter.defaultCenter removeObserver:windowMenu];
    windowInteraction=nil;windowMenu=nil;
    if(limits && !limits.allowsFullScreen)limits.allowsFullScreen=YES;
    displayLog(@"First scene: native fullscreen available");
}
static void beginWindowedLaunch(id<FnMacLaunchScene> scene) {
    if(initialSceneSeen || ![scene respondsToSelector:@selector(sizeRestrictions)])return;
    id<FnMacSceneRestrictions> limits=scene.sizeRestrictions;
    if(![limits respondsToSelector:@selector(allowsFullScreen)] || ![limits respondsToSelector:@selector(setAllowsFullScreen:)])return;
    initialSceneSeen=YES;
    if(!limits.allowsFullScreen)return;
    launchScene=scene;
    launchRestrictions=limits;
    limits.allowsFullScreen=NO;
    windowInteraction=[NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown|NSEventMaskKeyDown|NSEventMaskRightMouseDown handler:^NSEvent *(NSEvent *event){
        finishWindowedLaunch(launchScene);
        return event;
    }];
    windowMenu=[NSNotificationCenter.defaultCenter addObserverForName:NSMenuDidBeginTrackingNotification object:nil queue:nil usingBlock:^(NSNotification *note){
        finishWindowedLaunch(launchScene);
    }];
    displayLog(@"First scene: windowed presentation");
}
static void observeWindowedLaunch(void) {
    NSNotificationCenter *center=NSNotificationCenter.defaultCenter;
    for(NSString *name in @[@"UISceneWillConnectNotification",@"UISceneDidDisconnectNotification"]) {
        NSString *__unsafe_unretained *symbol=(NSString *__unsafe_unretained *)dlsym(RTLD_DEFAULT,name.UTF8String);
        [center addObserverForName:symbol ? *symbol : name object:nil queue:nil usingBlock:^(NSNotification *note){
            if(!NSThread.isMainThread)return;
            if([name isEqualToString:@"UISceneWillConnectNotification"])beginWindowedLaunch(note.object);
            else finishWindowedLaunch(note.object);
        }];
    }
}
__attribute__((constructor)) static void loadFrameAdapter(void) {
    const char *policy=getenv("FNMAC_WINDOW_REFRESH_POLICY");
    legacyWindowRefresh=policy && (!strcmp(policy,"1.6.1") || !strcmp(policy,"1.6.2") || !strcmp(policy,"1.6.3") || !strcmp(policy,"1.6.4"));
    @autoreleasepool {
        NSProcessInfo.processInfo.processName = @"Fortnite";
        observeWindowedLaunch();
        [NSUserDefaults.standardUserDefaults registerDefaults:@{@"fnmactweak.borderlessWindowEnabled": @NO, @"fnkbm.gfx3.queue": @1}];
        [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidBecomeKeyNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            NSWindow *window=note.object;
            if(!gameWindow(window))return;
            static dispatch_once_t firstPresentation;
            dispatch_once(&firstPresentation,^{
                displayLog([NSString stringWithFormat:@"First game window: fullscreen=%d", (window.styleMask & NSWindowStyleMaskFullScreen)!=0]);
            });
        }];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        installOrientationAdapter();installDrawableAspectAdapter();installAspectInputAdapter();
        for(NSNotificationName name in @[NSWindowDidChangeOcclusionStateNotification,NSApplicationDidBecomeActiveNotification]) {
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){resumeDrawableRefresh();}];
        }
        for(NSNotificationName name in @[NSWindowWillEnterFullScreenNotification,NSWindowWillExitFullScreenNotification]) {
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
                NSWindow *window=note.object;
                if(gameWindow(window)) {
                    transitioningSurface=window;
                    surfaceDeadline=CACurrentMediaTime()+1;
                    objc_setAssociatedObject(window,&WindowTransitionKey,@(NSDate.timeIntervalSinceReferenceDate+10),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    displayLog([note.name isEqualToString:NSWindowWillEnterFullScreenNotification] ? @"Native fullscreen: entering" : @"Native fullscreen: exiting");
                }
            }];
        }
        for(NSNotificationName name in @[NSWindowDidResizeNotification, NSWindowDidEndLiveResizeNotification,
                NSWindowDidChangeBackingPropertiesNotification, NSWindowDidEnterFullScreenNotification,
                NSWindowDidExitFullScreenNotification]) {
            [[NSNotificationCenter defaultCenter] addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *notification) {
                    NSWindow *window=notification.object;
                    if(gameWindow(window)) {
                        BOOL entered=[notification.name isEqualToString:NSWindowDidEnterFullScreenNotification];
                        BOOL exited=[notification.name isEqualToString:NSWindowDidExitFullScreenNotification];
                        if(entered || exited) {
                            if(transitioningSurface==window)transitioningSurface=nil;
                            finishDrawableTransition=YES;
                            objc_setAssociatedObject(window,&WindowTransitionKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                        }
                        // A real backing/fullscreen/final-live-resize transition may
                        // require a refresh even if UIKit reports the old geometry.
                        BOOL force=![notification.name isEqualToString:NSWindowDidResizeNotification];
                        scheduleDrawableRefresh(force);
                    }
                }];
        }
        [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
            resumeDrawableRefresh();
            configureWindows();
        }];
        // Keep the unverified mouse experiment opt-in, not part of this public fix.
        if ([NSProcessInfo.processInfo.environment[@"FNMAC_EXPERIMENTAL_POINTER_LOCK"] isEqualToString:@"1"]) {
            [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer) {
                FnMacUpdatePointerLock();
            }];
        }
    });
}
