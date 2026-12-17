#ifndef VULPI_HTTP_TLS_ROOTS_DARWIN_H
#define VULPI_HTTP_TLS_ROOTS_DARWIN_H

#if defined(__APPLE__)
#include <TargetConditionals.h>
#if !TARGET_OS_IPHONE
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <SystemConfiguration/SystemConfiguration.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static char *vulpi_http_darwin_export_roots_pem(int *out_len) {
	if (out_len) {
		*out_len = 0;
	}
	CFMutableArrayRef combined = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
	if (!combined) {
		return NULL;
	}
	CFArrayRef sys_anchors = NULL;
	if (SecTrustCopyAnchorCertificates(&sys_anchors) == errSecSuccess && sys_anchors != NULL) {
		CFArrayAppendArray(combined, sys_anchors, CFRangeMake(0, CFArrayGetCount(sys_anchors)));
		CFRelease(sys_anchors);
	}
	SecTrustSettingsDomain domains[2] = {
		kSecTrustSettingsDomainAdmin,
		kSecTrustSettingsDomainUser
	};
	for (int d = 0; d < 2; d++) {
		CFArrayRef dom_certs = NULL;
		if (SecTrustSettingsCopyCertificates(domains[d], &dom_certs) == errSecSuccess && dom_certs != NULL) {
			CFArrayAppendArray(combined, dom_certs, CFRangeMake(0, CFArrayGetCount(dom_certs)));
			CFRelease(dom_certs);
		}
	}
	if (CFArrayGetCount(combined) == 0) {
		CFRelease(combined);
		return NULL;
	}
	CFDataRef pem_data = NULL;
	OSStatus st = SecItemExport(combined, kSecFormatPEMSequence, kSecItemPemArmour, NULL, &pem_data);
	CFRelease(combined);
	if (st != errSecSuccess || pem_data == NULL) {
		if (pem_data) {
			CFRelease(pem_data);
		}
		return NULL;
	}
	CFIndex len = CFDataGetLength(pem_data);
	if (len <= 0) {
		CFRelease(pem_data);
		return NULL;
	}
	char *buf = (char *)malloc((size_t)len + 1); // DevSkim: ignore DS161085 (size from CFDataGetLength + 1)
	if (!buf) {
		CFRelease(pem_data);
		return NULL;
	}
	memcpy(buf, CFDataGetBytePtr(pem_data), (size_t)len); // DevSkim: ignore DS121708 (exact CFDataGetLength copy)
	buf[len] = '\0';
	CFRelease(pem_data);
	if (out_len) {
		*out_len = (int)len;
	}
	return buf;
}

static char *vulpi_http_cfstr_dup(CFTypeRef ref) {
	if (!ref || CFGetTypeID(ref) != CFStringGetTypeID()) {
		return NULL;
	}
	CFStringRef s = (CFStringRef)ref;
	CFIndex len = CFStringGetLength(s);
	CFIndex max_sz = CFStringGetMaximumSizeForEncoding(len, kCFStringEncodingUTF8) + 1;
	if (max_sz <= 1) {
		return NULL;
	}
	char *out = (char *)malloc((size_t)max_sz); // DevSkim: ignore DS161085 (size from CFStringGetMaximumSizeForEncoding + 1)
	if (!out) {
		return NULL;
	}
	if (!CFStringGetCString(s, out, max_sz, kCFStringEncodingUTF8)) {
		free(out);
		return NULL;
	}
	return out;
}

static int vulpi_http_cfnum_int(CFDictionaryRef d, CFStringRef key) {
	CFTypeRef v = CFDictionaryGetValue(d, key);
	if (!v || CFGetTypeID(v) != CFNumberGetTypeID()) {
		return 0;
	}
	int res = 0;
	CFNumberGetValue((CFNumberRef)v, kCFNumberIntType, &res);
	return res;
}

static char *vulpi_http_darwin_system_proxy(void) {
	CFDictionaryRef proxies = SCDynamicStoreCopyProxies(NULL);
	if (!proxies) {
		return NULL;
	}
	char *http_host = NULL;
	int http_port = 0;
	if (vulpi_http_cfnum_int(proxies, kSCPropNetProxiesHTTPEnable) != 0) {
		http_host = vulpi_http_cfstr_dup(CFDictionaryGetValue(proxies, kSCPropNetProxiesHTTPProxy));
		http_port = vulpi_http_cfnum_int(proxies, kSCPropNetProxiesHTTPPort);
	}
	char *https_host = NULL;
	int https_port = 0;
	if (vulpi_http_cfnum_int(proxies, kSCPropNetProxiesHTTPSEnable) != 0) {
		https_host = vulpi_http_cfstr_dup(CFDictionaryGetValue(proxies, kSCPropNetProxiesHTTPSProxy));
		https_port = vulpi_http_cfnum_int(proxies, kSCPropNetProxiesHTTPSPort);
	}
	size_t cap = 1024;
	char *out = (char *)malloc(cap); // DevSkim: ignore DS161085 (fixed 1024-byte proxy config buffer)
	if (!out) {
		free(http_host);
		free(https_host);
		CFRelease(proxies);
		return NULL;
	}
	out[0] = '\0';
	size_t used = 0;
	if (http_host && http_host[0] != '\0' && http_port > 0) {
		int w = snprintf(out + used, cap - used, "http=%s://%s:%d\n", "http", http_host, http_port);
		if (w > 0 && (size_t)w < cap - used) used += (size_t)w;
	}
	if (https_host && https_host[0] != '\0' && https_port > 0) {
		int w = snprintf(out + used, cap - used, "https=%s://%s:%d\n", "http", https_host, https_port);
		if (w > 0 && (size_t)w < cap - used) used += (size_t)w;
	}
	CFTypeRef exc = CFDictionaryGetValue(proxies, kSCPropNetProxiesExceptionsList);
	if (exc && CFGetTypeID(exc) == CFArrayGetTypeID()) {
		CFArrayRef arr = (CFArrayRef)exc;
		CFIndex cnt = CFArrayGetCount(arr);
		if (cnt > 0 && used + 16 < cap) {
			int w = snprintf(out + used, cap - used, "bypass=");
			if (w > 0 && (size_t)w < cap - used) used += (size_t)w;
			for (CFIndex i = 0; i < cnt; i++) {
				char *item = vulpi_http_cfstr_dup(CFArrayGetValueAtIndex(arr, i));
				if (item) {
					size_t ilen = strlen(item); // DevSkim: ignore DS140021 (NUL-terminated by CFStringGetCString)
					if (used + ilen + 4 < cap) {
						if (i > 0) out[used++] = ',';
						memcpy(out + used, item, ilen); // DevSkim: ignore DS121708 (bounds checked against cap above)
						used += ilen;
						out[used] = '\0';
					}
					free(item);
				}
			}
			if (used + 2 < cap) {
				out[used++] = '\n';
				out[used] = '\0';
			}
		}
	}
	free(http_host);
	free(https_host);
	CFRelease(proxies);
	if (used == 0) {
		free(out);
		return NULL;
	}
	return out;
}
#endif
#endif

#endif
