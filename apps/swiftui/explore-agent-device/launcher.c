// Starts the tested app with a session's arguments and environment, however macOS or agent-device launched it.
// agent-device can't pass either on macOS, and it may launch the app by itself. Without the session's launch file,
// which lies next to the app bundle, this program ends, so the app never opens the user's data.
//
// Each line of the file is an argument, or a variable after a leading '='. The first run of this program starts itself
// again with them. A run that has them already calls the app's code, which a debug build keeps in a library. Changing
// the arguments of a running process isn't enough: the app's frameworks read them earlier, and the app then opens the
// user's data.
#include <dlfcn.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int start_again(char *program, const char *file) {
    FILE *lines = fopen(file, "r");
    if (!lines) return 78;
    char *arguments[64] = {program}, line[4096];
    int count = 1;
    while (count < 63 && fgets(line, sizeof line, lines)) {
        line[strcspn(line, "\n")] = 0;
        if (line[0] == '=') putenv(strdup(line + 1));
        else arguments[count++] = strdup(line);
    }
    fclose(lines);
    if (count < 2 || strcmp(arguments[1], "-tt-ui-testing")) return 78;
    execv(program, arguments);
    return 71;
}

int main(int count, char **arguments) {
    char program[PATH_MAX], real[PATH_MAX], path[PATH_MAX + 64];
    uint32_t size = sizeof program;
    if (_NSGetExecutablePath(program, &size) != 0 || !realpath(program, real)) return 70;
    if (count > 1 && !strcmp(arguments[1], "-tt-ui-testing") && getenv("TT_UI_TEST_DATABASE_PATH")) {
        snprintf(path, sizeof path, "%s.debug.dylib", real);
        void *library = dlopen(path, RTLD_NOW | RTLD_GLOBAL);
        int (*start)(int, char **) = library ? dlsym(library, "__debug_main_executable_dylib_entry_point") : NULL;
        return start ? start(count, arguments) : 71;
    }
    // <folder>/TimeTracker.app/Contents/MacOS/TimeTracker
    for (int level = 0; level < 4; level++) *strrchr(real, '/') = 0;
    snprintf(path, sizeof path, "%s/launch", real);
    return start_again(program, path);
}
