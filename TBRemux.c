#include "TBRemux.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/stat.h>

typedef struct { const unsigned char *p; size_t n; int fd; } TBMap;

static int tb_map(const char *path, TBMap *m) {
    struct stat st; m->p = NULL; m->n = 0;
    m->fd = open(path, O_RDONLY); if (m->fd < 0) return -1;
    if (fstat(m->fd, &st) != 0 || st.st_size < 16) { close(m->fd); return -1; }
    void *p = mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_PRIVATE, m->fd, 0);
    if (p == MAP_FAILED) { close(m->fd); return -1; }
    m->p = (const unsigned char *)p; m->n = (size_t)st.st_size; return 0;
}
static void tb_unmap(TBMap *m) { if (m->p) munmap((void *)m->p, m->n); if (m->fd >= 0) close(m->fd); m->p = NULL; }

static uint32_t be32(const unsigned char *p) { return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3]; }
static uint64_t be64(const unsigned char *p) { return ((uint64_t)be32(p) << 32) | be32(p + 4); }
static uint32_t synchsafe(const unsigned char *p) { return ((uint32_t)(p[0] & 0x7F) << 21) | ((uint32_t)(p[1] & 0x7F) << 14) | ((uint32_t)(p[2] & 0x7F) << 7) | (p[3] & 0x7F); }

static long id3_skip(const unsigned char *d, size_t n) {
    long off = 0;
    while ((size_t)off + 10 <= n && d[off] == 'I' && d[off + 1] == 'D' && d[off + 2] == '3') {
        uint32_t sz = synchsafe(d + off + 6);
        off += 10 + sz + ((d[off + 5] & 0x10) ? 10 : 0);   // footer present
    }
    return off;
}

// Box walking -----------------------------------------------------------------
typedef struct { size_t start, body, end; char type[5]; } Box;

static int box_at(const unsigned char *d, size_t pos, size_t lim, Box *b) {
    if (pos + 8 > lim) return 0;
    uint64_t sz = be32(d + pos); size_t hdr = 8;
    if (sz == 1) { if (pos + 16 > lim) return 0; sz = be64(d + pos + 8); hdr = 16; }
    else if (sz == 0) sz = lim - pos;
    if (sz < hdr || pos + sz > lim) return 0;
    memcpy(b->type, d + pos + 4, 4); b->type[4] = 0;
    b->start = pos; b->body = pos + hdr; b->end = pos + (size_t)sz; return 1;
}
static int child(const unsigned char *d, size_t from, size_t to, const char *type, Box *out) {
    Box b; size_t p = from;
    while (box_at(d, p, to, &b)) { if (!memcmp(b.type, type, 4)) { *out = b; return 1; } p = b.end; }
    return 0;
}

int tb_sniff(const char *path, long *mp4Offset) {
    TBMap m; *mp4Offset = 0;
    if (tb_map(path, &m) != 0) return TB_FMT_UNKNOWN;
    const unsigned char *d = m.p; size_t n = m.n; int fmt = TB_FMT_UNKNOWN;
    long off = id3_skip(d, n);
    if ((size_t)off + 12 <= n) {
        const unsigned char *q = d + off;
        if (!memcmp(q + 4, "ftyp", 4)) {
            *mp4Offset = off; fmt = TB_FMT_MP4;
            Box b; size_t p = (size_t)off; int seen = 0;
            while (box_at(d, p, n, &b) && seen < 64) { if (!memcmp(b.type, "moof", 4)) { fmt = TB_FMT_MP4_FRAGMENTED; break; } p = b.end; seen++; }
        }
        else if (q[0] == 0x1A && q[1] == 0x45 && q[2] == 0xDF && q[3] == 0xA3) fmt = TB_FMT_WEBM;
        else if (q[0] == 0xFF && (q[1] & 0xF6) == 0xF0) fmt = TB_FMT_ADTS;
        else if (q[0] == 0xFF && (q[1] & 0xE0) == 0xE0) fmt = TB_FMT_MP3;
        else if (!memcmp(q, "RIFF", 4) || !memcmp(q, "FORM", 4) || !memcmp(q, "caff", 4)) fmt = TB_FMT_OTHER_OK;
        else if (off > 0) fmt = TB_FMT_MP3;   // ID3 then something: assume MP3
    }
    tb_unmap(&m); return fmt;
}

// Reads an MPEG-4 descriptor length (1-4 bytes, 7 bits each).
static size_t desc_len(const unsigned char *d, size_t *p, size_t end) {
    size_t len = 0;
    for (int i = 0; i < 4 && *p < end; i++) { unsigned char c = d[(*p)++]; len = (len << 7) | (c & 0x7F); if (!(c & 0x80)) break; }
    return len;
}

