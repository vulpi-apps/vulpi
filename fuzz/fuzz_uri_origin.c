/*
 * LibFuzzer harness for Vulpi's security-critical parsing boundaries:
 *   1. URI origin extraction and dangerous-scheme / credential rejection
 *   2. Custom protocol path canonicalization and traversal rejection
 *   3. HTTP Range (`bytes=...`) strict 64-bit parsing
 *   4. Bounded JSON IPC / native bridge envelope validation
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#define FUZZ_MAX_INPUT 4096

static size_t fuzz_cstr_len(const char *s, size_t max_len) {
	size_t n = 0;
	while (n < max_len && s[n] != '\0') {
		n++;
	}
	return n;
}

static void fuzz_copy_bytes(char *dst, const void *src, size_t n) {
	const char *s = (const char *)src;
	for (size_t i = 0; i < n; i++) {
		dst[i] = s[i];
	}
}

static bool fuzz_is_space(unsigned char c) {
	return c == ' ' || c == '\t' || c == '\n' || c == '\v' || c == '\f' || c == '\r';
}

static unsigned char fuzz_tolower(unsigned char c) {
	if (c >= 'A' && c <= 'Z') {
		return (unsigned char)(c + ('a' - 'A'));
	}
	return c;
}

static bool fuzz_is_alpha(unsigned char c) {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
}

static bool fuzz_is_alnum(unsigned char c) {
	return fuzz_is_alpha(c) || (c >= '0' && c <= '9');
}

static int fuzz_hex_val(unsigned char c) {
	if (c >= '0' && c <= '9') {
		return (int)(c - '0');
	}
	if (c >= 'a' && c <= 'f') {
		return (int)(c - 'a' + 10);
	}
	if (c >= 'A' && c <= 'F') {
		return (int)(c - 'A' + 10);
	}
	return -1;
}

static bool fuzz_has_nul(const char *s, size_t len) {
	return len > 0 && memchr(s, '\0', len) != NULL;
}

static bool fuzz_starts_with_ci(const char *s, size_t len, const char *prefix) {
	size_t plen = fuzz_cstr_len(prefix, 64);
	if (len < plen) {
		return false;
	}
	for (size_t i = 0; i < plen; i++) {
		if (fuzz_tolower((unsigned char)s[i]) != (unsigned char)prefix[i]) {
			return false;
		}
	}
	return true;
}

static void fuzz_trim(const char *s, size_t len, size_t *out_start, size_t *out_end) {
	size_t lo = 0;
	size_t hi = len;
	while (lo < hi && fuzz_is_space((unsigned char)s[lo])) {
		lo++;
	}
	while (hi > lo && fuzz_is_space((unsigned char)s[hi - 1])) {
		hi--;
	}
	*out_start = lo;
	*out_end = hi;
}

/* Mirrors webview/origin.v: extract_origin + has_credentials_in_authority. */
static bool fuzz_extract_origin(const char *raw, size_t len, char *out, size_t out_cap) {
	if (out == NULL || out_cap == 0) {
		return false;
	}
	out[0] = '\0';
	if (raw == NULL || len == 0 || fuzz_has_nul(raw, len)) {
		return false;
	}
	size_t lo = 0;
	size_t hi = 0;
	fuzz_trim(raw, len, &lo, &hi);
	if (lo >= hi) {
		return false;
	}
	const char *s = raw + lo;
	size_t slen = hi - lo;

	if (fuzz_starts_with_ci(s, slen, "javascript:") ||
	    fuzz_starts_with_ci(s, slen, "data:") ||
	    fuzz_starts_with_ci(s, slen, "vbscript:")) {
		return false;
	}
	if (fuzz_starts_with_ci(s, slen, "about:")) {
		if (out_cap < sizeof("about:blank")) {
			return false;
		}
		fuzz_copy_bytes(out, "about:blank", sizeof("about:blank"));
		return true;
	}
	if (fuzz_starts_with_ci(s, slen, "file://")) {
		if (out_cap < sizeof("file://")) {
			return false;
		}
		fuzz_copy_bytes(out, "file://", sizeof("file://"));
		return true;
	}

	size_t sep = 0;
	bool found_sep = false;
	for (size_t i = 0; i + 2 < slen; i++) {
		if (s[i] == ':' && s[i + 1] == '/' && s[i + 2] == '/') {
			sep = i;
			found_sep = true;
			break;
		}
	}
	if (!found_sep || sep == 0) {
		return false;
	}
	if (!fuzz_is_alpha((unsigned char)s[0])) {
		return false;
	}
	for (size_t i = 1; i < sep; i++) {
		unsigned char c = (unsigned char)s[i];
		if (!fuzz_is_alnum(c) && c != '+' && c != '-' && c != '.') {
			return false;
		}
	}

	size_t auth_start = sep + 3;
	size_t auth_end = auth_start;
	while (auth_end < slen) {
		unsigned char c = (unsigned char)s[auth_end];
		if (c == '/' || c == '?' || c == '#') {
			break;
		}
		if (c == '@' || c <= 0x20 || c == 0x7f) {
			return false;
		}
		auth_end++;
	}
	size_t auth_len = auth_end - auth_start;
	if (auth_len == 0) {
		return false;
	}
	if (s[auth_start] == '[') {
		const char *close_bracket = memchr(s + auth_start, ']', auth_len);
		if (close_bracket == NULL || close_bracket == s + auth_start + 1) {
			return false;
		}
	}

	size_t needed = sep + 3 + auth_len + 1;
	if (needed > out_cap) {
		return false;
	}
	for (size_t i = 0; i < sep; i++) {
		out[i] = (char)fuzz_tolower((unsigned char)s[i]);
	}
	out[sep] = ':';
	out[sep + 1] = '/';
	out[sep + 2] = '/';
	for (size_t i = 0; i < auth_len; i++) {
		out[sep + 3 + i] = (char)fuzz_tolower((unsigned char)s[auth_start + i]);
	}
	out[sep + 3 + auth_len] = '\0';

	/* Security invariants */
	if (fuzz_starts_with_ci(out, needed - 1, "javascript:") ||
	    fuzz_starts_with_ci(out, needed - 1, "data:") ||
	    fuzz_starts_with_ci(out, needed - 1, "vbscript:") ||
	    memchr(out, '@', needed - 1) != NULL) {
		__builtin_trap();
	}
	return true;
}

