/*
 * ndg_web - RAM-only HTTP/1.1 server for the NDG phone web interface + OTA updater.
 *
 * Serves a small self-contained mobile page on the wireless Android Auto hotspot
 * (default 10.10.0.1:8080, bound to that address only). Mutating endpoints need the
 * per-boot token (X-NDG-Token header, injected into the page); actions go through the
 * existing /tmp/.ndg_tap/ channel and OTA uploads are SHA-256 checked in-process.
 *
 * Usage:
 *   ndg_web [PORT] [--bind IP] [--token-file PATH] [--ota-script PATH]
 *           [--settings PATH] [--state-dir DIR]
 *   ndg_web --self-test
 *
 * Defaults: PORT 8080, --bind 10.10.0.1, --token-file /tmp/.ndg_web.token,
 * --ota-script /tmp/.ndg_rt/modules/webui/ota-update.sh, --settings /tmp/.ndg_settings.conf,
 * --state-dir /tmp (other state files live under it: .ndg_tap, .ndg_ota.zip,
 * .ndg_ota_status.json, .ndg_aa_status, .ndg_aa_session, .ndg_web_phone, .ndg_build.json,
 * .ndg_stick_dir, .ndg_car.conf).
 */
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>
#include <utime.h>

#include "ndg_web_ui.h"

static volatile sig_atomic_t g_stop = 0;
static void on_sig(int sig) { (void)sig; g_stop = 1; }

static char g_state[300] = "/tmp";
static char g_token[96] = "";
static char g_settings[320] = "/tmp/.ndg_settings.conf";
static char g_ota_script[320] = "/tmp/.ndg_rt/modules/webui/ota-update.sh";
/* "Update page mode": while this flag file holds an epoch in the future, the car DNS answers every A query with
   10.10.0.1 and :80 answers /generate_204 with 204, so Android validates the AA hotspot as "has internet" and the
   phone browser routes http://10.10.0.1 over the hotspot instead of the cellular default network. OFF = DNS REFUSED /
   503, the phone stays on cellular (normal driving). Expiry is enforced here, so a forgotten mode turns itself off. */
static char g_flagfile[256] = "/tmp/.ndg_web_validate";
static int g_dns_port = 53;
static int validate_mode_on(void) {
    FILE *f = fopen(g_flagfile, "r");
    if (!f) return 0;
    long exp = 0;
    int got = fscanf(f, "%ld", &exp);
    fclose(f);
    if (got != 1 || exp <= 0) return 0;
    if (time(NULL) > exp) { unlink(g_flagfile); return 0; }
    return 1;
}

/* ------------------------------------------------------------------ buffers / helpers */

typedef struct { char *s; size_t n, cap; } jb;

static void jb_init(jb *b, size_t cap) {
    b->s = (char *)malloc(cap);
    if (!b->s) { b->n = b->cap = 0; return; }
    b->cap = cap; b->n = 0; b->s[0] = 0;
}
static void jb_reserve(jb *b, size_t extra) {
    if (!b->s) return;
    if (b->n + extra + 1 <= b->cap) return;
    size_t nc = b->cap ? b->cap * 2 : 1024;
    while (nc < b->n + extra + 1) nc *= 2;
    char *p = (char *)realloc(b->s, nc);
    if (!p) return;
    b->s = p; b->cap = nc;
}
static void jb_addn(jb *b, const char *s, size_t n) {
    if (!b->s) return;
    jb_reserve(b, n);
    if (b->n + n + 1 > b->cap) return;
    memcpy(b->s + b->n, s, n);
    b->n += n; b->s[b->n] = 0;
}
static void jb_add(jb *b, const char *s) { if (s) jb_addn(b, s, strlen(s)); }
static void jb_addc(jb *b, char c) { jb_addn(b, &c, 1); }
static void jb_addf(jb *b, const char *fmt, ...) {
    char tmp[256];
    va_list ap; va_start(ap, fmt);
    int n = vsnprintf(tmp, sizeof(tmp), fmt, ap);
    va_end(ap);
    if (n < 0) return;
    if ((size_t)n < sizeof(tmp)) { jb_addn(b, tmp, (size_t)n); return; }
    char *big = (char *)malloc((size_t)n + 1);
    if (!big) return;
    va_start(ap, fmt); vsnprintf(big, (size_t)n + 1, fmt, ap); va_end(ap);
    jb_addn(b, big, (size_t)n);
    free(big);
}
static void jb_str(jb *b, const char *s) {
    jb_addc(b, '"');
    if (s) {
        for (; *s; s++) {
            unsigned char c = (unsigned char)*s;
            if (c == '"') jb_add(b, "\\\"");
            else if (c == '\\') jb_add(b, "\\\\");
            else if (c == '\n') jb_add(b, "\\n");
            else if (c == '\r') jb_add(b, "\\r");
            else if (c == '\t') jb_add(b, "\\t");
            else if (c < 0x20) { char t[8]; snprintf(t, sizeof(t), "\\u%04x", c); jb_add(b, t); }
            else jb_addc(b, (char)c);
        }
    }
    jb_addc(b, '"');
}

static void spath(char *out, size_t cap, const char *name) {
    snprintf(out, cap, "%s/%s", g_state, name);
}

static int write_all(int fd, const void *buf, size_t len) {
    const char *p = (const char *)buf;
    while (len > 0) {
        ssize_t n = write(fd, p, len);
        if (n < 0) {
            if (errno == EINTR) { if (g_stop) return -1; continue; }
            return -1;
        }
        p += n; len -= (size_t)n;
    }
    return 0;
}

static void send_resp(int fd, const char *status, const char *ctype, const char *body, size_t blen) {
    char hdr[512];
    int n = snprintf(hdr, sizeof(hdr),
        "HTTP/1.1 %s\r\n"
        "Content-Type: %s\r\n"
        "Content-Length: %zu\r\n"
        "Cache-Control: no-store\r\n"
        "X-Content-Type-Options: nosniff\r\n"
        "Connection: close\r\n\r\n",
        status, ctype, blen);
    if (n > 0) write_all(fd, hdr, (size_t)n);
    if (body && blen > 0) write_all(fd, body, blen);
}

static void send_json(int fd, const char *status, const char *json) {
    send_resp(fd, status, "application/json", json, strlen(json));
}

static char *read_file_text(const char *path, size_t max_bytes) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) return NULL;
    char *buf = (char *)malloc(max_bytes + 1);
    if (!buf) { close(fd); return NULL; }
    size_t got = 0;
    while (got < max_bytes) {
        ssize_t n = read(fd, buf + got, max_bytes - got);
        if (n < 0) { if (errno == EINTR) continue; break; }
        if (n == 0) break;
        got += (size_t)n;
    }
    close(fd);
    buf[got] = '\0';
    return buf;
}

