#include <libproc.h>
#include <dlfcn.h>
#include <unistd.h>

static inline pid_t earshot_parent(pid_t pid) {
    struct proc_bsdinfo info;
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) == sizeof(info) ? info.pbi_ppid : 0;
}
// XPC WebKit helpers may be parented by launchd. Darwin's responsibility
// record identifies their originating application. Older systems can fall
// back to the executable path, bundle identifier and process ancestry.
static inline pid_t earshot_responsible(pid_t pid) {
    typedef pid_t (*lookup)(pid_t);
    lookup f = (lookup)dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid");
    return f ? f(pid) : 0;
}
static inline int earshot_path(pid_t pid, char *out, uint32_t size) {
    return proc_pidpath(pid, out, size);
}
