/* SPDX-License-Identifier: MIT
 * Copyright (c) 2026 No-World
 *
 * RootKit runtime tool for the GPL-2.0 KernelSU LKM. This file is not part
 * of KernelSU; see third_party/kernelsu/NOTICE.
 */
/* modload.c — finit_module 加载器（产物 assets/ml2）
 * 用法: modload <file.ko> [param=value ...]
 *
 * 所有额外参数按顺序用空格拼成一个 uargs 字符串传给 finit_module（内核
 * parse_args 按空格切分模块参数）。只给 argv[2] 时与旧版等价；旧实现只取
 * argv[2] 会把 `... allow_shell=1 force_feature=...` 里的 force_feature 静默丢掉。
 */
#define _GNU_SOURCE
#include <stdio.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>
#include <stdlib.h>
#include <sys/syscall.h>
#include <sys/stat.h>
int main(int argc, char**argv){
    if(argc<2){printf("usage: modload file.ko [param=value ...]\n");return 2;}
    int fd=open(argv[1],O_RDONLY|O_CLOEXEC);
    if(fd<0){printf("open fail errno=%d\n",errno);return 1;}
    char uargs[1024]="";
    size_t used=0;
    for(int i=2;i<argc;i++){
        size_t n=strlen(argv[i]);
        if(used&&used+1<sizeof(uargs)) uargs[used++]=' ';
        if(used+n>=sizeof(uargs)) n=sizeof(uargs)-1-used;
        memcpy(uargs+used,argv[i],n);
        used+=n;
        uargs[used]='\0';
    }
    long r=syscall(SYS_finit_module,fd,uargs,0);
    int e=errno;
    printf("finit ret=%ld errno=%d\n",r,e);
    if(uargs[0]){ printf("(uargs=%s)\n", uargs); }
    if(r!=0){
        struct stat st; fstat(fd,&st);
        void *b=malloc(st.st_size);
        if(b&&pread(fd,b,st.st_size,0)==st.st_size){
            r=syscall(SYS_init_module,b,st.st_size,"");
            printf("init_module ret=%ld errno=%d\n",r,errno);
        }
    }
    return r?1:0;
}
