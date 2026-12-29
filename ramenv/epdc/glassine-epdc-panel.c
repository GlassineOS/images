/* SPDX-License-Identifier: GPL-2.0-or-later */
/* glassine-epdc-panel: the recovery's panel daemon on an i.MX EPDC (docs/recovery.md,
 * "The screen on an i.MX EPDC"). glassine-epdd drives raw panels; here the panel has a
 * controller with a kernel driver (mxc-epdc), so this is all that is needed: it serves
 * glassine-epdd's frame protocol (include/glassine/glassine-epd-proto.h) to
 * glassine-rscreen and hands the pixels to the driver.
 *
 * A whole frame (nrect 0, a new page) drives every pixel with GC16; rectangles (the
 * focus ring moving) drive what changed in them. DONE goes back once the panel has
 * finished, so the client drops input until the person can have seen the page. The
 * driver owns the voltages, takes the temperature from the panel's power chip and
 * reads the waveform when it probes; nothing here touches any of them.
 *
 *   glassine-epdc-panel -c EPD.CONF -s SOCKET [--sim FILE]
 *
 *   --sim   tests: no display; the panel's pixels go to FILE (PGM) after each update,
 *           and each update is printed
 *
 * EPD.CONF: panel_width, panel_height (the panel as the controller has it) and
 * rotation (none, cw, ccw), read as glassine-rscreen reads them.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <stdarg.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>
#include <drm/drm.h>
#include <drm/drm_fourcc.h>
#include <drm/drm_mode.h>
#include <glassine/glassine-epd-proto.h>
#include "mxc-epdc-uapi.h"

#define DONE_MS 4000		/* the client gives up after 5 s */

static int pw = 1448, ph = 1072, rot;	/* the panel; rot 0 none, 1 ccw, 2 cw */
static int SW, SH;			/* the client's surface */
static const char *o_sim;

static int card = -1;
static uint8_t *fb;			/* the panel's pixels, fb_cpp bytes each */
static uint32_t fb_id, gc16;
static size_t fb_pitch;
static int fb_cpp = 1;
static uint64_t cookie;

static void say(const char *f, ...) __attribute__((format(printf, 1, 2)));
static void say(const char *f, ...)
{
	va_list a;
	va_start(a, f);
	fprintf(stderr, "glassine-epdc-panel: ");
	vfprintf(stderr, f, a);
	fprintf(stderr, "\n");
	va_end(a);
}

static void read_conf(const char *path)
{
	FILE *f = fopen(path, "r");
	if (!f) { say("%s: %s", path, strerror(errno)); exit(1); }
	char l[512];
	while (fgets(l, sizeof l, f)) {
		char *v = strchr(l, '=');
		if (*l == '#' || !v) continue;
		*v++ = 0;
		v[strcspn(v, "\r\n#")] = 0;
		for (char *e = v + strlen(v); e > v && (e[-1] == ' ' || e[-1] == '\t');) *--e = 0;
		if (!strcmp(l, "panel_width")) pw = atoi(v);
		else if (!strcmp(l, "panel_height")) ph = atoi(v);
		else if (!strcmp(l, "rotation")) rot = !strcmp(v, "cw") ? 2 : !strcmp(v, "none") ? 0 : 1;
	}
	fclose(f);
}

static int xioctl(int fd, unsigned long req, void *arg)
{
	int r;
	do r = ioctl(fd, req, arg); while (r < 0 && errno == EINTR);
	return r < 0 ? -errno : 0;
}

/* the card of the mxc_epdc driver */
static int find_card(void)
{
	for (int i = 0; i < 8; i++) {
		char p[64], name[32] = "";
		snprintf(p, sizeof p, "/dev/dri/card%d", i);
		int fd = open(p, O_RDWR | O_CLOEXEC | O_NONBLOCK);
		if (fd < 0) continue;
		struct drm_version v = { .name = name, .name_len = sizeof name - 1 };
		if (!xioctl(fd, DRM_IOCTL_VERSION, &v) && !strcmp(name, "mxc_epdc")) return fd;
		close(fd);
	}
	return -1;
}

/* the panel's one mode with a buffer of its size, grey (XRGB8888 from a driver that
 * takes no R8), white; enabling the pipe clears the panel */
