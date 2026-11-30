/* voidlock - the Eight screen locker for Wayland.
 *
 * Modelled on waylock (ext-session-lock-v1, PAM in a forked child, a locked
 * password buffer) and slock (one file, settings in config.h). Shows the
 * blurred wallpaper with a clock, the date, a message and typing feedback.
 *
 * The compositor keeps the session locked until voidlock unlocks it after a
 * successful PAM check, even if voidlock crashes.
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <locale.h>
#include <poll.h>
#include <pwd.h>
#include <security/pam_appl.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/timerfd.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include <wchar.h>

#include <fcft/fcft.h>
#include <pixman.h>
#include <png.h>
#include <turbojpeg.h>
#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>

#include "ext-session-lock-v1-client-protocol.h"

/* Typing feedback, chosen in config.h */
enum feedback {
	FEEDBACK_DOTS, /* one square per character */
	FEEDBACK_BAR,  /* a fixed bar that changes shade per key, hiding the length */
};

#include "config.h"

#define PASSWORD_MAX 1024
#define MESSAGE_MAX 512
#define IMAGE_SIDE_MAX 16384
#define LENGTH(a) (sizeof(a) / sizeof((a)[0]))

struct buffer {
	struct wl_buffer *wl_buffer;
	pixman_image_t *image;
	void *data;
	size_t size;
	bool busy;
};

struct output {
	struct wl_list link;
	uint32_t name;
	struct wl_output *wl_output;
	struct wl_surface *surface;
	struct ext_session_lock_surface_v1 *lock_surface;
	uint32_t width, height; /* logical size from the configure event */
	int32_t scale, pending_scale;
	int32_t background_scale;
	pixman_image_t *background; /* in buffer pixels */
	struct buffer buffers[2];
	bool configured, dirty;
};

struct seat {
	struct wl_list link;
	uint32_t name;
	struct wl_seat *wl_seat;
	struct wl_keyboard *keyboard;
	struct xkb_keymap *keymap;
	struct xkb_state *state;
};

/* Fonts are loaded per output scale, at fontconfig's default 75 dpi times
 * the scale, so sizes match other fcft programs at scale 1. */
struct fontset {
	int32_t scale;
	struct fcft_font *clock, *date, *message, *detail;
};

enum state { IDLE, TYPING, CHECKING, FAILED };

static struct wl_display *display;
static struct wl_compositor *compositor;
static struct wl_shm *shm;
static struct ext_session_lock_manager_v1 *lock_manager;
static struct ext_session_lock_v1 *session_lock;
static struct wl_list outputs, seats;
static struct xkb_context *xkb_context;
static struct fontset fontsets[4];
static pixman_image_t *wallpaper_image;

static char *password; /* mlock()ed, PASSWORD_MAX bytes */
static size_t password_len;
static unsigned int keypresses; /* for the bar's shade */
static size_t checking_characters; /* shown, dimmed, while PAM checks */
static enum state state = IDLE;
static bool caps_lock, locked, fork_on_lock;
static char pam_message[MESSAGE_MAX]; /* PAM's own message after a failure */
static time_t locked_until; /* from pam_faillock's "minutes left to unlock" */
static char detail[256];
static int auth_write = -1, auth_read = -1;

/* Key repeat, with the compositor's rate and delay */
static int repeat_timer = -1;
static int32_t repeat_rate = 25, repeat_delay = 600;
static struct seat *repeat_seat;
static xkb_keycode_t repeat_key;

static void
die(const char *message)
{
	fprintf(stderr, "voidlock: %s\n", message);
	exit(1);
}

static void
clear_password(void)
{
	explicit_bzero(password, PASSWORD_MAX);
	password_len = 0;
}

static bool
read_all(int fd, void *buffer, size_t size)
{
	char *at = buffer;
	while (size) {
		ssize_t n = read(fd, at, size);
		if (n < 0 && errno == EINTR)
			continue;
		if (n <= 0)
			return false;
		at += n;
		size -= n;
	}
	return true;
}

static bool
write_all(int fd, const void *buffer, size_t size)
{
	const char *at = buffer;
	while (size) {
		ssize_t n = write(fd, at, size);
		if (n < 0 && errno == EINTR)
			continue;
		if (n <= 0)
			return false;
		at += n;
		size -= n;
	}
	return true;
}

/* Authentication child (as in waylock): it keeps no Wayland state. For each
 * password it answers one byte (1: correct) and PAM's own messages, such as
 * pam_faillock's "(9 minutes left to unlock)", as a length and the text. */

static const char *pam_password;
static char pam_messages[MESSAGE_MAX];

static int
pam_conversation(int count, const struct pam_message **messages,
		struct pam_response **responses, void *data)
{
	(void)data;
	struct pam_response *reply = calloc(count, sizeof(*reply));
	if (!reply)
		return PAM_BUF_ERR;
	for (int i = 0; i < count; i++) {
		switch (messages[i]->msg_style) {
		case PAM_PROMPT_ECHO_OFF:
		case PAM_PROMPT_ECHO_ON:
			reply[i].resp = strdup(pam_password);
			if (!reply[i].resp) {
				for (int j = 0; j < i; j++) {
					if (reply[j].resp) {
						explicit_bzero(reply[j].resp, strlen(reply[j].resp));
						free(reply[j].resp);
					}
				}
				free(reply);
				return PAM_BUF_ERR;
			}
			break;
		case PAM_ERROR_MSG:
		case PAM_TEXT_INFO: {
			size_t used = strlen(pam_messages);
			snprintf(pam_messages + used, sizeof(pam_messages) - used, "%s%s",
				used ? " " : "", messages[i]->msg ? messages[i]->msg : "");
			break;
		}
		}
	}
	*responses = reply;
	return PAM_SUCCESS;
}

/* pam_unix asks for about two seconds' pause after a wrong password; with
 * this delay function the failure shows at once. pam_faillock still locks
 * the account after a few failures, which is what stops guessing. */
static void
no_fail_delay(int status, unsigned int microseconds, void *data)
{
	(void)status; (void)microseconds; (void)data;
}

