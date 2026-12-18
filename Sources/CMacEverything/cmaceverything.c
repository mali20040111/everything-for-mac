#include "cmaceverything.h"
#include <errno.h>
#include <string.h>
#include <sys/attr.h>
#include <sys/vnode.h>
#include <sys/syslimits.h>
#include <sys/stat.h>
#include <sys/fcntl.h>
#include <unistd.h>
#include <mach/mach.h>
#if defined(__aarch64__)
#include <arm_neon.h>
#endif

static inline uint8_t fold(uint8_t x) { return (uint8_t)(x | (((uint8_t)(x - 'A') < 26) ? 0x20 : 0)); }
static inline int eq(uint8_t a, uint8_t b, int cs) { return cs ? a == b : fold(a) == b; }

#if defined(__aarch64__)
static inline uint64_t mask16(uint8x16_t x) {
    uint8x8_t y = vshrn_n_u16(vreinterpretq_u16_u8(x), 4);
    return vget_lane_u64(vreinterpret_u64_u8(y), 0);
}
static inline uint8x16_t cmp16(uint8x16_t v, uint8x16_t target, int do_fold) {
    return vceqq_u8(do_fold ? vorrq_u8(v, vdupq_n_u8(0x20)) : v, target);
}
#endif
static inline int verify_inner(const uint8_t *hay, size_t p, const uint8_t *needle, size_t nlen, int cs) {
    for (size_t j = 1; j + 1 < nlen; j++) if (!eq(hay[p + j], needle[j], cs)) return 0;
    return 1;
}
long sift_find(const uint8_t *hay, size_t len, size_t from, const uint8_t *needle, size_t nlen, int cs) {
    if (from > len) return -1;
    if (!nlen) return (long)from;
    if (nlen > len - from) return -1;
    uint8_t n0 = needle[0], nt = needle[nlen - 1];
    if (!cs && (((uint8_t)(n0 - 'A') < 26) || ((uint8_t)(nt - 'A') < 26))) return -1;
    size_t last = len - nlen, i = from;
#if defined(__aarch64__)
    int fold0 = !cs && ((uint8_t)(n0 - 'a') < 26);
    int foldt = !cs && ((uint8_t)(nt - 'a') < 26);
    uint8x16_t first = vdupq_n_u8(n0), tail = vdupq_n_u8(nt);
    if (nlen == 1) {
        while (i <= last && last - i >= 63) {
            uint8x16_t m0 = cmp16(vld1q_u8(hay + i), first, fold0);
            uint8x16_t m1 = cmp16(vld1q_u8(hay + i + 16), first, fold0);
            uint8x16_t m2 = cmp16(vld1q_u8(hay + i + 32), first, fold0);
            uint8x16_t m3 = cmp16(vld1q_u8(hay + i + 48), first, fold0);
            if (vmaxvq_u8(vorrq_u8(vorrq_u8(m0, m1), vorrq_u8(m2, m3)))) {
                uint64_t mk;
                if ((mk = mask16(m0))) return (long)(i + (unsigned)__builtin_ctzll(mk) / 4);
                if ((mk = mask16(m1))) return (long)(i + 16 + (unsigned)__builtin_ctzll(mk) / 4);
                if ((mk = mask16(m2))) return (long)(i + 32 + (unsigned)__builtin_ctzll(mk) / 4);
                if ((mk = mask16(m3))) return (long)(i + 48 + (unsigned)__builtin_ctzll(mk) / 4);
            }
            i += 64;
        }
        while (i <= last && last - i >= 15) {
            uint64_t mk = mask16(cmp16(vld1q_u8(hay + i), first, fold0));
            if (mk) return (long)(i + (unsigned)__builtin_ctzll(mk) / 4);
            i += 16;
        }
    } else {
        size_t off_t = nlen - 1;
        while (i <= last && last - i >= 63) {
            uint8x16_t m0 = vandq_u8(cmp16(vld1q_u8(hay + i), first, fold0), cmp16(vld1q_u8(hay + i + off_t), tail, foldt));
            uint8x16_t m1 = vandq_u8(cmp16(vld1q_u8(hay + i + 16), first, fold0), cmp16(vld1q_u8(hay + i + 16 + off_t), tail, foldt));
            uint8x16_t m2 = vandq_u8(cmp16(vld1q_u8(hay + i + 32), first, fold0), cmp16(vld1q_u8(hay + i + 32 + off_t), tail, foldt));
            uint8x16_t m3 = vandq_u8(cmp16(vld1q_u8(hay + i + 48), first, fold0), cmp16(vld1q_u8(hay + i + 48 + off_t), tail, foldt));
            if (vmaxvq_u8(vorrq_u8(vorrq_u8(m0, m1), vorrq_u8(m2, m3)))) {
                uint8x16_t ms[4] = { m0, m1, m2, m3 };
                for (size_t k = 0; k < 4; k++) {
                    uint64_t mask = mask16(ms[k]);
                    while (mask) {
                        unsigned bit = (unsigned)__builtin_ctzll(mask);
                        size_t p = i + k * 16 + bit / 4;
                        if (nlen == 2 || verify_inner(hay, p, needle, nlen, cs)) return (long)p;
                        mask &= ~((uint64_t)15 << (bit & ~3u));
                    }
                }
            }
            i += 64;
        }
        while (i <= last && last - i >= 15) {
            uint64_t mask = mask16(vandq_u8(cmp16(vld1q_u8(hay + i), first, fold0), cmp16(vld1q_u8(hay + i + off_t), tail, foldt)));
            while (mask) {
                unsigned bit = (unsigned)__builtin_ctzll(mask);
                size_t p = i + bit / 4;
                if (nlen == 2 || verify_inner(hay, p, needle, nlen, cs)) return (long)p;
                mask &= ~((uint64_t)15 << (bit & ~3u));
            }
            i += 16;
        }
    }
#endif
    for (; i <= last; i++) {
        if (eq(hay[i], n0, cs) && eq(hay[i + nlen - 1], nt, cs) && (nlen <= 2 || verify_inner(hay, i, needle, nlen, cs))) return (long)i;
    }
    return -1;
}
static inline uint32_t locate_entry(const uint32_t *off, uint32_t e, uint32_t e1, size_t p) {
    if (e < e1 && off[e + 1] > p) return e;
    if (e + 1 < e1 && off[e + 2] > p) return e + 1;
    if (e + 2 < e1 && off[e + 3] > p) return e + 2;
    uint32_t lo = e + 3;
    if (lo < e1 && off[lo + 1] > p) return lo;
    uint32_t step = 4, hi = e1;
    while (lo < hi && off[lo + 1] <= p) {
        uint32_t next = (hi - lo > step) ? lo + step : hi;
        if (next == hi || off[next + 1] > p) { hi = next; break; }
        lo = next; step <<= 1;
    }
    while (lo < hi) {
        uint32_t mid = lo + ((hi - lo) >> 1);
        if (off[mid + 1] <= p) lo = mid + 1;
        else hi = mid;
    }
    return lo;
}
size_t sift_scan_entries(const uint8_t *blob, const uint32_t *off, uint32_t e0, uint32_t e1, const uint8_t *needle, size_t nlen, int cs, uint32_t *out, size_t cap, uint32_t *resume) {
    uint32_t e = e0; size_t pos = off[e0], end = off[e1], count = 0;
    if (!nlen || e0 >= e1 || nlen > end - pos) { *resume = e1; return 0; }
    while (e < e1 && count < cap) {
        long found = sift_find(blob, end, pos, needle, nlen, cs);
        if (found < 0) { e = e1; break; }
        size_t p = (size_t)found;
        e = locate_entry(off, e, e1, p);
        if (e >= e1) break;
        if (p + nlen <= off[e + 1]) { out[count++] = e++; pos = off[e]; }
        else pos = p + 1;
    }
    *resume = e; return count;
}
size_t sift_filter_entries(uint32_t e0,uint32_t e1,const uint8_t *flags,
                           const uint8_t *kind,uint16_t kind_mask,
                           const uint8_t *path_mask,uint32_t *out) {
    size_t count=0;
    for(uint32_t i=e0;i<e1;i++) {
        if((flags[i]&8) || !(kind_mask & (1u<<kind[i])) || (path_mask && !(path_mask[i]&1)))continue;
        out[count++]=i;
    }
    return count;
}
static inline int is_ascii_word_char(uint8_t c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9');
}
static inline int is_unicode_word_codepoint(uint32_t cp) {
    if (cp < 0x80) return is_ascii_word_char((uint8_t)cp);
    if (cp >= 0x00C0 && cp <= 0x024F) return cp != 0x00D7 && cp != 0x00F7;
    if (cp >= 0x0300 && cp <= 0x03FF) return 1;
    if (cp >= 0x0400 && cp <= 0x052F) return 1;
    if (cp >= 0x1E00 && cp <= 0x1EFF) return 1;
    return 0;
}
static inline uint32_t decode_utf8_at(const uint8_t *s, size_t len, size_t pos) {
    uint8_t b0 = s[pos];
    if (b0 < 0x80) return b0;
    if ((b0 & 0xE0) == 0xC0 && pos + 1 < len && (s[pos + 1] & 0xC0) == 0x80) {
        return ((uint32_t)(b0 & 0x1F) << 6) | (uint32_t)(s[pos + 1] & 0x3F);
    }
    if ((b0 & 0xF0) == 0xE0 && pos + 2 < len && (s[pos + 1] & 0xC0) == 0x80 && (s[pos + 2] & 0xC0) == 0x80) {
        return ((uint32_t)(b0 & 0x0F) << 12) | ((uint32_t)(s[pos + 1] & 0x3F) << 6) | (uint32_t)(s[pos + 2] & 0x3F);
    }
    if ((b0 & 0xF8) == 0xF0 && pos + 3 < len && (s[pos + 1] & 0xC0) == 0x80 && (s[pos + 2] & 0xC0) == 0x80 && (s[pos + 3] & 0xC0) == 0x80) {
        return ((uint32_t)(b0 & 0x07) << 18) | ((uint32_t)(s[pos + 1] & 0x3F) << 12) | ((uint32_t)(s[pos + 2] & 0x3F) << 6) | (uint32_t)(s[pos + 3] & 0x3F);
    }
    return 0xFFFD;
}
static inline int is_word_before(const uint8_t *s, size_t pos) {
    if (pos == 0) return 0;
    uint8_t prev = s[pos - 1];
    if (prev < 0x80) return is_ascii_word_char(prev);
    size_t start = pos - 1;
    size_t back = 0;
    while (start > 0 && back < 3 && (s[start] & 0xC0) == 0x80) { start--; back++; }
    return is_unicode_word_codepoint(decode_utf8_at(s, pos, start));
}
static inline int is_word_at(const uint8_t *s, size_t len, size_t pos) {
    if (pos >= len) return 0;
    if (s[pos] < 0x80) return is_ascii_word_char(s[pos]);
    return is_unicode_word_codepoint(decode_utf8_at(s, len, pos));
}
int sift_contains(const uint8_t *s,size_t len,const uint8_t *p,size_t plen,int cs) { return sift_find(s,len,0,p,plen,cs)>=0; }
int sift_contains_whole_word(const uint8_t *s, size_t len, const uint8_t *needle, size_t nlen, int cs) {
    if (!nlen || nlen > len) return 0;
    size_t pos = 0;
    while (pos + nlen <= len) {
        long found = sift_find(s, len, pos, needle, nlen, cs);
        if (found < 0) return 0;
        size_t p = (size_t)found;
        int left_ok = !is_word_before(s, p);
        int right_ok = !is_word_at(s, len, p + nlen);
        if (left_ok && right_ok) return 1;
        pos = p + 1;
    }
    return 0;
}
size_t sift_scan_candidates(const uint32_t *ids,size_t count,const uint8_t *blob,
                            const uint32_t *off,const uint8_t *needle,size_t nlen,
                            int cs,int include_non_ascii,uint32_t *out) {
    size_t hits=0;
    for(size_t j=0;j<count;j++) {
        if (j + 8 < count) {
            uint32_t fid = ids[j + 8];
            __builtin_prefetch(off + fid, 0, 0);
            __builtin_prefetch(blob + off[fid], 0, 0);
        }
        uint32_t id=ids[j]; const uint8_t *name=blob+off[id]; size_t len=off[id+1]-off[id];
        int hit=sift_contains(name,len,needle,nlen,cs);
        /* Alternate-key matches are verified by the shared scoring pipeline. */
        if(!hit && include_non_ascii) {
            for(size_t k=0;k<len;k++) { if(name[k]>=128) { hit=1; break; } }
        }
        if(hit) out[hits++]=id;
    }
    return hits;
}
static inline int bytes_eq(const uint8_t *s, const uint8_t *p, size_t n, int cs) {
    if (cs) return memcmp(s, p, n) == 0;
    for (size_t i = 0; i < n; i++) if (fold(s[i]) != p[i]) return 0;
    return 1;
}
int sift_has_prefix(const uint8_t *s,size_t len,const uint8_t *p,size_t plen,int cs) { return plen<=len && bytes_eq(s,p,plen,cs); }
int sift_has_suffix(const uint8_t *s,size_t len,const uint8_t *p,size_t plen,int cs) { return plen<=len && bytes_eq(s+len-plen,p,plen,cs); }
int sift_equals(const uint8_t *s,size_t len,const uint8_t *p,size_t plen,int cs) { return len==plen && bytes_eq(s,p,plen,cs); }
int sift_has_ancestor(uint32_t id, const uint32_t *parents, const uint8_t *names,
                      const uint32_t *offsets, const uint8_t *needle, size_t length) {
    for (uint32_t p = parents[id]; p; p = parents[p]) {
        size_t start = offsets[p], len = offsets[p + 1] - start;
        if (len == length && sift_equals(names + start, len, needle, length, 0)) return 1;
    }
    return 0;
}
static inline int is_boundary(const uint8_t *name, size_t p) {
    uint8_t a = name[p - 1], b = name[p];
    return a==' '||a=='-'||a=='_'||a=='.'||a=='('||a=='['||a=='+'||a==',' ||
           (a>='a'&&a<='z'&&b>='A'&&b<='Z') || (a<0x80&&b>=0x80) ||
           ((a>='0'&&a<='9')&&((b>='a'&&b<='z')||(b>='A'&&b<='Z'))) ||
           ((b>='0'&&b<='9')&&((a>='a'&&a<='z')||(a>='A'&&a<='Z')));
}
static inline int quality_from_pos(const uint8_t *name, size_t len, size_t rel, const uint8_t *needle, size_t nlen, int cs) {
    if (!rel) {
        if (nlen == len) return 4;
        return (name[nlen] == '.' && !memchr(name + nlen + 1, '.', len - nlen - 1)) ? 4 : 3;
    }
    if (is_boundary(name, rel)) return 2;
    size_t next = rel + 1;
    if (nlen == 1) {
        uint8_t n0 = needle[0];
        for (size_t p = next; p < len; p++) {
            if (eq(name[p], n0, cs) && is_boundary(name, p)) return 2;
        }
        return 1;
    }
    if (len - next < 32) {
        uint8_t n0 = needle[0], nt = needle[nlen - 1];
        size_t last = len - nlen;
        for (size_t p = next; p <= last; p++) {
            if (eq(name[p], n0, cs) && eq(name[p + nlen - 1], nt, cs) &&
                (nlen == 2 || verify_inner(name, p, needle, nlen, cs)) && is_boundary(name, p)) return 2;
        }
        return 1;
    }
    while (next + nlen <= len) {
        long found = sift_find(name, len, next, needle, nlen, cs);
        if (found < 0) break;
        if (is_boundary(name, (size_t)found)) return 2;
        next = (size_t)found + 1;
    }
    return 1;
}
int sift_match_quality(const uint8_t *name,size_t len,const uint8_t *needle,size_t nlen,int cs) {
    if (!nlen || nlen>len) return 0;
    long first = sift_find(name, len, 0, needle, nlen, cs);
    if (first < 0) return 0;
    return quality_from_pos(name, len, (size_t)first, needle, nlen, cs);
}
static size_t utf8step(const uint8_t *s,size_t n,size_t p) {
    if (p>=n) return p; size_t q=p+1; while(q<n && (s[q]&0xc0)==0x80) q++; return q;
}
int sift_glob_match(const uint8_t *pat,size_t plen,const uint8_t *s,size_t slen,int cs) {
    size_t p=0,i=0,star=(size_t)-1,back=0;
    while(i<slen) {
        if(p<plen && pat[p]=='*') { star=p++; back=i; }
        else if(p<plen && pat[p]=='?') { i=utf8step(s,slen,i); p++; }
        else if(p<plen && eq(s[i],pat[p],cs)) { i++; p++; }
        else if(star!=(size_t)-1 && back<slen) { back=utf8step(s,slen,back); i=back; p=star+1; }
        else return 0;
    }
    while(p<plen && pat[p]=='*') p++; return p==plen;
}
int sift_name_compare(const uint8_t *a,size_t alen,const uint8_t *b,size_t blen) {
    size_t i=0,j=0;
    while(i<alen && j<blen) {
        if(a[i]>='0'&&a[i]<='9'&&b[j]>='0'&&b[j]<='9') {
            size_t ai=i,bj=j; while(ai<alen&&a[ai]=='0')ai++; while(bj<blen&&b[bj]=='0')bj++;
            size_t ae=ai,be=bj; while(ae<alen&&a[ae]>='0'&&a[ae]<='9')ae++; while(be<blen&&b[be]>='0'&&b[be]<='9')be++;
            if(ae-ai!=be-bj)return ae-ai<be-bj?-1:1;
            int cmp=memcmp(a+ai,b+bj,ae-ai); if(cmp)return cmp<0?-1:1;
            size_t az=ae-i,bz=be-j; if(az!=bz)return az<bz?-1:1;
            i=ae;j=be;continue;
        }
        uint8_t x=fold(a[i]),y=fold(b[j]); if(x!=y)return x<y?-1:1; i++;j++;
    }
    return i==alen?(j==blen?0:-1):1;
}