static int open_panel(void)
{
	if (o_sim) {
		fb_pitch = (size_t)pw;
		fb = malloc(fb_pitch * ph);
		if (!fb) return -1;
		memset(fb, 0xff, fb_pitch * ph);
		return 0;
	}
	if ((card = find_card()) < 0) { say("no mxc_epdc card"); return -1; }
	if (xioctl(card, DRM_IOCTL_SET_MASTER, NULL)) { say("cannot become the DRM master"); return -1; }
	struct drm_mxc_epdc_query q = { 0 };
	if (xioctl(card, DRM_IOCTL_MXC_EPDC_QUERY, &q) || q.version < 1) { say("the driver has no update interface"); return -1; }
	gc16 = q.waveform_gc16;

	uint32_t crtcs[8], conns[8], encs[8], cencs[8], props[64];
	uint64_t vals[64];
	struct drm_mode_modeinfo modes[8];
	struct drm_mode_card_res res = { 0 };
	if (xioctl(card, DRM_IOCTL_MODE_GETRESOURCES, &res)) return -1;
	if (!res.count_crtcs || !res.count_connectors || res.count_crtcs > 8 || res.count_connectors > 8
	    || res.count_encoders > 8) { say("unexpected display resources"); return -1; }
	res.count_fbs = 0;
	res.crtc_id_ptr = (uintptr_t)crtcs;
	res.connector_id_ptr = (uintptr_t)conns;
	res.encoder_id_ptr = (uintptr_t)encs;
	if (xioctl(card, DRM_IOCTL_MODE_GETRESOURCES, &res)) return -1;
	struct drm_mode_get_connector con = { .connector_id = conns[0] };
	if (xioctl(card, DRM_IOCTL_MODE_GETCONNECTOR, &con)) return -1;
	if (!con.count_modes || con.count_modes > 8 || con.count_props > 64 || con.count_encoders > 8) {
		say("unexpected connector");
		return -1;
	}
	con.modes_ptr = (uintptr_t)modes;
	con.props_ptr = (uintptr_t)props;
	con.prop_values_ptr = (uintptr_t)vals;
	con.encoders_ptr = (uintptr_t)cencs;
	if (xioctl(card, DRM_IOCTL_MODE_GETCONNECTOR, &con)) return -1;
	if (modes[0].hdisplay != pw || modes[0].vdisplay != ph) {
		say("the panel is %ux%u, the adapter says %dx%d", modes[0].hdisplay, modes[0].vdisplay, pw, ph);
		return -1;
	}
	struct drm_mode_create_dumb d;
	for (fb_cpp = 1;; fb_cpp = 4) {
		d = (struct drm_mode_create_dumb){ .width = (uint32_t)pw, .height = (uint32_t)ph, .bpp = (uint32_t)fb_cpp * 8 };
		if (xioctl(card, DRM_IOCTL_MODE_CREATE_DUMB, &d)) { say("no buffer"); return -1; }
		struct drm_mode_fb_cmd2 f = { .width = d.width, .height = d.height,
					      .pixel_format = fb_cpp == 1 ? DRM_FORMAT_R8 : DRM_FORMAT_XRGB8888,
					      .handles = { d.handle }, .pitches = { d.pitch } };
		if (!xioctl(card, DRM_IOCTL_MODE_ADDFB2, &f)) { fb_id = f.fb_id; break; }
		struct drm_mode_destroy_dumb x = { .handle = d.handle };
		xioctl(card, DRM_IOCTL_MODE_DESTROY_DUMB, &x);
		if (fb_cpp == 4) { say("no framebuffer"); return -1; }
	}
	struct drm_mode_map_dumb map = { .handle = d.handle };
	if (xioctl(card, DRM_IOCTL_MODE_MAP_DUMB, &map)) return -1;
	void *p = mmap(NULL, d.size, PROT_READ | PROT_WRITE, MAP_SHARED, card, (off_t)map.offset);
	if (p == MAP_FAILED) return -1;
	fb = p;
	fb_pitch = d.pitch;
	memset(fb, 0xff, d.size);
	struct drm_mode_crtc set = { .crtc_id = crtcs[0], .fb_id = fb_id, .set_connectors_ptr = (uintptr_t)conns,
				     .count_connectors = 1, .mode = modes[0], .mode_valid = 1 };
	if (xioctl(card, DRM_IOCTL_MODE_SETCRTC, &set)) { say("cannot set the mode"); return -1; }
	say("panel %dx%d, %u waveform modes, GC16 is %u", pw, ph, q.num_waveform_modes, gc16);
	return 0;
}

