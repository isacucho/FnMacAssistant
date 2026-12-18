#include <stdbool.h>
#include <stdint.h>
typedef struct {
    uintptr_t root, owner;
    bool preferred, locked, eligible;
} FnMacPointerSnapshot;
typedef struct { bool known, capture, frontend; } FnMacPointerEngineState;
FnMacPointerEngineState FnMacPointerObserveLine(FnMacPointerEngineState previous, const char *line, bool rightHeld);
volatile uint8_t *FnMacPointerFlagFromModule(void *module, const char *name);
bool FnMacPointerShouldRefresh(FnMacPointerSnapshot previous, FnMacPointerSnapshot current);
void FnMacUpdatePointerLock(void);