static inline int32_t score_meta(int base, uint8_t f, uint8_t k, uint8_t d, uint32_t mt, uint32_t now) {
    int score = base;
    if ((f & 0x80) && !(f & (0x10 | 0x20 | 0x04))) score += 60;
    if (k == 2) score += 150;
    if (k == 1) score += 20;
    uint32_t age = now >= mt ? now - mt : 0;
    if (age <= 86400) score += 60;
    else if (age <= 604800) score += 45;
    else if (age <= 2592000) score += 30;
    else if (age <= 31536000) score += 10;
    if (f & 0x10) score -= 350;
    if (f & 0x20) score -= 300;
    if (f & 0x04) score -= 200;
    score -= 5 * (d < 16 ? d : 16);
    return score;
}
static inline void hist_add(uint32_t *hist, int32_t score) {
    if (!hist) return;
    int32_t b = MACEVERYTHING_SCORE_MAX - score;
    if (b < 0) b = 0; else if ((size_t)b >= MACEVERYTHING_SCORE_BUCKETS) b = (int32_t)MACEVERYTHING_SCORE_BUCKETS - 1;
    hist[b]++;
}
void sift_score_name_batch(const uint32_t *ids,size_t count,const uint8_t *names,const uint32_t *name_off,
                           const uint8_t *flags,const uint8_t *kind,const uint8_t *depth,const uint32_t *mtime,
                           const uint8_t *needle,size_t needle_len,int cs,uint32_t now,int32_t *scores) {
    static const int base[5]={0,400,600,800,1000};
    for(size_t j=0;j<count;j++) {
        if (j + 8 < count) {
            uint32_t fid = ids[j + 8];
            __builtin_prefetch(name_off + fid, 0, 0);
            __builtin_prefetch(names + name_off[fid], 0, 0);
            __builtin_prefetch(flags + fid, 0, 0);
            __builtin_prefetch(mtime + fid, 0, 0);
        }
        uint32_t id=ids[j]; size_t start=name_off[id],len=name_off[id+1]-start;
        int quality=sift_match_quality(names+start,len,needle,needle_len,cs);
        if(!quality) {
            scores[j]=MACEVERYTHING_SCORE_NO_MATCH;
            if(!cs) {
                for(size_t k=0;k<len;k++) {
                    if(names[start+k]>=128) { scores[j]=MACEVERYTHING_SCORE_FALLBACK; break; }
                }
            }
            continue;
        }
        int b=base[quality]-(int)(2*((len>needle_len && len-needle_len<64)?len-needle_len:(len>needle_len?64:0)));
        scores[j]=score_meta(b,flags[id],kind[id],depth[id],mtime[id],now);
    }
}
static inline uint64_t ext_key_c(const uint8_t *name, size_t len) {
    size_t i = len;
    while (i > 0) {
        i--;
        if (name[i] == '.') {
            size_t ext_len = len - i - 1;
            if (ext_len == 0 || ext_len > 8) return 0;
            uint64_t key = 0;
            for (size_t j = i + 1; j < len; j++) {
                uint8_t c = name[j];
                if (c >= 128) return 0;
                key = (key << 8) | (uint64_t)fold(c);
            }
            return key;
        }
    }
    return 0;
}
static inline int has_no_ext_c(const uint8_t *name, size_t len) {
    for (size_t i = len; i > 0; ) {
        i--;
        if (name[i] == '.') return i == 0 || i == len - 1;
    }
    return 1;
}
static inline uint64_t decode_size_c(uint32_t c) {
    return (c & 0x80000000u) == 0 ? (uint64_t)c : ((uint64_t)(c & 0x7fffffffu) << 12);
}
size_t sift_scan_score_name(const uint8_t *names, const uint32_t *name_off,
                            const uint8_t *flags, const uint8_t *kind,
                            const uint8_t *depth, const uint32_t *mtime,
                            uint32_t e0, uint32_t e1, uint16_t kind_mask,
                            const uint8_t *needle, size_t nlen, int cs,
                            uint32_t now, SiftRanked *out, size_t cap,
                            uint32_t *resume, uint32_t *hist) {
    static const int base[5] = {0, 400, 600, 800, 1000};
    uint32_t e = e0; size_t pos = name_off[e0], end = name_off[e1], count = 0;
    if (!nlen || e0 >= e1 || nlen > end - pos) { *resume = e1; return 0; }
    while (e < e1 && count < cap) {
        long found = sift_find(names, end, pos, needle, nlen, cs);
        if (found < 0) { e = e1; break; }
        size_t p = (size_t)found;
        e = locate_entry(name_off, e, e1, p);
        if (e >= e1) break;
        size_t start = name_off[e], stop = name_off[e + 1];
        if (p + nlen <= stop) {
            uint8_t f = flags[e], k = kind[e];
            if (!(f & 8) && (kind_mask & (1u << k))) {
                size_t len = stop - start;
                int q = quality_from_pos(names + start, len, p - start, needle, nlen, cs);
                int b = base[q] - (int)(2 * ((len > nlen && len - nlen < 64) ? len - nlen : (len > nlen ? 64 : 0)));
                int32_t score = score_meta(b, f, k, depth[e], mtime[e], now);
                out[count++] = (SiftRanked){ e, score };
                hist_add(hist, score);
            }
            e++; pos = stop;
        } else {
            pos = p + 1;
        }
    }
    *resume = e;
    return count;
}
size_t sift_filter_score_entries(uint32_t e0, uint32_t e1,
                                 const uint8_t *flags, const uint8_t *kind,
                                 const uint8_t *depth, const uint32_t *mtime,
                                 uint16_t kind_mask, const uint8_t *path_mask,
                                 const SiftFilterSpec *spec,
                                 int score_relevance, uint32_t now,
                                 SiftRanked *out, size_t cap,
                                 uint32_t *resume, uint32_t *hist) {
    size_t count = 0;
    uint32_t i = e0;
    uint8_t fm = spec ? spec->filter_mask : 0;
    if (!fm) {
        for (; i < e1 && count < cap; i++) {
            uint8_t f = flags[i], k = kind[i];
            if ((f & 8) || !(kind_mask & (1u << k)) || (path_mask && !(path_mask[i] & 1))) continue;
            int32_t score = score_relevance ? score_meta(400, f, k, depth[i], mtime[i], now) : 0;
            out[count++] = (SiftRanked){ i, score };
            if (score_relevance) hist_add(hist, score);
        }
        *resume = i;
        return count;
    }
    for (; i < e1 && count < cap; i++) {
        uint8_t f = flags[i], k = kind[i];
        if ((f & 8) || !(kind_mask & (1u << k)) || (path_mask && !(path_mask[i] & 1))) continue;
        if ((fm & 8) && (mtime[i] < spec->min_mtime || mtime[i] > spec->max_mtime)) continue;
        if ((fm & 16) && (depth[i] < spec->min_depth || depth[i] > spec->max_depth)) continue;
        if (fm & 4) {
            uint64_t sz = decode_size_c(spec->size_c[i]);
            if (sz < spec->min_size || sz > spec->max_size) continue;
        }
        if (fm & (1 | 2 | 32)) {
            size_t start = spec->name_off[i], len = spec->name_off[i + 1] - start;
            if ((fm & 32) && (len < spec->min_len || len > spec->max_len)) continue;
            if ((fm & 2) && !has_no_ext_c(spec->names + start, len)) continue;
            if (fm & 1) {
                uint64_t ek = ext_key_c(spec->names + start, len);
                int matched = 0;
                for (size_t j = 0; j < spec->ext_count; j++) {
                    if (spec->ext_keys[j] == ek) { matched = 1; break; }
                }
                if (!matched) continue;
            }
        }
        int32_t score = score_relevance ? score_meta(400, f, k, depth[i], mtime[i], now) : 0;
        out[count++] = (SiftRanked){ i, score };
        if (score_relevance) hist_add(hist, score);
    }
    *resume = i;
    return count;
}
int sift_mark_descendant_dirs(uint32_t e0, uint32_t e1, const uint8_t *flags,
                              const uint32_t *parents, const uint8_t *names, const uint32_t *name_off,
                              const SiftSpan *components, size_t comp_count, uint8_t *mask) {
    int found = 0;
    size_t last = comp_count - 2;
    const uint8_t *c0 = components[last].bytes;
    size_t c0len = components[last].count;
    for (uint32_t i = e0; i < e1; i++) {
        if (!(flags[i] & 1)) { mask[i] = 0; continue; }
        uint32_t e = i;
        if (c0len > 0) {
            size_t s = name_off[e], len = name_off[e + 1] - s;
            int hit = last == 0 ? sift_has_suffix(names + s, len, c0, c0len, 0)
                                : sift_equals(names + s, len, c0, c0len, 0);
            if (!hit) { mask[i] = 0; continue; }
        }
        int okay = 1;
        for (size_t k = last; k > 0; ) {
            k--;
            if (e == 0) { okay = 0; break; }
            e = parents[e];
            const uint8_t *cb = components[k].bytes;
            size_t clen = components[k].count;
            if (clen > 0) {
                size_t s = name_off[e], len = name_off[e + 1] - s;
                int hit = k == 0 ? sift_has_suffix(names + s, len, cb, clen, 0)
                                 : sift_equals(names + s, len, cb, clen, 0);
                if (!hit) { okay = 0; break; }
            }
        }
        if (okay) { mask[i] = 2; found = 1; } else mask[i] = 0;
    }
    return found;
}
void sift_propagate_mask(uint8_t *mask, const uint32_t *parents, size_t count) {
    if (!count) return;
    mask[0] &= 2;
    for (size_t i = 1; i < count; i++) {
        mask[i] = (uint8_t)((mask[i] & 2) | (mask[parents[i]] != 0 ? 1 : 0));
    }
}
static inline int recent_better(uint32_t a, uint32_t b, const uint32_t *mtime) {
    uint32_t ma = mtime[a], mb = mtime[b];
    return ma == mb ? a < b : ma > mb;
}
size_t sift_recent_chunk(uint32_t e0, uint32_t e1,
                         const uint8_t *flags, const uint8_t *kind, const uint32_t *mtime,
                         int require_user_area, uint16_t kind_mask,
                         uint32_t *out, size_t cap, int bounded) {
    size_t n = 0;
    uint32_t worst_mt = 0, worst_id = UINT32_MAX;
    for (uint32_t i = e0; i < e1; i++) {
        uint8_t f = flags[i];
        if (f & (0x08 | 0x10 | 0x20 | 0x04)) continue;
        if (require_user_area && !(f & 0x80)) continue;
        uint8_t k = kind[i];
        if (!(kind_mask & (1u << k))) continue;
        if (!bounded) {
            if (n < cap) out[n++] = i;
            continue;
        }
        if (n < cap) {
            out[n++] = i;
            size_t cur = n - 1;
            while (cur > 0) {
                size_t p = (cur - 1) >> 1;
                if (!recent_better(out[p], out[cur], mtime)) break;
                uint32_t t = out[p]; out[p] = out[cur]; out[cur] = t; cur = p;
            }
            if (n == cap) { worst_id = out[0]; worst_mt = mtime[worst_id]; }
        } else {
            uint32_t mt = mtime[i];
            if (mt < worst_mt || (mt == worst_mt && i >= worst_id)) continue;
            out[0] = i;
            size_t cur = 0;
            while (cur * 2 + 1 < n) {
                size_t c = cur * 2 + 1;
                if (c + 1 < n && recent_better(out[c], out[c + 1], mtime)) c++;
                if (!recent_better(out[cur], out[c], mtime)) break;
                uint32_t t = out[cur]; out[cur] = out[c]; out[c] = t; cur = c;
            }
            worst_id = out[0]; worst_mt = mtime[worst_id];
        }
    }
    return n;
}