static long now_ms(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec * 1000L + t.tv_nsec / 1000000L;
}

/* one update of the panel rectangle, waited for */
static void update(int x, int y, int w, int h, int full)
{
	if (o_sim) {
		say("update %d %d %d %d %s", x, y, w, h, full ? "full" : "partial");
		FILE *f = fopen(o_sim, "wb");
		if (!f) return;
		fprintf(f, "P5\n%d %d\n255\n", pw, ph);
		fwrite(fb, 1, (size_t)pw * ph, f);
		fclose(f);
		return;
	}
	struct drm_mxc_epdc_submit s = { .cookie = ++cookie, .fb_id = fb_id, .x = (uint32_t)x, .y = (uint32_t)y,
		.width = (uint32_t)w, .height = (uint32_t)h, .waveform_mode = gc16,
		.update_mode = full ? DRM_MXC_EPDC_UPDATE_FULL : DRM_MXC_EPDC_UPDATE_PARTIAL };
	int r = xioctl(card, DRM_IOCTL_MXC_EPDC_SUBMIT, &s);
	if (r) { say("update refused: %s", strerror(-r)); return; }
	for (long end = now_ms() + DONE_MS, left; (left = end - now_ms()) > 0;) {
		struct pollfd p = { card, POLLIN, 0 };
		if (poll(&p, 1, (int)left) <= 0) continue;
		union { char b[16 * sizeof(struct drm_mxc_epdc_event_done)]; struct drm_event e; } u;
		ssize_t n = read(card, u.b, sizeof u.b);
		for (ssize_t o = 0; o + (ssize_t)sizeof(struct drm_event) <= n;) {
			struct drm_event e;
			memcpy(&e, u.b + o, sizeof e);
			if (e.length < sizeof e || o + (ssize_t)e.length > n) break;
			if (e.type == DRM_MXC_EPDC_EVENT_UPDATE_DONE && e.length >= sizeof(struct drm_mxc_epdc_event_done)) {
				struct drm_mxc_epdc_event_done d;
				memcpy(&d, u.b + o, sizeof d);
				if (d.status) say("update failed: %s", strerror(-d.status));
				if (d.cookie == cookie) return;
			}
			o += e.length;
		}
	}
	say("no end of the update after %d ms", DONE_MS);
}

/* the client's rectangle (inside the surface) onto the panel: copied, turned, and the
 * panel rectangle it covers */
static void draw(const uint8_t *src, size_t stride, int rx, int ry, int rw, int rh, int *out)
{
	for (int v = ry; v < ry + rh; v++)
		for (int u = rx; u < rx + rw; u++) {
			/* the inverse of glassine-rscreen's to_surface */
			int x = rot == 1 ? pw - 1 - v : rot == 2 ? v : u;
			int y = rot == 1 ? u : rot == 2 ? ph - 1 - u : v;
			uint8_t g = src[(size_t)v * stride + (size_t)u * 4];	/* XBGR: R = G = B */
			uint8_t *d = fb + (size_t)y * fb_pitch + (size_t)x * fb_cpp;
			for (int k = 0; k < fb_cpp; k++) d[k] = g;
		}
	out[0] = rot == 1 ? pw - ry - rh : rot == 2 ? ry : rx;
	out[1] = rot == 1 ? rx : rot == 2 ? ph - rx - rw : ry;
	out[2] = rot ? rh : rw;
	out[3] = rot ? rw : rh;
}

