//
// CtProbe.xm — Theos 标准流程编译的极简探针（纯 C constructor，写文件）。
// 多候选路径：沙盒 Documents / 沙盒 tmp / 全局 tmp / /var/jb，避免沙盒权限落不到可观测位置。
//
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

__attribute__((constructor)) static void ct_probe_init(void) {
    const char *home = getenv("HOME") ? getenv("HOME") : "";

    char body[320];
    snprintf(body, sizeof(body), "CtProbe theos loaded at %lld (pid %d) HOME=%s\n",
             (long long)time(NULL), (int)getpid(), home);

    char p1[512]; snprintf(p1, sizeof(p1), "%s/Documents/ctprobe.txt", home);
    char p2[512]; snprintf(p2, sizeof(p2), "%s/tmp/ctprobe.txt", home);

    const char *paths[] = { p1, p2, "/tmp/ctprobe.txt", "/var/jb/ctprobe.txt" };
    for (int i = 0; i < (int)(sizeof(paths) / sizeof(paths[0])); i++) {
        FILE *f = fopen(paths[i], "w");
        if (f) { fputs(body, f); fclose(f); }
    }
}
