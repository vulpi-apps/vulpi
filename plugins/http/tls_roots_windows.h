#ifndef VULPI_HTTP_TLS_ROOTS_WINDOWS_H
#define VULPI_HTTP_TLS_ROOTS_WINDOWS_H

#if defined(_WIN32)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <wincrypt.h>
#include <winhttp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static char *vulpi_http_windows_export_roots_pem(int *out_len) {
	if (out_len) {
		*out_len = 0;
	}
	HCERTSTORE store = CertOpenSystemStoreW(0, L"ROOT");
	if (!store) {
		return NULL;
	}
	size_t cap = 65536;
	size_t used = 0;
	char *buf = (char *)malloc(cap); // DevSkim: ignore DS161085 (bounded PEM accumulation buffer)
	if (!buf) {
		CertCloseStore(store, 0);
		return NULL;
	}
	buf[0] = '\0';
	PCCERT_CONTEXT ctx = NULL;
	while ((ctx = CertEnumCertificatesInStore(store, ctx)) != NULL) {
		DWORD pem_len = 0;
		if (!CryptBinaryToStringA(ctx->pbCertEncoded, ctx->cbCertEncoded,
				CRYPT_STRING_BASE64HEADER, NULL, &pem_len) || pem_len == 0) {
			continue;
		}
		if (used + (size_t)pem_len + 2 > cap) {
			size_t next_cap = cap * 2;
			while (next_cap < used + (size_t)pem_len + 2) {
				next_cap *= 2;
			}
			char *nb = (char *)realloc(buf, next_cap);
			if (!nb) {
				CertFreeCertificateContext(ctx);
				free(buf);
				CertCloseStore(store, 0);
				return NULL;
			}
			buf = nb;
			cap = next_cap;
		}
		DWORD written = pem_len;
		if (CryptBinaryToStringA(ctx->pbCertEncoded, ctx->cbCertEncoded,
				CRYPT_STRING_BASE64HEADER, buf + used, &written)) {
			size_t slen = strlen(buf + used); // DevSkim: ignore DS140021 (NUL-terminated by CryptBinaryToStringA)
			used += slen;
			if (used > 0 && buf[used - 1] != '\n') {
				buf[used++] = '\n';
			}
		}
	}
	CertCloseStore(store, 0);
	buf[used] = '\0';
	if (out_len) {
		*out_len = (int)used;
	}
	return buf;
}

static char *vulpi_http_wide_to_utf8(LPCWSTR ws) {
	if (!ws || ws[0] == 0) {
		return NULL;
	}
	int needed = WideCharToMultiByte(CP_UTF8, 0, ws, -1, NULL, 0, NULL, NULL);
	if (needed <= 1) {
		return NULL;
	}
	char *out = (char *)malloc((size_t)needed); // DevSkim: ignore DS161085 (size from WideCharToMultiByte)
	if (!out) {
		return NULL;
	}
	WideCharToMultiByte(CP_UTF8, 0, ws, -1, out, needed, NULL, NULL);
	return out;
}

static char *vulpi_http_windows_system_proxy(void) {
	WINHTTP_CURRENT_USER_IE_PROXY_CONFIG cfg;
	memset(&cfg, 0, sizeof(cfg)); // DevSkim: ignore DS121708 (zero-init struct)
	if (!WinHttpGetIEProxyConfigForCurrentUser(&cfg)) {
		return NULL;
	}
	char *proxy = vulpi_http_wide_to_utf8(cfg.lpszProxy);
	char *bypass = vulpi_http_wide_to_utf8(cfg.lpszProxyBypass);
	if (cfg.lpszAutoConfigUrl) GlobalFree(cfg.lpszAutoConfigUrl);
	if (cfg.lpszProxy) GlobalFree(cfg.lpszProxy);
	if (cfg.lpszProxyBypass) GlobalFree(cfg.lpszProxyBypass);
	if (!proxy) {
		free(bypass);
		return NULL;
	}
	size_t plen = strlen(proxy); // DevSkim: ignore DS140021 (NUL-terminated by vulpi_http_wide_to_utf8)
	size_t blen = bypass ? strlen(bypass) : 0; // DevSkim: ignore DS140021 (NUL-terminated by vulpi_http_wide_to_utf8)
	size_t cap = plen + blen + 64;
	char *out = (char *)malloc(cap); // DevSkim: ignore DS161085 (sized from bounded plen + blen + header)
	if (!out) {
		free(proxy);
		free(bypass);
		return NULL;
	}
	if (bypass && blen > 0) {
		snprintf(out, cap, "proxy=%s\nbypass=%s\n", proxy, bypass);
	} else {
		snprintf(out, cap, "proxy=%s\n", proxy);
	}
	free(proxy);
	free(bypass);
	return out;
}
#endif

#endif
