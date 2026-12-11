// Pure C helpers (no Foundation) so they can be tested on a PC.
#ifndef TB_REMUX_H
#define TB_REMUX_H
#include <stddef.h>

// What is really inside an audio file, regardless of its extension.
enum { TB_FMT_UNKNOWN = 0, TB_FMT_MP3 = 1, TB_FMT_MP4 = 2, TB_FMT_MP4_FRAGMENTED = 3, TB_FMT_WEBM = 4, TB_FMT_ADTS = 5, TB_FMT_OTHER_OK = 6 };

// Looks at the first bytes of the file. *mp4Offset = where the MP4 starts (after any ID3 tag).
int tb_sniff(const char *path, long *mp4Offset);

// Rewrites a fragmented MP4 (YouTube/DASH) AAC stream as a plain ADTS .aac file. No re-encoding.
// Returns 0 on success and sets *seconds. Negative = failure.
int tb_remux_fmp4_to_adts(const char *src, long mp4Offset, const char *dst, double *seconds);

// Copies an MP4 that hides behind an ID3 tag / wrong extension into a clean .m4a. Returns 0 on success.
int tb_copy_from(const char *src, long offset, const char *dst);

// ID3v2 reader. Calls cb for every frame with its 4-char id (3-char for v2.2) and raw body bytes.
typedef void (*tb_id3_cb)(void *ctx, const char *fid, const unsigned char *body, size_t len);
int tb_id3_frames(const char *path, tb_id3_cb cb, void *ctx);

#endif