static void serve(int c)
{
	uint8_t *map = NULL;
	size_t mlen = 0, stride = 0;
	for (;;) {
		struct glassine_epd_msg m = { 0 };
		char cb[CMSG_SPACE(sizeof(int))];
		struct iovec iov = { &m, sizeof m };
		struct msghdr h = { .msg_iov = &iov, .msg_iovlen = 1, .msg_control = cb, .msg_controllen = sizeof cb };
		ssize_t n = recvmsg(c, &h, MSG_CMSG_CLOEXEC);
		if (n < 0 && errno == EINTR) continue;
		if (n <= 0) break;
		int fd = -1;
		for (struct cmsghdr *cm = CMSG_FIRSTHDR(&h); cm; cm = CMSG_NXTHDR(&h, cm))
			if (cm->cmsg_level == SOL_SOCKET && cm->cmsg_type == SCM_RIGHTS) memcpy(&fd, CMSG_DATA(cm), sizeof fd);
		if ((size_t)n < sizeof m) { if (fd >= 0) close(fd); break; }
		if (m.type == GLASSINE_EPD_HELLO) {
			struct glassine_epd_msg r = { .type = GLASSINE_EPD_HELLO, .id = GLASSINE_EPD_PROTO_VERSION };
			send(c, &r, sizeof r, MSG_NOSIGNAL);
			if (m.id != GLASSINE_EPD_PROTO_VERSION) { if (fd >= 0) close(fd); break; }
		} else if (m.type == GLASSINE_EPD_BUF) {
			if (map) { munmap(map, mlen); map = NULL; }
			struct stat st;
			size_t len = (size_t)SW * SH * 4;
			if (fd >= 0 && m.width == (uint32_t)SW && m.height == (uint32_t)SH && m.stride == (uint32_t)SW * 4
			    && !m.offset && !fstat(fd, &st) && st.st_size >= (off_t)len) {
				void *p = mmap(NULL, len, PROT_READ, MAP_SHARED, fd, 0);
				if (p != MAP_FAILED) { map = p; mlen = len; stride = m.stride; }
			} else say("a buffer that isn't the panel's %dx%d: ignored", SW, SH);
		} else if (m.type == GLASSINE_EPD_FRAME) {
			if (map && !m.nrect) {
				int r[4];
				draw(map, stride, 0, 0, SW, SH, r);
				update(0, 0, pw, ph, 1);
			} else if (map && m.nrect <= GLASSINE_EPD_MAXRECT) {
				for (uint32_t k = 0; k < m.nrect; k++) {
					struct glassine_epd_rect q = m.rect[k];
					if (q.x < 0 || q.y < 0 || q.w <= 0 || q.h <= 0 || q.x >= SW || q.y >= SH
					    || q.w > SW - q.x || q.h > SH - q.y) continue;
					int r[4];
					draw(map, stride, q.x, q.y, q.w, q.h, r);
					update(r[0], r[1], r[2], r[3], 0);
				}
			}
			struct glassine_epd_msg d = { .type = GLASSINE_EPD_DONE, .id = m.id, .seq = m.seq };
			send(c, &d, sizeof d, MSG_NOSIGNAL);
		}
		if (fd >= 0) close(fd);
	}
	if (map) munmap(map, mlen);
}

int main(int argc, char **argv)
{
	const char *conf = "/etc/glassine/epd.conf", *sock = "/run/glassine-epd.sock";
	for (int i = 1; i + 1 < argc; i += 2) {
		if (!strcmp(argv[i], "-c")) conf = argv[i + 1];
		else if (!strcmp(argv[i], "-s")) sock = argv[i + 1];
		else if (!strcmp(argv[i], "--sim")) o_sim = argv[i + 1];
		else { say("usage: glassine-epdc-panel [-c EPD.CONF] [-s SOCKET] [--sim FILE]"); return 2; }
	}
	signal(SIGPIPE, SIG_IGN);
	read_conf(conf);
	if (pw < 64 || ph < 64 || pw > 4096 || ph > 4096) { say("panel %dx%d: not a panel", pw, ph); return 1; }
	SW = rot ? ph : pw;
	SH = rot ? pw : ph;
	if (open_panel()) return 1;
	int s = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0);
	struct sockaddr_un a = { .sun_family = AF_UNIX };
	snprintf(a.sun_path, sizeof a.sun_path, "%s", sock);
	unlink(sock);
	if (s < 0 || bind(s, (struct sockaddr *)&a, sizeof a) || listen(s, 1)) { say("%s: %s", sock, strerror(errno)); return 1; }
	for (;;) {
		int c = accept4(s, NULL, NULL, SOCK_CLOEXEC);
		if (c < 0) { if (errno == EINTR || errno == ECONNABORTED) continue; return 1; }
		serve(c);
		close(c);
	}
}
