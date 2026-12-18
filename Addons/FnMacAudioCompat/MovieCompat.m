// Narrow, read-only experiment for three local BrightCalm transition movies.
// Original file operations run first. Only ENOENT can select a bundle fallback.
#import "ProcessScope.h"
#include <mach-o/dyld.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <errno.h>
#include <limits.h>
#include <string.h>
#include <stdlib.h>
#include <unistd.h>

static int movieOpen(const char *,int,...);
static FILE *movieFopen(const char *,const char *);
typedef struct {const void *replacement;const void * volatile original;} MovieInterpose;
// Keep the original address in the interpose tuple, not a rebindable import
// slot. Another module's import rebinding can otherwise form A -> B -> A.
__attribute__((used)) static MovieInterpose movieInterposes[]
 __attribute__((section("__DATA,__interpose")))={
  {(const void*)movieOpen,(const void*)open},
  {(const void*)movieFopen,(const void*)fopen}
 };
static int originalOpen(const char *p,int flags,mode_t mode) {
 return ((int(*)(const char *,int,...))movieInterposes[0].original)(p,flags,mode);
}
static FILE *originalFopen(const char *p,const char *mode) {
 return ((FILE*(*)(const char *,const char *))movieInterposes[1].original)(p,mode);
}

static const char *names[]={"loadingintrowipe.bk2","crloadingscreen_proto.bk2","loadingoutrowipe.bk2"};
static const char *prefixes[]={
 "../../../FortniteGame/Content/Movies/BrightCalm/",
 "../../../FortniteGame/PersistentDownloadDir/InstalledBundles/FortniteCatchAll/FortniteGame/Content/Movies/BrightCalm/",
 "../../../FortniteGame/Saved/Bink/Movies/BrightCalm/"
};
static _Thread_local int busy;
static atomic_uint reports;