static bool fuzz_percent_decode_once(const char *in, size_t in_len, char *out, size_t out_cap, size_t *out_len) {
	size_t j = 0;
	for (size_t i = 0; i < in_len; i++) {
		unsigned char ch = (unsigned char)in[i];
		if (ch == '\0' || ch == '\\') {
			return false;
		}
		if (ch == '%' && i + 2 < in_len) {
			int hi = fuzz_hex_val((unsigned char)in[i + 1]);
			int lo = fuzz_hex_val((unsigned char)in[i + 2]);
			if (hi >= 0 && lo >= 0) {
				unsigned char decoded = (unsigned char)((hi << 4) | lo);
				if (decoded == '\0' || decoded == '\\') {
					return false;
				}
				if (j + 1 >= out_cap) {
					return false;
				}
				out[j++] = (char)decoded;
				i += 2;
				continue;
			}
		}
		if (j + 1 >= out_cap) {
			return false;
		}
		out[j++] = (char)ch;
	}
	out[j] = '\0';
	*out_len = j;
	return true;
}

/* Mirrors webview/protocol.v: clean_protocol_path + capabilities.clean_path. */
static bool fuzz_clean_protocol_path(const char *raw, size_t len, char *out, size_t out_cap) {
	if (out == NULL || out_cap == 0 || raw == NULL || len > FUZZ_MAX_INPUT) {
		return false;
	}
	out[0] = '\0';
	if (fuzz_has_nul(raw, len)) {
		return false;
	}
	char pass1[FUZZ_MAX_INPUT + 1];
	char pass2[FUZZ_MAX_INPUT + 1];
	size_t pass1_len = 0;
	size_t pass2_len = 0;
	if (!fuzz_percent_decode_once(raw, len, pass1, sizeof(pass1), &pass1_len)) {
		return false;
	}
	if (!fuzz_percent_decode_once(pass1, pass1_len, pass2, sizeof(pass2), &pass2_len)) {
		return false;
	}

	size_t out_len = 0;
	size_t seg_start = 0;
	for (size_t i = 0; i <= pass2_len; i++) {
		if (i < pass2_len && pass2[i] != '/') {
			continue;
		}
		size_t seg_len = i - seg_start;
		const char *seg = pass2 + seg_start;
		seg_start = i + 1;
		if (seg_len == 0 || (seg_len == 1 && seg[0] == '.')) {
			continue;
		}
		if (seg_len == 2 && seg[0] == '.' && seg[1] == '.') {
			return false;
		}
		if (out_len > 0) {
			if (out_len + 1 >= out_cap) {
				return false;
			}
			out[out_len++] = '/';
		}
		if (out_len + seg_len >= out_cap) {
			return false;
		}
		fuzz_copy_bytes(out + out_len, seg, seg_len);
		out_len += seg_len;
	}
	out[out_len] = '\0';

	/* Invariant: canonical path must never contain backslash, NUL, or ".." segments */
	if (memchr(out, '\\', out_len) != NULL || fuzz_cstr_len(out, out_cap) != out_len) {
		__builtin_trap();
	}
	return true;
}