static void
auth_child(int in, int out, const char *user)
{
	char *secret = mmap(NULL, PASSWORD_MAX + 1, PROT_READ | PROT_WRITE,
			MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
	if (secret == MAP_FAILED || mlock(secret, PASSWORD_MAX + 1) != 0)
		_exit(1);
	for (;;) {
		uint32_t length;
		if (!read_all(in, &length, sizeof(length)) || length > PASSWORD_MAX)
			break;
		if (!read_all(in, secret, length))
			break;
		secret[length] = '\0';
		pam_password = secret;
		pam_messages[0] = '\0';
		pam_handle_t *handle;
		struct pam_conv conversation = { pam_conversation, NULL };
		uint8_t result = 0;
		if (pam_start("voidlock", user, &conversation, &handle) == PAM_SUCCESS) {
			pam_set_item(handle, PAM_FAIL_DELAY, (const void *)no_fail_delay);
			int status = pam_authenticate(handle, 0);
			if (status == PAM_SUCCESS)
				status = pam_acct_mgmt(handle, 0);
			result = status == PAM_SUCCESS;
			pam_end(handle, status);
		}
		explicit_bzero(secret, PASSWORD_MAX + 1);
		pam_password = NULL;
		uint16_t message_length = strlen(pam_messages);
		if (!write_all(out, &result, 1) || !write_all(out, &message_length, sizeof(message_length))
				|| !write_all(out, pam_messages, message_length))
			break;
	}
	explicit_bzero(secret, PASSWORD_MAX + 1);
	_exit(0);
}

static void
start_auth_child(const char *user)
{
	int to_child[2], from_child[2];
	if (pipe2(to_child, O_CLOEXEC) || pipe2(from_child, O_CLOEXEC))
		die("pipe failed");
	pid_t pid = fork();
	if (pid < 0)
		die("fork failed");
	if (pid == 0) {
		close(to_child[1]);
		close(from_child[0]);
		auth_child(to_child[0], from_child[1], user);
	}
	close(to_child[0]);
	close(from_child[1]);
	auth_write = to_child[1];
	auth_read = from_child[0];
}

/* Wallpaper: decoded with the system libpng and libjpeg-turbo in a throwaway
 * child, so a malicious image can only compromise that child. It sends the
 * width, the height and the pixels; the size is checked before use. */

static uint32_t *
rgba_to_pixels(unsigned char *rgba, size_t count)
{
	uint32_t *pixels = malloc(count * sizeof(*pixels));
	if (!pixels)
		return NULL;
	for (size_t i = 0; i < count; i++) {
		unsigned char *p = rgba + i * 4;
		pixels[i] = 0xff000000u | (uint32_t)p[0] << 16 | (uint32_t)p[1] << 8 | p[2];
	}
	return pixels;
}

static uint32_t *
decode_png(const char *path, int32_t *width, int32_t *height)
{
	png_image png = { .version = PNG_IMAGE_VERSION };
	if (!png_image_begin_read_from_file(&png, path))
		return NULL;
	if (png.width > IMAGE_SIDE_MAX || png.height > IMAGE_SIDE_MAX) {
		png_image_free(&png);
		return NULL;
	}
	png.format = PNG_FORMAT_RGBA;
	unsigned char *rgba = malloc(PNG_IMAGE_SIZE(png));
	uint32_t *pixels = NULL;
	if (rgba && png_image_finish_read(&png, NULL, rgba, 0, NULL)) {
		pixels = rgba_to_pixels(rgba, (size_t)png.width * png.height);
		*width = png.width;
		*height = png.height;
	} else {
		png_image_free(&png);
	}
	free(rgba);
	return pixels;
}

static uint32_t *
decode_jpeg(const char *path, int32_t *width, int32_t *height)
{
	FILE *file = fopen(path, "rb");
	if (!file)
		return NULL;
	unsigned char *data = NULL, *rgba = NULL;
	uint32_t *pixels = NULL;
	long size;
	if (fseek(file, 0, SEEK_END) || (size = ftell(file)) <= 0 || fseek(file, 0, SEEK_SET))
		goto out;
	data = malloc(size);
	if (!data || fread(data, 1, size, file) != (size_t)size)
		goto out;
	tjhandle tj = tj3Init(TJINIT_DECOMPRESS);
	if (tj && !tj3DecompressHeader(tj, data, size)) {
		int w = tj3Get(tj, TJPARAM_JPEGWIDTH), h = tj3Get(tj, TJPARAM_JPEGHEIGHT);
		if (w > 0 && h > 0 && w <= IMAGE_SIDE_MAX && h <= IMAGE_SIDE_MAX
				&& (rgba = malloc((size_t)w * h * 4))
				&& !tj3Decompress8(tj, data, size, rgba, 0, TJPF_RGBA)) {
			pixels = rgba_to_pixels(rgba, (size_t)w * h);
			*width = w;
			*height = h;
		}
	}
	tj3Destroy(tj);
out:
	free(data);
	free(rgba);
	fclose(file);
	return pixels;
}

static bool
is_image_name(const char *name)
{
	const char *dot = strrchr(name, '.');
	return dot && (!strcasecmp(dot, ".png") || !strcasecmp(dot, ".jpg") || !strcasecmp(dot, ".jpeg"));
}

static int
select_image(const struct dirent *entry)
{
	return is_image_name(entry->d_name);
}

/* Without "current", the first readable PNG or JPEG in glob order, as the
 * desktop's dwl-background picks it. */
static uint32_t *
decode_first_image(const char *current, int32_t *width, int32_t *height)
{
	char folder[4096];
	snprintf(folder, sizeof(folder), "%s", current);
	char *slash = strrchr(folder, '/');
	if (!slash)
		return NULL;
	*slash = '\0';
	struct dirent **entries;
	int count = scandir(folder, &entries, select_image, alphasort);
	uint32_t *pixels = NULL;
	for (int i = 0; i < count; i++) {
		char path[8192];
		snprintf(path, sizeof(path), "%s/%s", folder, entries[i]->d_name);
		if (!pixels && access(path, R_OK) == 0) {
			pixels = decode_png(path, width, height);
			if (!pixels)
				pixels = decode_jpeg(path, width, height);
		}
		free(entries[i]);
	}
	if (count >= 0)
		free(entries);
	return pixels;
}

static void
load_wallpaper(void)
{
	const char *data_home = getenv("XDG_DATA_HOME");
	const char *home = getenv("HOME");
	char path[4096];
	if (data_home && *data_home)
		snprintf(path, sizeof(path), "%s/%s", data_home, wallpaper);
	else if (home)
		snprintf(path, sizeof(path), "%s/.local/share/%s", home, wallpaper);
	else
		return;

	int pipefd[2];
	if (pipe2(pipefd, O_CLOEXEC))
		return;
	pid_t pid = fork();
	if (pid < 0) {
		close(pipefd[0]);
		close(pipefd[1]);
		return;
	}
	if (pid == 0) {
		close(pipefd[0]);
		int32_t size[2] = { 0, 0 };
		uint32_t *pixels = decode_png(path, &size[0], &size[1]);
		if (!pixels)
			pixels = decode_jpeg(path, &size[0], &size[1]);
		if (!pixels && access(path, F_OK) != 0)
			pixels = decode_first_image(path, &size[0], &size[1]);
		if (pixels && write_all(pipefd[1], size, sizeof(size)))
			write_all(pipefd[1], pixels, (size_t)size[0] * size[1] * 4);
		_exit(0);
	}
	close(pipefd[1]);
	int32_t size[2];
	if (read_all(pipefd[0], size, sizeof(size)) && size[0] > 0 && size[1] > 0
			&& size[0] <= IMAGE_SIDE_MAX && size[1] <= IMAGE_SIDE_MAX) {
		pixman_image_t *image = pixman_image_create_bits(PIXMAN_x8r8g8b8, size[0], size[1], NULL, size[0] * 4);
		if (image && read_all(pipefd[0], pixman_image_get_data(image), (size_t)size[0] * size[1] * 4))
			wallpaper_image = image;
		else if (image)
			pixman_image_unref(image);
	}
	close(pipefd[0]);
	waitpid(pid, NULL, 0);
}

/* Three box blurs approximate a Gaussian blur. */
static void
box_blur(uint32_t *pixels, int width, int height, int radius)
{
	uint32_t *line = malloc(sizeof(*line) * (width > height ? width : height));
	if (!line)
		return;
	for (int pass = 0; pass < 6; pass++) {
		bool horizontal = pass % 2 == 0;
		int length = horizontal ? width : height, count = horizontal ? height : width;
		for (int i = 0; i < count; i++) {
			uint32_t sum[3] = { 0 };
			int window = 2 * radius + 1;
#define AT(k) pixels[horizontal ? i * width + (k) : (k) * width + i]
#define CLAMP(k) ((k) < 0 ? 0 : (k) >= length ? length - 1 : (k))
			for (int k = -radius; k <= radius; k++) {
				uint32_t p = AT(CLAMP(k));
				sum[0] += p >> 16 & 0xff; sum[1] += p >> 8 & 0xff; sum[2] += p & 0xff;
			}
			for (int k = 0; k < length; k++) {
				line[k] = 0xff000000u | (sum[0] / window) << 16 | (sum[1] / window) << 8 | sum[2] / window;
				uint32_t out = AT(CLAMP(k - radius)), in = AT(CLAMP(k + radius + 1));
				sum[0] += (in >> 16 & 0xff) - (out >> 16 & 0xff);
				sum[1] += (in >> 8 & 0xff) - (out >> 8 & 0xff);
				sum[2] += (in & 0xff) - (out & 0xff);
			}
			for (int k = 0; k < length; k++)
				AT(k) = line[k];
#undef AT
#undef CLAMP
		}
	}
	free(line);
}

static pixman_color_t
color(uint32_t rgb, uint16_t alpha)
{
	/* pixman colors are premultiplied, 16 bits per channel */
	uint32_t a = alpha;
	return (pixman_color_t){
		.red = (uint16_t)(((rgb >> 16 & 0xff) * 257 * a) / 0xffff),
		.green = (uint16_t)(((rgb >> 8 & 0xff) * 257 * a) / 0xffff),
		.blue = (uint16_t)(((rgb & 0xff) * 257 * a) / 0xffff),
		.alpha = alpha,
	};
}

/* Scale the wallpaper to fill the output, blur it small, scale it back up
 * and lay the dim color over it. Sizes are in buffer pixels. */
static pixman_image_t *
make_background(int width, int height)
{
	pixman_image_t *background = pixman_image_create_bits(PIXMAN_x8r8g8b8, width, height, NULL, width * 4);
	if (!background)
		return NULL;
	pixman_color_t base = color(col_background, 0xffff);
	pixman_image_t *fill = pixman_image_create_solid_fill(&base);
	pixman_image_composite32(PIXMAN_OP_SRC, fill, NULL, background, 0, 0, 0, 0, 0, 0, width, height);
	pixman_image_unref(fill);
	if (!wallpaper_image)
		return background;

	int small_w = width / (int)blur_shrink > 0 ? width / (int)blur_shrink : 1;
	int small_h = height / (int)blur_shrink > 0 ? height / (int)blur_shrink : 1;
	pixman_image_t *small = pixman_image_create_bits(PIXMAN_x8r8g8b8, small_w, small_h, NULL, small_w * 4);
	if (!small)
		return background;
	int iw = pixman_image_get_width(wallpaper_image), ih = pixman_image_get_height(wallpaper_image);
	double scale = (double)small_w / iw > (double)small_h / ih ? (double)small_w / iw : (double)small_h / ih;
	pixman_transform_t transform;
	pixman_transform_init_scale(&transform, pixman_double_to_fixed(1 / scale), pixman_double_to_fixed(1 / scale));
	pixman_transform_translate(&transform, NULL,
		pixman_double_to_fixed((iw - small_w / scale) / 2), pixman_double_to_fixed((ih - small_h / scale) / 2));
	pixman_image_set_transform(wallpaper_image, &transform);
	pixman_image_set_filter(wallpaper_image, PIXMAN_FILTER_GOOD, NULL, 0);
	pixman_image_composite32(PIXMAN_OP_SRC, wallpaper_image, NULL, small, 0, 0, 0, 0, 0, 0, small_w, small_h);
	pixman_image_set_transform(wallpaper_image, NULL);
	box_blur(pixman_image_get_data(small), small_w, small_h, blur_radius);

	pixman_transform_init_scale(&transform,
		pixman_double_to_fixed((double)small_w / width), pixman_double_to_fixed((double)small_h / height));
	pixman_image_set_transform(small, &transform);
	pixman_image_set_filter(small, PIXMAN_FILTER_BILINEAR, NULL, 0);
	pixman_image_set_repeat(small, PIXMAN_REPEAT_PAD);
	pixman_image_composite32(PIXMAN_OP_SRC, small, NULL, background, 0, 0, 0, 0, 0, 0, width, height);
	pixman_image_unref(small);

	pixman_color_t dim = color(col_dim, dim_alpha * 257);
	fill = pixman_image_create_solid_fill(&dim);
	pixman_image_composite32(PIXMAN_OP_OVER, fill, NULL, background, 0, 0, 0, 0, 0, 0, width, height);
	pixman_image_unref(fill);
	return background;
}

/* Fonts and text */

static struct fcft_font *
load_font(const char *name, int32_t scale)
{
	const char *names[] = { name, "Noto Sans:size=12" };
	char attributes[32];
	snprintf(attributes, sizeof(attributes), "dpi=%d", 75 * scale);
	struct fcft_font *font = fcft_from_name(LENGTH(names), names, attributes);
	if (!font)
		die("font not found");
	return font;
}

static struct fontset *
fonts_for(int32_t scale)
{
	for (size_t i = 0; i < LENGTH(fontsets); i++)
		if (fontsets[i].scale == scale)
			return &fontsets[i];
	for (size_t i = 0; i < LENGTH(fontsets); i++) {
		if (fontsets[i].scale == 0) {
			fontsets[i] = (struct fontset){
				.scale = scale,
				.clock = load_font(font_clock, scale),
				.date = load_font(font_date, scale),
				.message = load_font(font_message, scale),
				.detail = load_font(font_detail, scale),
			};
			return &fontsets[i];
		}
	}
	return &fontsets[0];
}

static int
text_width(struct fcft_font *font, const char *text, int spacing)
{
	int width = 0, glyphs = 0;
	mbstate_t mb = { 0 };
	for (const char *p = text; *p;) {
		wchar_t wc;
		size_t n = mbrtowc(&wc, p, strlen(p), &mb);
		if (n == (size_t)-1 || n == (size_t)-2 || n == 0)
			break;
		p += n;
		const struct fcft_glyph *glyph = fcft_rasterize_char_utf32(font, wc, FCFT_SUBPIXEL_NONE);
		if (glyph) {
			width += glyph->advance.x;
			glyphs++;
		}
	}
	return width + (glyphs > 1 ? (glyphs - 1) * spacing : 0);
}

/* Draw text centered on x with its baseline at y. */
static void
draw_text(pixman_image_t *target, struct fcft_font *font, const char *text,
		int x, int y, uint32_t rgb, int spacing)
{
	pixman_color_t c = color(rgb, 0xffff);
	pixman_image_t *fill = pixman_image_create_solid_fill(&c);
	int pen = x - text_width(font, text, spacing) / 2;
	mbstate_t mb = { 0 };
	for (const char *p = text; *p;) {
		wchar_t wc;
		size_t n = mbrtowc(&wc, p, strlen(p), &mb);
		if (n == (size_t)-1 || n == (size_t)-2 || n == 0)
			break;
		p += n;
		const struct fcft_glyph *glyph = fcft_rasterize_char_utf32(font, wc, FCFT_SUBPIXEL_NONE);
		if (!glyph)
			continue;
		if (glyph->is_color_glyph)
			pixman_image_composite32(PIXMAN_OP_OVER, glyph->pix, NULL, target, 0, 0, 0, 0,
				pen + glyph->x, y - glyph->y, glyph->width, glyph->height);
		else
			pixman_image_composite32(PIXMAN_OP_OVER, fill, glyph->pix, target, 0, 0, 0, 0,
				pen + glyph->x, y - glyph->y, glyph->width, glyph->height);
		pen += glyph->advance.x + spacing;
	}
	pixman_image_unref(fill);
}

/* Buffers */

static void
buffer_release(void *data, struct wl_buffer *wl_buffer)
{
	(void)wl_buffer;
	((struct buffer *)data)->busy = false;
}

static const struct wl_buffer_listener buffer_listener = { .release = buffer_release };

static void
destroy_buffer(struct buffer *buffer)
{
	if (buffer->wl_buffer)
		wl_buffer_destroy(buffer->wl_buffer);
	if (buffer->image)
		pixman_image_unref(buffer->image);
	if (buffer->data)
		munmap(buffer->data, buffer->size);
	*buffer = (struct buffer){ 0 };
}

static bool
create_buffer(struct buffer *buffer, int width, int height)
{
	size_t stride = (size_t)width * 4, size = stride * height;
	int fd = memfd_create("voidlock", MFD_CLOEXEC);
	if (fd < 0 || ftruncate(fd, size) != 0) {
		if (fd >= 0)
			close(fd);
		return false;
	}
	void *data = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
	if (data == MAP_FAILED) {
		close(fd);
		return false;
	}
	struct wl_shm_pool *pool = wl_shm_create_pool(shm, fd, size);
	buffer->wl_buffer = wl_shm_pool_create_buffer(pool, 0, width, height, stride, WL_SHM_FORMAT_XRGB8888);
	wl_shm_pool_destroy(pool);
	close(fd);
	buffer->data = data;
	buffer->size = size;
	buffer->image = pixman_image_create_bits(PIXMAN_x8r8g8b8, width, height, data, stride);
	wl_buffer_add_listener(buffer->wl_buffer, &buffer_listener, buffer);
	return true;
}

/* Drawing */

static size_t
password_characters(void)
{
	size_t characters = 0;
	for (size_t i = 0; i < password_len; i++)
		if ((password[i] & 0xc0) != 0x80)
			characters++;
	return characters;
}

static void
draw_feedback(pixman_image_t *image, int x, int y, int scale)
{
	size_t characters = state == CHECKING ? checking_characters : password_characters();
	if (!characters)
		return;
	int size = dot_size * scale, gap = dot_gap * scale;
	pixman_color_t c = color(state == CHECKING ? col_secondary : col_dots, 0xffff);
	if (feedback == FEEDBACK_BAR) {
		/* Same width for any length; the shade alternates with each key. */
		if (state != CHECKING && keypresses % 2)
			c = color(col_secondary, 0xffff);
		int width = bar_width * scale;
		pixman_box32_t box = { x - width / 2, y, x + width / 2, y + size / 2 };
		pixman_image_fill_boxes(PIXMAN_OP_SRC, image, &c, 1, &box);
		return;
	}
	if (characters > dot_max)
		characters = dot_max;
	pixman_box32_t boxes[64];
	if (characters > LENGTH(boxes))
		characters = LENGTH(boxes);
	int row = characters * size + (characters - 1) * gap, left = x - row / 2;
	for (size_t i = 0; i < characters; i++)
		boxes[i] = (pixman_box32_t){ left + i * (size + gap), y, left + i * (size + gap) + size, y + size };
	pixman_image_fill_boxes(PIXMAN_OP_SRC, image, &c, characters, boxes);
}

static void
render(struct output *output)
{
	if (!output->configured || !output->background)
		return;
	struct buffer *buffer = NULL;
	for (size_t i = 0; i < LENGTH(output->buffers); i++) {
		if (!output->buffers[i].busy) {
			buffer = &output->buffers[i];
			break;
		}
	}
	if (!buffer) {
		output->dirty = true;
		return;
	}
	int scale = output->background_scale;
	int w = output->width * scale, h = output->height * scale, x = w / 2;
	if (!buffer->wl_buffer && !create_buffer(buffer, w, h))
		return;
	output->dirty = false;
	pixman_image_t *image = buffer->image;
	struct fontset *fonts = fonts_for(scale);
	pixman_image_composite32(PIXMAN_OP_SRC, output->background, NULL, image, 0, 0, 0, 0, 0, 0, w, h);

	char clock[64] = "", date[128] = "";
	time_t now = time(NULL);
	struct tm local;
	localtime_r(&now, &local);
	strftime(clock, sizeof(clock), clock_format, &local);
	strftime(date, sizeof(date), date_format, &local);

	/* One group, centered a little above the middle: clock, date, message,
	 * feedback and the Caps Lock line. user@host sits at the bottom; on a
	 * short output the group moves up to stay clear of it. */
	struct fcft_font *fc = fonts->clock, *fd = fonts->date, *fm = fonts->message, *ft = fonts->detail;
	int feedback_height = dot_size * scale;
	int gap_date = fd->height * 2 / 3, gap_message = fm->height * 2, gap_feedback = fm->height;
	int group = fc->ascent + fc->descent + gap_date + fd->ascent + fd->descent + gap_message
		+ fm->ascent + fm->descent + gap_feedback + feedback_height + ft->height * 2;
	int detail_y = h - ft->height * 3;
	int top = h * 9 / 20 - group / 2;
	if (top > detail_y - ft->height * 2 - group)
		top = detail_y - ft->height * 2 - group;
	if (top < 0)
		top = 0;

	int y = top + fc->ascent;
	draw_text(image, fc, clock, x, y, col_text, 0);
	y += fc->descent + gap_date + fd->ascent;
	draw_text(image, fd, date, x, y, col_date, 0);
	y += fd->descent + gap_message + fm->ascent;
	int spacing = message_spacing * scale;
	if (locked_until > now) {
		/* pam_faillock's lockout, shown until it ends, even while typing. */
		char until[128];
		struct tm end;
		localtime_r(&locked_until, &end);
		strftime(until, sizeof(until), lockout_format, &end);
		draw_text(image, fm, until, x, y, col_fail, spacing);
	} else if (state == FAILED && pam_message[0]) {
		draw_text(image, fm, pam_message, x, y, col_fail, 0);
	} else if (state == FAILED) {
		draw_text(image, fm, fail_message, x, y, col_fail, spacing);
	} else {
		draw_text(image, fm, message, x, y, col_secondary, spacing);
	}

	y += fm->descent + gap_feedback;
	draw_feedback(image, x, y, scale);
	if (caps_lock)
		draw_text(image, ft, "caps lock", x, y + feedback_height + ft->height + ft->ascent,
			col_warning, 2 * scale);

	draw_text(image, ft, detail, x, detail_y, col_detail, scale);

	wl_surface_set_buffer_scale(output->surface, scale);
	wl_surface_attach(output->surface, buffer->wl_buffer, 0, 0);
	wl_surface_damage_buffer(output->surface, 0, 0, w, h);
	wl_surface_commit(output->surface);
	buffer->busy = true;
}

static void
render_all(void)
{
	struct output *output;
	wl_list_for_each(output, &outputs, link)
		render(output);
}

/* Rebuild the background and buffers after a size or scale change. */
static void
prepare_output(struct output *output)
{
	if (!output->configured)
		return;
	int32_t scale = output->scale > 0 ? output->scale : 1;
	if (output->background && output->background_scale == scale
			&& pixman_image_get_width(output->background) == (int)output->width * scale
			&& pixman_image_get_height(output->background) == (int)output->height * scale)
		return;
	for (size_t i = 0; i < LENGTH(output->buffers); i++)
		destroy_buffer(&output->buffers[i]);
	if (output->background)
		pixman_image_unref(output->background);
	output->background_scale = scale;
	output->background = make_background(output->width * scale, output->height * scale);
}

/* Outputs and the session lock */

static void
output_geometry(void *data, struct wl_output *wl_output, int32_t x, int32_t y,
		int32_t pw, int32_t ph, int32_t subpixel, const char *make, const char *model, int32_t transform)
{
	(void)data; (void)wl_output; (void)x; (void)y; (void)pw; (void)ph;
	(void)subpixel; (void)make; (void)model; (void)transform;
}

static void
output_mode(void *data, struct wl_output *wl_output, uint32_t flags, int32_t width, int32_t height, int32_t refresh)
{
	(void)data; (void)wl_output; (void)flags; (void)width; (void)height; (void)refresh;
}

static void
output_scale(void *data, struct wl_output *wl_output, int32_t factor)
{
	(void)wl_output;
	((struct output *)data)->pending_scale = factor;
}

static void
output_done(void *data, struct wl_output *wl_output)
{
	(void)wl_output;
	struct output *output = data;
	if (output->pending_scale > 0 && output->pending_scale != output->scale) {
		output->scale = output->pending_scale;
		prepare_output(output);
		render(output);
	}
}

static const struct wl_output_listener output_listener = {
	.geometry = output_geometry,
	.mode = output_mode,
	.done = output_done,
	.scale = output_scale,
};

static void
lock_surface_configure(void *data, struct ext_session_lock_surface_v1 *lock_surface,
		uint32_t serial, uint32_t width, uint32_t height)
{
	struct output *output = data;
	ext_session_lock_surface_v1_ack_configure(lock_surface, serial);
	output->width = width;
	output->height = height;
	output->configured = true;
	prepare_output(output);
	render(output);
}

static const struct ext_session_lock_surface_v1_listener lock_surface_listener = {
	.configure = lock_surface_configure,
};

static void
create_lock_surface(struct output *output)
{
	output->surface = wl_compositor_create_surface(compositor);
	output->lock_surface = ext_session_lock_v1_get_lock_surface(session_lock, output->surface, output->wl_output);
	ext_session_lock_surface_v1_add_listener(output->lock_surface, &lock_surface_listener, output);
}

static void
destroy_output(struct output *output)
{
	for (size_t i = 0; i < LENGTH(output->buffers); i++)
		destroy_buffer(&output->buffers[i]);
	if (output->background)
		pixman_image_unref(output->background);
	if (output->lock_surface)
		ext_session_lock_surface_v1_destroy(output->lock_surface);
	if (output->surface)
		wl_surface_destroy(output->surface);
	wl_output_release(output->wl_output);
	wl_list_remove(&output->link);
	free(output);
}

static void
lock_locked(void *data, struct ext_session_lock_v1 *lock)
{
	(void)data;
	(void)lock;
	locked = true;
	if (fork_on_lock) {
		/* For swayidle's before-sleep: return once the session is locked. */
		pid_t pid = fork();
		if (pid < 0)
			die("fork failed");
		if (pid > 0)
			_exit(0);
		setsid();
		/* Memory locks are not inherited across fork(). */
		if (mlock(password, PASSWORD_MAX) != 0)
			die("could not lock the password buffer in memory");
	}
}

static void
lock_finished(void *data, struct ext_session_lock_v1 *lock)
{
	(void)data;
	(void)lock;
	if (!locked)
		die("the compositor refused to lock; is another locker running?");
	exit(0);
}

static const struct ext_session_lock_v1_listener lock_listener = {
	.locked = lock_locked,
	.finished = lock_finished,
};

/* Keyboard */

static void
submit(void)
{
	if (state == CHECKING || password_len == 0)
		return;
	uint32_t length = password_len;
	if (!write_all(auth_write, &length, sizeof(length)) || !write_all(auth_write, password, length))
		die("the authentication process exited");
	checking_characters = password_characters();
	clear_password();
	state = CHECKING;
}

static void
stop_repeat(void)
{
	struct itimerspec off = { 0 };
	timerfd_settime(repeat_timer, 0, &off, NULL);
	repeat_seat = NULL;
}

/* Act on one key press (or one repeat). */
static void
press(struct seat *seat, xkb_keycode_t code)
{
	if (state == CHECKING)
		return;
	xkb_keysym_t sym = xkb_state_key_get_one_sym(seat->state, code);
	bool ctrl = xkb_state_mod_name_is_active(seat->state, XKB_MOD_NAME_CTRL, XKB_STATE_MODS_EFFECTIVE) > 0;

	switch (sym) {
	case XKB_KEY_Return:
	case XKB_KEY_KP_Enter:
		submit();
		break;
	case XKB_KEY_Escape:
		clear_password();
		break;
	case XKB_KEY_BackSpace:
		if (ctrl) {
			clear_password();
		} else {
			while (password_len > 0 && (password[password_len - 1] & 0xc0) == 0x80)
				password[--password_len] = 0;
			if (password_len > 0)
				password[--password_len] = 0;
		}
		break;
	default:
		if (ctrl && (sym == XKB_KEY_u || sym == XKB_KEY_U)) {
			clear_password();
			break;
		}
		char text[16];
		int n = xkb_state_key_get_utf8(seat->state, code, text, sizeof(text));
		if (n > 0 && (unsigned char)text[0] >= 0x20 && text[0] != 0x7f
				&& password_len + n < PASSWORD_MAX) {
			memcpy(password + password_len, text, n);
			password_len += n;
		}
		explicit_bzero(text, sizeof(text));
	}
	keypresses++;
	if (state != CHECKING)
		state = password_len ? TYPING : (state == FAILED ? state : IDLE);
	render_all();
}

static void
keyboard_keymap(void *data, struct wl_keyboard *keyboard, uint32_t format, int32_t fd, uint32_t size)
{
	(void)keyboard;
	struct seat *seat = data;
	if (format != WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1) {
		close(fd);
		return;
	}
	char *map = mmap(NULL, size, PROT_READ, MAP_PRIVATE, fd, 0);
	close(fd);
	if (map == MAP_FAILED)
		return;
	struct xkb_keymap *keymap = xkb_keymap_new_from_string(xkb_context, map,
		XKB_KEYMAP_FORMAT_TEXT_V1, XKB_KEYMAP_COMPILE_NO_FLAGS);
	munmap(map, size);
	if (!keymap)
		return;
	if (repeat_seat == seat)
		stop_repeat();
	xkb_state_unref(seat->state);
	xkb_keymap_unref(seat->keymap);
	seat->keymap = keymap;
	seat->state = xkb_state_new(keymap);
}

static void
keyboard_enter(void *data, struct wl_keyboard *keyboard, uint32_t serial,
		struct wl_surface *surface, struct wl_array *keys)
{
	(void)data; (void)keyboard; (void)serial; (void)surface; (void)keys;
}

static void
keyboard_leave(void *data, struct wl_keyboard *keyboard, uint32_t serial, struct wl_surface *surface)
{
	(void)keyboard; (void)serial; (void)surface;
	if (repeat_seat == data)
		stop_repeat();
}

static void
keyboard_key(void *data, struct wl_keyboard *keyboard, uint32_t serial,
		uint32_t time, uint32_t key, uint32_t key_state)
{
	(void)keyboard; (void)serial; (void)time;
	struct seat *seat = data;
	if (!seat->state)
		return;
	xkb_keycode_t code = key + 8;
	if (key_state != WL_KEYBOARD_KEY_STATE_PRESSED) {
		if (repeat_seat == seat && repeat_key == code)
			stop_repeat();
		return;
	}
	press(seat, code);
	/* Repeat held characters and Backspace, not Enter or Escape. */
	xkb_keysym_t sym = xkb_state_key_get_one_sym(seat->state, code);
	if (repeat_rate > 0 && xkb_keymap_key_repeats(seat->keymap, code)
			&& sym != XKB_KEY_Return && sym != XKB_KEY_KP_Enter && sym != XKB_KEY_Escape) {
		struct itimerspec spec = {
			.it_value = { repeat_delay / 1000, (repeat_delay % 1000) * 1000000L },
			.it_interval = { 0, 1000000000L / repeat_rate },
		};
		repeat_seat = seat;
		repeat_key = code;
		timerfd_settime(repeat_timer, 0, &spec, NULL);
	} else if (repeat_seat) {
		stop_repeat();
	}
}

static void
keyboard_modifiers(void *data, struct wl_keyboard *keyboard, uint32_t serial,
		uint32_t depressed, uint32_t latched, uint32_t locked_mods, uint32_t group)
{
	(void)keyboard; (void)serial;
	struct seat *seat = data;
	if (!seat->state)
		return;
	xkb_state_update_mask(seat->state, depressed, latched, locked_mods, 0, 0, group);
	bool caps = xkb_state_mod_name_is_active(seat->state, XKB_MOD_NAME_CAPS, XKB_STATE_MODS_LOCKED) > 0;
	if (caps != caps_lock) {
		caps_lock = caps;
		render_all();
	}
}

static void
keyboard_repeat_info(void *data, struct wl_keyboard *keyboard, int32_t rate, int32_t delay)
{
	(void)data; (void)keyboard;
	repeat_rate = rate > 1000 ? 1000 : rate;
	repeat_delay = delay > 0 ? delay : 1;
}

static const struct wl_keyboard_listener keyboard_listener = {
	.keymap = keyboard_keymap,
	.enter = keyboard_enter,
	.leave = keyboard_leave,
	.key = keyboard_key,
	.modifiers = keyboard_modifiers,
	.repeat_info = keyboard_repeat_info,
};

static void
seat_capabilities(void *data, struct wl_seat *wl_seat, uint32_t capabilities)
{
	struct seat *seat = data;
	bool has_keyboard = capabilities & WL_SEAT_CAPABILITY_KEYBOARD;
	if (has_keyboard && !seat->keyboard) {
		seat->keyboard = wl_seat_get_keyboard(wl_seat);
		wl_keyboard_add_listener(seat->keyboard, &keyboard_listener, seat);
	} else if (!has_keyboard && seat->keyboard) {
		if (repeat_seat == seat)
			stop_repeat();
		wl_keyboard_release(seat->keyboard);
		seat->keyboard = NULL;
	}
}

static void
seat_name(void *data, struct wl_seat *wl_seat, const char *name)
{
	(void)data; (void)wl_seat; (void)name;
}

static const struct wl_seat_listener seat_listener = {
	.capabilities = seat_capabilities,
	.name = seat_name,
};

static void
destroy_seat(struct seat *seat)
{
	if (repeat_seat == seat)
		stop_repeat();
	if (seat->keyboard)
		wl_keyboard_release(seat->keyboard);
	xkb_state_unref(seat->state);
	xkb_keymap_unref(seat->keymap);
	wl_seat_release(seat->wl_seat);
	wl_list_remove(&seat->link);
	free(seat);
}

/* Registry */

static void
registry_global(void *data, struct wl_registry *registry, uint32_t name,
		const char *interface, uint32_t version)
{
	(void)data;
	if (!strcmp(interface, wl_compositor_interface.name) && version >= 4) {
		compositor = wl_registry_bind(registry, name, &wl_compositor_interface, 4);
	} else if (!strcmp(interface, wl_shm_interface.name)) {
		shm = wl_registry_bind(registry, name, &wl_shm_interface, 1);
	} else if (!strcmp(interface, ext_session_lock_manager_v1_interface.name)) {
		lock_manager = wl_registry_bind(registry, name, &ext_session_lock_manager_v1_interface, 1);
	} else if (!strcmp(interface, wl_output_interface.name) && version >= 3) {
		struct output *output = calloc(1, sizeof(*output));
		if (!output)
			return;
		output->name = name;
		output->scale = 1;
		output->wl_output = wl_registry_bind(registry, name, &wl_output_interface, 3);
		wl_output_add_listener(output->wl_output, &output_listener, output);
		wl_list_insert(&outputs, &output->link);
		if (session_lock)
			create_lock_surface(output);
	} else if (!strcmp(interface, wl_seat_interface.name) && version >= 5) {
		struct seat *seat = calloc(1, sizeof(*seat));
		if (!seat)
			return;
		seat->name = name;
		seat->wl_seat = wl_registry_bind(registry, name, &wl_seat_interface, 5);
		wl_seat_add_listener(seat->wl_seat, &seat_listener, seat);
		wl_list_insert(&seats, &seat->link);
	}
}

static void
registry_global_remove(void *data, struct wl_registry *registry, uint32_t name)
{
	(void)data; (void)registry;
	struct output *output, *next_output;
	wl_list_for_each_safe(output, next_output, &outputs, link)
		if (output->name == name)
			destroy_output(output);
	struct seat *seat, *next_seat;
	wl_list_for_each_safe(seat, next_seat, &seats, link)
		if (seat->name == name)
			destroy_seat(seat);
}

static const struct wl_registry_listener registry_listener = {
	.global = registry_global,
	.global_remove = registry_global_remove,
};

/* Main */

static int
minute_timer(void)
{
	int fd = timerfd_create(CLOCK_REALTIME, TFD_CLOEXEC);
	if (fd < 0)
		die("timerfd failed");
	/* Fire at each minute boundary, also after the clock is changed. */
	struct itimerspec spec = { .it_interval = { 60, 0 } };
	time_t now = time(NULL);
	spec.it_value.tv_sec = now - now % 60 + 60;
	if (timerfd_settime(fd, TFD_TIMER_ABSTIME | TFD_TIMER_CANCEL_ON_SET, &spec, NULL))
		die("timerfd failed");
	return fd;
}

/* pam_faillock reports "(N minutes left to unlock)"; the lockout then ends at
 * the start of the minute N minutes from now, rounded up. */
static void
read_lockout(const char *text)
{
	const char *open = strchr(text, '(');
	int minutes;
	if (open && sscanf(open, "(%d minute", &minutes) == 1 && minutes > 0 && minutes < 100000) {
		time_t end = time(NULL) + (time_t)minutes * 60;
		locked_until = end + 59 - (end + 59) % 60;
	}
}

static void
handle_auth_result(void)
{
	uint8_t result;
	uint16_t length;
	if (!read_all(auth_read, &result, 1) || !read_all(auth_read, &length, sizeof(length))
			|| length >= MESSAGE_MAX || !read_all(auth_read, pam_message, length))
		die("the authentication process exited");
	pam_message[length] = '\0';
	if (result) {
		ext_session_lock_v1_unlock_and_destroy(session_lock);
		wl_display_roundtrip(display);
		exit(0);
	}
	read_lockout(pam_message);
	state = FAILED;
	render_all();
}

int
main(int argc, char *argv[])
{
	for (int i = 1; i < argc; i++) {
		if (!strcmp(argv[i], "-f") || !strcmp(argv[i], "-fork-on-lock"))
			fork_on_lock = true;
		else {
			fprintf(stderr, "usage: voidlock [-f]\n"
				"  -f  return once the session is locked (for swayidle's before-sleep)\n");
			return 2;
		}
	}
	setlocale(LC_ALL, "");
	/* No core dumps or ptrace attach that could expose the password. */
	prctl(PR_SET_DUMPABLE, 0);
	signal(SIGPIPE, SIG_IGN);

	struct passwd *pw = getpwuid(getuid());
	if (!pw)
		die("unknown user");
	char host[128] = "";
	gethostname(host, sizeof(host) - 1);
	snprintf(detail, sizeof(detail), "%s@%s", pw->pw_name, host);

	/* The PAM child is forked before anything else is loaded. */
	start_auth_child(pw->pw_name);
	/* So is the image decoder, which exits once the wallpaper is read. */
	load_wallpaper();

	password = mmap(NULL, PASSWORD_MAX, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
	if (password == MAP_FAILED || mlock(password, PASSWORD_MAX) != 0)
		die("could not lock the password buffer in memory");

	wl_list_init(&outputs);
	wl_list_init(&seats);
	xkb_context = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
	if (!xkb_context)
		die("xkbcommon failed");
	fcft_init(FCFT_LOG_COLORIZE_NEVER, false, FCFT_LOG_CLASS_ERROR);
	fonts_for(1);

	repeat_timer = timerfd_create(CLOCK_MONOTONIC, TFD_CLOEXEC);
	if (repeat_timer < 0)
		die("timerfd failed");

	display = wl_display_connect(NULL);
	if (!display)
		die("cannot connect to the Wayland compositor");
	struct wl_registry *registry = wl_display_get_registry(display);
	wl_registry_add_listener(registry, &registry_listener, NULL);
	wl_display_roundtrip(display);
	if (!compositor || !shm || !lock_manager)
		die("the compositor does not support ext-session-lock-v1");

	session_lock = ext_session_lock_manager_v1_lock(lock_manager);
	ext_session_lock_v1_add_listener(session_lock, &lock_listener, NULL);
	struct output *output;
	wl_list_for_each(output, &outputs, link)
		create_lock_surface(output);

	int timer = minute_timer();
	struct pollfd fds[] = {
		{ .fd = wl_display_get_fd(display), .events = POLLIN },
		{ .fd = auth_read, .events = POLLIN },
		{ .fd = timer, .events = POLLIN },
		{ .fd = repeat_timer, .events = POLLIN },
	};
	for (;;) {
		while (wl_display_prepare_read(display) != 0)
			wl_display_dispatch_pending(display);
		wl_display_flush(display);
		if (poll(fds, LENGTH(fds), -1) < 0) {
			wl_display_cancel_read(display);
			if (errno == EINTR)
				continue;
			die("poll failed");
		}
		if (fds[0].revents & POLLIN) {
			if (wl_display_read_events(display) < 0)
				die("lost the Wayland connection");
		} else {
			wl_display_cancel_read(display);
		}
		if (fds[0].revents & (POLLERR | POLLHUP))
			die("lost the Wayland connection");
		wl_display_dispatch_pending(display);

		if (fds[1].revents & (POLLIN | POLLHUP))
			handle_auth_result();
		if (fds[2].revents & POLLIN) {
			uint64_t expirations;
			if (read(timer, &expirations, sizeof(expirations)) < 0 && errno == ECANCELED) {
				close(timer);
				timer = fds[2].fd = minute_timer();
			}
			if (locked_until && time(NULL) >= locked_until) {
				locked_until = 0;
				if (state == FAILED)
					state = IDLE;
			}
			render_all();
		}
		if (fds[3].revents & POLLIN) {
			uint64_t expirations = 0;
			if (read(repeat_timer, &expirations, sizeof(expirations)) > 0 && repeat_seat && repeat_seat->state) {
				if (expirations > 50)
					expirations = 50;
				while (expirations-- && repeat_seat)
					press(repeat_seat, repeat_key);
			}
		}
		wl_list_for_each(output, &outputs, link)
			if (output->dirty)
				render(output);
	}
}
