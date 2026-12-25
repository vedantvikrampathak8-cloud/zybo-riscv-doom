// What the C library needs from an OS: console, heap, and a small RAM file system.
// The WAD appears as a read-only file that points straight at DDR. Files the game
// writes (config, savegames) live in RAM until the board is reset.
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>
#include "hw.h"
#include "platform.h"

#ifdef __PICOLIBC__
#define SYS(n) n
#else
#define SYS(n) _##n         // newlib calls the underscored names
#endif

// ---- console ---------------------------------------------------------------
void uart_init(void)
{
    UART_CR = 0x28;                         // disable rx, tx
    UART_BAUDGEN = 124;                     // 100 MHz / (124 * 7) = 115207
    UART_BAUDDIV = 6;
    UART_MR = 0x20;                         // 8N1
    UART_CR = 0x03;                         // reset FIFOs
    UART_CR = 0x14;                         // enable
}
void uart_putc(char c)
{
    if (c == '\n') uart_putc('\r');
    while (UART_SR & UART_TXFULL) {}
    UART_FIFO = (uint8_t)c;
}
#ifdef __PICOLIBC__
static int con_put(char c, FILE *f) { (void)f; uart_putc(c); return (unsigned char)c; }
static FILE con = FDEV_SETUP_STREAM(con_put, NULL, NULL, _FDEV_SETUP_WRITE);
FILE *const stdin = &con; FILE *const stdout = &con; FILE *const stderr = &con;
#endif

// ---- heap ------------------------------------------------------------------
extern char __heap_start[], __heap_end[];
static char *brk;
void *SYS(sbrk)(ptrdiff_t n)
{
    if (!brk) brk = __heap_start;
    if (brk + n > __heap_end || brk + n < __heap_start) { errno = ENOMEM; return (void *)-1; }
    char *p = brk;
    brk += n;
    return p;
}

// ---- files -----------------------------------------------------------------
typedef struct { char name[64]; uint8_t *data; size_t size, cap; int used, ro; } file_t;
typedef struct { file_t *f; size_t pos; int append; } fd_t;
static file_t files[24];
static fd_t   fds[8];
#define FD0 3

static file_t *find(const char *n)
{
    if (n[0] == '.' && n[1] == '/') n += 2;
    for (int i = 0; i < 24; i++) if (files[i].used && !strcmp(files[i].name, n)) return &files[i];
    return NULL;
}
static file_t *create(const char *n)
{
    if (n[0] == '.' && n[1] == '/') n += 2;
    for (int i = 0; i < 24; i++) if (!files[i].used) {
        memset(&files[i], 0, sizeof files[i]);
        strncpy(files[i].name, n, sizeof files[i].name - 1);
        files[i].used = 1;
        return &files[i];
    }
    return NULL;
}
void fs_add_rom(const char *name, const void *data, size_t size)
{
    file_t *f = create(name);
    if (f) { f->data = (uint8_t *)data; f->size = f->cap = size; f->ro = 1; }
}
int SYS(open)(const char *name, int flags, ...)
{
    file_t *f = find(name);
    int wr = (flags & O_ACCMODE) != O_RDONLY;
    if (!f && !(flags & O_CREAT)) { errno = ENOENT; return -1; }
    if (f && f->ro && wr) { errno = EACCES; return -1; }
    if (!f && !(f = create(name))) { errno = ENOSPC; return -1; }
    if (flags & O_TRUNC) f->size = 0;
    for (int i = 0; i < 8; i++) if (!fds[i].f) {
        fds[i].f = f; fds[i].pos = 0; fds[i].append = !!(flags & O_APPEND);
        return i + FD0;
    }
    errno = EMFILE;
    return -1;
}
static fd_t *get(int fd)
{
    if (fd < FD0 || fd >= FD0 + 8 || !fds[fd - FD0].f) { errno = EBADF; return NULL; }
    return &fds[fd - FD0];
}
int SYS(close)(int fd) { fd_t *d = get(fd); if (!d) return -1; d->f = NULL; return 0; }
ssize_t SYS(read)(int fd, void *buf, size_t n)
{
    fd_t *d = get(fd);
    if (!d) return -1;
    size_t left = d->pos < d->f->size ? d->f->size - d->pos : 0;
    if (n > left) n = left;
    memcpy(buf, d->f->data + d->pos, n);
    d->pos += n;
    return n;
}
ssize_t SYS(write)(int fd, const void *buf, size_t n)
{
    if (fd == 1 || fd == 2) { for (size_t i = 0; i < n; i++) uart_putc(((const char *)buf)[i]); return n; }
    fd_t *d = get(fd);
    if (!d) return -1;
    file_t *f = d->f;
    if (f->ro) { errno = EACCES; return -1; }
    if (d->append) d->pos = f->size;
    if (d->pos + n > f->cap) {
        size_t cap = (d->pos + n) * 2 + 1024;
        uint8_t *p = realloc(f->data, cap);
        if (!p) { errno = ENOSPC; return -1; }
        f->data = p; f->cap = cap;
    }
    if (d->pos > f->size) memset(f->data + f->size, 0, d->pos - f->size);
    memcpy(f->data + d->pos, buf, n);
    d->pos += n;
    if (d->pos > f->size) f->size = d->pos;
    return n;
}
off_t SYS(lseek)(int fd, off_t off, int whence)
{
    fd_t *d = get(fd);
    if (!d) return -1;
    off_t b = whence == SEEK_SET ? 0 : whence == SEEK_CUR ? (off_t)d->pos : (off_t)d->f->size;
    if (b + off < 0) { errno = EINVAL; return -1; }
    return d->pos = b + off;
}
int SYS(unlink)(const char *n)
{
    file_t *f = find(n);
    if (!f || f->ro) { errno = ENOENT; return -1; }
    free(f->data);
    f->used = 0;
    return 0;
}
int remove(const char *n) { return SYS(unlink)(n); }
int rename(const char *a, const char *b)
{
    file_t *f = find(a);
    if (!f || f->ro) { errno = ENOENT; return -1; }
    SYS(unlink)(b);
    memset(f->name, 0, sizeof f->name);
    strncpy(f->name, b, sizeof f->name - 1);
    return 0;
}
int SYS(fstat)(int fd, struct stat *st) { (void)fd; memset(st, 0, sizeof *st); st->st_mode = S_IFCHR; return 0; }
int SYS(isatty)(int fd) { return fd < FD0; }
int SYS(getpid)(void) { return 1; }
int SYS(kill)(int p, int s) { (void)p; (void)s; return -1; }
int mkdir(const char *n, mode_t m) { (void)n; (void)m; return 0; }
int system(const char *c) { (void)c; return -1; }

void _exit(int code)
{
    extern void _start(void);
    printf("exit(%d), restarting\n", code);
    _start();
    for (;;) {}
}
