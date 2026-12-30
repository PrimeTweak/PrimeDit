#import "PDTSwift.h"
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#import <mach/mach.h>

// How Swift says that a class follows a protocol: four numbers, each the distance from itself to
// what it names. The lowest bit of the first one means the protocol is behind one more address.
typedef struct {
    int32_t protocol;
    int32_t type;
    int32_t table;
    uint32_t flags;
} PDTConformance;

// Where a class keeps the description of its Swift type, counted in addresses.
static const NSUInteger kPDTClassDescription = 8;
// In the flags: set when the type is named another way than by its description.
static const uint32_t kPDTOtherNaming = 7 << 3;

static const void *PDTNamedBy(const int32_t *distance) {
    return (const char *)distance + *distance;
}

static const struct mach_header_64 *PDTAppImage(void) {
    for (uint32_t index = 0; index < _dyld_image_count(); index++) {
        const struct mach_header *image = _dyld_get_image_header(index);
        if (image && image->filetype == MH_EXECUTE) return (const struct mach_header_64 *)image;
    }
    return NULL;
}

const void **PDTProtocolTable(Class cls, const char *protocol) {
    const struct mach_header_64 *app = cls ? PDTAppImage() : NULL;
    if (!app) return NULL;
    unsigned long size = 0;
    const int32_t *records = (const int32_t *)getsectiondata(app, "__TEXT", "__swift5_proto", &size);
    const void *description = ((const void *const *)(__bridge const void *)cls)[kPDTClassDescription];
    for (unsigned long index = 0; records && index < size / sizeof(int32_t); index++) {
        const PDTConformance *found = PDTNamedBy(&records[index]);
        if ((found->flags & kPDTOtherNaming) || PDTNamedBy(&found->type) != description) continue;
        const char *named = (const char *)&found->protocol + (found->protocol & ~1);
        if (found->protocol & 1) named = *(const char *const *)named;
        // A protocol's description holds its flags and its module, then its name.
        if (named && strcmp(PDTNamedBy((const int32_t *)named + 2), protocol) == 0)
            return (const void **)PDTNamedBy(&found->table);
    }
    return NULL;
}

static BOOL PDTIsRedditCode(const void *address) {
    Dl_info info;
    return address && dladdr(address, &info) && info.dli_fname &&
           [@(info.dli_fname) hasPrefix:NSBundle.mainBundle.bundlePath];
}

BOOL PDTReplaceInTable(const void **table, NSUInteger method, const void *function, const void **original) {
    // The table starts with its own description.
    if (!table || !PDTIsRedditCode(table[method])) return NO;
    vm_address_t page = (vm_address_t)&table[method] & ~(vm_address_t)(vm_page_size - 1);
    if (vm_protect(mach_task_self(), page, vm_page_size, false, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY)) return NO;
    *original = table[method];
    table[method] = function;
    return YES;
}
