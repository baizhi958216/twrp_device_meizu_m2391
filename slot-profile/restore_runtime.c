// SPDX-License-Identifier: Apache-2.0
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

// Run before the recovery second-stage init. At this point the bootloader's
// full ramdisk overlay exists and /data and logical partitions are unmounted.
static int restore_dir(const char* subdir) {
    char source[PATH_MAX], target[PATH_MAX];
    snprintf(source, sizeof(source), "/m2391-runtime/%s", subdir);
    DIR* dir = opendir(source);
    if (!dir) return -1;
    int result = 0;
    for (;;) {
        errno = 0;
        struct dirent* entry = readdir(dir);
        if (!entry) {
            if (errno != 0) result = -1;
            break;
        }
        if (entry->d_name[0] == '.') continue;
        snprintf(source, sizeof(source), "/m2391-runtime/%s/%s", subdir, entry->d_name);
        snprintf(target, sizeof(target), "/system/%s/%s", subdir, entry->d_name);
        // mkbootfs assigns 0644 to regular files outside /system/bin.
        // Applet symlinks acquire execute permission from their target.
        if (!strcmp(subdir, "bin") && entry->d_type == DT_REG && chmod(source, 0755) != 0) {
            result = -1;
            break;
        }
        if (rename(source, target) != 0) {
            result = -1;
            break;
        }
    }
    closedir(dir);
    return result;
}

int main(int argc, char** argv) {
    (void)argc;
    if (restore_dir("lib64") == 0 && restore_dir("bin") == 0 &&
        chmod("/m2391-runtime/init", 0755) == 0 &&
        rename("/m2391-runtime/init", "/system/bin/init") == 0) {
        execv("/system/bin/init", argv);
    }
    int error = errno;
    int log = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
    if (log >= 0) dprintf(log, "<3>m2391: restoring recovery runtime: %s\n", strerror(error));
    return 1;
}
