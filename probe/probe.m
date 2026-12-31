//
//  CtProbe.m — 极简加载探针（纯 C，不依赖 Foundation / UIKit / ObjC 运行期）。
//  目的：区分「dylib 根本没被 ElleKit 加载」与「主 dylib 加载即崩」。
//  constructor 阶段只做一件事：把时间戳写到几个候选文件。
//    - 文件出现  => dylib 已被注入并执行 constructor（加载链路 OK，问题在主 dylib 逻辑）
//    - 文件不出现 => dylib 未被加载（注入匹配 / 架构选择层问题）
//
#include <stdio.h>
#include <time.h>
#include <unistd.h>
#include <string.h>

__attribute__((constructor)) static void ct_probe_init(void) {
    const char *paths[] = {
        "/var/jb/ctprobe.txt",
        "/tmp/ctprobe.txt",
    };
    time_t t = time(NULL);
    char body[256];
    snprintf(body, sizeof(body), "CtProbe loaded at %lld (pid %d)\n",
             (long long)t, (int)getpid());

    for (int i = 0; i < (int)(sizeof(paths) / sizeof(paths[0])); i++) {
        FILE *f = fopen(paths[i], "w");
        if (f) {
            fputs(body, f);
            fclose(f);
        }
    }
}