// Finds the AudioSpecificConfig inside esds. Returns its offset and length.
static int find_asc(const unsigned char *d, const Box *esds, size_t *ascOff, size_t *ascLen) {
    size_t p = esds->body + 4, end = esds->end;
    if (p >= end || d[p] != 0x03) return 0;
    p++; desc_len(d, &p, end);
    p += 2; if (p >= end) return 0;
    unsigned char fl = d[p++];
    if (fl & 0x80) p += 2;
    if (fl & 0x40) { if (p >= end) return 0; p += 1 + d[p]; }
    if (fl & 0x20) p += 2;
    if (p >= end || d[p] != 0x04) return 0;
    p++; desc_len(d, &p, end); p += 13;
    if (p >= end || d[p] != 0x05) return 0;
    p++; size_t l = desc_len(d, &p, end);
    if (l < 2 || p + l > end) return 0;
    *ascOff = p; *ascLen = l; return 1;
}

static const int SR[13] = {96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350};

int tb_remux_fmp4_to_adts(const char *src, long mp4Offset, const char *dst, double *seconds) {
    TBMap m; if (tb_map(src, &m) != 0) return -1;
    const unsigned char *d = m.p; size_t n = m.n; int rc = -2;
    FILE *out = NULL; unsigned char *buf = NULL;
    Box moov, trak, mdia, minf, stbl, stsd, mvex, trex;
    if (!child(d, (size_t)mp4Offset, n, "moov", &moov)) goto done;

    // --- audio config (first trak that has an mp4a entry)
    int obj = 0, sfi = -1, chans = 0; uint32_t trexSize = 0; int found = 0;
    size_t p = moov.body; Box b;
    while (!found && box_at(d, p, moov.end, &b)) {
        p = b.end;
        if (memcmp(b.type, "trak", 4)) continue;
        trak = b;
        if (!child(d, trak.body, trak.end, "mdia", &mdia) || !child(d, mdia.body, mdia.end, "minf", &minf) ||
            !child(d, minf.body, minf.end, "stbl", &stbl) || !child(d, stbl.body, stbl.end, "stsd", &stsd)) continue;
        Box ent; if (!box_at(d, stsd.body + 8, stsd.end, &ent) || memcmp(ent.type, "mp4a", 4)) continue;
        int ver = (int)((d[ent.body + 8] << 8) | d[ent.body + 9]);
        size_t kids = ent.body + 28 + (ver == 1 ? 16 : (ver == 2 ? 36 : 0));
        Box esds; if (!child(d, kids, ent.end, "esds", &esds)) continue;
        size_t ao, al; if (!find_asc(d, &esds, &ao, &al)) continue;
        uint32_t bits = ((uint32_t)d[ao] << 8) | d[ao + 1];
        obj = (int)(bits >> 11);
        sfi = (int)((bits >> 7) & 0xF);
        chans = (int)((bits >> 3) & 0xF);
        if (obj == 31 || sfi == 15) { rc = -3; goto done; }     // escape codes: unusual stream, give up
        if (obj == 5 || obj == 29) obj = 2;                      // HE-AAC: ADTS carries the AAC-LC core, decoder finds SBR itself
        found = 1;
    }
    if (!found || sfi < 0 || sfi > 12 || chans < 1 || chans > 7 || obj < 1 || obj > 4) { rc = -4; goto done; }
    if (child(d, moov.body, moov.end, "mvex", &mvex) && child(d, mvex.body, mvex.end, "trex", &trex) && trex.end - trex.body >= 24)
        trexSize = be32(d + trex.body + 16);

    out = fopen(dst, "wb"); if (!out) { rc = -5; goto done; }
    buf = malloc(1 << 16); size_t bl = 0;
    unsigned long frames = 0;
    unsigned char h[7];
    h[0] = 0xFF; h[1] = 0xF1;
    h[2] = (unsigned char)((((obj - 1) & 3) << 6) | ((sfi & 0xF) << 2) | ((chans >> 2) & 1));
    h[6] = 0xFC;

    // --- walk fragments
    p = (size_t)mp4Offset;
    while (box_at(d, p, n, &b)) {
        size_t next = b.end;
        if (!memcmp(b.type, "moof", 4)) {
            size_t moofStart = b.start, q = b.body; Box traf;
            while (box_at(d, q, b.end, &traf)) {
                q = traf.end;
                if (memcmp(traf.type, "traf", 4)) continue;
                Box tfhd; if (!child(d, traf.body, traf.end, "tfhd", &tfhd)) continue;
                uint32_t tf = be32(d + tfhd.body) & 0xFFFFFF; size_t t = tfhd.body + 8;
                size_t base = moofStart; uint32_t defSize = trexSize;
                if (tf & 0x01) { base = (size_t)mp4Offset + (size_t)be64(d + t); t += 8; }
                if (tf & 0x02) t += 4;
                if (tf & 0x08) t += 4;
                if (tf & 0x10) { defSize = be32(d + t); t += 4; }
                size_t cursor = base; Box trun; size_t r = traf.body;
                while (box_at(d, r, traf.end, &trun)) {
                    r = trun.end;
                    if (memcmp(trun.type, "trun", 4)) continue;
                    uint32_t fl = be32(d + trun.body) & 0xFFFFFF, cnt = be32(d + trun.body + 4);
                    size_t u = trun.body + 8;
                    if (fl & 0x001) { int32_t off = (int32_t)be32(d + u); u += 4; cursor = (size_t)((long)base + off); }
                    if (fl & 0x004) u += 4;
                    for (uint32_t i = 0; i < cnt; i++) {
                        uint32_t sz = defSize;
                        if (fl & 0x100) u += 4;
                        if (fl & 0x200) { if (u + 4 > trun.end) break; sz = be32(d + u); u += 4; }
                        if (fl & 0x400) u += 4;
                        if (fl & 0x800) u += 4;
                        if (sz == 0 || sz > 8184 || cursor + sz > n) { rc = -6; goto done; }
                        size_t fl7 = sz + 7;
                        h[3] = (unsigned char)(((chans & 3) << 6) | ((fl7 >> 11) & 3));
                        h[4] = (unsigned char)((fl7 >> 3) & 0xFF);
                        h[5] = (unsigned char)(((fl7 & 7) << 5) | 0x1F);
                        if (bl + fl7 > (1 << 16)) { fwrite(buf, 1, bl, out); bl = 0; }
                        memcpy(buf + bl, h, 7); memcpy(buf + bl + 7, d + cursor, sz); bl += fl7;
                        cursor += sz; frames++;
                    }
                }
            }
        }
        p = next;
    }
    if (bl) fwrite(buf, 1, bl, out);
    if (!frames) { rc = -7; goto done; }
    *seconds = (double)frames * 1024.0 / (double)SR[sfi];
    rc = 0;
done:
    if (buf) free(buf);
    if (out) { fclose(out); if (rc != 0) remove(dst); }
    tb_unmap(&m);
    return rc;
}