static void strip_trailing_ws(char *s) {
    size_t n = strlen(s);
    while (n > 0 && (s[n - 1] == '\r' || s[n - 1] == '\n' || s[n - 1] == ' ' || s[n - 1] == '\t')) s[--n] = '\0';
}

static int looks_json(const char *s) {
    if (!s) return 0;
    while (*s && isspace((unsigned char)*s)) s++;
    return (*s == '{' || *s == '[');
}

/* ------------------------------------------------------------------ SHA-256 */

typedef struct {
    uint32_t state[8];
    uint64_t bitlen;
    unsigned char data[64];
    size_t datalen;
} sha256_ctx;

static const uint32_t SHA256_K[64] = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
};

static uint32_t rotr32(uint32_t x, unsigned n) { return (x >> n) | (x << (32 - n)); }

static void sha256_transform(sha256_ctx *ctx, const unsigned char data[64]) {
    uint32_t m[64];
    for (int i = 0; i < 16; i++)
        m[i] = ((uint32_t)data[i * 4] << 24) | ((uint32_t)data[i * 4 + 1] << 16) |
               ((uint32_t)data[i * 4 + 2] << 8) | (uint32_t)data[i * 4 + 3];
    for (int i = 16; i < 64; i++) {
        uint32_t s0 = rotr32(m[i - 15], 7) ^ rotr32(m[i - 15], 18) ^ (m[i - 15] >> 3);
        uint32_t s1 = rotr32(m[i - 2], 17) ^ rotr32(m[i - 2], 19) ^ (m[i - 2] >> 10);
        m[i] = m[i - 16] + s0 + m[i - 7] + s1;
    }
    uint32_t a = ctx->state[0], b = ctx->state[1], c = ctx->state[2], d = ctx->state[3];
    uint32_t e = ctx->state[4], f = ctx->state[5], g = ctx->state[6], h = ctx->state[7];
    for (int i = 0; i < 64; i++) {
        uint32_t S1 = rotr32(e, 6) ^ rotr32(e, 11) ^ rotr32(e, 25);
        uint32_t ch = (e & f) ^ ((~e) & g);
        uint32_t t1 = h + S1 + ch + SHA256_K[i] + m[i];
        uint32_t S0 = rotr32(a, 2) ^ rotr32(a, 13) ^ rotr32(a, 22);
        uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
        uint32_t t2 = S0 + maj;
        h = g; g = f; f = e; e = d + t1;
        d = c; c = b; b = a; a = t1 + t2;
    }
    ctx->state[0] += a; ctx->state[1] += b; ctx->state[2] += c; ctx->state[3] += d;
    ctx->state[4] += e; ctx->state[5] += f; ctx->state[6] += g; ctx->state[7] += h;
}

static void sha256_init(sha256_ctx *ctx) {
    ctx->datalen = 0; ctx->bitlen = 0;
    ctx->state[0] = 0x6a09e667; ctx->state[1] = 0xbb67ae85;
    ctx->state[2] = 0x3c6ef372; ctx->state[3] = 0xa54ff53a;
    ctx->state[4] = 0x510e527f; ctx->state[5] = 0x9b05688c;
    ctx->state[6] = 0x1f83d9ab; ctx->state[7] = 0x5be0cd19;
}

static void sha256_update(sha256_ctx *ctx, const void *data, size_t len) {
    const unsigned char *p = (const unsigned char *)data;
    for (size_t i = 0; i < len; i++) {
        ctx->data[ctx->datalen++] = p[i];
        if (ctx->datalen == 64) {
            sha256_transform(ctx, ctx->data);
            ctx->bitlen += 512;
            ctx->datalen = 0;
        }
    }
}

static void sha256_final(sha256_ctx *ctx, unsigned char hash[32]) {
    size_t i = ctx->datalen;
    ctx->bitlen += (uint64_t)ctx->datalen * 8;
    ctx->data[i++] = 0x80;
    if (i > 56) {
        while (i < 64) ctx->data[i++] = 0;
        sha256_transform(ctx, ctx->data);
        i = 0;
    }
    while (i < 56) ctx->data[i++] = 0;
    for (int j = 0; j < 8; j++)
        ctx->data[63 - j] = (unsigned char)(ctx->bitlen >> (j * 8));
    sha256_transform(ctx, ctx->data);
    for (int j = 0; j < 8; j++) {
        hash[j * 4] = (unsigned char)(ctx->state[j] >> 24);
        hash[j * 4 + 1] = (unsigned char)(ctx->state[j] >> 16);
        hash[j * 4 + 2] = (unsigned char)(ctx->state[j] >> 8);
        hash[j * 4 + 3] = (unsigned char)(ctx->state[j]);
    }
}

static void sha256_hex(const void *data, size_t len, char out[65]) {
    sha256_ctx ctx; unsigned char h[32];
    sha256_init(&ctx); sha256_update(&ctx, data, len); sha256_final(&ctx, h);
    static const char hx[] = "0123456789abcdef";
    for (int i = 0; i < 32; i++) { out[i * 2] = hx[h[i] >> 4]; out[i * 2 + 1] = hx[h[i] & 15]; }
    out[64] = 0;
}

/* ------------------------------------------------------------------ request parsing */

static int query_param(const char *query, const char *key, char *out, size_t cap) {
    size_t klen = strlen(key);
    const char *p = query;
    while (p && *p) {
        if (strncmp(p, key, klen) == 0 && p[klen] == '=') {
            const char *v = p + klen + 1;
            size_t i = 0;
            while (*v && *v != '&' && *v != ' ' && i + 1 < cap) {
                if (*v == '%' && v[1] && v[2] && isxdigit((unsigned char)v[1]) && isxdigit((unsigned char)v[2])) {
                    char hx[3] = { v[1], v[2], 0 };
                    out[i++] = (char)strtol(hx, NULL, 16);
                    v += 3;
                } else {
                    out[i++] = *v++;
                }
            }
            out[i] = '\0';
            return 1;
        }
        p = strchr(p, '&');
        if (p) p++;
    }
    return 0;
}

static int header_value(const char *hdr, const char *name, char *out, size_t cap) {
    size_t nl = strlen(name);
    const char *p = strchr(hdr, '\n');
    if (!p) return 0;
    p++;
    while (*p) {
        const char *e = strchr(p, '\n');
        size_t len = e ? (size_t)(e - p) : strlen(p);
        while (len > 0 && (p[len - 1] == '\r' || p[len - 1] == ' ' || p[len - 1] == '\t')) len--;
        if (len > nl && strncasecmp(p, name, nl) == 0 && p[nl] == ':') {
            const char *v = p + nl + 1;
            size_t vlen = len - nl - 1;
            while (vlen > 0 && (*v == ' ' || *v == '\t')) { v++; vlen--; }
            if (vlen >= cap) vlen = cap - 1;
            memcpy(out, v, vlen); out[vlen] = '\0';
            return 1;
        }
        if (!e) break;
        p = e + 1;
    }
    return 0;
}

