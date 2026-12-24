// macOS FSEvents native watcher for `vulpi.plugins.fs` (`#275`).
#ifndef VULPI_FS_WATCH_DARWIN_NATIVE_H
#define VULPI_FS_WATCH_DARWIN_NATIVE_H

#include <CoreServices/CoreServices.h>
#include <dispatch/dispatch.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
	int kind; // 0=create, 1=modify, 2=rename, 3=delete
	char path[1024];
} VulpiDarwinWatchEvent;

typedef struct {
	FSEventStreamRef stream;
	dispatch_queue_t queue;
	pthread_mutex_t mu;
	VulpiDarwinWatchEvent events[256];
	int head;
	int count;
	int stopped;
} VulpiDarwinWatch;

static void vulpi_darwin_push_event_locked(VulpiDarwinWatch *ctx, int kind, const char *path) {
	int idx = (ctx->head + ctx->count) % 256;
	if (ctx->count == 256) {
		ctx->head = (ctx->head + 1) % 256;
	} else {
		ctx->count++;
	}
	ctx->events[idx].kind = kind;
	strlcpy(ctx->events[idx].path, path, sizeof(ctx->events[idx].path));
}

static void vulpi_darwin_fsevents_cb(ConstFSEventStreamRef stream_ref,
                                     void *client_info,
                                     size_t num_events,
                                     void *event_paths,
                                     const FSEventStreamEventFlags event_flags[],
                                     const FSEventStreamEventId event_ids[]) {
	(void)stream_ref;
	(void)event_ids;
	VulpiDarwinWatch *ctx = (VulpiDarwinWatch *)client_info;
	if (!ctx) return;
	char **paths = (char **)event_paths;
	pthread_mutex_lock(&ctx->mu);
	if (!ctx->stopped) {
		for (size_t i = 0; i < num_events; i++) {
			if (!paths[i]) continue;
			FSEventStreamEventFlags f = event_flags[i];
			// FSEvents coalesces cumulative flags per path, so emit each present kind.
			if (f & kFSEventStreamEventFlagItemCreated) {
				vulpi_darwin_push_event_locked(ctx, 0, paths[i]);
			}
			if (f & (kFSEventStreamEventFlagItemModified |
			         kFSEventStreamEventFlagItemInodeMetaMod |
			         kFSEventStreamEventFlagItemXattrMod)) {
				vulpi_darwin_push_event_locked(ctx, 1, paths[i]);
			}
			if (f & kFSEventStreamEventFlagItemRenamed) {
				vulpi_darwin_push_event_locked(ctx, 2, paths[i]);
			}
			if (f & kFSEventStreamEventFlagItemRemoved) {
				vulpi_darwin_push_event_locked(ctx, 3, paths[i]);
			}
		}
	}
	pthread_mutex_unlock(&ctx->mu);
}

static void *vulpi_darwin_watch_start(const char *path) {
	if (!path) return NULL;
	VulpiDarwinWatch *ctx = (VulpiDarwinWatch *)calloc(1, sizeof(VulpiDarwinWatch));
	if (!ctx) return NULL;
	pthread_mutex_init(&ctx->mu, NULL);

	CFStringRef cf_path = CFStringCreateWithCString(kCFAllocatorDefault, path, kCFStringEncodingUTF8);
	if (!cf_path) {
		pthread_mutex_destroy(&ctx->mu);
		free(ctx);
		return NULL;
	}
	CFArrayRef paths = CFArrayCreate(kCFAllocatorDefault, (const void **)&cf_path, 1, &kCFTypeArrayCallBacks);
	CFRelease(cf_path);
	if (!paths) {
		pthread_mutex_destroy(&ctx->mu);
		free(ctx);
		return NULL;
	}

	FSEventStreamContext fsc;
	memset(&fsc, 0, sizeof(fsc));
	fsc.info = ctx;

	FSEventStreamCreateFlags flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer;
	ctx->stream = FSEventStreamCreate(kCFAllocatorDefault,
	                                  vulpi_darwin_fsevents_cb,
	                                  &fsc,
	                                  paths,
	                                  kFSEventStreamEventIdSinceNow,
	                                  0.02,
	                                  flags);
	CFRelease(paths);
	if (!ctx->stream) {
		pthread_mutex_destroy(&ctx->mu);
		free(ctx);
		return NULL;
	}
	ctx->queue = dispatch_queue_create("vulpi.fs.watch", DISPATCH_QUEUE_SERIAL);
	FSEventStreamSetDispatchQueue(ctx->stream, ctx->queue);
	if (!FSEventStreamStart(ctx->stream)) {
		FSEventStreamInvalidate(ctx->stream);
		FSEventStreamRelease(ctx->stream);
		dispatch_release(ctx->queue);
		pthread_mutex_destroy(&ctx->mu);
		free(ctx);
		return NULL;
	}
	return ctx;
}

static int vulpi_darwin_watch_pop(void *handle, int *out_kind, char *out_path, int out_path_len) {
	if (!handle) return 0;
	VulpiDarwinWatch *ctx = (VulpiDarwinWatch *)handle;
	pthread_mutex_lock(&ctx->mu);
	if (ctx->count <= 0) {
		pthread_mutex_unlock(&ctx->mu);
		return 0;
	}
	VulpiDarwinWatchEvent ev = ctx->events[ctx->head];
	ctx->head = (ctx->head + 1) % 256;
	ctx->count--;
	pthread_mutex_unlock(&ctx->mu);

	*out_kind = ev.kind;
	strlcpy(out_path, ev.path, (size_t)out_path_len);
	return 1;
}

static void vulpi_darwin_watch_stop(void *handle) {
	if (!handle) return;
	VulpiDarwinWatch *ctx = (VulpiDarwinWatch *)handle;
	pthread_mutex_lock(&ctx->mu);
	ctx->stopped = 1;
	pthread_mutex_unlock(&ctx->mu);
	if (ctx->stream) {
		FSEventStreamStop(ctx->stream);
		FSEventStreamInvalidate(ctx->stream);
		FSEventStreamRelease(ctx->stream);
		ctx->stream = NULL;
	}
	if (ctx->queue) {
		dispatch_release(ctx->queue);
		ctx->queue = NULL;
	}
	pthread_mutex_destroy(&ctx->mu);
	free(ctx);
}

#endif
