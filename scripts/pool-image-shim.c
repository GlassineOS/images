/* SPDX-License-Identifier: GPL-2.0-or-later */
/* LD_PRELOAD for mkfs.btrfs and btrfs, made by scripts/pool-image-container.sh so that
 * a pool image is the same bytes every time (docs/artifacts.md, "Reproducible base"):
 *   - the real-time clock reads SOURCE_DATE_EPOCH (what mkfs.btrfs stamps as the
 *     creation, change and subvolume times of everything it makes);
 *   - stat and its relatives report SOURCE_DATE_EPOCH as every file's access and change
 *     time (mkfs.btrfs --rootdir copies them into the inodes; the change time is when
 *     the source was copied, never the same twice, and can't be set); the modification
 *     time is the file's own;
 *   - nftw visits each directory's entries by name: mkfs.btrfs --rootdir numbers inodes
 *     (and picks which name of a hard-linked file comes first) in visiting order, which
 *     is the directory's order, and that depends on the file system and its history;
 *     this nftw is the one mkfs.btrfs calls: pre-order, no symlink followed (FTW_PHYS);
 *   - uuid_generate gives UUIDs from a counter, seeded by UUID_SEED (the chunk tree's
 *     and the subvolumes' UUIDs, which mkfs.btrfs has no option for).
 * Only these calls change; other clocks and the files' own times are the real ones. */
#define _GNU_SOURCE
#include <dirent.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <stdint.h>
#include <ftw.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <time.h>
#include <sys/syscall.h>
#include <unistd.h>

static time_t sde(void)
{
	const char *s = getenv("SOURCE_DATE_EPOCH");
	return s ? (time_t)strtoll(s, NULL, 10) : 0;
}

time_t time(time_t *t)
{
	time_t v = sde();
	if (t)
		*t = v;
	return v;
}

int gettimeofday(struct timeval *tv, void *tz)
{
	(void)tz;
	if (tv) {
		tv->tv_sec = sde();
		tv->tv_usec = 0;
	}
	return 0;
}

int clock_gettime(clockid_t c, struct timespec *ts)
{
	if (c == CLOCK_REALTIME || c == CLOCK_REALTIME_COARSE) {
		ts->tv_sec = sde();
		ts->tv_nsec = 0;
		return 0;
	}
	return (int)syscall(SYS_clock_gettime, c, ts);
}

static uint64_t mix(uint64_t x)
{
	x += 0x9e3779b97f4a7c15ULL;
	x = (x ^ (x >> 30)) * 0xbf58476d1ce4e5b9ULL;
	x = (x ^ (x >> 27)) * 0x94d049bb133111ebULL;
	return x ^ (x >> 31);
}

void uuid_generate(unsigned char out[16])
{
	static uint64_t st;
	static int init;
	if (!init) {
		const char *s = getenv("UUID_SEED");
		st = 1469598103934665603ULL;
		for (; s && *s; s++)
			st = (st ^ (unsigned char)*s) * 1099511628211ULL;
		init = 1;
	}
	uint64_t a = mix(st++), b = mix(st++);
	memcpy(out, &a, 8);
	memcpy(out + 8, &b, 8);
	out[6] = (out[6] & 0x0f) | 0x40;	/* version 4, variant 1: a UUID like any other */
	out[8] = (out[8] & 0x3f) | 0x80;
}

static void fix(struct stat *st)
{
	st->st_atim.tv_sec = st->st_ctim.tv_sec = sde();
	st->st_atim.tv_nsec = st->st_ctim.tv_nsec = 0;
}

#define FORWARD(name, decl, call) \
int name decl \
{ \
	static int (*real) decl; \
	int r; \
	if (!real) \
		real = dlsym(RTLD_NEXT, #name); \
	r = real call; \
	if (r == 0) \
		fix(st); \
	return r; \
}
FORWARD(stat, (const char *path, struct stat *st), (path, st))
FORWARD(lstat, (const char *path, struct stat *st), (path, st))
FORWARD(fstat, (int fd, struct stat *st), (fd, st))
FORWARD(fstatat, (int fd, const char *path, struct stat *st, int flag), (fd, path, st, flag))

static int cmpname(const void *a, const void *b)
{
	return strcmp(*(char *const *)a, *(char *const *)b);
}

static int walk(const char *path, int base, int level, int (*fn)(const char *, const struct stat *, int, struct FTW *))
{
	struct stat st;
	struct FTW f = { base, level };
	int r, type;

	if (lstat(path, &st) < 0)
		return fn(path, &st, FTW_NS, &f);
	type = S_ISLNK(st.st_mode) ? FTW_SL : S_ISDIR(st.st_mode) ? FTW_D : FTW_F;
	if (type == FTW_D) {
		DIR *d = opendir(path);
		if (!d)
			type = FTW_DNR;
		else
			closedir(d);
	}
	if ((r = fn(path, &st, type, &f)) != 0 || type != FTW_D)
		return r;

	DIR *d = opendir(path);
	struct dirent *e;
	char **names = NULL;
	size_t n = 0, cap = 0, i;
	size_t pl = strlen(path);

	if (!d)
		return -1;
	while ((e = readdir(d))) {
		if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, ".."))
			continue;
		if (n == cap && !(names = realloc(names, (cap = cap ? cap * 2 : 64) * sizeof *names)))
			abort();
		if (!(names[n++] = strdup(e->d_name)))
			abort();
	}
	closedir(d);
	qsort(names, n, sizeof *names, cmpname);
	for (i = 0; i < n && r == 0; i++) {
		size_t l = pl + 1 + strlen(names[i]) + 1;
		char *child = malloc(l);
		if (!child)
			abort();
		snprintf(child, l, "%s%s%s", path, pl && path[pl - 1] == '/' ? "" : "/", names[i]);
		r = walk(child, (int)(pl + (pl && path[pl - 1] == '/' ? 0 : 1)), level + 1, fn);
		free(child);
	}
	for (i = 0; i < n; i++)
		free(names[i]);
	free(names);
	return r;
}

int nftw(const char *path, int (*fn)(const char *, const struct stat *, int, struct FTW *), int fds, int flags)
{
	const char *b = strrchr(path, '/');
	(void)fds;
	if (flags != FTW_PHYS)
		return -1;	/* the only use: mkfs.btrfs's */
	return walk(path, b ? (int)(b - path + 1) : 0, 0, fn);
}