void sift_exclude_name_batch(const uint32_t *ids, size_t count,
                             const uint8_t *names, const uint32_t *name_off,
                             const uint32_t *parents, const uint8_t *flags,
                             const uint8_t *kind, uint16_t kind_mask, const uint8_t *needle,
                             size_t needle_len, int cs, int ancestors,
                             int root_matches, int32_t *scores) {
    for (size_t j = 0; j < count; j++) {
        if (scores[j] == MACEVERYTHING_SCORE_NO_MATCH) continue;
        uint32_t id = ids[j];
        if ((flags[id] & 0x08) || !(kind_mask & (1u << kind[id]))) {
            scores[j] = MACEVERYTHING_SCORE_NO_MATCH;
            continue;
        }
        if (scores[j] == MACEVERYTHING_SCORE_FALLBACK) continue;
        size_t start = name_off[id], len = name_off[id + 1] - start;
        if (root_matches || sift_contains(names + start, len, needle, needle_len, cs)) {
            scores[j] = MACEVERYTHING_SCORE_NO_MATCH;
            continue;
        }
        /* Unicode and pinyin exclusions use the shared alternate-key evaluator. */
        int non_ascii = 0;
        for (size_t k = 0; k < len; k++) {
            if (names[start + k] >= 128) { non_ascii = 1; break; }
        }
        if (non_ascii) scores[j] = MACEVERYTHING_SCORE_FALLBACK;
        else if (ancestors && sift_has_ancestor(id, parents, names, name_off, needle, needle_len)) scores[j] = MACEVERYTHING_SCORE_NO_MATCH;
    }
}

