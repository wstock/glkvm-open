// LD_PRELOAD shim that records what a program says to an I2C bus through
// /dev/i2c-N: every ioctl (I2C_SLAVE, I2C_RDWR, I2C_SMBUS) and every plain
// read()/write() on that descriptor, one line each, with a millisecond clock.
// Made to learn the register sequences of the vendor's closed LT86102SXE
// splitter program so that an open one can be written; nothing here is
// specific to it.
//
//   LD_PRELOAD=/tmp/i2ctrace.so I2CTRACE_OUT=/tmp/i2c.log program ...
//
// Line format:
//   <ms> W <addr> <hex bytes>         bytes written to the device
//   <ms> R <addr> <hex bytes>         bytes read from it
//   <ms> S <addr>                     I2C_SLAVE: address for later read/write
//   <ms> ? <request>                  an ioctl this does not decode
// In an I2C_RDWR with several messages, the lines of one transfer follow each
// other and all but the last end with " +".
#define _GNU_SOURCE
#include <dlfcn.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <linux/i2c.h>
#include <linux/i2c-dev.h>

#define MAXFD 1024
static unsigned char is_i2c[MAXFD];
static int slave[MAXFD];
static FILE *out;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

static int (*real_open)(const char *, int, ...);
static int (*real_open64)(const char *, int, ...);
static int (*real_openat)(int, const char *, int, ...);
static int (*real_close)(int);
static int (*real_ioctl)(int, unsigned long, ...);
static ssize_t (*real_read)(int, void *, size_t);
static ssize_t (*real_write)(int, const void *, size_t);

static void init(void) {
	if (real_ioctl) return;
	real_open = dlsym(RTLD_NEXT, "open");
	real_open64 = dlsym(RTLD_NEXT, "open64");
	real_openat = dlsym(RTLD_NEXT, "openat");
	real_close = dlsym(RTLD_NEXT, "close");
	real_read = dlsym(RTLD_NEXT, "read");
	real_write = dlsym(RTLD_NEXT, "write");
	real_ioctl = dlsym(RTLD_NEXT, "ioctl");
	const char *path = getenv("I2CTRACE_OUT");
	int fd = real_open(path ? path : "/tmp/i2ctrace.log", O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
	if (fd >= 0) out = fdopen(fd, "a");
}

static long ms(void) {
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec * 1000L + t.tv_nsec / 1000000L;
}

static void line(char kind, int addr, const uint8_t *buf, size_t len, int more) {
	if (!out) return;
	fprintf(out, "%ld %c %02x", ms(), kind, addr);
	for (size_t i = 0; i < len; i++) fprintf(out, " %02x", buf[i]);
	fputs(more ? " +\n" : "\n", out);
	fflush(out);
}

static void note(int fd, const char *path) {
	if (fd >= 0 && fd < MAXFD && path && !strncmp(path, "/dev/i2c-", 9)) {
		is_i2c[fd] = 1;
		slave[fd] = 0;
		if (out) { fprintf(out, "%ld O %s\n", ms(), path); fflush(out); }
	}
}

#define OPEN_BODY(real, ...) \
	init(); \
	mode_t mode = 0; \
	if (flags & (O_CREAT | O_TMPFILE)) { va_list ap; va_start(ap, flags); mode = va_arg(ap, mode_t); va_end(ap); } \
	int fd = real(__VA_ARGS__, flags, mode); \
	note(fd, path); \
	return fd;

int open(const char *path, int flags, ...) { OPEN_BODY(real_open, path) }
int open64(const char *path, int flags, ...) { OPEN_BODY(real_open64, path) }
int openat(int dirfd, const char *path, int flags, ...) { OPEN_BODY(real_openat, dirfd, path) }

int close(int fd) {
	init();
	if (fd >= 0 && fd < MAXFD) is_i2c[fd] = 0;
	return real_close(fd);
}

ssize_t read(int fd, void *buf, size_t n) {
	init();
	ssize_t r = real_read(fd, buf, n);
	if (fd >= 0 && fd < MAXFD && is_i2c[fd] && r > 0) {
		pthread_mutex_lock(&lock); line('R', slave[fd], buf, (size_t)r, 0); pthread_mutex_unlock(&lock);
	}
	return r;
}

ssize_t write(int fd, const void *buf, size_t n) {
	init();
	ssize_t r = real_write(fd, buf, n);
	if (fd >= 0 && fd < MAXFD && is_i2c[fd]) {
		pthread_mutex_lock(&lock); line(r < 0 ? '!' : 'W', slave[fd], buf, n, 0); pthread_mutex_unlock(&lock);
	}
	return r;
}

int ioctl(int fd, unsigned long req, ...) {
	init();
	va_list ap; va_start(ap, req); void *arg = va_arg(ap, void *); va_end(ap);
	if (fd < 0 || fd >= MAXFD || !is_i2c[fd]) return real_ioctl(fd, req, arg);
	pthread_mutex_lock(&lock);
	int r;
	if (req == I2C_SLAVE || req == I2C_SLAVE_FORCE) {
		r = real_ioctl(fd, req, arg);
		slave[fd] = (int)(long)arg;
		if (out) { fprintf(out, "%ld S %02x\n", ms(), slave[fd]); fflush(out); }
	} else if (req == I2C_RDWR) {
		struct i2c_rdwr_ioctl_data *d = arg;
		// writes are known before the call, reads after it
		r = real_ioctl(fd, req, arg);
		for (unsigned i = 0; d && i < d->nmsgs; i++) {
			struct i2c_msg *m = &d->msgs[i];
			line(r < 0 ? '!' : (m->flags & I2C_M_RD) ? 'R' : 'W', m->addr, m->buf, m->len, i + 1 < d->nmsgs);
		}
	} else if (req == I2C_SMBUS) {
		struct i2c_smbus_ioctl_data *d = arg;
		r = real_ioctl(fd, req, arg);
		if (out && d) {
			fprintf(out, "%ld %c %02x smbus cmd %02x size %u", ms(), r < 0 ? '!' : d->read_write ? 'R' : 'W',
				slave[fd], d->command, d->size);
			if (d->data) for (int i = 0; i < 4; i++) fprintf(out, " %02x", d->data->block[i]);
			fputc('\n', out); fflush(out);
		}
	} else {
		r = real_ioctl(fd, req, arg);
		if (out) { fprintf(out, "%ld ? %lx\n", ms(), req); fflush(out); }
	}
	pthread_mutex_unlock(&lock);
	return r;
}