static int token_ok(const char *hdr) {
    char tok[128];
    if (!g_token[0]) return 0;
    if (!header_value(hdr, "X-NDG-Token", tok, sizeof(tok))) return 0;
    return strcmp(tok, g_token) == 0;
}

static int valid_tap_id(const char *s) {
    if (!s || !s[0] || strlen(s) > 64) return 0;
    if (strstr(s, "..")) return 0;
    for (; *s; s++) {
        if (!(isalnum((unsigned char)*s) || *s == '.' || *s == '-' || *s == '_')) return 0;
    }
    return 1;
}

static const char *const TAP_WHITELIST[] = {
    "android-auto.wireless-start",
    "android-auto.wireless-stop",
    "android-auto.wireless-restart",
    "core.settings-apply",
    "webui.ota-update",
    "webui.dev-ap",
    NULL
};

static int tap_allowed(const char *id) {
    for (int i = 0; TAP_WHITELIST[i]; i++)
        if (strcmp(id, TAP_WHITELIST[i]) == 0) return 1;
    return 0;
}

static int trigger_tap(const char *tap_id) {
    if (!valid_tap_id(tap_id)) return -1;
    char path[400];
    snprintf(path, sizeof(path), "%s/.ndg_tap/%s", g_state, tap_id);
    int fd = open(path, O_RDONLY);
    if (fd < 0) return -1;
    char tmp[32];
    ssize_t r = read(fd, tmp, sizeof(tmp));
    (void)r;
    close(fd);
    /* bump atime explicitly in case the filesystem is not strictatime */
    struct stat st;
    if (stat(path, &st) == 0) {
        struct timeval tv[2];
        gettimeofday(&tv[0], NULL);
        tv[1].tv_sec = st.st_mtime; tv[1].tv_usec = 0;
        utimes(path, tv);
    }
    return 0;
}

static int handle_set_setting(const char *key, const char *val) {
    if (!key || !key[0] || strlen(key) > 32 || !val || !val[0] || strlen(val) > 8) return -1;
    for (const char *p = key; *p; p++)
        if (!(isupper((unsigned char)*p) || isdigit((unsigned char)*p) || *p == '_')) return -1;
    for (const char *p = val; *p; p++)
        if (!isdigit((unsigned char)*p)) return -1;
    /* only an existing choice file may be picked: never create one here */
    char choice[400];
    snprintf(choice, sizeof(choice), "%s/.ndg_tap/aa/%s_%s", g_state, key, val);
    int fd = open(choice, O_RDONLY);
    if (fd < 0) return -1;
    char tmp[8];
    ssize_t r = read(fd, tmp, sizeof(tmp));
    (void)r;
    close(fd);
    struct timeval tv[2];
    gettimeofday(&tv[0], NULL);
    tv[1] = tv[0];
    utimes(choice, tv);
    return trigger_tap("core.settings-apply");
}

/* ------------------------------------------------------------------ JSON builders */