static size_t align4(size_t n) { return (n+3)&~(size_t)3; }
int sift_read_dir(int fd,void *scratch,size_t scratch_size,maceverything_dirent *out,int out_cap) {
    struct attrlist al={0}; al.bitmapcount=ATTR_BIT_MAP_COUNT;
    al.commonattr=ATTR_CMN_RETURNED_ATTRS|ATTR_CMN_NAME|ATTR_CMN_ERROR|ATTR_CMN_DEVID|ATTR_CMN_OBJTYPE|ATTR_CMN_MODTIME|ATTR_CMN_FLAGS|ATTR_CMN_FILEID;
    al.fileattr=ATTR_FILE_DATALENGTH;
    int n; do { n=getattrlistbulk(fd,&al,scratch,scratch_size,0); } while(n<0&&errno==EINTR);
    if(n<=0)return n;
    if(n>out_cap) { errno=ENOBUFS; return -1; }
    uint8_t *cur=scratch,*limit=cur+scratch_size;
    for(int k=0;k<n;k++) {
        if(cur+sizeof(uint32_t)>limit) {errno=EIO;return -1;}
        uint32_t length; memcpy(&length,cur,4); if(length<8||cur+length>limit){errno=EIO;return -1;}
        uint8_t *end=cur+length,*p=cur+4; attribute_set_t got={0};
        if(p+sizeof(got)>end){errno=EIO;return -1;} memcpy(&got,p,sizeof(got));p+=sizeof(got);
        maceverything_dirent e={0};
#define TAKE(dst,sz) do { if(p+(sz)>end){errno=EIO;return -1;} memcpy(&(dst),p,(sz)); p+=align4(sz); } while(0)
        /* getattrlistbulk returns ERROR immediately after RETURNED_ATTRS. */
        if(got.commonattr&ATTR_CMN_ERROR) TAKE(e.error,sizeof(int32_t));
        if(got.commonattr&ATTR_CMN_NAME) { attrreference_t ref; uint8_t *refp=p; TAKE(ref,sizeof(ref)); uint8_t *str=refp+ref.attr_dataoffset; if(str<cur||str>=end){errno=EIO;return -1;} e.name=(const char*)str; e.name_len=(uint32_t)strnlen((const char*)str,(size_t)(end-str)); }
        if(got.commonattr&ATTR_CMN_DEVID) { dev_t v; TAKE(v,sizeof(v)); e.dev=v; }
        if(got.commonattr&ATTR_CMN_OBJTYPE) { fsobj_type_t v; TAKE(v,sizeof(v)); e.type=v==VDIR?1:v==VLNK?2:v==VREG?0:3; }
        if(got.commonattr&ATTR_CMN_MODTIME) { struct timespec v; TAKE(v,sizeof(v)); e.mtime=v.tv_sec; }
        if(got.commonattr&ATTR_CMN_FLAGS) TAKE(e.bsd_flags,sizeof(uint32_t));
        if(got.commonattr&ATTR_CMN_FILEID) TAKE(e.fileid,sizeof(uint64_t));
        if(got.fileattr&ATTR_FILE_DATALENGTH) TAKE(e.size,sizeof(uint64_t));
#undef TAKE
        /* Firmlink source IDs differ from the inode seen by open; capture the target
           through this verified parent before enqueueing the directory. */
        if(e.type==1 && (e.bsd_flags&SF_FIRMLINK) && e.name) {
            struct stat target;
            if(fstatat(fd,e.name,&target,AT_SYMLINK_NOFOLLOW)!=0) e.error=errno;
            else if(!S_ISDIR(target.st_mode)) e.error=ENOTDIR;
            else {
                e.fileid=target.st_ino; e.dev=target.st_dev; e.bsd_flags=target.st_flags;
                e.mtime=target.st_mtimespec.tv_sec;
            }
        }
        out[k]=e; cur=end;
    }
    return n;
}

