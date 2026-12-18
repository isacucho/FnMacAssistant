// Portability adapter for the iOS-only os_proc_available_memory query.
// No entitlements are granted; no exit, authentication or integrity functions are hooked.
#include <mach/mach.h>
#include <sys/sysctl.h>
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <stdatomic.h>
extern size_t os_proc_available_memory(void);
static atomic_flag first = ATOMIC_FLAG_INIT;
static size_t catalyst_memory_budget(void) {
 uint64_t physical=0;size_t length=sizeof(physical);
 if(sysctlbyname("hw.memsize",&physical,&length,0,0)!=0)return 0;
 task_vm_info_data_t info={0};mach_msg_type_number_t count=TASK_VM_INFO_COUNT;
 kern_return_t kr=task_info(mach_task_self(),TASK_VM_INFO,(task_info_t)&info,&count);
 if(kr!=KERN_SUCCESS || physical<=info.phys_footprint)return 0;
 uint64_t result=physical-info.phys_footprint;
 if(!atomic_flag_test_and_set(&first))
  dprintf(2,"FNMEM: Catalyst process memory budget estimate: %llu MiB (physical minus process footprint; not a permission grant).\n",(unsigned long long)(result/(1024*1024)));
 return (size_t)result;
}
__attribute__((used)) static struct {const void *replacement;const void *original;}
memory_adapter __attribute__((section("__DATA,__interpose"))) = {
 (const void*)&catalyst_memory_budget,(const void*)&os_proc_available_memory
};