static bool fuzz_parse_strict_u64(const char *s, size_t start, size_t end, uint64_t *out) {
	if (start >= end) {
		return false;
	}
	uint64_t val = 0;
	for (size_t i = start; i < end; i++) {
		unsigned char c = (unsigned char)s[i];
		if (c < '0' || c > '9') {
			return false;
		}
		uint64_t digit = (uint64_t)(c - '0');
		if (val > (UINT64_MAX - digit) / 10) {
			return false;
		}
		val = val * 10 + digit;
	}
	*out = val;
	return true;
}

/* Mirrors webview/protocol.v: parse_byte_range. */
static bool fuzz_parse_byte_range(const char *raw, size_t len, uint64_t total_size, uint64_t *out_start, uint64_t *out_end) {
	if (total_size == 0 || raw == NULL || len == 0 || fuzz_has_nul(raw, len)) {
		return false;
	}
	size_t lo = 0;
	size_t hi = 0;
	fuzz_trim(raw, len, &lo, &hi);
	const char *s = raw + lo;
	size_t slen = hi - lo;
	if (!fuzz_starts_with_ci(s, slen, "bytes=")) {
		return false;
	}
	if (memchr(s, ',', slen) != NULL) {
		return false;
	}
	const char *dash_ptr = memchr(s, '-', slen);
	if (dash_ptr == NULL) {
		return false;
	}
	size_t dash = (size_t)(dash_ptr - s);
	size_t prefix_len = 6; /* bytes= */
	if (dash < prefix_len) {
		return false;
	}

	size_t l_lo = 0, l_hi = 0, r_lo = 0, r_hi = 0;
	fuzz_trim(s + prefix_len, dash - prefix_len, &l_lo, &l_hi);
	l_lo += prefix_len;
	l_hi += prefix_len;

	fuzz_trim(s + dash + 1, slen - (dash + 1), &r_lo, &r_hi);
	r_lo += dash + 1;
	r_hi += dash + 1;

	if (l_lo == l_hi && r_lo == r_hi) {
		return false;
	}
	if (l_lo == l_hi) {
		uint64_t suffix = 0;
		if (!fuzz_parse_strict_u64(s, r_lo, r_hi, &suffix) || suffix == 0) {
			return false;
		}
		*out_start = (suffix >= total_size) ? 0 : (total_size - suffix);
		*out_end = total_size - 1;
	} else {
		uint64_t start = 0;
		if (!fuzz_parse_strict_u64(s, l_lo, l_hi, &start) || start >= total_size) {
			return false;
		}
		if (r_lo == r_hi) {
			*out_start = start;
			*out_end = total_size - 1;
		} else {
			uint64_t end = 0;
			if (!fuzz_parse_strict_u64(s, r_lo, r_hi, &end) || end < start) {
				return false;
			}
			if (end >= total_size) {
				end = total_size - 1;
			}
			*out_start = start;
			*out_end = end;
		}
	}

	if (*out_start > *out_end || *out_end >= total_size) {
		__builtin_trap();
	}
	return true;
}

static bool fuzz_scan_json_string(const char *s, size_t len, size_t *pos, size_t *tok_start, size_t *tok_end) {
	if (*pos >= len || s[*pos] != '"') {
		return false;
	}
	(*pos)++;
	*tok_start = *pos;
	while (*pos < len) {
		unsigned char c = (unsigned char)s[*pos];
		if (c < 0x20) {
			return false;
		}
		if (c == '"') {
			*tok_end = *pos;
			(*pos)++;
			return true;
		}
		if (c == '\\') {
			(*pos)++;
			if (*pos >= len) {
				return false;
			}
			unsigned char esc = (unsigned char)s[*pos];
			switch (esc) {
			case '"':
			case '\\':
			case '/':
			case 'b':
			case 'f':
			case 'n':
			case 'r':
			case 't':
				(*pos)++;
				break;
			case 'u':
				if (*pos + 4 >= len) {
					return false;
				}
				for (size_t k = 1; k <= 4; k++) {
					if (fuzz_hex_val((unsigned char)s[*pos + k]) < 0) {
						return false;
					}
				}
				*pos += 5;
				break;
			default:
				return false;
			}
			continue;
		}
		(*pos)++;
	}
	return false;
}

