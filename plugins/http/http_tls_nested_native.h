#ifndef VULPI_HTTP_TLS_NESTED_NATIVE_H
#define VULPI_HTTP_TLS_NESTED_NATIVE_H

#include <stdint.h>
#include <mbedtls/ssl.h>

typedef int (*vulpi_mbedtls_send_fn)(void *, const unsigned char *, size_t);
typedef int (*vulpi_mbedtls_recv_fn)(void *, unsigned char *, size_t);
typedef int (*vulpi_mbedtls_recv_timeout_fn)(void *, unsigned char *, size_t, uint32_t);

static int32_t vulpi_http_nested_tls_setup(void *ssl_ctx, const char *host, void *outer_ctx,
                                           void *f_send, void *f_recv, void *f_recv_timeout) {
	if (!ssl_ctx || !host) {
		return -1;
	}
	int ret = mbedtls_ssl_set_hostname((mbedtls_ssl_context *)ssl_ctx, host);
	if (ret != 0) {
		return (int32_t)ret;
	}
	mbedtls_ssl_set_bio((mbedtls_ssl_context *)ssl_ctx, outer_ctx,
	                    (vulpi_mbedtls_send_fn)f_send,
	                    (vulpi_mbedtls_recv_fn)f_recv,
	                    (vulpi_mbedtls_recv_timeout_fn)f_recv_timeout);
	return 0;
}

static int32_t vulpi_http_nested_tls_handshake(void *ssl_ctx) {
	if (!ssl_ctx) {
		return -1;
	}
	return (int32_t)mbedtls_ssl_handshake((mbedtls_ssl_context *)ssl_ctx);
}

static int32_t vulpi_http_nested_tls_read(void *ssl_ctx, uint8_t *buf, uint32_t len) {
	if (!ssl_ctx || !buf) {
		return -1;
	}
	return (int32_t)mbedtls_ssl_read((mbedtls_ssl_context *)ssl_ctx, (unsigned char *)buf, (size_t)len);
}

static int32_t vulpi_http_nested_tls_write(void *ssl_ctx, const uint8_t *buf, uint32_t len) {
	if (!ssl_ctx || !buf) {
		return -1;
	}
	return (int32_t)mbedtls_ssl_write((mbedtls_ssl_context *)ssl_ctx, (const unsigned char *)buf, (size_t)len);
}

static int32_t vulpi_http_tls_close_notify(void *ssl_ctx) {
	if (!ssl_ctx) {
		return -1;
	}
	return (int32_t)mbedtls_ssl_close_notify((mbedtls_ssl_context *)ssl_ctx);
}

#endif