static inline uint64_t fold8(uint64_t w) {
    uint64_t hi = w & UINT64_C(0x8080808080808080);
    uint64_t lo = w & UINT64_C(0x7F7F7F7F7F7F7F7F);
    uint64_t geA = (lo + UINT64_C(0x3F3F3F3F3F3F3F3F)) & UINT64_C(0x8080808080808080);
    uint64_t gtZ = (lo + UINT64_C(0x2525252525252525)) & UINT64_C(0x8080808080808080);
    return w | (((geA & ~gtZ) & ~hi) >> 2);
}
uint64_t sift_entry_hash(uint32_t parent, const uint8_t *name, size_t len, int case_sensitive) {
    uint64_t h = ((uint64_t)parent * UINT64_C(0x9E3779B97F4A7C15)) ^ ((uint64_t)len * UINT64_C(0xBF58476D1CE4E5B9));
    size_t i = 0;
    for (; i + 8 <= len; i += 8) {
        uint64_t w; memcpy(&w, name + i, 8);
        if (!case_sensitive) w = fold8(w);
        h = (h ^ w) * UINT64_C(0x9E3779B97F4A7C15);
        h ^= h >> 31;
    }
    if (i < len) {
        uint64_t tail = 0;
        for (size_t shift = 0; i < len; i++, shift += 8) {
            tail |= (uint64_t)(case_sensitive ? name[i] : fold(name[i])) << shift;
        }
        h = (h ^ tail) * UINT64_C(0x9E3779B97F4A7C15);
    }
    h ^= h >> 33;
    h *= UINT64_C(0xff51afd7ed558ccd);
    h ^= h >> 33;
    h *= UINT64_C(0xc4ceb9fe1a85ec53);
    h ^= h >> 33;
    return h;
}
void sift_build_hash(uint32_t *table,size_t capacity,const uint32_t *parents,
                     const uint8_t *names,const uint32_t *offsets,size_t count,
                     int case_sensitive) {
    memset(table,255,capacity*sizeof(uint32_t));
    size_t slots[16];
    size_t pre = count < 16 ? count : 16;
    for(size_t i=0;i<pre;i++) {
        size_t s=(size_t)(((__uint128_t)sift_entry_hash(parents[i],names+offsets[i],offsets[i+1]-offsets[i],case_sensitive)*capacity)>>64);
        slots[i]=s;
        __builtin_prefetch(&table[s], 1, 0);
    }
    for(size_t i=0;i<count;i++) {
        size_t slot=slots[i&15];
        if(i+16<count) {
            size_t j=i+16;
            size_t ns=(size_t)(((__uint128_t)sift_entry_hash(parents[j],names+offsets[j],offsets[j+1]-offsets[j],case_sensitive)*capacity)>>64);
            slots[j&15]=ns;
            __builtin_prefetch(&table[ns], 1, 0);
        }
        while(table[slot]!=UINT32_MAX) slot=slot+1==capacity?0:slot+1;
        table[slot]=(uint32_t)i;
    }
}
void sift_sweep(uint8_t *flags,const uint32_t *parents,size_t count,uint32_t *removed) {
    uint32_t n=0;
    for(size_t i=1;i<count;i++) if(!(flags[i]&8) && (flags[parents[i]]&8)) { flags[i]|=8; n++; }
    *removed=n;
}