/* Bounded JSON IPC / bridge envelope validator mirroring ipc.decode_message & origin unwrap. */
static bool fuzz_parse_ipc_envelope(const char *raw, size_t len, size_t max_bytes) {
	if (raw == NULL || len == 0 || len > max_bytes || fuzz_has_nul(raw, len)) {
		return false;
	}
	size_t lo = 0;
	size_t hi = 0;
	fuzz_trim(raw, len, &lo, &hi);
	if (lo >= hi || raw[lo] != '{') {
		return false;
	}

	int depth = 0;
	bool saw_id = false;
	bool saw_cmd = false;
	bool saw_vulpi_tok = false;
	bool saw_vulpi_orig = false;
	size_t pos = lo;

	while (pos < hi) {
		unsigned char c = (unsigned char)raw[pos];
		if (fuzz_is_space(c)) {
			pos++;
			continue;
		}
		if (c == '"') {
			size_t ks = 0, ke = 0;
			if (!fuzz_scan_json_string(raw, hi, &pos, &ks, &ke)) {
				return false;
			}
			size_t klen = ke - ks;
			size_t probe = pos;
			while (probe < hi && fuzz_is_space((unsigned char)raw[probe])) {
				probe++;
			}
			if (depth == 1 && probe < hi && raw[probe] == ':' && klen > 0) {
				probe++;
				while (probe < hi && fuzz_is_space((unsigned char)raw[probe])) {
					probe++;
				}
				if (probe < hi && raw[probe] == '"') {
					size_t vs = 0, ve = 0;
					size_t vpos = probe;
					if (fuzz_scan_json_string(raw, hi, &vpos, &vs, &ve)) {
						size_t vlen = ve - vs;
						if (klen == 2 && memcmp(raw + ks, "id", 2) == 0 && vlen > 0) {
							saw_id = true;
						} else if (klen == 7 && memcmp(raw + ks, "command", 7) == 0 && vlen > 0) {
							saw_cmd = true;
						} else if (klen == 9 && memcmp(raw + ks, "__vulpi_t", 9) == 0 && vlen > 0) {
							saw_vulpi_tok = true;
						} else if (klen == 9 && memcmp(raw + ks, "__vulpi_o", 9) == 0) {
							char orig_buf[512];
							if (fuzz_extract_origin(raw + vs, vlen, orig_buf, sizeof(orig_buf))) {
								saw_vulpi_orig = true;
							}
						}
					}
				}
			}
			continue;
		}
		if (c == '{' || c == '[') {
			depth++;
			if (depth > 32) {
				return false;
			}
		} else if (c == '}' || c == ']') {
			depth--;
			if (depth < 0) {
				return false;
			}
			if (depth == 0) {
				pos++;
				while (pos < hi && fuzz_is_space((unsigned char)raw[pos])) {
					pos++;
				}
				if (pos != hi) {
					return false;
				}
				return (saw_id && saw_cmd) || (saw_vulpi_tok && saw_vulpi_orig);
			}
		} else if (c < 0x20) {
			return false;
		}
		pos++;
	}
	return false;
}

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
	if (data == NULL || size == 0) {
		return 0;
	}
	size_t bounded = size > FUZZ_MAX_INPUT ? FUZZ_MAX_INPUT : size;
	char buf[FUZZ_MAX_INPUT + 1];
	fuzz_copy_bytes(buf, data, bounded);
	buf[bounded] = '\0';

	char origin_out[512];
	(void)fuzz_extract_origin(buf, bounded, origin_out, sizeof(origin_out));

	char path_out[FUZZ_MAX_INPUT + 1];
	(void)fuzz_clean_protocol_path(buf, bounded, path_out, sizeof(path_out));

	uint64_t r_start = 0;
	uint64_t r_end = 0;
	uint64_t total_size = ((uint64_t)data[0] << 8) | (bounded > 1 ? (uint64_t)data[1] : 0ULL);
	(void)fuzz_parse_byte_range(buf, bounded, total_size, &r_start, &r_end);

	(void)fuzz_parse_ipc_envelope(buf, bounded, 2048);

	/* Also test URL-like prefix + fuzzed suffix to boost branch coverage */
	if (bounded > 4) {
		char uri[FUZZ_MAX_INPUT + 16];
		static const char prefix[] = "vulpi://app/";
		size_t plen = sizeof(prefix) - 1;
		size_t copy_len = bounded > (sizeof(uri) - plen - 1) ? (sizeof(uri) - plen - 1) : bounded;
		fuzz_copy_bytes(uri, prefix, plen);
		fuzz_copy_bytes(uri + plen, data, copy_len);
		uri[plen + copy_len] = '\0';
		(void)fuzz_extract_origin(uri, plen + copy_len, origin_out, sizeof(origin_out));
		(void)fuzz_clean_protocol_path(uri + plen, copy_len, path_out, sizeof(path_out));
	}

	return 0;
}
