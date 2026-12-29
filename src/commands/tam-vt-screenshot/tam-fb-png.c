/* tam-fb-png: capture a Linux framebuffer (/dev/fb0) to an opaque RGB PNG on stdout.
 * Replaces ffmpeg for tam-vt-screenshot; links only against libpng and libc.
 * GPL-3.0-or-later.
 */
#define _POSIX_C_SOURCE 200809L

#include <errno.h>
#include <fcntl.h>
#include <linux/fb.h>
#include <png.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

struct fb_layout {
	uint32_t width;
	uint32_t height;
	uint32_t bpp;
	uint32_t line_length;
	uint32_t xoffset;
	uint32_t yoffset;
	struct fb_bitfield red;
	struct fb_bitfield green;
	struct fb_bitfield blue;
};

static uint8_t extract_channel(uint32_t pixel, struct fb_bitfield bf)
{
	if (bf.length == 0 || bf.length > 16 || bf.offset >= 32)
		return 0;
	uint32_t mask = (1u << bf.length) - 1u;
	uint32_t val = (pixel >> bf.offset) & mask;
	if (bf.length == 8)
		return (uint8_t)val;
	return (uint8_t)((val * 255u + mask / 2u) / mask);
}

static int read_full(int fd, uint8_t *buf, size_t len)
{
	size_t done = 0;
	while (done < len) {
		ssize_t n = read(fd, buf + done, len - done);
		if (n < 0) {
			if (errno == EINTR)
				continue;
			return -1;
		}
		if (n == 0)
			return -1;
		done += (size_t)n;
	}
	return 0;
}

static int write_png_stdout(const uint8_t *fb, const struct fb_layout *lay)
{
	png_structp png = png_create_write_struct(PNG_LIBPNG_VER_STRING, NULL, NULL, NULL);
	if (!png)
		return -1;
	png_infop info = png_create_info_struct(png);
	if (!info) {
		png_destroy_write_struct(&png, NULL);
		return -1;
	}
	uint8_t *row = malloc((size_t)lay->width * 3u);
	if (!row) {
		png_destroy_write_struct(&png, &info);
		return -1;
	}
	if (setjmp(png_jmpbuf(png))) {
		free(row);
		png_destroy_write_struct(&png, &info);
		return -1;
	}

	png_init_io(png, stdout);
	png_set_IHDR(png, info, lay->width, lay->height, 8, PNG_COLOR_TYPE_RGB,
	             PNG_INTERLACE_NONE, PNG_COMPRESSION_TYPE_DEFAULT,
	             PNG_FILTER_TYPE_DEFAULT);
	png_write_info(png, info);

	uint32_t bytes_pp = lay->bpp / 8u;
	for (uint32_t y = 0; y < lay->height; y++) {
		const uint8_t *src = fb + ((size_t)y + lay->yoffset) * lay->line_length
		                   + (size_t)lay->xoffset * bytes_pp;
		for (uint32_t x = 0; x < lay->width; x++) {
			const uint8_t *p = src + (size_t)x * bytes_pp;
			uint32_t pixel = 0;
			if (bytes_pp == 4) {
				pixel = (uint32_t)p[0] | ((uint32_t)p[1] << 8)
				      | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
			} else if (bytes_pp == 3) {
				pixel = (uint32_t)p[0] | ((uint32_t)p[1] << 8)
				      | ((uint32_t)p[2] << 16);
			} else if (bytes_pp == 2) {
				pixel = (uint32_t)p[0] | ((uint32_t)p[1] << 8);
			}
			row[x * 3u + 0u] = extract_channel(pixel, lay->red);
			row[x * 3u + 1u] = extract_channel(pixel, lay->green);
			row[x * 3u + 2u] = extract_channel(pixel, lay->blue);
		}
		png_write_row(png, row);
	}

	png_write_end(png, NULL);
	free(row);
	png_destroy_write_struct(&png, &info);
	return fflush(stdout) == 0 ? 0 : -1;
}

