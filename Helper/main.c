// fontswaphelper —— root 身份运行（巨魔 persona）
// copy <src> <dst>          覆盖单个字体文件
// copydir <src> <dst>       备份整个字体子目录
// restore <backup> <fonts>  从备份恢复
// touch <path>              建标记文件
// finish                    清键盘缓存 + 重启用户空间
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <spawn.h>
#include <sys/wait.h>
#include <sys/stat.h>

extern char **environ;

static int run(const char *path, char *const argv[]) {
    pid_t pid; int status = 0;
    if (posix_spawn(&pid, path, NULL, NULL, argv, environ) != 0) return -1;
    waitpid(pid, &status, 0);
    return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}

int main(int argc, char *argv[]) {
    if (getuid() != 0) { fprintf(stderr, "must run as root\n"); return 1; }
    if (argc < 2) return 1;

    if (strcmp(argv[1], "copy") == 0 && argc == 4) {
        char *a[] = {"/bin/cp", "-f", argv[2], argv[3], NULL};
        return run("/bin/cp", a);
    }
    if (strcmp(argv[1], "copydir") == 0 && argc == 4) {
        char *mkdir[] = {"/bin/mkdir", "-p", argv[3], NULL};
        run("/bin/mkdir", mkdir);
        char src[1024]; snprintf(src, sizeof(src), "%s/.", argv[2]);
        char *a[] = {"/bin/cp", "-Rf", src, argv[3], NULL};
        return run("/bin/cp", a);
    }
    if (strcmp(argv[1], "restore") == 0 && argc == 4) {
        const char *subs[] = {"Core", "CoreAddition", "CoreUI", "LanguageSupport"};
        for (int i = 0; i < 4; i++) {
            char src[1024], dst[1024];
            snprintf(src, sizeof(src), "%s/%s/.", argv[2], subs[i]);
            snprintf(dst, sizeof(dst), "%s/%s/", argv[3], subs[i]);
            char *a[] = {"/bin/cp", "-Rf", src, dst, NULL};
            run("/bin/cp", a);
        }
        return 0;
    }
    if (strcmp(argv[1], "touch") == 0 && argc == 3) {
        FILE *f = fopen(argv[2], "w");
        if (f) fclose(f);
        return f ? 0 : 1;
    }
    if (strcmp(argv[1], "finish") == 0) {
        char *rm[] = {"/bin/rm", "-rf",
                      "/var/mobile/Library/Caches/com.apple.keyboards", NULL};
        run("/bin/rm", rm);
        // 重启用户空间（字体全局生效必需，普通注销不够）
        char *ld[] = {"/var/jb/usr/bin/ldrestart", NULL};
        if (access(ld[0], X_OK) == 0) return run(ld[0], ld);
        char *lc[] = {"/bin/launchctl", "reboot", "userspace", NULL};
        return run("/bin/launchctl", lc);
    }
    return 1;
}