// Classify only the three supported basenames before checking directories.
// Unrelated asset/config misses must not format or scan all nine movie paths.
static int movieNameIndex(const char *path) {
 if(!path)return -1;
 const char *base=strrchr(path,'/');base=base?base+1:path;
 for(int i=0;i<3;i++)if(!strcasecmp(base,names[i]))return i;
 return -1;
}
static int movieIndex(const char *path) {
 int index=movieNameIndex(path);if(index<0)return -1;
 const char *base=strrchr(path,'/');base=base?base+1:path;
 size_t directory=(size_t)(base-path);
 for(size_t p=0;p<sizeof(prefixes)/sizeof(*prefixes);p++) {
  size_t n=strlen(prefixes[p]);
  if(directory==n && !strncasecmp(path,prefixes[p],n))return index;
 }
 if(path[0]=='/' && !strstr(path,"/../") && !strstr(path,"/./")) {
  static const char *tails[]={
   "/fortnitegame/content/movies/brightcalm/",
   "/fortnitegame/persistentdownloaddir/installedbundles/fortnitecatchall/fortnitegame/content/movies/brightcalm/",
   "/fortnitegame/saved/bink/movies/brightcalm/"
  };
  for(size_t t=0;t<sizeof(tails)/sizeof(*tails);t++) {
   size_t n=strlen(tails[t]);
   if(directory>=n && !strncasecmp(base-n,tails[t],n))return index;
  }
 }
 return -1;
}
static atomic_bool movieDiagnostics;
static atomic_bool movieFallbackDisabled;
__attribute__((constructor)) static void configureMovieDiagnostics(void) {
 const char *profile=getenv("FNMAC_CONTINUE_RUN");
 atomic_store(&movieFallbackDisabled,profile && !strcmp(profile,"0"));
 const char *flag=getenv("FNMAC_MOVIE_DIAGNOSTICS");
 atomic_store(&movieDiagnostics,flag && !strcmp(flag,"1"));
}
static int fallback(const char *path,char out[PATH_MAX],int *index) {
 int i=movieIndex(path);
 if(i<0 || busy)return 0;
 busy=1;
 BOOL allowed=FnMacIsCompatibilityProcess();
 if(!allowed){busy=0;return 0;}
 char exe[PATH_MAX];uint32_t size=sizeof(exe);
 if(_NSGetExecutablePath(exe,&size)){busy=0;return 0;}
 char *slash=strrchr(exe,'/');
 if(!slash){busy=0;return 0;}
 *slash=0;
 int n=snprintf(out,PATH_MAX,"%s/cookeddata/fortnitegame/content/movies/brightcalm/%s",exe,names[i]);
 busy=0;
 if(n<0 || n>=PATH_MAX)return 0;
 *index=i;return 1;
}
static void writeReport(int index,const char *operation,int ok,int error,int recognized) {
 if(!atomic_load_explicit(&movieDiagnostics,memory_order_relaxed))return;
 int saved=errno;
 if(atomic_fetch_add(&reports,1)<64) {
  // No account identifiers, tokens, arbitrary paths or file contents.
  @autoreleasepool {
   NSString *home=NSHomeDirectory();
   NSString *path=[home stringByAppendingPathComponent:@"Documents/FnMacMoviePath.log"];
   FILE *f=originalFopen(path.fileSystemRepresentation,"a");
   if(f){fprintf(f,"MOVIE_PATH %s %s %s errno=%d recognized=%d\n",operation,names[index],ok?"OPENED":"FAILED",ok?0:error,recognized);fclose(f);}
  }
 }
 errno=saved;
}
static void traceOriginal(const char *path,const char *api,int ok,int error) {
 if(!path || busy || !atomic_load_explicit(&movieDiagnostics,memory_order_relaxed) || atomic_load_explicit(&reports,memory_order_relaxed)>=64)return;
 const char *base=strrchr(path,'/');base=base?base+1:path;
 int i=-1;for(int n=0;n<3;n++)if(!strcasecmp(base,names[n])){i=n;break;}
 if(i<0)return;
 int saved=errno;busy=1;
 if(FnMacIsCompatibilityProcess())writeReport(i,api,ok,error,movieIndex(path)>=0);
 busy=0;errno=saved;
}
static int readFlags(int flags) {
 return (flags&O_ACCMODE)==O_RDONLY && !(flags&(O_CREAT|O_TRUNC|O_APPEND|O_EVTONLY|O_DIRECTORY));
}
static int movieOpen(const char *path,int flags,...) {
 mode_t mode=0;
 if(flags&O_CREAT){va_list ap;va_start(ap,flags);mode=(mode_t)va_arg(ap,int);va_end(ap);}
 int fd=originalOpen(path,flags,mode),saved=errno;
 if(atomic_load_explicit(&movieFallbackDisabled,memory_order_relaxed))return fd;
 if(saved!=EFAULT && atomic_load_explicit(&movieDiagnostics,memory_order_relaxed))traceOriginal(path,"open-original",fd>=0,saved);
 if(fd>=0 || saved!=ENOENT || !readFlags(flags))return fd;
 if(movieNameIndex(path)<0){errno=saved;return fd;}
 char mapped[PATH_MAX];int i;
 if(!fallback(path,mapped,&i)){errno=saved;return fd;}
 int replacement=originalOpen(mapped,flags|O_NOFOLLOW,0);
 writeReport(i,"open-bundle-fallback",replacement>=0,errno,1);
 if(replacement>=0)return replacement;
 errno=saved;return fd;
}
static int readMode(const char *mode) {
 return mode && (!strcmp(mode,"r") || !strcmp(mode,"rb"));
}
static FILE *movieFopen(const char *path,const char *mode) {
 FILE *f=originalFopen(path,mode);int saved=errno;
 if(atomic_load_explicit(&movieFallbackDisabled,memory_order_relaxed))return f;
 if(saved!=EFAULT && atomic_load_explicit(&movieDiagnostics,memory_order_relaxed))traceOriginal(path,"fopen-original",f!=NULL,saved);
 if(f || saved!=ENOENT || !readMode(mode))return f;
 if(movieNameIndex(path)<0){errno=saved;return f;}
 char mapped[PATH_MAX];int i;
 if(!fallback(path,mapped,&i)){errno=saved;return f;}
 int fd=originalOpen(mapped,O_RDONLY|O_NOFOLLOW,0);
 FILE *replacement=fd<0?NULL:fdopen(fd,mode);
 if(fd>=0 && !replacement)close(fd);
 writeReport(i,"fopen-bundle-fallback",replacement!=NULL,errno,1);
 if(replacement)return replacement;
 errno=saved;return f;
}