int sift_name_equal_folded(const uint8_t *a,size_t alen,const uint8_t *b,size_t blen) {
    if(alen!=blen)return 0;
    for(size_t i=0;i<alen;i++)if(fold(a[i])!=fold(b[i]))return 0;
    return 1;
}

int sift_name_equal(const uint8_t *a,size_t alen,const uint8_t *b,size_t blen,int case_sensitive) {
    if(alen!=blen)return 0;
    if(case_sensitive)return memcmp(a,b,alen)==0;
    return sift_name_equal_folded(a,alen,b,blen);
}

int sift_validate_index(const uint32_t *name_off, const uint32_t *parent,
                        const uint8_t *kind, const uint8_t *flags, size_t count, size_t names_len,
                        const uint32_t *alt_off, const uint32_t *alt_owner,
                        size_t alt_count, size_t alt_len, uint32_t home_index, uint32_t deleted_count) {
    if (!count || name_off[0] != 0 || name_off[count] != names_len || parent[0] != 0 ||
        kind[0] > 8 || (flags[0] & 8) || (home_index != UINT32_MAX && home_index >= count) ||
        alt_off[0] != 0 || alt_off[alt_count] != alt_len) return 0;

    // Reductions let Clang vectorize the full validation pass on large snapshots.
    uint32_t invalid = 0, deleted = 0;
    for (size_t i = 1; i < count; i++) {
        invalid |= (name_off[i + 1] < name_off[i]) | (parent[i] >= i) | (kind[i] > 8);
        deleted += (flags[i] & 8) != 0;
    }
    for (size_t i = 0; i < alt_count; i++) {
        invalid |= (alt_off[i + 1] < alt_off[i]) | (alt_owner[i] >= count);
        if (i) invalid |= alt_owner[i] < alt_owner[i - 1];
    }
    return !invalid && deleted == deleted_count;
}

int sift_actual_name(const char *path,uint8_t *out,size_t capacity) {
    struct attrlist al={0}; al.bitmapcount=ATTR_BIT_MAP_COUNT; al.commonattr=ATTR_CMN_NAME;
    struct { uint32_t length; attrreference_t ref; char bytes[1024]; } value;
    if(getattrlist(path,&al,&value,sizeof(value),FSOPT_NOFOLLOW)!=0)return -1;
    const char *name=(const char *)&value.ref+value.ref.attr_dataoffset;
    size_t n=strnlen(name,value.ref.attr_length);
    if(n>capacity)return -1;
    memcpy(out,name,n); return (int)n;
}

uint64_t sift_resident_bytes(void) {
    mach_task_basic_info_data_t info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    if(task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count)!=KERN_SUCCESS)return 0;
    return info.resident_size;
}