static void build_settings_json(jb *b) {
    FILE *f = fopen(g_settings, "r");
    jb_addc(b, '{');
    int first = 1;
    if (f) {
        char line[256];
        while (fgets(line, sizeof(line), f)) {
            if (line[0] == '#' || !(line[0] >= 'A' && line[0] <= 'Z')) continue;
            char *eq = strchr(line, '=');
            if (!eq) continue;
            *eq = '\0';
            char *v = eq + 1;
            char *nl = strpbrk(v, "\r\n \t");
            if (nl) *nl = '\0';
            if (!v[0]) continue;
            int ok = 1;
            for (char *q = v; *q; q++) if (!isdigit((unsigned char)*q)) { ok = 0; break; }
            for (char *q = line; *q; q++) {
                char c = *q;
                if (!((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_')) { ok = 0; break; }
            }
            if (!ok || strlen(line) > 40 || strlen(v) > 9) continue;
            if (!first) jb_addc(b, ',');
            first = 0;
            jb_str(b, line);
            jb_addc(b, ':');
            jb_add(b, v);
        }
        fclose(f);
    }
    jb_addc(b, '}');
}

typedef struct { char key[48]; int vals[32]; int n; } choice_ent;

static int cmp_choice(const void *a, const void *b) {
    return strcmp(((const choice_ent *)a)->key, ((const choice_ent *)b)->key);
}
static int cmp_int(const void *a, const void *b) {
    int x = *(const int *)a, y = *(const int *)b;
    return (x > y) - (x < y);
}

static void build_choices_json(jb *b) {
    char dir[360];
    snprintf(dir, sizeof(dir), "%s/.ndg_tap/aa", g_state);
    DIR *d = opendir(dir);
    choice_ent *ents = NULL;
    int ne = 0, cap = 0;
    if (d) {
        struct dirent *de;
        while ((de = readdir(d))) {
            const char *nm = de->d_name;
            const char *us = strrchr(nm, '_');
            if (!us || us == nm) continue;
            size_t kl = (size_t)(us - nm);
            if (kl == 0 || kl >= sizeof(ents[0].key)) continue;
            int ok = (nm[0] >= 'A' && nm[0] <= 'Z');
            for (size_t i = 0; i < kl && ok; i++) {
                char c = nm[i];
                if (!((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_')) ok = 0;
            }
            const char *vs = us + 1;
            if (!*vs || strlen(vs) > 8) ok = 0;
            for (const char *q = vs; ok && *q; q++) if (!isdigit((unsigned char)*q)) ok = 0;
            if (!ok) continue;
            int v = atoi(vs);
            int idx = -1;
            for (int i = 0; i < ne; i++)
                if (strncmp(ents[i].key, nm, kl) == 0 && ents[i].key[kl] == '\0') { idx = i; break; }
            if (idx < 0) {
                if (ne == cap) {
                    int nc = cap ? cap * 2 : 32;
                    choice_ent *p = (choice_ent *)realloc(ents, (size_t)nc * sizeof(*p));
                    if (!p) break;
                    ents = p; cap = nc;
                }
                idx = ne++;
                memset(&ents[idx], 0, sizeof(ents[idx]));
                memcpy(ents[idx].key, nm, kl);
                ents[idx].key[kl] = '\0';
            }
            int dup = 0;
            for (int i = 0; i < ents[idx].n; i++) if (ents[idx].vals[i] == v) dup = 1;
            if (!dup && ents[idx].n < 32) ents[idx].vals[ents[idx].n++] = v;
        }
        closedir(d);
    }
    jb_addc(b, '{');
    if (ents) {
        qsort(ents, (size_t)ne, sizeof(*ents), cmp_choice);
        int first = 1;
        for (int i = 0; i < ne; i++) {
            if (ents[i].n == 0) continue;
            qsort(ents[i].vals, (size_t)ents[i].n, sizeof(int), cmp_int);
            if (!first) jb_addc(b, ',');
            first = 0;
            jb_str(b, ents[i].key);
            jb_addc(b, ':');
            jb_addc(b, '[');
            for (int j = 0; j < ents[i].n; j++) {
                if (j) jb_addc(b, ',');
                jb_addf(b, "%d", ents[i].vals[j]);
            }
            jb_addc(b, ']');
        }
        free(ents);
    }
    jb_addc(b, '}');
}

static int json_get_str(const char *json, const char *key, char *out, size_t cap) {
    char pat[64];
    snprintf(pat, sizeof(pat), "\"%s\"", key);
    const char *p = strstr(json, pat);
    if (!p) return 0;
    p += strlen(pat);
    while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
    if (*p != ':') return 0;
    p++;
    while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
    if (*p != '"') return 0;
    p++;
    size_t i = 0;
    while (*p && *p != '"' && i + 1 < cap) {
        if (*p == '\\' && p[1]) {
            p++;
            char c = *p;
            if (c == 'n') c = '\n';
            else if (c == 'r') c = '\r';
            else if (c == 't') c = '\t';
            out[i++] = c; p++;
        } else out[i++] = *p++;
    }
    out[i] = '\0';
    return 1;
}

static void get_build_info(char *ver, size_t vc, char *build, size_t bc,
                           char *name, size_t nc, char *built, size_t uc, char *car, size_t cc) {
    ver[0] = build[0] = name[0] = built[0] = car[0] = '\0';
    char p[360];
    spath(p, sizeof(p), ".ndg_build.json");
    char *j = read_file_text(p, 16384);
    if (j) {
        json_get_str(j, "ver", ver, vc);
        json_get_str(j, "build", build, bc);
        json_get_str(j, "name", name, nc);
        json_get_str(j, "built", built, uc);
        json_get_str(j, "car", car, cc);
        free(j);
    }
    if (!ver[0] || !build[0] || !name[0] || !built[0]) {
        spath(p, sizeof(p), ".ndg_stick_dir");
        char *s = read_file_text(p, 512);
        if (s) {
            strip_trailing_ws(s);
            if (s[0]) {
                char bp[700];
                snprintf(bp, sizeof(bp), "%s/ndg-build.conf", s);
                FILE *f = fopen(bp, "r");
                if (f) {
                    char line[256];
                    while (fgets(line, sizeof(line), f)) {
                        strip_trailing_ws(line);
                        if (!ver[0] && strncmp(line, "NDG_VER=", 8) == 0) snprintf(ver, vc, "%.*s", (int)vc - 1, line + 8);
                        if (!build[0] && strncmp(line, "NDG_BUILD=", 10) == 0) snprintf(build, bc, "%.*s", (int)bc - 1, line + 10);
                        if (!name[0] && strncmp(line, "NDG_NAME=", 9) == 0) snprintf(name, nc, "%.*s", (int)nc - 1, line + 9);
                        if (!built[0] && strncmp(line, "NDG_BUILT=", 10) == 0) snprintf(built, uc, "%.*s", (int)uc - 1, line + 10);
                    }
                    fclose(f);
                }
            }
            free(s);
        }
    }
    if (!car[0]) {
        spath(p, sizeof(p), ".ndg_car.conf");
        FILE *f = fopen(p, "r");
        if (f) {
            char line[128];
            while (fgets(line, sizeof(line), f)) {
                if (strncmp(line, "CARTYPE=", 8) == 0) {
                    char *v = line + 8;
                    char *nl = strpbrk(v, "\r\n");
                    if (nl) *nl = '\0';
                    snprintf(car, cc, "%.*s", (int)cc - 1, v);
                    break;
                }
            }
            fclose(f);
        }
    }
}

static int read_phone(char *name, size_t nc, char *mac, size_t mc) {
    name[0] = mac[0] = '\0';
    char p[360];
    spath(p, sizeof(p), ".ndg_web_phone");
    FILE *f = fopen(p, "r");
    if (!f) return 0;
    char line[256];
    while (fgets(line, sizeof(line), f)) {
        strip_trailing_ws(line);
        if (strncmp(line, "name=", 5) == 0) snprintf(name, nc, "%.*s", (int)nc - 1, line + 5);
        else if (strncmp(line, "mac=", 4) == 0) snprintf(mac, mc, "%.*s", (int)mc - 1, line + 4);
    }
    fclose(f);
    return name[0] || mac[0];
}

static void handle_api_all(int fd) {
    char ver[96], build[48], name[96], built[48], car[48];
    get_build_info(ver, sizeof(ver), build, sizeof(build), name, sizeof(name), built, sizeof(built), car, sizeof(car));

    jb b;
    jb_init(&b, 8192);
    if (!b.s) { send_json(fd, "500 Internal Server Error", "{\"ok\":0,\"err\":\"oom\"}"); return; }

    jb_add(&b, "{\"ver\":");
    jb_str(&b, ver);
    jb_add(&b, ",\"build\":");
    jb_str(&b, build);
    jb_add(&b, ",\"name\":");
    jb_str(&b, name);
    jb_add(&b, ",\"built\":");
    jb_str(&b, built);
    jb_add(&b, ",\"car\":");
    jb_str(&b, car);
    jb_add(&b, ",\"settings\":");
    build_settings_json(&b);
    jb_add(&b, ",\"choices\":");
    build_choices_json(&b);

    char p[360];
    spath(p, sizeof(p), ".ndg_ota_status.json");
    char *ota = read_file_text(p, 2048);
    jb_add(&b, ",\"ota\":");
    if (ota && looks_json(ota)) {
        char *s = ota;
        while (*s && isspace((unsigned char)*s)) s++;
        char *e = s + strlen(s);
        while (e > s && isspace((unsigned char)e[-1])) *--e = '\0';
        jb_add(&b, s);
    } else jb_add(&b, "null");
    free(ota);

    spath(p, sizeof(p), ".ndg_aa_status");
    char *aast = read_file_text(p, 1024);
    if (aast) strip_trailing_ws(aast);
    spath(p, sizeof(p), ".ndg_aa_session");
    char *aase = read_file_text(p, 512);
    if (aase) strip_trailing_ws(aase);
    jb_add(&b, ",\"aa\":{\"status\":");
    jb_str(&b, aast ? aast : "");
    jb_add(&b, ",\"session\":");
    jb_str(&b, aase ? aase : "");
    jb_addc(&b, '}');
    free(aast); free(aase);

    char phn[96], phm[64];
    jb_add(&b, ",\"phone\":");
    if (read_phone(phn, sizeof(phn), phm, sizeof(phm))) {
        jb_add(&b, "{\"name\":");
        jb_str(&b, phn);
        jb_add(&b, ",\"mac\":");
        jb_str(&b, phm);
        jb_addc(&b, '}');
    } else jb_add(&b, "null");

    jb_add(&b, ",\"validate\":"); jb_addc(&b, validate_mode_on() ? '1' : '0');
    jb_add(&b, ",\"taps\":[");
    for (int i = 0; TAP_WHITELIST[i]; i++) {
        if (i) jb_addc(&b, ',');
        jb_str(&b, TAP_WHITELIST[i]);
    }
    jb_add(&b, "]}");

    if (b.s) send_resp(fd, "200 OK", "application/json", b.s, b.n);
    else send_json(fd, "500 Internal Server Error", "{\"ok\":0,\"err\":\"oom\"}");
    free(b.s);
}

/* ------------------------------------------------------------------ OTA upload */

static void write_ota_status(const char *state, const char *msg) {
    char p[360], tmp[400];
    spath(p, sizeof(p), ".ndg_ota_status.json");
    snprintf(tmp, sizeof(tmp), "%s.tmp", p);
    FILE *f = fopen(tmp, "w");
    if (!f) return;
    fprintf(f, "{\"state\":\"%s\",\"msg\":\"%s\"}\n", state, msg);
    fclose(f);
    rename(tmp, p);
}

static int feed_upload(int ofd, sha256_ctx *sh, unsigned char magic[4], size_t *mn,
                       const char *buf, size_t n) {
    if (*mn < 4) {
        size_t c = 4 - *mn;
        if (c > n) c = n;
        memcpy(magic + *mn, buf, c);
        *mn += c;
    }
    sha256_update(sh, buf, n);
    return write_all(ofd, buf, n);
}

static void handle_upload(int cfd, const char *hdr, const char *body_start,
                          size_t body_have, const char *query) {
    char clbuf[32];
    if (!header_value(hdr, "Content-Length", clbuf, sizeof(clbuf))) {
        send_json(cfd, "411 Length Required", "{\"ok\":0,\"err\":\"Content-Length required\"}");
        return;
    }
    char *endp = NULL;
    long clen = strtol(clbuf, &endp, 10);
    if (endp == clbuf || (endp && *endp) || clen < 0) {
        send_json(cfd, "400 Bad Request", "{\"ok\":0,\"err\":\"bad Content-Length\"}");
        return;
    }
    if (clen < 8192 || clen > 32 * 1024 * 1024) {
        send_json(cfd, "400 Bad Request", "{\"ok\":0,\"err\":\"ZIP size invalid (8 KB..32 MB)\"}");
        return;
    }

    char want[80];
    int has_sha = 0;
    if (query && query_param(query, "sha256", want, sizeof(want))) {
        if (strlen(want) != 64) {
            send_json(cfd, "400 Bad Request", "{\"ok\":0,\"err\":\"bad sha256 parameter\"}");
            return;
        }
        for (int i = 0; i < 64; i++) {
            char c = want[i];
            if (c >= 'A' && c <= 'F') c = (char)(c - 'A' + 'a');
            if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) {
                send_json(cfd, "400 Bad Request", "{\"ok\":0,\"err\":\"bad sha256 parameter\"}");
                return;
            }
            want[i] = c;
        }
        want[64] = '\0';
        has_sha = 1;
    }

    struct stat st;
    if (!g_ota_script[0] || stat(g_ota_script, &st) != 0 || !S_ISREG(st.st_mode)) {
        send_json(cfd, "500 Internal Server Error", "{\"ok\":0,\"err\":\"ota script not found\"}");
        return;
    }

    char expect[64];
    if (header_value(hdr, "Expect", expect, sizeof(expect)) && strcasestr(expect, "100-continue"))
        write_all(cfd, "HTTP/1.1 100 Continue\r\n\r\n", 25);

    struct timeval tv = { .tv_sec = 30, .tv_usec = 0 };
    setsockopt(cfd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));

    char zippath[360];
    spath(zippath, sizeof(zippath), ".ndg_ota.zip");
    int ofd = open(zippath, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (ofd < 0) {
        send_json(cfd, "500 Internal Server Error", "{\"ok\":0,\"err\":\"cannot write ota zip\"}");
        return;
    }

    sha256_ctx sh;
    sha256_init(&sh);
    unsigned char magic[4] = { 0, 0, 0, 0 };
    size_t mn = 0, written = 0;

    if (body_have > 0) {
        size_t w = body_have > (size_t)clen ? (size_t)clen : body_have;
        if (feed_upload(ofd, &sh, magic, &mn, body_start, w) < 0) {
            close(ofd); unlink(zippath);
            send_json(cfd, "500 Internal Server Error", "{\"ok\":0,\"err\":\"write failed\"}");
            return;
        }
        written += w;
    }

    char buf[8192];
    while (written < (size_t)clen) {
        size_t need = (size_t)clen - written;
        if (need > sizeof(buf)) need = sizeof(buf);
        ssize_t n = read(cfd, buf, need);
        if (n < 0) {
            if (errno == EINTR) {
                if (g_stop) { close(ofd); unlink(zippath); return; }
                continue;
            }
            close(ofd); unlink(zippath);
            send_json(cfd, "400 Bad Request", "{\"ok\":0,\"err\":\"upload aborted\"}");
            return;
        }
        if (n == 0) {
            close(ofd); unlink(zippath);
            send_json(cfd, "400 Bad Request", "{\"ok\":0,\"err\":\"upload incomplete\"}");
            return;
        }
        if (feed_upload(ofd, &sh, magic, &mn, buf, (size_t)n) < 0) {
            close(ofd); unlink(zippath);
            send_json(cfd, "500 Internal Server Error", "{\"ok\":0,\"err\":\"write failed\"}");
            return;
        }
        written += (size_t)n;
    }
    close(ofd);

    if (mn < 4 || magic[0] != 'P' || magic[1] != 'K' || magic[2] != 0x03 || magic[3] != 0x04) {
        unlink(zippath);
        send_json(cfd, "400 Bad Request", "{\"ok\":0,\"err\":\"not a valid ZIP file\"}");
        return;
    }

    unsigned char digest[32];
    sha256_final(&sh, digest);
    char got[65];
    static const char hx[] = "0123456789abcdef";
    for (int i = 0; i < 32; i++) { got[i * 2] = hx[digest[i] >> 4]; got[i * 2 + 1] = hx[digest[i] & 15]; }
    got[64] = '\0';

    if (has_sha && strcmp(got, want) != 0) {
        unlink(zippath);
        send_json(cfd, "400 Bad Request", "{\"ok\":0,\"err\":\"sha256 mismatch\"}");
        return;
    }

    char msg[160];
    snprintf(msg, sizeof(msg), "ZIP received (%zu KB), installing on USB...", written / 1024);
    write_ota_status("installing", msg);

    pid_t pid = fork();
    if (pid == 0) {
        setsid();
        close(cfd);
        int dn = open("/dev/null", O_RDWR);
        if (dn >= 0) {
            dup2(dn, 0); dup2(dn, 1); dup2(dn, 2);
            if (dn > 2) close(dn);
        }
        execl("/bin/sh", "sh", g_ota_script, (char *)NULL);
        _exit(127);
    }
    if (pid < 0) {
        write_ota_status("error", "could not start the OTA script");
        send_json(cfd, "500 Internal Server Error", "{\"ok\":0,\"err\":\"cannot start ota script\"}");
        return;
    }

    char resp[256];
    snprintf(resp, sizeof(resp), "{\"ok\":1,\"bytes\":%zu,\"sha256\":\"%s\"}", written, got);
    send_json(cfd, "200 OK", resp);
}

/* ------------------------------------------------------------------ page / routing */

static void handle_index(int cfd) {
    const char *html = NDG_WEB_UI_HTML;
    const char *ph = strstr(html, "%%TOKEN%%");
    if (!ph) {
        send_resp(cfd, "200 OK", "text/html; charset=utf-8", html, strlen(html));
        return;
    }
    size_t pre = (size_t)(ph - html);
    size_t phlen = strlen("%%TOKEN%%");
    size_t tlen = strlen(g_token);
    size_t total = strlen(html) - phlen + tlen;
    char *out = (char *)malloc(total + 1);
    if (!out) { send_json(cfd, "500 Internal Server Error", "{\"ok\":0,\"err\":\"oom\"}"); return; }
    memcpy(out, html, pre);
    memcpy(out + pre, g_token, tlen);
    strcpy(out + pre + tlen, ph + phlen);
    send_resp(cfd, "200 OK", "text/html; charset=utf-8", out, total);
    free(out);
}

/* ------------------------------------------------------------------ captive-portal DNS (update mode only) */
/* Answers A queries with 10.10.0.1 (and AAAA/others with NOERROR, no answers) while update mode is ON;
   REFUSED otherwise. Runs on 10.10.0.1:53 (UDP); udhcpd already hands 10.10.0.1 out as the phone's DNS. */
static void handle_dns(int fd) {
    unsigned char in[512], out[512];
    for (;;) {
        struct sockaddr_in from; socklen_t fl = sizeof(from);
        ssize_t n = recvfrom(fd, in, sizeof(in), 0, (struct sockaddr *)&from, &fl);
        if (n < 12) break;
        if ((in[2] & 0x80) == 0) {                     /* QR must be 0 (a query) */
            if (n < 12) continue;
            size_t p = 12;
            int ok = 1;
            while (p < (size_t)n && in[p] != 0) {
                unsigned l = in[p];
                if (l > 63 || p + 1 + l > (size_t)n) { ok = 0; break; }
                p += 1 + l;
            }
            if (!ok || p + 5 > (size_t)n) continue;
            p += 1;                                    /* root label */
            unsigned qtype = (unsigned)((in[p] << 8) | in[p + 1]);
            p += 4;                                    /* QTYPE + QCLASS */
            memset(out, 0, sizeof(out));
            memcpy(out, in, p);
            out[2] = (unsigned char)((in[2] & 0x79) | 0x84); /* QR=1, AA=1, RD copied */
            out[3] = validate_mode_on() ? 0x80 : 0x85;       /* RA=1; RCODE 0 or 5 (REFUSED) */
            out[6] = out[7] = out[8] = out[9] = out[10] = out[11] = 0;
            size_t olen = p;
            if (validate_mode_on() && (qtype == 1 || qtype == 255)) {
                unsigned char ans[16] = { 0xc0, 0x0c, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x1e, 0x00, 0x04, 10, 10, 0, 1 };
                if (olen + sizeof(ans) <= sizeof(out)) { memcpy(out + olen, ans, sizeof(ans)); olen += sizeof(ans); out[6] = 0; out[7] = 1; }
            }
            sendto(fd, out, olen, 0, (struct sockaddr *)&from, fl);
        }
    }
}

static void handle_client(int cfd) {
    struct timeval tv = { .tv_sec = 2, .tv_usec = 0 };
    setsockopt(cfd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(cfd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    char req[8192];
    size_t got = 0;
    char *hend = NULL;
    while (got < sizeof(req) - 1) {
        ssize_t n = read(cfd, req + got, sizeof(req) - 1 - got);
        if (n < 0) {
            if (errno == EINTR) { if (g_stop) return; continue; }
            break;
        }
        if (n == 0) break;
        got += (size_t)n;
        req[got] = '\0';
        hend = strstr(req, "\r\n\r\n");
        if (hend) break;
    }
    if (got == 0) return;
    req[got] = '\0';

    char method[16] = "", target[512] = "";
    if (sscanf(req, "%15s %511s", method, target) != 2) {
        send_resp(cfd, "400 Bad Request", "text/plain", "bad request", 11);
        return;
    }
    char *q = strchr(target, '?');
    if (q) *q++ = '\0';

    if (strcmp(method, "OPTIONS") == 0) {
        send_resp(cfd, "204 No Content", "text/plain", NULL, 0);
        return;
    }

    int is_post = (strcmp(method, "POST") == 0);
    if (is_post && !token_ok(req)) {
        send_json(cfd, "403 Forbidden", "{\"ok\":0,\"err\":\"forbidden\"}");
        return;
    }

    if (is_post && strcmp(target, "/api/upload") == 0) {
        const char *bstart = hend ? (hend + 4) : (req + got);
        size_t bhave = hend ? got - (size_t)(bstart - req) : 0;
        handle_upload(cfd, req, bstart, bhave, q);
        return;
    }

    /* Android connectivity validation on the hotspot (reachable only from wlan0, like any other path here). */
    if (!is_post && (strcmp(target, "/generate_204") == 0 || strcmp(target, "/gen_204") == 0)) {
        if (validate_mode_on()) {
            const char *h = "HTTP/1.1 204 No Content\r\nConnection: close\r\nCache-Control: no-store\r\nContent-Length: 0\r\n\r\n";
            write_all(cfd, h, strlen(h));
        } else send_resp(cfd, "503 Service Unavailable", "text/plain", "no", 2);
        return;
    }
    if (!is_post && (strcmp(target, "/hotspot-detect.html") == 0 || strcmp(target, "/canonical.html") == 0)) {
        if (validate_mode_on())
            send_resp(cfd, "200 OK", "text/html", "<HTML><HEAD><TITLE>Success</TITLE></HEAD><BODY>Success</BODY></HTML>", 68);
        else send_resp(cfd, "503 Service Unavailable", "text/plain", "no", 2);
        return;
    }

    if (!is_post && (strcmp(target, "/") == 0 || strcmp(target, "/index.html") == 0)) {
        handle_index(cfd);
    } else if (!is_post && strcmp(target, "/api/all") == 0) {
        handle_api_all(cfd);
    } else if (is_post && strcmp(target, "/api/tap") == 0) {
        char id[96] = "";
        if (q && query_param(q, "id", id, sizeof(id)) && valid_tap_id(id) && tap_allowed(id)) {
            if (trigger_tap(id) == 0) send_json(cfd, "200 OK", "{\"ok\":1}");
            else send_json(cfd, "400 Bad Request", "{\"ok\":0,\"err\":\"tap not available\"}");
        } else {
            send_json(cfd, "400 Bad Request", "{\"ok\":0,\"err\":\"invalid or disallowed tap\"}");
        }
    } else if (is_post && strcmp(target, "/api/validate") == 0) {
        char on[8] = "";
        if (q && query_param(q, "on", on, sizeof(on))) {
            if (strcmp(on, "0") == 0) unlink(g_flagfile);
            else { FILE *f = fopen(g_flagfile, "w"); if (f) { fprintf(f, "%ld\n", (long)time(NULL) + 900); fclose(f); } }
            send_json(cfd, "200 OK", "{\"ok\":1}");
        } else send_json(cfd, "400 Bad Request", "{\"ok\":0,\"err\":\"need on=0|1\"}");
    } else if (is_post && strcmp(target, "/api/set") == 0) {
        char k[64] = "", v[32] = "";
        if (q && query_param(q, "k", k, sizeof(k)) && query_param(q, "v", v, sizeof(v)) &&
            handle_set_setting(k, v) == 0) {
            send_json(cfd, "200 OK", "{\"ok\":1}");
        } else {
            send_json(cfd, "400 Bad Request", "{\"ok\":0,\"err\":\"invalid choice\"}");
        }
    } else {
        send_resp(cfd, "404 Not Found", "text/plain", "not found", 9);
    }
}

/* ------------------------------------------------------------------ self-test / main */

static int self_test(void) {
    static const struct { const char *in, *want; } vec[] = {
        { "", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855" },
        { "abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" },
        { "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
          "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1" }
    };
    for (size_t i = 0; i < sizeof(vec) / sizeof(vec[0]); i++) {
        char h[65];
        sha256_hex(vec[i].in, strlen(vec[i].in), h);
        if (strcmp(h, vec[i].want) != 0) {
            fprintf(stderr, "FAIL: sha256 vector %zu: got %s\n", i, h);
            return 1;
        }
    }
    /* incremental path across block boundaries */
    {
        sha256_ctx ctx; unsigned char d[32]; char h[65];
        sha256_init(&ctx);
        for (int i = 0; i < 1000; i++) sha256_update(&ctx, "a", 1);
        sha256_final(&ctx, d);
        for (int i = 0; i < 32; i++) snprintf(h + i * 2, 3, "%02x", d[i]);
        if (strcmp(h, "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3") != 0) {
            fprintf(stderr, "FAIL: sha256 incremental: got %s\n", h);
            return 1;
        }
    }
    if (!valid_tap_id("core.settings-apply") || !valid_tap_id("diag.scan") ||
        valid_tap_id("../etc/passwd") || valid_tap_id("a/b")) {
        fprintf(stderr, "FAIL: valid_tap_id\n");
        return 1;
    }
    if (!tap_allowed("android-auto.wireless-start") || tap_allowed("evil.tap")) {
        fprintf(stderr, "FAIL: tap whitelist\n");
        return 1;
    }
    char out[64];
    if (!query_param("k=AA_DPI&v=240", "k", out, sizeof(out)) || strcmp(out, "AA_DPI") != 0) {
        fprintf(stderr, "FAIL: query_param\n");
        return 1;
    }
    if (!query_param("x=a%20b", "x", out, sizeof(out)) || strcmp(out, "a b") != 0) {
        fprintf(stderr, "FAIL: query_param decode\n");
        return 1;
    }
    if (strlen(NDG_WEB_UI_HTML) < 4000 || !strstr(NDG_WEB_UI_HTML, "%%TOKEN%%")) {
        fprintf(stderr, "FAIL: HTML/placeholder\n");
        return 1;
    }
    printf("ndg_web self-test OK (HTML %zu bytes)\n", strlen(NDG_WEB_UI_HTML));
    return 0;
}

int main(int argc, char **argv) {
    if (argc >= 2 && strcmp(argv[1], "--self-test") == 0) return self_test();

    const char *bind_ip = "10.10.0.1";
    char token_path[320] = "/tmp/.ndg_web.token";
    char settings_path[320] = "/tmp/.ndg_settings.conf";
    char ota_path[320] = "/tmp/.ndg_rt/modules/webui/ota-update.sh";
    char state_dir[300] = "/tmp";
    int token_set = 0, settings_set = 0, ota_set = 0, state_set = 0, port = 8080, port_set = 0, alt_port = 0;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--bind") == 0 && i + 1 < argc) bind_ip = argv[++i];
        else if (strcmp(argv[i], "--token-file") == 0 && i + 1 < argc) { snprintf(token_path, sizeof(token_path), "%s", argv[++i]); token_set = 1; }
        else if (strcmp(argv[i], "--settings") == 0 && i + 1 < argc) { snprintf(settings_path, sizeof(settings_path), "%s", argv[++i]); settings_set = 1; }
        else if (strcmp(argv[i], "--ota-script") == 0 && i + 1 < argc) { snprintf(ota_path, sizeof(ota_path), "%s", argv[++i]); ota_set = 1; }
        else if (strcmp(argv[i], "--state-dir") == 0 && i + 1 < argc) { snprintf(state_dir, sizeof(state_dir), "%s", argv[++i]); state_set = 1; }
        else if (strcmp(argv[i], "--port") == 0 && i + 1 < argc) { port = atoi(argv[++i]); port_set = 1; }
        else if (strcmp(argv[i], "--also-port") == 0 && i + 1 < argc) { alt_port = atoi(argv[++i]); }
        else if (strcmp(argv[i], "--flag-file") == 0 && i + 1 < argc) { snprintf(g_flagfile, sizeof(g_flagfile), "%s", argv[++i]); }
        else if (strcmp(argv[i], "--dns-port") == 0 && i + 1 < argc) { g_dns_port = atoi(argv[++i]); }
        else if (argv[i][0] != '-' && !port_set) { port = atoi(argv[i]); port_set = 1; }
        else if (strcmp(argv[i], "--alt-port") == 0 && i + 1 < argc) { alt_port = atoi(argv[++i]); }
        else if (strcmp(argv[i], "--help") == 0) {
            printf("usage: ndg_web [PORT] [--bind IP] [--also-port PORT2] [--token-file PATH] [--ota-script PATH] [--settings PATH] [--state-dir DIR] | --self-test\n");
            return 0;
        } else {
            fprintf(stderr, "ndg_web: unknown argument %s\n", argv[i]);
            return 2;
        }
    }
    if (port < 1 || port > 65535) { fprintf(stderr, "ndg_web: invalid port %d\n", port); return 2; }

    size_t sl = strlen(state_dir);
    while (sl > 1 && state_dir[sl - 1] == '/') state_dir[--sl] = '\0';
    snprintf(g_state, sizeof(g_state), "%s", state_dir);
    if (!token_set) snprintf(token_path, sizeof(token_path), "%s/.ndg_web.token", g_state);
    if (!settings_set) snprintf(settings_path, sizeof(settings_path), "%s/.ndg_settings.conf", g_state);
    if (!ota_set && state_set) snprintf(ota_path, sizeof(ota_path), "%s/ota-update.sh", g_state);
    snprintf(g_settings, sizeof(g_settings), "%s", settings_path);
    snprintf(g_ota_script, sizeof(g_ota_script), "%s", ota_path);

    char *t = read_file_text(token_path, 128);
    if (!t) {
        fprintf(stderr, "ndg_web: cannot read token file %s\n", token_path);
        return 1;
    }
    char *s = t;
    while (*s == ' ' || *s == '\t' || *s == '\r' || *s == '\n') s++;
    char *e = s + strlen(s);
    while (e > s && (e[-1] == '\r' || e[-1] == '\n' || e[-1] == ' ' || e[-1] == '\t')) *--e = '\0';
    if (!*s || strlen(s) >= sizeof(g_token)) {
        fprintf(stderr, "ndg_web: token file %s is empty or too long\n", token_path);
        free(t);
        return 1;
    }
    snprintf(g_token, sizeof(g_token), "%s", s);
    free(t);

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = on_sig;
    sigemptyset(&sa.sa_mask);
    sa.sa_flags = 0;                     /* no SA_RESTART: poll/read return EINTR on SIGTERM */
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);
    signal(SIGCHLD, SIG_IGN);

    int lfd = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (lfd < 0) { perror("socket"); return 1; }
    int one = 1;
    setsockopt(lfd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));

    struct sockaddr_in sin;
    memset(&sin, 0, sizeof(sin));
    sin.sin_family = AF_INET;
    if (inet_pton(AF_INET, bind_ip, &sin.sin_addr) != 1) {
        fprintf(stderr, "ndg_web: invalid bind address %s\n", bind_ip);
        close(lfd);
        return 1;
    }
    sin.sin_port = htons((uint16_t)port);
    if (bind(lfd, (struct sockaddr *)&sin, sizeof(sin)) < 0) {
        fprintf(stderr, "ndg_web: bind %s:%d failed: %s\n", bind_ip, port, strerror(errno));
        close(lfd);
        return 1;
    }
    if (listen(lfd, 16) < 0) {
        fprintf(stderr, "ndg_web: listen failed: %s\n", strerror(errno));
        close(lfd);
        return 1;
    }
    fprintf(stderr, "ndg_web: listening on %s:%d\n", bind_ip, port);

    /* --also-port: listen on a second port with the same handler (e.g. 80: the car kernel has no iptables nat table, so a
       :80 -> :8080 REDIRECT is impossible; binding :80 directly lets "http://10.10.0.1" work without typing the port). */
    int lfd2 = -1;
    if (alt_port > 0 && alt_port != port && alt_port <= 65535) {
        lfd2 = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
        if (lfd2 >= 0) {
            setsockopt(lfd2, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
            struct sockaddr_in sin2 = sin;
            sin2.sin_port = htons((uint16_t)alt_port);
            if (bind(lfd2, (struct sockaddr *)&sin2, sizeof(sin2)) < 0) {
                fprintf(stderr, "ndg_web: bind %s:%d failed: %s (continuing on :%d)\n", bind_ip, alt_port, strerror(errno), port);
                close(lfd2); lfd2 = -1;
            } else if (listen(lfd2, 16) < 0) {
                close(lfd2); lfd2 = -1;
            } else {
                fprintf(stderr, "ndg_web: also listening on %s:%d\n", bind_ip, alt_port);
            }
        }
    }

    /* DNS responder (UDP, update mode only): the phone's DHCP DNS is 10.10.0.1 already (udhcpd opt dns). */
    int dfd = -1;
    if (g_dns_port > 0) {
        dfd = socket(AF_INET, SOCK_DGRAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
        if (dfd >= 0) {
            struct sockaddr_in sd = sin;
            sd.sin_port = htons((uint16_t)g_dns_port);
            if (bind(dfd, (struct sockaddr *)&sd, sizeof(sd)) < 0) {
                fprintf(stderr, "ndg_web: dns bind %s:%d failed: %s (update mode without DNS)\n", bind_ip, g_dns_port, strerror(errno));
                close(dfd); dfd = -1;
            } else fprintf(stderr, "ndg_web: dns listening on %s:%d (udp, update mode answers 10.10.0.1)\n", bind_ip, g_dns_port);
        }
    }

    while (!g_stop) {
        struct pollfd pfd[3];
        int nfd = 0;
        pfd[nfd].fd = lfd; pfd[nfd].events = POLLIN; pfd[nfd].revents = 0; nfd++;
        if (lfd2 >= 0) { pfd[nfd].fd = lfd2; pfd[nfd].events = POLLIN; pfd[nfd].revents = 0; nfd++; }
        if (dfd >= 0) { pfd[nfd].fd = dfd; pfd[nfd].events = POLLIN; pfd[nfd].revents = 0; nfd++; }
        int pr = poll(pfd, nfd, 500);
        if (pr < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (pr == 0) continue;
        for (int k = 0; k < nfd; k++) {
            if (!(pfd[k].revents & POLLIN)) continue;
            if (pfd[k].fd == dfd) { handle_dns(dfd); continue; }
            int al = pfd[k].fd;
            int cfd = accept(al, NULL, NULL);
        if (cfd < 0) {
            if (errno == EINTR) continue;
            continue;
        }
            fcntl(cfd, F_SETFD, FD_CLOEXEC);
            handle_client(cfd);
            close(cfd);
        }
    }
    close(lfd);
    if (lfd2 >= 0) close(lfd2);
    if (dfd >= 0) close(dfd);
    return 0;
}
