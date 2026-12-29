/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Unit test of what the recovery never arms for writing (--write-min-sector,
 * --no-write-part; docs/recovery.md, "What is never written"): parse_ranges, the one way
 * to an armed range, over disks and a /sys/block made up here.
 *   cc -DGLASSINE_RECOVERY -O2 -pthread -o unit-guard ramenv/test/unit-guard.c
 */
#define RAMREAD_NO_MAIN
#ifndef GLASSINE_RECOVERY
#define GLASSINE_RECOVERY
#endif
#include "../glassine-ramread.c"

static int fails;
#define CHECK(c, ...) do { if (c) printf("ok   " __VA_ARGS__); else { printf("FAIL " __VA_ARGS__); fails++; } printf("\n"); } while (0)

static char root[64] = "/tmp/unit-guard.XXXXXX";

static void put(const char *disk, const char *part, const char *what, long v)
{
	char p[256];
	snprintf(p, sizeof p, "%s/%s", root, disk);
	mkdir(p, 0700);
	snprintf(p, sizeof p, "%s/%s/%s", root, disk, part);
	mkdir(p, 0700);
	snprintf(p, sizeof p, "%s/%s/%s/%s", root, disk, part, what);
	FILE *f = fopen(p, "w");
	if (!f) exit(2);
	fprintf(f, "%ld\n", v);
	fclose(f);
}

/* ARM one range of disk 0, in sectors */
static uint16_t arm(long first, long n, char *why)
{
	char t[128];
	struct range rg[MAX_RANGES];
	int got = 0;
	int len = snprintf(t, sizeof t, "range 0 %ld %ld\n", first * 512, n * 512);
	why[0] = 0;
	return parse_ranges(t, (size_t)len, rg, &got, why, 160);
}

static void allowed(long first, long n, const char *what)
{
	char why[160];
	uint16_t st = arm(first, n, why);
	CHECK(st == ST_OK, "%s: sectors %ld+%ld are armed %s", what, first, n, why);
}

static void refused(long first, long n, const char *what)
{
	char why[160];
	uint16_t st = arm(first, n, why);
	CHECK(st == ST_RANGE, "%s: sectors %ld+%ld are refused (%s)", what, first, n, why);
}

int main(void)
{
	if (!mkdtemp(root)) return 2;
	g_sys_block = root;
	g_ndisks = 1;
	snprintf(g_disk[0].name, sizeof g_disk[0].name, "mmcblk0");
	g_disk[0].size = 1000000UL * 512;
	g_disk[0].sector = 512;
	/* made up: two boot partitions, then a system partition */
	put("mmcblk0", "mmcblk0p1", "start", 50000);
	put("mmcblk0", "mmcblk0p1", "size", 1000);
	put("mmcblk0", "mmcblk0p2", "start", 51000);
	put("mmcblk0", "mmcblk0p2", "size", 1000);

	allowed(0, 8, "nothing set");
	allowed(50000, 8, "nothing set");

	g_write_floor = 38912UL * 512;
	refused(0, 8, "floor");
	refused(38904, 8, "floor");
	refused(38904, 16, "floor, straddling");
	allowed(38912, 8, "floor");
	refused(0, 1000000, "floor, the whole disk");

	g_keep_part[0] = 1;
	g_keep_part[1] = 2;
	g_nkeep_part = 2;
	allowed(49992, 8, "up to the first boot partition");
	refused(49992, 16, "into p1");
	refused(50000, 8, "p1's first");
	refused(50992, 16, "p1 into p2");
	refused(51992, 8, "p2's last");
	refused(49000, 5000, "around both");
	refused(38912, 961088, "from the floor to the end");
	allowed(52000, 8, "behind p2");
	allowed(52000, 948000, "behind p2 to the end");

	/* a protected partition that isn't there: nothing is armed */
	g_keep_part[1] = 9;
	refused(52000, 8, "p9 is missing");
	g_keep_part[1] = 2;
	put("mmcblk0", "mmcblk0p2", "size", -1);
	refused(52000, 8, "p2's size can't be read");
	put("mmcblk0", "mmcblk0p2", "size", 1000);
	allowed(52000, 8, "p2's size back");

	/* a disk whose name doesn't end in a digit */
	snprintf(g_disk[0].name, sizeof g_disk[0].name, "vda");
	put("vda", "vda1", "start", 50000);
	put("vda", "vda1", "size", 1000);
	put("vda", "vda2", "start", 51000);
	put("vda", "vda2", "size", 1000);
	refused(51000, 8, "vda2");
	allowed(52000, 8, "vda behind it");

	/* the eMMC's boot areas, as before */
	snprintf(g_disk[0].name, sizeof g_disk[0].name, "mmcblk0boot0");
	refused(52000, 8, "a boot area");

	char cmd[96];
	snprintf(cmd, sizeof cmd, "rm -rf %s", root);
	if (system(cmd)) return 2;
	printf("%s\n", fails ? "unit-guard: FAILED" : "unit-guard: all passed");
	return fails ? 1 : 0;
}