int tb_copy_from(const char *src, long offset, const char *dst) {
    TBMap m; if (tb_map(src, &m) != 0) return -1;
    int rc = -1;
    if ((size_t)offset < m.n) {
        FILE *o = fopen(dst, "wb");
        if (o) {
            size_t left = m.n - (size_t)offset, w = 0;
            while (left) { size_t c = left > (1 << 20) ? (1 << 20) : left; if (fwrite(m.p + offset + w, 1, c, o) != c) break; w += c; left -= c; }
            fclose(o); rc = left ? -2 : 0; if (rc) remove(dst);
        }
    }
    tb_unmap(&m); return rc;
}

int tb_id3_frames(const char *path, tb_id3_cb cb, void *ctx) {
    TBMap m; if (tb_map(path, &m) != 0) return -1;
    const unsigned char *d = m.p; size_t n = m.n;
    if (n < 10 || memcmp(d, "ID3", 3)) { tb_unmap(&m); return -2; }
    int ver = d[3]; unsigned char flags = d[5]; size_t end = 10 + synchsafe(d + 6), p = 10;
    if (end > n) end = n;
    if (flags & 0x40) p += (ver == 4) ? synchsafe(d + 10) : 4 + be32(d + 10);
    if (ver == 2) {
        while (p + 6 <= end && d[p]) {
            size_t sz = ((size_t)d[p + 3] << 16) | ((size_t)d[p + 4] << 8) | d[p + 5];
            if (p + 6 + sz > end) break;
            char id[5] = {(char)d[p], (char)d[p + 1], (char)d[p + 2], 0, 0};
            cb(ctx, id, d + p + 6, sz); p += 6 + sz;
        }
    } else {
        while (p + 10 <= end && d[p]) {
            size_t sz = (ver == 4) ? synchsafe(d + p + 4) : be32(d + p + 4);
            if (p + 10 + sz > end) break;
            char id[5] = {(char)d[p], (char)d[p + 1], (char)d[p + 2], (char)d[p + 3], 0};
            cb(ctx, id, d + p + 10, sz); p += 10 + sz;
        }
    }
    tb_unmap(&m); return 0;
}
