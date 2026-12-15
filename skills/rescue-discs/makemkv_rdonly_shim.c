#define _GNU_SOURCE
#include <dlfcn.h>
#include <fcntl.h>
#include <stdarg.h>
#include <string.h>
#include <stdio.h>
#include <unistd.h>
static const char *map_path(const char *path, char *buf, size_t n){
    if(!path) return path;
    if(strncmp(path,"/dev/sg",7)==0){
        const char *num = path+7;
        if(num[0] && num[1]==0){ /* sgN -> srN, only if srN exists */
            snprintf(buf,n,"/dev/sr%s",num);
            if(access(buf,F_OK)==0) return buf;
        }
    }
    return path;
}
static int fixflags(const char *p, int flags){
    if(!p) return flags;
    if(strncmp(p,"/dev/sr",7)==0) flags=(flags & ~O_ACCMODE)|O_RDONLY;
    return flags;
}
#define REAL(name) static __typeof__(name) *real_##name=0; if(!real_##name) real_##name=dlsym(RTLD_NEXT,#name)
int open(const char *path, int flags, ...) {
    REAL(open); mode_t mode=0; if(flags & O_CREAT){ va_list ap; va_start(ap,flags); mode=va_arg(ap,int); va_end(ap); }
    char buf[32]; const char *p=map_path(path,buf,sizeof buf); flags=fixflags(p,flags);
    return real_open(p,flags,mode);
}
int open64(const char *path, int flags, ...) {
    REAL(open64); mode_t mode=0; if(flags & O_CREAT){ va_list ap; va_start(ap,flags); mode=va_arg(ap,int); va_end(ap); }
    char buf[32]; const char *p=map_path(path,buf,sizeof buf); flags=fixflags(p,flags);
    return real_open64(p,flags,mode);
}
int openat(int dirfd, const char *path, int flags, ...) {
    REAL(openat); mode_t mode=0; if(flags & O_CREAT){ va_list ap; va_start(ap,flags); mode=va_arg(ap,int); va_end(ap); }
    char buf[32]; const char *p=map_path(path,buf,sizeof buf); flags=fixflags(p,flags);
    return real_openat(dirfd,p,flags,mode);
}
int openat64(int dirfd, const char *path, int flags, ...) {
    REAL(openat64); mode_t mode=0; if(flags & O_CREAT){ va_list ap; va_start(ap,flags); mode=va_arg(ap,int); va_end(ap); }
    char buf[32]; const char *p=map_path(path,buf,sizeof buf); flags=fixflags(p,flags);
    return real_openat64(dirfd,p,flags,mode);
}