static int parse_raw_spec(const char *spec, struct fb_layout *lay)
{
	unsigned int w = 0, h = 0, bpp = 0;
	char extra;
	if (sscanf(spec, "%ux%u:%u%c", &w, &h, &bpp, &extra) != 3)
		return -1;
	if (w == 0 || h == 0 || w > 16384 || h > 16384)
		return -1;
	if (bpp != 16 && bpp != 24 && bpp != 32)
		return -1;
	memset(lay, 0, sizeof(*lay));
	lay->width = w;
	lay->height = h;
	lay->bpp = bpp;
	lay->line_length = w * (bpp / 8u);
	if (bpp == 16) {
		lay->red = (struct fb_bitfield){ .offset = 11, .length = 5 };
		lay->green = (struct fb_bitfield){ .offset = 5, .length = 6 };
		lay->blue = (struct fb_bitfield){ .offset = 0, .length = 5 };
	} else {
		/* Little-endian BGR(X) matching standard Linux fbdev layout */
		lay->red = (struct fb_bitfield){ .offset = 16, .length = 8 };
		lay->green = (struct fb_bitfield){ .offset = 8, .length = 8 };
		lay->blue = (struct fb_bitfield){ .offset = 0, .length = 8 };
	}
	return 0;
}

static size_t frame_size(const struct fb_layout *lay)
{
	size_t bytes = lay->bpp / 8u;
	if (!lay->width || !lay->height || !bytes || !lay->line_length)
		return 0;
	size_t pixels = lay->line_length / bytes;
	if (lay->xoffset > pixels || lay->width > pixels - lay->xoffset)
		return 0;
	size_t rows = SIZE_MAX / lay->line_length;
	if (lay->yoffset > rows || lay->height > rows - lay->yoffset)
		return 0;
	return ((size_t)lay->yoffset + lay->height) * lay->line_length;
}

int main(int argc, char **argv)
{
	const char *path = "/dev/fb0";
	struct fb_layout lay;
	int raw_mode = 0;

	if (argc >= 2 && strcmp(argv[1], "--raw") == 0) {
		if (argc < 3 || argc > 4 || parse_raw_spec(argv[2], &lay) != 0) {
			fprintf(stderr, "usage: tam-fb-png [--raw WxH:bpp] [path]\n");
			return 2;
		}
		raw_mode = 1;
		path = (argc == 4) ? argv[3] : NULL;
	} else if (argc == 2) {
		path = argv[1];
	} else if (argc > 2) {
		fprintf(stderr, "usage: tam-fb-png [fb_device]\n");
		return 2;
	}

	int fd = path ? open(path, O_RDONLY) : STDIN_FILENO;
	if (fd < 0) {
		fprintf(stderr, "tam-fb-png: open %s: %s\n", path, strerror(errno));
		return 1;
	}

	if (!raw_mode) {
		struct fb_fix_screeninfo finfo;
		struct fb_var_screeninfo vinfo;
		if (ioctl(fd, FBIOGET_FSCREENINFO, &finfo) < 0 ||
		    ioctl(fd, FBIOGET_VSCREENINFO, &vinfo) < 0) {
			fprintf(stderr, "tam-fb-png: ioctl %s: %s\n", path, strerror(errno));
			close(fd);
			return 1;
		}
		if (vinfo.bits_per_pixel != 16 && vinfo.bits_per_pixel != 24 &&
		    vinfo.bits_per_pixel != 32) {
			fprintf(stderr, "tam-fb-png: unsupported bpp %u\n", vinfo.bits_per_pixel);
			close(fd);
			return 1;
		}
		memset(&lay, 0, sizeof(lay));
		lay.width = vinfo.xres;
		lay.height = vinfo.yres;
		lay.bpp = vinfo.bits_per_pixel;
		lay.line_length = finfo.line_length;
		lay.xoffset = vinfo.xoffset;
		lay.yoffset = vinfo.yoffset;
		lay.red = vinfo.red;
		lay.green = vinfo.green;
		lay.blue = vinfo.blue;
	}

	size_t total = frame_size(&lay);
	if (!total) {
		fprintf(stderr, "tam-fb-png: invalid framebuffer geometry\n");
		if (path)
			close(fd);
		return 1;
	}

	uint8_t *buf = malloc(total);
	if (!buf) {
		fprintf(stderr, "tam-fb-png: out of memory\n");
		if (path)
			close(fd);
		return 1;
	}

	if (read_full(fd, buf, total) != 0) {
		fprintf(stderr, "tam-fb-png: short read from %s\n", path ? path : "stdin");
		free(buf);
		if (path)
			close(fd);
		return 1;
	}
	if (path)
		close(fd);

	int rc = write_png_stdout(buf, &lay);
	free(buf);
	if (rc != 0) {
		fprintf(stderr, "tam-fb-png: failed to write PNG\n");
		return 1;
	}
	return 0;
}
