// Darwin WKWebView shim for vulpi.webview (real Objective-C).
//
// Textually included by webview_darwin.c.v into V's generated
// translation unit on Darwin only (ADR 0006 Step 0 verdict: PASS).
// Plain-C ABI for V; all Objective-C objects stay inside this file
// under manual retain/release. Strings passed from V are UTF-8,
// NUL-terminated, and copied synchronously via NSString creation;
// V must not expect this code to retain them.

#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <Network/Network.h>
#include <dispatch/dispatch.h>
#include <pthread.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <float.h>
#include "menu_native.h"
#include "tray_native.h"
#include "window_options_native.h"

// The callback returns an autoreleased NSString or NULL for deferred or ignored messages.
typedef void *(*VulpiDarwinMessageCallback)(void *ctx, const char *text, size_t text_len, const char *origin, int is_main_frame);

// VulpiDarwinSchemeCallback handles a custom URI scheme request (sync or async).
typedef void (*VulpiDarwinSchemeCallback)(void *ctx, void *task_ptr, const char *uri,
    const char *method, const char *range_hdr);

// VulpiDarwinHeaderCallback iterates incoming request headers for a scheme task.
typedef void (*VulpiDarwinHeaderCallback)(void *ctx, const char *name, const char *value);

// VulpiDarwinNavCallback returns 1 to allow navigation/popup, 0 to cancel.
// phase: 0=request, 1=new_window(popup), 2=response; frame_kind: 0=main, 1=subframe.
typedef int (*VulpiDarwinNavCallback)(void *ctx, int phase, const char *url, int frame_kind);

// VulpiDarwinOpenPanelCallback returns 1 to allow `<input type="file">`, 0 to deny.
typedef int (*VulpiDarwinOpenPanelCallback)(void *ctx, int is_main_frame, const char *origin);

// VulpiDarwinPageLoadCallback notifies V of main-frame navigation phases (0=started, 1=committed, 2=finished).
typedef void (*VulpiDarwinPageLoadCallback)(void *ctx, int phase, const char *url);

// VulpiDarwinLoadFailedCallback notifies V of provisional or committed navigation failures.
typedef void (*VulpiDarwinLoadFailedCallback)(void *ctx, const char *url, const char *err_msg, int err_code, int is_provisional);

// VulpiDarwinProcessTermCallback notifies V when the WKWebContent process terminates.
typedef void (*VulpiDarwinProcessTermCallback)(void *ctx, int reason_code);

// VulpiDarwinCloseCallback returns 1 to veto closing the window, 0 to allow close.
typedef int (*VulpiDarwinCloseCallback)(void *ctx);

// VulpiDarwinTerminateCallback runs idempotent app cleanup hooks on macOS termination.
typedef void (*VulpiDarwinTerminateCallback)(void);

// VulpiDarwinEvalCallback receives the eval_result outcome.
typedef void (*VulpiDarwinEvalCallback)(unsigned long long eval_id, const char *result, const char *err_msg);

// VulpiDarwinDispatchFn runs a task on the Darwin main queue.
typedef void (*VulpiDarwinDispatchFn)(void *data);

// VulpiDarwinGeometryCallback notifies V of window move/resize events.
typedef void (*VulpiDarwinGeometryCallback)(void *ctx, int is_resize, int a, int b);

// VulpiDarwinFilterReadyCallback signals ContentRuleList compilation completion.
typedef void (*VulpiDarwinFilterReadyCallback)(void *user_data, int ok, const char *err_msg);

// VulpiDarwinDndCallback notifies V of main-webview OS file drag-and-drop events.
typedef void (*VulpiDarwinDndCallback)(void *ctx, int kind, const char * const *paths, int count, double x, double y);

// Wave 5 Track 1 callbacks for cookies, browsing data, and downloads (#267, #268).
typedef void (*VulpiDarwinCookiesCallback)(unsigned long long op_id, const char *json, const char *err_msg);
typedef void (*VulpiDarwinVoidCallback)(unsigned long long op_id, const char *err_msg);
typedef int (*VulpiDarwinDownloadDecideCallback)(void *ctx, const char *dl_id, const char *url,
    const char *suggested_filename, const char *source_uri, char *dest_buf, int dest_cap);
typedef void (*VulpiDarwinDownloadProgressCallback)(void *ctx, const char *dl_id, const char *url,
    const char *dest, unsigned long long received, unsigned long long total);
typedef void (*VulpiDarwinDownloadFinishedCallback)(void *ctx, const char *dl_id, const char *url,
    const char *dest, int success, const char *err_msg);

static int g_darwin_open_windows = 0;
static NSLock *g_darwin_scheme_lock = nil;
static NSHashTable *g_darwin_active_tasks = nil;
static NSMutableArray<NSValue *> *g_darwin_live_handles = nil;
static dispatch_source_t g_darwin_sigint_src = NULL;
static dispatch_source_t g_darwin_sigterm_src = NULL;
static VulpiDarwinTerminateCallback g_darwin_terminate_cb = NULL;
static id g_darwin_terminate_observer = nil;
static int g_darwin_terminate_fired = 0;

static void vulpi_darwin_ensure_globals(void) {
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		g_darwin_scheme_lock = [[NSLock alloc] init];
		g_darwin_active_tasks = [[NSHashTable hashTableWithOptions:
		    NSPointerFunctionsOpaqueMemory | NSPointerFunctionsObjectPointerPersonality] retain];
		g_darwin_live_handles = [[NSMutableArray alloc] init];
	});
}

static NSArray<NSString *> *vulpi_darwin_extract_drag_paths(id<NSDraggingInfo> sender) {
	if (sender == nil) return nil;
	NSPasteboard *pb = [sender draggingPasteboard];
	if (pb == nil) return nil;
	NSArray *urls = [pb readObjectsForClasses:@[[NSURL class]]
	    options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
	if (urls == nil || [urls count] == 0) return nil;
	NSMutableArray<NSString *> *out = [NSMutableArray arrayWithCapacity:[urls count]];
	for (NSURL *url in urls) {
		if (!url.isFileURL) continue;
		if (url.host.length > 0 && ![url.host isEqualToString:@"localhost"]) continue; // DevSkim: ignore DS162092 (file://localhost URI host check)
		NSString *path = url.path;
		if (path != nil && path.isAbsolutePath && path.UTF8String != NULL) {
			[out addObject:path];
		}
	}
	return [out count] > 0 ? out : nil;
}

static void vulpi_darwin_emit_dnd(VulpiDarwinDndCallback cb, void *ctx, int kind,
    NSArray<NSString *> *paths, double x, double y) {
	if (cb == NULL || ctx == NULL) return;
	int count = paths != nil ? (int)[paths count] : 0;
	if (count <= 0) {
		cb(ctx, kind, NULL, 0, x, y);
		return;
	}
	const char **ptrs = (const char **)calloc((size_t)count, sizeof(char *));
	if (ptrs == NULL) return;
	for (int i = 0; i < count; ++i) {
		ptrs[i] = [paths[(NSUInteger)i] UTF8String];
	}
	cb(ctx, kind, ptrs, count, x, y);
	free(ptrs);
}

void vulpi_darwin_open_devtools_ex(void *handle_ptr, int allow_in_release);

// VulpiWKWebView intercepts OS file drops with coordinates while preserving
// normal HTML5 drag-and-drop when no OS file URLs are on the drag pasteboard.
@interface VulpiWKWebView : WKWebView
@property(nonatomic, assign) VulpiDarwinDndCallback dndCallback;
@property(nonatomic, assign) void *dndCtx;
@property(nonatomic, assign) int vulpiDragDropEnabled;
@property(nonatomic, assign) int vulpiDevtoolsShortcutEnabled;
@property(nonatomic, assign) int vulpiZoomHotkeysEnabled;
@property(nonatomic, assign) void *vulpiHandlePtr;
@property(nonatomic, assign) BOOL activeFileDrag;
@end

@implementation VulpiWKWebView
- (BOOL)performKeyEquivalent:(NSEvent *)event {
	if (event != nil && event.type == NSEventTypeKeyDown) {
		NSEventModifierFlags mods = event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
#ifndef VULPI_RELEASE
		if (self.vulpiDevtoolsShortcutEnabled) {
			BOOL hasCmdOpt = ((mods & (NSEventModifierFlagCommand | NSEventModifierFlagOption))
			    == (NSEventModifierFlagCommand | NSEventModifierFlagOption));
			BOOL noShiftCtrl = ((mods & (NSEventModifierFlagShift | NSEventModifierFlagControl)) == 0);
			if (hasCmdOpt && noShiftCtrl) {
				NSString *chars = [event.charactersIgnoringModifiers lowercaseString];
				if ([chars isEqualToString:@"i"]) {
					vulpi_darwin_open_devtools_ex(self.vulpiHandlePtr, 0);
					return YES;
				}
			}
		}
#endif
		BOOL cmdOnly = ((mods & NSEventModifierFlagCommand) != 0) &&
		    ((mods & (NSEventModifierFlagOption | NSEventModifierFlagControl)) == 0);
		if (cmdOnly) {
			NSString *chars = event.charactersIgnoringModifiers;
			BOOL isZoomIn = [chars isEqualToString:@"+"] || [chars isEqualToString:@"="];
			BOOL isZoomOut = [chars isEqualToString:@"-"] || [chars isEqualToString:@"_"];
			BOOL isZoomReset = [chars isEqualToString:@"0"];
			if (isZoomIn || isZoomOut || isZoomReset) {
				if (!self.vulpiZoomHotkeysEnabled) {
					return YES;
				}
				if (@available(macOS 11.0, *)) {
					CGFloat cur = self.pageZoom;
					if (isZoomReset) {
						self.pageZoom = 1.0;
					} else if (isZoomIn) {
						CGFloat next = cur + 0.1;
						self.pageZoom = next > 10.0 ? 10.0 : next;
					} else if (isZoomOut) {
						CGFloat next = cur - 0.1;
						self.pageZoom = next < 0.1 ? 0.1 : next;
					}
				}
				return YES;
			}
		}
	}
	return [super performKeyEquivalent:event];
}
- (NSPoint)vulpiPointFromSender:(id<NSDraggingInfo>)sender {
	NSPoint pt = [self convertPoint:[sender draggingLocation] fromView:nil];
	CGFloat y = self.isFlipped ? pt.y : (self.bounds.size.height - pt.y);
	return NSMakePoint(pt.x, y);
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
	if (self.vulpiDragDropEnabled) {
		NSArray<NSString *> *paths = vulpi_darwin_extract_drag_paths(sender);
		if (paths != nil) {
			self.activeFileDrag = YES;
			NSPoint pt = [self vulpiPointFromSender:sender];
			vulpi_darwin_emit_dnd(self.dndCallback, self.dndCtx, 0, paths, pt.x, pt.y);
			return NSDragOperationCopy & [sender draggingSourceOperationMask];
		}
	}
	self.activeFileDrag = NO;
	return [super draggingEntered:sender];
}

- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
	if (self.vulpiDragDropEnabled && self.activeFileDrag) {
		NSPoint pt = [self vulpiPointFromSender:sender];
		vulpi_darwin_emit_dnd(self.dndCallback, self.dndCtx, 1, nil, pt.x, pt.y);
		return NSDragOperationCopy & [sender draggingSourceOperationMask];
	}
	return [super draggingUpdated:sender];
}

- (void)draggingExited:(id<NSDraggingInfo>)sender {
	if (self.activeFileDrag) {
		self.activeFileDrag = NO;
		vulpi_darwin_emit_dnd(self.dndCallback, self.dndCtx, 3, nil, 0.0, 0.0);
		return;
	}
	[super draggingExited:sender];
}

- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender {
	if (self.vulpiDragDropEnabled && vulpi_darwin_extract_drag_paths(sender) != nil) {
		return YES;
	}
	return [super prepareForDragOperation:sender];
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
	if (self.vulpiDragDropEnabled) {
		NSArray<NSString *> *paths = vulpi_darwin_extract_drag_paths(sender);
		if (paths != nil) {
			self.activeFileDrag = NO;
			NSPoint pt = [self vulpiPointFromSender:sender];
			vulpi_darwin_emit_dnd(self.dndCallback, self.dndCtx, 2, paths, pt.x, pt.y);
			return YES;
		}
	}
	return [super performDragOperation:sender];
}
@end

// Include the status byte without allocating a temporary V string. The
// length is a V string byte count, so embedded NULs survive the conversion.
static void *vulpi_darwin_reply_string(int ok, const char *bytes, size_t length) {
	if (length > INT32_MAX || (length && !bytes)) return @"-vulpi: invalid reply length";
	char small[256];
	char *data = length < sizeof small ? small : calloc(length + 1, 1);
	if (data == NULL) return @"-vulpi: reply allocation failed";
	data[0] = ok ? '+' : '-';
	for (size_t i = 0; i < length; ++i) data[i + 1] = bytes[i];
	NSString *reply;
	if (data == small) {
		reply = [[[NSString alloc] initWithBytes:data length:length + 1 encoding:NSUTF8StringEncoding] autorelease];
	} else {
		// Foundation takes ownership of the heap buffer, never V memory.
		reply = [[[NSString alloc] initWithBytesNoCopy:data length:length + 1
			encoding:NSUTF8StringEncoding freeWhenDone:YES] autorelease];
	}
	// Reserve nil for work without a synchronous result.
	return reply != nil ? reply : @"-vulpi: invalid UTF-8 reply";
}

// VulpiDarwinBridgeHandler forwards WKScriptMessage bodies and frame origins to V.
@interface VulpiDarwinBridgeHandler : NSObject <WKScriptMessageHandlerWithReply>
@property(nonatomic, assign) VulpiDarwinMessageCallback callback;
@property(nonatomic, assign) void *ctx;
@property(nonatomic, assign) int maxPayloadBytes;
@end

@implementation VulpiDarwinBridgeHandler
- (NSString *)dispatchMessage:(WKScriptMessage *)message {
	NSString *bodyStr = (NSString *)message.body;
	if (![bodyStr isKindOfClass:[NSString class]]) {
		return nil;
	}
	if (self.callback == NULL || self.ctx == NULL) {
		return nil;
	}
	NSUInteger byteCount = [bodyStr lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
	if (self.maxPayloadBytes > 0 && byteCount > (NSUInteger)self.maxPayloadBytes + 4096) {
		return [NSString stringWithFormat:@"-payload_too_large: message exceeds max_payload_bytes %lu",
		    (unsigned long)self.maxPayloadBytes];
	}
	const char *utf8 = [bodyStr UTF8String];
	if (utf8 == NULL) {
		return nil;
	}
	NSString *originStr = @"";
	WKFrameInfo *frameInfo = message.frameInfo;
	WKSecurityOrigin *sec = frameInfo.securityOrigin;
	if (sec != nil) {
		NSString *proto = sec.protocol != nil ? [sec.protocol lowercaseString] : @"";
		if ([proto isEqualToString:@"file"]) {
			originStr = @"file://";
		} else if ([proto isEqualToString:@"about"]) {
			originStr = @"about:blank";
		} else if (sec.host != nil && [sec.host length] > 0) {
			if (sec.port > 0) {
				originStr = [NSString stringWithFormat:@"%@://%@:%ld", proto, sec.host, (long)sec.port];
			} else {
				originStr = [NSString stringWithFormat:@"%@://%@", proto, sec.host];
			}
		} else if ([proto length] > 0) {
			originStr = [NSString stringWithFormat:@"%@://", proto];
		}
	}
	int isMainFrame = (frameInfo != nil && frameInfo.isMainFrame) ? 1 : 0;
	const char *originUtf8 = [originStr UTF8String];
	// Both UTF-8 pointers are borrowed only for this synchronous callback.
	return (NSString *)self.callback(self.ctx, utf8, byteCount, originUtf8 != NULL ? originUtf8 : "", isMainFrame);
}

- (void)userContentController:(WKUserContentController *)controller
       didReceiveScriptMessage:(WKScriptMessage *)message
                  replyHandler:(void (^)(id, NSString *))replyHandler {
	(void)controller;
	// A nil reply resolves postMessage with undefined. Queued work settles
	// the pending invoke separately when its worker finishes.
	replyHandler([self dispatchMessage:message], nil);
}
@end

// VulpiDarwinSchemeHandler forwards registered custom scheme requests to V.
@interface VulpiDarwinSchemeHandler : NSObject <WKURLSchemeHandler>
@property(nonatomic, assign) VulpiDarwinSchemeCallback schemeCallback;
@property(nonatomic, assign) void *ctx;
@property(nonatomic, retain) NSLock *activeLock;
@property(nonatomic, retain) NSHashTable *activeTasks;
- (BOOL)isTaskActive:(id<WKURLSchemeTask>)task;
- (void)finishTask:(id<WKURLSchemeTask>)task;
@end

@implementation VulpiDarwinSchemeHandler
- (instancetype)init {
	self = [super init];
	if (self) {
		vulpi_darwin_ensure_globals();
		_activeLock = [[NSLock alloc] init];
		_activeTasks = [[NSHashTable hashTableWithOptions:
		    NSPointerFunctionsOpaqueMemory | NSPointerFunctionsObjectPointerPersonality] retain];
	}
	return self;
}

- (void)dealloc {
	[_activeTasks release];
	[_activeLock release];
	[super dealloc];
}

- (BOOL)isTaskActive:(id<WKURLSchemeTask>)task {
	vulpi_darwin_ensure_globals();
	[g_darwin_scheme_lock lock];
	BOOL active = [g_darwin_active_tasks containsObject:task];
	[g_darwin_scheme_lock unlock];
	return active;
}

- (void)finishTask:(id<WKURLSchemeTask>)task {
	vulpi_darwin_ensure_globals();
	[g_darwin_scheme_lock lock];
	[g_darwin_active_tasks removeObject:task];
	[g_darwin_scheme_lock unlock];
}

- (void)webView:(WKWebView *)webView startURLSchemeTask:(id<WKURLSchemeTask>)urlSchemeTask {
	(void)webView;
	vulpi_darwin_ensure_globals();
	if (self.schemeCallback == NULL) {
		NSError *err = [NSError errorWithDomain:@"vulpi.protocol"
		                                   code:500
		                               userInfo:@{NSLocalizedDescriptionKey: @"scheme handler not configured"}];
		[urlSchemeTask didFailWithError:err];
		return;
	}
	[g_darwin_scheme_lock lock];
	[g_darwin_active_tasks addObject:urlSchemeTask];
	[urlSchemeTask retain];
	[g_darwin_scheme_lock unlock];
	NSString *uri = urlSchemeTask.request.URL.absoluteString;
	NSString *method = urlSchemeTask.request.HTTPMethod != nil
	    ? urlSchemeTask.request.HTTPMethod
	    : @"GET";
	NSString *rangeHdr = [urlSchemeTask.request valueForHTTPHeaderField:@"Range"];
	const char *uriUtf8 = uri != nil ? [uri UTF8String] : "";
	const char *methodUtf8 = [method UTF8String];
	const char *rangeUtf8 = rangeHdr != nil ? [rangeHdr UTF8String] : "";
	self.schemeCallback(self.ctx, (void *)urlSchemeTask,
	    uriUtf8 != NULL ? uriUtf8 : "",
	    methodUtf8 != NULL ? methodUtf8 : "GET",
	    rangeUtf8 != NULL ? rangeUtf8 : "");
}

- (void)webView:(WKWebView *)webView stopURLSchemeTask:(id<WKURLSchemeTask>)urlSchemeTask {
	(void)webView;
	[self finishTask:urlSchemeTask];
}
@end

void vulpi_darwin_scheme_request_headers(void *task_ptr, VulpiDarwinHeaderCallback cb, void *ctx) {
	if (task_ptr == NULL || cb == NULL) return;
	id<WKURLSchemeTask> task = (id<WKURLSchemeTask>)task_ptr;
	NSDictionary<NSString *, NSString *> *fields = task.request.allHTTPHeaderFields;
	if (fields == nil) return;
	for (NSString *key in fields) {
		NSString *val = fields[key];
		const char *k = [key UTF8String];
		const char *v = val != nil ? [val UTF8String] : "";
		if (k != NULL) {
			cb(ctx, k, v != NULL ? v : "");
		}
	}
}

void vulpi_darwin_scheme_request_frame_info(void *task_ptr, int *out_frame_kind,
    char *origin_buf, int origin_cap) {
	if (out_frame_kind != NULL) *out_frame_kind = 0;
	if (origin_buf != NULL && origin_cap > 0) origin_buf[0] = '\0';
	if (task_ptr == NULL) return;
	id<WKURLSchemeTask> task = (id<WKURLSchemeTask>)task_ptr;
	NSURLRequest *req = task.request;
	if (req == nil) return;
	if (out_frame_kind != NULL) {
		NSString *dest = [req valueForHTTPHeaderField:@"Sec-Fetch-Dest"];
		if (dest != nil) {
			NSString *dl = [dest lowercaseString];
			if ([dl isEqualToString:@"document"]) {
				*out_frame_kind = 1;
			} else if ([dl isEqualToString:@"iframe"] || [dl isEqualToString:@"frame"]) {
				*out_frame_kind = 2;
			}
		} else if (req.mainDocumentURL != nil && req.URL != nil) {
			if ([req.mainDocumentURL.absoluteString isEqualToString:req.URL.absoluteString]) {
				*out_frame_kind = 1;
			}
		}
	}
	if (origin_buf != NULL && origin_cap > 1) {
		NSString *orig = [req valueForHTTPHeaderField:@"Origin"];
		if ((orig == nil || [orig length] == 0) && req.mainDocumentURL != nil) {
			NSURL *docUrl = req.mainDocumentURL;
			NSString *scheme = docUrl.scheme != nil ? [docUrl.scheme lowercaseString] : @"";
			if ([scheme isEqualToString:@"file"]) {
				orig = @"file://";
			} else if (docUrl.host != nil && [docUrl.host length] > 0) {
				if (docUrl.port != nil && [docUrl.port intValue] > 0) {
					orig = [NSString stringWithFormat:@"%@://%@:%@", scheme, docUrl.host, docUrl.port];
				} else if ([scheme length] > 0) {
					orig = [NSString stringWithFormat:@"%@://%@", scheme, docUrl.host];
				}
			} else if ([scheme length] > 0) {
				orig = [NSString stringWithFormat:@"%@://", scheme];
			}
		}
		if (orig != nil && [orig length] > 0) {
			const char *u = [orig UTF8String];
			if (u != NULL) {
				size_t len = strlen(u); // DevSkim: ignore DS140021 (NUL-terminated NSString UTF8String)
				size_t copy_len = len < (size_t)(origin_cap - 1) ? len : (size_t)(origin_cap - 1);
				memcpy(origin_buf, u, copy_len); // DevSkim: ignore DS121708
				origin_buf[copy_len] = '\0';
			}
		}
	}
}

void *vulpi_darwin_scheme_request_body(void *task_ptr, int max_body_bytes,
    int *out_len, int *out_too_large, int *out_read_error) {
	if (out_len != NULL) *out_len = 0;
	if (out_too_large != NULL) *out_too_large = 0;
	if (out_read_error != NULL) *out_read_error = 0;
	if (task_ptr == NULL || out_len == NULL) return NULL;
	const NSUInteger maxBody = max_body_bytes > 0
	    ? (NSUInteger)max_body_bytes
	    : (16U * 1024U * 1024U);
	id<WKURLSchemeTask> task = (id<WKURLSchemeTask>)task_ptr;
	NSData *data = task.request.HTTPBody;
	if (data != nil && [data length] > 0) {
		NSUInteger n = [data length];
		if (n > maxBody) {
			if (out_too_large != NULL) *out_too_large = 1;
			return NULL;
		}
		void *buf = malloc((size_t)n); // DevSkim: ignore DS161085 (bounded HTTPBody length <= maxBody)
		if (buf == NULL) return NULL;
		memcpy(buf, [data bytes], (size_t)n); // DevSkim: ignore DS121708 (exact-size copy matching allocation)
		*out_len = (int)n;
		return buf;
	}
	NSInputStream *stream = task.request.HTTPBodyStream;
	if (stream == nil) return NULL;
	[stream open];
	NSMutableData *acc = [[NSMutableData alloc] init];
	uint8_t tmp[8192];
	BOOL tooLarge = NO;
	BOOL readError = NO;
	while ([acc length] <= maxBody) {
		NSUInteger remaining = (maxBody + 1U) - [acc length];
		NSUInteger cap = MIN(sizeof(tmp), remaining);
		NSInteger n = [stream read:tmp maxLength:cap];
		if (n < 0) {
			readError = YES;
			break;
		}
		if (n == 0) break;
		[acc appendBytes:tmp length:(NSUInteger)n];
		if ([acc length] > maxBody) {
			tooLarge = YES;
			break;
		}
	}
	if (!readError && [stream streamStatus] == NSStreamStatusError) {
		readError = YES;
	}
	[stream close];
	if (readError) {
		if (out_read_error != NULL) *out_read_error = 1;
		[acc release];
		return NULL;
	}
	if (tooLarge) {
		if (out_too_large != NULL) *out_too_large = 1;
		[acc release];
		return NULL;
	}
	void *buf = NULL;
	if ([acc length] > 0) {
		buf = malloc((size_t)[acc length]); // DevSkim: ignore DS161085 (bounded stream buffer <= maxBody)
		if (buf != NULL) {
			memcpy(buf, [acc bytes], (size_t)[acc length]); // DevSkim: ignore DS121708 (exact-size copy matching allocation)
			*out_len = (int)[acc length];
		}
	}
	[acc release];
	return buf;
}

// Read one bounded chunk at a time from an already-open descriptor, always
// closing `fd` exactly once before returning.
static int vulpi_darwin_stream_range_fd(id<WKURLSchemeTask> task, int fd,
    unsigned long long start, unsigned long long end) {
	if (fd < 0) return EBADF;
	if (end < start || end > INT64_MAX) {
		close(fd);
		return EINVAL;
	}
	struct stat info;
	if (fstat(fd, &info) != 0) {
		int err = errno;
		close(fd);
		return err;
	}
	if (!S_ISREG(info.st_mode)) {
		close(fd);
		return EACCES;
	}
	int error = 0;
	while (start <= end) {
		@autoreleasepool {
			const size_t count = (size_t)MIN(end - start + 1, 262144ULL);
			void *bytes = calloc(count, 1);
			if (!bytes) {
				error = ENOMEM;
				break;
			}
			ssize_t n;
			do {
				n = pread(fd, bytes, count, (off_t)start);
			} while (n < 0 && errno == EINTR);
			if (n <= 0) {
				error = n < 0 ? errno : EIO;
				free(bytes);
				break;
			}
			NSData *chunk = [NSData dataWithBytesNoCopy:bytes length:(NSUInteger)n freeWhenDone:YES];
			[task didReceiveData:chunk];
			start += (unsigned long long)n;
		}
	}
	close(fd);
	return error;
}

// Open `path` (refusing symlinks and verifying device/inode when `nofollow` is
// non-zero) and return the validated regular-file descriptor or -1 with `*out_err`.
static int vulpi_darwin_open_range_fd(const char *path, int nofollow,
    unsigned long long expected_dev, unsigned long long expected_ino, int *out_err) {
	if (out_err != NULL) *out_err = 0;
	if (path == NULL || path[0] == '\0') {
		if (out_err != NULL) *out_err = ENOENT;
		return -1;
	}
	int flags = O_RDONLY | O_CLOEXEC;
	if (nofollow != 0) {
		flags |= O_NOFOLLOW;
	}
	int fd = open(path, flags);
	if (fd < 0) {
		if (out_err != NULL) *out_err = errno;
		return -1;
	}
	struct stat info;
	if (fstat(fd, &info) != 0) {
		int err = errno;
		close(fd);
		if (out_err != NULL) *out_err = err;
		return -1;
	}
	if (!S_ISREG(info.st_mode)) {
		close(fd);
		if (out_err != NULL) *out_err = EACCES;
		return -1;
	}
	if (nofollow != 0 && (expected_dev != 0 || expected_ino != 0)) {
		if ((unsigned long long)info.st_dev != expected_dev ||
		    (unsigned long long)info.st_ino != expected_ino) {
			close(fd);
			if (out_err != NULL) *out_err = EACCES;
			return -1;
		}
	}
	return fd;
}

static BOOL vulpi_darwin_is_task_active(id<WKURLSchemeTask> task) {
	[g_darwin_scheme_lock lock];
	BOOL active = [g_darwin_active_tasks containsObject:task];
	[g_darwin_scheme_lock unlock];
	return active;
}

static BOOL vulpi_darwin_claim_task_finish(id<WKURLSchemeTask> task) {
	[g_darwin_scheme_lock lock];
	BOOL active = [g_darwin_active_tasks containsObject:task];
	if (active) {
		[g_darwin_active_tasks removeObject:task];
	}
	[g_darwin_scheme_lock unlock];
	return active;
}

// Stream `[start..end]` from `fd` on a background queue while marshaling only
// `[task didReceiveData:]` and terminal completion onto the main queue.
// Uses `dispatch_sync` per 256 KiB chunk for natural backpressure and re-checks
// `g_darwin_active_tasks` before every chunk so a stopped task is never messaged
// again. Owns and closes `fd` exactly once and balances `task`'s retain.
static void vulpi_darwin_stream_range_fd_async(id<WKURLSchemeTask> task, int fd,
    unsigned long long start, unsigned long long end) {
	int error = 0;
	if (fd < 0) {
		error = EBADF;
	} else if (end < start || end > INT64_MAX) {
		close(fd);
		fd = -1;
		error = EINVAL;
	} else {
		struct stat info;
		if (fstat(fd, &info) != 0) {
			error = errno;
			close(fd);
			fd = -1;
		} else if (!S_ISREG(info.st_mode)) {
			error = EACCES;
			close(fd);
			fd = -1;
		}
	}

	BOOL cancelled = NO;
	while (fd >= 0 && error == 0 && start <= end) {
		if (!vulpi_darwin_is_task_active(task)) {
			cancelled = YES;
			break;
		}
		@autoreleasepool {
			const size_t count = (size_t)MIN(end - start + 1, 262144ULL);
			void *bytes = calloc(count, 1);
			if (!bytes) {
				error = ENOMEM;
				break;
			}
			ssize_t n;
			do {
				n = pread(fd, bytes, count, (off_t)start);
			} while (n < 0 && errno == EINTR);
			if (n <= 0) {
				error = n < 0 ? errno : EIO;
				free(bytes);
				break;
			}
			NSData *chunk = [[NSData alloc] initWithBytesNoCopy:bytes
			                                             length:(NSUInteger)n
			                                       freeWhenDone:YES];
			__block BOOL delivered = NO;
			dispatch_sync(dispatch_get_main_queue(), ^{
				@autoreleasepool {
					if (vulpi_darwin_is_task_active(task)) {
						[task didReceiveData:chunk];
						delivered = YES;
					}
				}
			});
			[chunk release];
			if (!delivered) {
				cancelled = YES;
				break;
			}
			start += (unsigned long long)n;
		}
	}
	if (fd >= 0) {
		close(fd);
	}
	int finalError = error;
	BOOL wasCancelled = cancelled;
	dispatch_async(dispatch_get_main_queue(), ^{
		@autoreleasepool {
			if (!wasCancelled && vulpi_darwin_claim_task_finish(task)) {
				if (finalError != 0) {
					[task didFailWithError:[NSError errorWithDomain:NSPOSIXErrorDomain
					                                           code:finalError
					                                       userInfo:nil]];
				} else {
					[task didFinish];
				}
			} else {
				// Ensure cancelled task is removed from active set if still present.
				vulpi_darwin_claim_task_finish(task);
			}
			[task release];
		}
	});
}

// Open `path` (refusing symlinks and verifying device/inode when `nofollow` is
// non-zero) and stream `[start..end]` via `vulpi_darwin_stream_range_fd`.
static int vulpi_darwin_stream_range_nofollow(id<WKURLSchemeTask> task, const char *path,
    int nofollow, unsigned long long expected_dev, unsigned long long expected_ino,
    unsigned long long start, unsigned long long end) {
	if (end < start || end > INT64_MAX) return EINVAL;
	int open_err = 0;
	int fd = vulpi_darwin_open_range_fd(path, nofollow, expected_dev, expected_ino, &open_err);
	if (fd < 0) return open_err != 0 ? open_err : ENOENT;
	return vulpi_darwin_stream_range_fd(task, fd, start, end);
}

static int vulpi_darwin_stream_range(id<WKURLSchemeTask> task, const char *path,
    unsigned long long start, unsigned long long end) {
	return vulpi_darwin_stream_range_nofollow(task, path, 0, 0, 0, start, end);
}

typedef struct VulpiDarwinHandle VulpiDarwinHandle;

@interface VulpiDarwinWindowDelegate : NSObject <NSWindowDelegate>
@property(nonatomic, assign) VulpiDarwinHandle *handle;
- (void)trayShow:(id)sender;
- (void)trayQuit:(id)sender;
- (void)trayAction:(id)sender;
@end

#if defined(__MAC_11_3) && __MAC_OS_X_VERSION_MAX_ALLOWED >= __MAC_11_3
@interface VulpiDarwinNavDelegate : NSObject <WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate>
#else
@interface VulpiDarwinNavDelegate : NSObject <WKNavigationDelegate, WKUIDelegate>
#endif
@property(nonatomic, assign) VulpiDarwinNavCallback navCallback;
@property(nonatomic, assign) VulpiDarwinOpenPanelCallback openPanelCallback;
@property(nonatomic, assign) VulpiDarwinPageLoadCallback pageLoadCallback;
@property(nonatomic, assign) VulpiDarwinLoadFailedCallback loadFailedCallback;
@property(nonatomic, assign) VulpiDarwinProcessTermCallback processTermCallback;
@property(nonatomic, assign) VulpiDarwinDownloadDecideCallback downloadDecideCallback;
@property(nonatomic, assign) VulpiDarwinDownloadProgressCallback downloadProgressCallback;
@property(nonatomic, assign) VulpiDarwinDownloadFinishedCallback downloadFinishedCallback;
@property(nonatomic, assign) WKWebView *ownerWebView;
@property(nonatomic, retain) NSMutableDictionary<NSValue *, NSMutableDictionary *> *activeDownloads;
@property(nonatomic, assign) void *ctx;
@end

@interface VulpiWindow : NSWindow
@end

@implementation VulpiWindow
- (BOOL)canBecomeKeyWindow {
	return YES;
}
- (BOOL)canBecomeMainWindow {
	return YES;
}
@end

struct VulpiDarwinHandle {
	NSWindow *window;
	NSWindow *parentWindow;
	NSMenu *menu;
	NSMutableDictionary<NSString *, NSMenuItem *> *menuIdMap;
	WKWebView *webView;
	VulpiDarwinBridgeHandler *handler;
	VulpiDarwinSchemeHandler *schemeHandler;
	VulpiDarwinWindowDelegate *delegate;
	VulpiDarwinNavDelegate *navDelegate;
	NSString *handlerName;
	VulpiDarwinGeometryCallback geoCallback;
	VulpiDarwinDndCallback dndCallback;
	VulpiDarwinCloseCallback closeCallback;
	void *ctx;
	int closed;
	int counted_closed;
	int exit_on_last;
	int running;
	int closable;
	int minimizable;
	int maximizable;
	int decorations;
	int custom_titlebar;
	int resizable;
	NSStatusItem *trayItem;
	int trayCloseToTray;
	VulpiTrayActionCb trayActionCb;
	void *trayActionCtx;
	VulpiMenuCheckToggleFn checkToggleFn;
	void *checkToggleCtx;
	NSString *menuClosedScript;
	void (*focusCallback)(void *ctx, int focused);
	void (*scaleCallback)(void *ctx, double scale, int w, int h);
	void (*themeCallback)(void *ctx, int is_dark);
	void (*destroyedCallback)(void *ctx);
	int hasTrafficLightPos;
	double trafficLightX;
	double trafficLightY;
	NSInteger attentionRequestId;
	int cursorHidden;
	NSVisualEffectView *effectView;
	int simpleFullscreen;
	NSRect savedFrame;
	NSWindowStyleMask savedStyleMask;
	NSApplicationPresentationOptions savedPresentationOptions;
	int lastThemeIsDark;
	id themeObserver;
};

static void vulpi_darwin_apply_traffic_lights(VulpiDarwinHandle *handle) {
	if (handle == NULL || handle->window == nil || !handle->hasTrafficLightPos) return;
	NSButton *closeBtn = [handle->window standardWindowButton:NSWindowCloseButton];
	NSButton *minBtn = [handle->window standardWindowButton:NSWindowMiniaturizeButton];
	NSButton *zoomBtn = [handle->window standardWindowButton:NSWindowZoomButton];
	if (closeBtn == nil || closeBtn.superview == nil) return;
	NSView *superview = closeBtn.superview;
	CGFloat superH = superview.frame.size.height;
	CGFloat btnH = closeBtn.frame.size.height;
	CGFloat y = superH - (CGFloat)handle->trafficLightY - btnH;
	CGFloat x = (CGFloat)handle->trafficLightX;
	CGFloat spacing = 20.0;
	if (minBtn != nil) {
		CGFloat delta = minBtn.frame.origin.x - closeBtn.frame.origin.x;
		if (delta > 0.0) spacing = delta;
	}
	[closeBtn setFrameOrigin:NSMakePoint(x, y)];
	if (minBtn != nil) [minBtn setFrameOrigin:NSMakePoint(x + spacing, y)];
	if (zoomBtn != nil) [zoomBtn setFrameOrigin:NSMakePoint(x + spacing * 2.0, y)];
}

static int vulpi_darwin_window_is_dark(NSWindow *window) {
	NSAppearance *appearance = window != nil ? window.effectiveAppearance : [NSApp effectiveAppearance];
	if (appearance == nil) return 0;
	NSAppearanceName match = [appearance bestMatchFromAppearancesWithNames:@[
		NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
	return [match isEqualToString:NSAppearanceNameDarkAqua] ? 1 : 0;
}

static void vulpi_darwin_clear_dock_state(VulpiDarwinHandle *handle) {
	if (handle == NULL) return;
	NSDockTile *tile = [[NSApplication sharedApplication] dockTile];
	if (tile != nil) {
		if (tile.badgeLabel != nil) {
			[tile setBadgeLabel:nil];
		}
		if (tile.contentView != nil) {
			[tile setContentView:nil];
		}
		[tile display];
	}
	if (handle->attentionRequestId != 0) {
		[[NSApplication sharedApplication] cancelUserAttentionRequest:handle->attentionRequestId];
		handle->attentionRequestId = 0;
	}
	if (handle->cursorHidden) {
		[NSCursor unhide];
		handle->cursorHidden = 0;
	}
}

static CGFloat vulpi_darwin_primary_screen_height(void) {
	NSArray<NSScreen *> *screens = [NSScreen screens];
	if (screens != nil && [screens count] > 0) {
		return screens[0].frame.size.height;
	}
	NSScreen *mainScreen = [NSScreen mainScreen];
	return mainScreen != nil ? mainScreen.frame.size.height : 0.0;
}

static void vulpi_darwin_stop_loop(void) {
	NSApplication *app = [NSApplication sharedApplication];
	if (app != nil) {
		[app stop:nil];
		NSEvent *dummy = [NSEvent otherEventWithType:NSEventTypeApplicationDefined
		                                    location:NSZeroPoint
		                               modifierFlags:0
		                                   timestamp:0
		                                windowNumber:0
		                                     context:nil
		                                     subtype:0
		                                       data1:0
		                                       data2:0];
		[app postEvent:dummy atStart:YES];
	}
}

static pthread_mutex_t g_vulpi_darwin_tray_mu = PTHREAD_MUTEX_INITIALIZER;
static VulpiDarwinHandle *g_vulpi_darwin_active_tray = NULL;

static void vulpi_darwin_remove_tray(VulpiDarwinHandle *handle) {
	pthread_mutex_lock(&g_vulpi_darwin_tray_mu);
	if (g_vulpi_darwin_active_tray == handle) {
		g_vulpi_darwin_active_tray = NULL;
	}
	pthread_mutex_unlock(&g_vulpi_darwin_tray_mu);
	if (handle != NULL && handle->trayItem != nil) {
		[handle->trayItem setMenu:nil];
		[[NSStatusBar systemStatusBar] removeStatusItem:handle->trayItem];
		[handle->trayItem release];
		handle->trayItem = nil;
		handle->trayActionCb = NULL;
		handle->trayActionCtx = NULL;
	}
}

static void vulpi_darwin_maybe_stop_app(VulpiDarwinHandle *handle) {
	if (handle == NULL || handle->counted_closed) {
		return;
	}
	handle->counted_closed = 1;
	if (g_darwin_open_windows > 0) {
		g_darwin_open_windows--;
	}
	if (g_darwin_open_windows == 0 && handle->exit_on_last) {
		vulpi_darwin_stop_loop();
	}
}

@implementation VulpiDarwinWindowDelegate
- (BOOL)windowShouldClose:(NSWindow *)sender {
	if (self.handle != NULL && !self.handle->closable) {
		return NO;
	}
	if (self.handle != NULL && self.handle->closeCallback != NULL) {
		if (self.handle->closeCallback(self.handle->ctx)) {
			return NO;
		}
	}
	if (self.handle != NULL && self.handle->trayItem != nil
	    && self.handle->trayCloseToTray != 0
	    && [self.handle->trayItem isVisible]) {
		[sender orderOut:nil];
		return NO;
	}
	return YES;
}

- (void)trayShow:(id)sender {
	(void)sender;
	if (self.handle == NULL || self.handle->closed) return;
	[self.handle->window deminiaturize:nil];
	[self.handle->window makeKeyAndOrderFront:nil];
	[[NSApplication sharedApplication] activateIgnoringOtherApps:YES];
}

- (void)trayQuit:(id)sender {
	(void)sender;
	if (self.handle == NULL) return;
	self.handle->closed = 1;
	vulpi_darwin_stop_loop();
}

- (void)trayAction:(id)sender {
	if (self.handle == NULL || self.handle->trayItem == nil) return;
	NSString *actionId = nil;
	if ([sender isKindOfClass:[NSMenuItem class]]) {
		id rep = [(NSMenuItem *)sender representedObject];
		if ([rep isKindOfClass:[NSString class]]) actionId = (NSString *)rep;
	}
	const char *cid = actionId != nil ? [actionId UTF8String] : "";
	if (self.handle->trayActionCb != NULL) {
		self.handle->trayActionCb(cid != NULL ? cid : "", self.handle->trayActionCtx);
	} else if (cid != NULL && strcmp(cid, "show") == 0) {
		[self trayShow:sender];
	} else if (cid != NULL && strcmp(cid, "quit") == 0) {
		[self trayQuit:sender];
	}
}

- (void)windowDidMove:(NSNotification *)notification {
	(void)notification;
	if (self.handle == NULL || self.handle->closed || self.handle->window == nil
	    || self.handle->geoCallback == NULL) {
		return;
	}
	NSWindow *win = self.handle->window;
	CGFloat sf = win.backingScaleFactor > 0.0 ? win.backingScaleFactor : 1.0;
	CGFloat primaryH = vulpi_darwin_primary_screen_height();
	NSRect frame = win.frame;
	int px = (int)(frame.origin.x * sf);
	CGFloat topY = primaryH > 0.0 ? (primaryH - (frame.origin.y + frame.size.height)) : frame.origin.y;
	int py = (int)(topY * sf);
	self.handle->geoCallback(self.handle->ctx, 0, px, py);
}

- (void)windowDidResize:(NSNotification *)notification {
	(void)notification;
	if (self.handle == NULL || self.handle->closed || self.handle->window == nil) {
		return;
	}
	vulpi_darwin_apply_traffic_lights(self.handle);
	if (self.handle->geoCallback == NULL) {
		return;
	}
	NSWindow *win = self.handle->window;
	CGFloat sf = win.backingScaleFactor > 0.0 ? win.backingScaleFactor : 1.0;
	NSRect frame = win.frame;
	int pw = (int)(frame.size.width * sf);
	int ph = (int)(frame.size.height * sf);
	self.handle->geoCallback(self.handle->ctx, 1, pw, ph);
}

- (void)windowDidEndLiveResize:(NSNotification *)notification {
	(void)notification;
	if (self.handle != NULL && !self.handle->closed) {
		vulpi_darwin_apply_traffic_lights(self.handle);
	}
}

- (void)windowDidExitFullScreen:(NSNotification *)notification {
	(void)notification;
	if (self.handle != NULL && !self.handle->closed) {
		vulpi_darwin_apply_traffic_lights(self.handle);
	}
}

- (void)windowDidBecomeKey:(NSNotification *)notification {
	(void)notification;
	if (self.handle != NULL && !self.handle->closed && self.handle->focusCallback != NULL) {
		self.handle->focusCallback(self.handle->ctx, 1);
	}
}

- (void)windowDidResignKey:(NSNotification *)notification {
	(void)notification;
	if (self.handle != NULL && !self.handle->closed && self.handle->focusCallback != NULL) {
		self.handle->focusCallback(self.handle->ctx, 0);
	}
}

- (void)windowDidChangeBackingProperties:(NSNotification *)notification {
	(void)notification;
	if (self.handle == NULL || self.handle->closed || self.handle->window == nil
	    || self.handle->scaleCallback == NULL) {
		return;
	}
	NSWindow *win = self.handle->window;
	CGFloat sf = win.backingScaleFactor > 0.0 ? win.backingScaleFactor : 1.0;
	NSRect frame = win.frame;
	self.handle->scaleCallback(self.handle->ctx, (double)sf,
	    (int)(frame.size.width * sf), (int)(frame.size.height * sf));
}

- (void)windowWillClose:(NSNotification *)notification {
	(void)notification;
	if (self.handle != NULL) {
		self.handle->closed = 1;
		vulpi_darwin_clear_dock_state(self.handle);
		if (self.handle->themeObserver != nil) {
			[[NSDistributedNotificationCenter defaultCenter] removeObserver:self.handle->themeObserver];
			self.handle->themeObserver = nil;
		}
		if (self.handle->window != nil) {
			if (self.handle->window.attachedSheet != nil) {
				[self.handle->window endSheet:self.handle->window.attachedSheet
				                   returnCode:NSModalResponseCancel];
			}
			NSArray<NSWindow *> *children = [[self.handle->window childWindows] copy];
			for (NSWindow *child in children) {
				[self.handle->window removeChildWindow:child];
				[child close];
			}
			[children release];
			if (self.handle->parentWindow != nil) {
				[self.handle->parentWindow removeChildWindow:self.handle->window];
				self.handle->parentWindow = nil;
			}
		}
		if (self.handle->menu != nil && [NSApp mainMenu] == self.handle->menu) {
			[NSApp setMainMenu:nil];
		}
		if (self.handle->destroyedCallback != NULL) {
			self.handle->destroyedCallback(self.handle->ctx);
		}
		vulpi_darwin_maybe_stop_app(self.handle);
	}
}
@end

static unsigned long long g_darwin_dl_seq = 1;

@implementation VulpiDarwinNavDelegate
- (instancetype)init {
	self = [super init];
	if (self) {
		_activeDownloads = [[NSMutableDictionary alloc] init];
	}
	return self;
}

- (void)dealloc {
	[_activeDownloads release];
	[super dealloc];
}

- (void)webView:(WKWebView *)webView
    decidePolicyForNavigationAction:(WKNavigationAction *)navigationAction
                    decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
	(void)webView;
#if defined(__MAC_11_3) && __MAC_OS_X_VERSION_MAX_ALLOWED >= __MAC_11_3
	if (@available(macOS 11.3, *)) {
		if (navigationAction.shouldPerformDownload) {
			decisionHandler(WKNavigationActionPolicyDownload);
			return;
		}
	}
#endif
	if (self.navCallback == NULL) {
		decisionHandler(WKNavigationActionPolicyAllow);
		return;
	}
	NSString *url = navigationAction.request.URL.absoluteString;
	const char *utf8 = url != nil ? [url UTF8String] : "";
	BOOL isMain = (navigationAction.targetFrame != nil && navigationAction.targetFrame.isMainFrame);
	int allowed = self.navCallback(self.ctx, 0, utf8 != NULL ? utf8 : "", isMain ? 0 : 1);
	decisionHandler(allowed ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)webView:(WKWebView *)webView
    decidePolicyForNavigationResponse:(WKNavigationResponse *)navigationResponse
                      decisionHandler:(void (^)(WKNavigationResponsePolicy))decisionHandler {
	(void)webView;
	if (self.navCallback != NULL) {
		NSString *url = navigationResponse.response.URL.absoluteString;
		const char *utf8 = url != nil ? [url UTF8String] : "";
		BOOL isMain = navigationResponse.isForMainFrame;
		int allowed = self.navCallback(self.ctx, 2, utf8 != NULL ? utf8 : "", isMain ? 0 : 1);
		if (!allowed) {
			decisionHandler(WKNavigationResponsePolicyCancel);
			return;
		}
	}
#if defined(__MAC_11_3) && __MAC_OS_X_VERSION_MAX_ALLOWED >= __MAC_11_3
	if (@available(macOS 11.3, *)) {
		BOOL isAttachment = !navigationResponse.canShowMIMEType;
		if (!isAttachment && [navigationResponse.response isKindOfClass:[NSHTTPURLResponse class]]) {
			NSHTTPURLResponse *httpResp = (NSHTTPURLResponse *)navigationResponse.response;
			NSString *cd = httpResp.allHeaderFields[@"Content-Disposition"];
			if (cd == nil) cd = httpResp.allHeaderFields[@"content-disposition"];
			if (cd != nil && [[cd lowercaseString] hasPrefix:@"attachment"]) {
				isAttachment = YES;
			}
		}
		if (isAttachment) {
			decisionHandler(WKNavigationResponsePolicyDownload);
			return;
		}
	}
#endif
	decisionHandler(WKNavigationResponsePolicyAllow);
}

#if defined(__MAC_11_3) && __MAC_OS_X_VERSION_MAX_ALLOWED >= __MAC_11_3
- (void)webView:(WKWebView *)webView
    navigationAction:(WKNavigationAction *)navigationAction
    didBecomeDownload:(WKDownload *)download API_AVAILABLE(macos(11.3)) {
	(void)webView;
	(void)navigationAction;
	if (download != nil) {
		download.delegate = self;
	}
}

- (void)webView:(WKWebView *)webView
    navigationResponse:(WKNavigationResponse *)navigationResponse
     didBecomeDownload:(WKDownload *)download API_AVAILABLE(macos(11.3)) {
	(void)webView;
	(void)navigationResponse;
	if (download != nil) {
		download.delegate = self;
	}
}

- (void)download:(WKDownload *)download
    decideDestinationUsingResponse:(NSURLResponse *)response
                 suggestedFilename:(NSString *)suggestedFilename
                 completionHandler:(void (^)(NSURL * _Nullable destination))completionHandler API_AVAILABLE(macos(11.3)) {
	if (completionHandler == nil) return;
	if (self.downloadDecideCallback == NULL) {
		completionHandler(nil);
		return;
	}
	NSString *dlId = [NSString stringWithFormat:@"dl-mac-%llu", (unsigned long long)(g_darwin_dl_seq++)];
	NSString *urlStr = response.URL.absoluteString;
	if (urlStr == nil) urlStr = download.originalRequest.URL.absoluteString;
	NSString *srcUri = self.ownerWebView != nil ? self.ownerWebView.URL.absoluteString : @"";
	char destBuf[4096];
	destBuf[0] = '\0';
	int allow = self.downloadDecideCallback(self.ctx,
	    [dlId UTF8String],
	    urlStr != nil ? [urlStr UTF8String] : "",
	    suggestedFilename != nil ? [suggestedFilename UTF8String] : "",
	    srcUri != nil ? [srcUri UTF8String] : "",
	    destBuf, (int)sizeof(destBuf));
	if (!allow || destBuf[0] == '\0') {
		completionHandler(nil);
		return;
	}
	NSString *destStr = [NSString stringWithUTF8String:destBuf];
	if (destStr == nil) {
		completionHandler(nil);
		return;
	}
	NSValue *key = [NSValue valueWithPointer:(const void *)download];
	NSMutableDictionary *meta = [NSMutableDictionary dictionaryWithObjectsAndKeys:
	    dlId, @"id",
	    urlStr != nil ? urlStr : @"", @"url",
	    destStr, @"dest",
	    nil];
	self.activeDownloads[key] = meta;
	completionHandler([NSURL fileURLWithPath:destStr]);
}

- (void)downloadDidFinish:(WKDownload *)download API_AVAILABLE(macos(11.3)) {
	NSValue *key = [NSValue valueWithPointer:(const void *)download];
	NSDictionary *meta = self.activeDownloads[key];
	if (self.downloadFinishedCallback != NULL) {
		NSString *dlId = meta[@"id"];
		NSString *urlStr = meta[@"url"];
		NSString *destStr = meta[@"dest"];
		if (self.downloadProgressCallback != NULL && download.progress != nil) {
			unsigned long long done = (unsigned long long)download.progress.completedUnitCount;
			unsigned long long total = (unsigned long long)download.progress.totalUnitCount;
			self.downloadProgressCallback(self.ctx,
			    dlId != nil ? [dlId UTF8String] : "",
			    urlStr != nil ? [urlStr UTF8String] : "",
			    destStr != nil ? [destStr UTF8String] : "",
			    done, total);
		}
		self.downloadFinishedCallback(self.ctx,
		    dlId != nil ? [dlId UTF8String] : "",
		    urlStr != nil ? [urlStr UTF8String] : "",
		    destStr != nil ? [destStr UTF8String] : "",
		    1, "");
	}
	[self.activeDownloads removeObjectForKey:key];
}

- (void)download:(WKDownload *)download
    didFailWithError:(NSError *)error
          resumeData:(NSData *)resumeData API_AVAILABLE(macos(11.3)) {
	(void)resumeData;
	NSValue *key = [NSValue valueWithPointer:(const void *)download];
	NSDictionary *meta = self.activeDownloads[key];
	if (self.downloadFinishedCallback != NULL) {
		NSString *dlId = meta[@"id"];
		NSString *urlStr = meta[@"url"];
		NSString *destStr = meta[@"dest"];
		const char *errUtf8 = error != nil ? [error.localizedDescription UTF8String] : "download failed";
		self.downloadFinishedCallback(self.ctx,
		    dlId != nil ? [dlId UTF8String] : "",
		    urlStr != nil ? [urlStr UTF8String] : "",
		    destStr != nil ? [destStr UTF8String] : "",
		    0, errUtf8 != NULL ? errUtf8 : "download failed");
	}
	[self.activeDownloads removeObjectForKey:key];
}
#endif

- (WKWebView *)webView:(WKWebView *)webView
    createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration
               forNavigationAction:(WKNavigationAction *)navigationAction
                    windowFeatures:(WKWindowFeatures *)windowFeatures {
	(void)webView;
	(void)configuration;
	(void)windowFeatures;
	// Deny external popups by default unless explicitly permitted.
	if (self.navCallback != NULL) {
		NSString *url = navigationAction.request.URL.absoluteString;
		const char *utf8 = url != nil ? [url UTF8String] : "";
		int allowed = self.navCallback(self.ctx, 1, utf8 != NULL ? utf8 : "", 0);
		if (allowed && navigationAction.request != nil) {
			[webView loadRequest:navigationAction.request];
		}
	}
	return nil;
}

- (void)webView:(WKWebView *)webView
    runOpenPanelWithParameters:(WKOpenPanelParameters *)parameters
              initiatedByFrame:(WKFrameInfo *)frame
             completionHandler:(void (^)(NSArray<NSURL *> * _Nullable URLs))completionHandler {
	if (completionHandler == nil) return;
	BOOL isMainFrame = (frame == nil || frame.isMainFrame);
	if (!isMainFrame) {
		NSString *originStr = @"";
		WKSecurityOrigin *sec = frame.securityOrigin;
		if (sec != nil) {
			NSString *proto = sec.protocol != nil ? [sec.protocol lowercaseString] : @"";
			if ([proto isEqualToString:@"file"]) {
				originStr = @"file://";
			} else if ([proto isEqualToString:@"about"]) {
				originStr = @"about:blank";
			} else if (sec.host != nil && [sec.host length] > 0) {
				if (sec.port > 0) {
					originStr = [NSString stringWithFormat:@"%@://%@:%ld", proto, sec.host, (long)sec.port];
				} else {
					originStr = [NSString stringWithFormat:@"%@://%@", proto, sec.host];
				}
			} else if ([proto length] > 0) {
				originStr = [NSString stringWithFormat:@"%@://", proto];
			}
		}
		const char *originUtf8 = [originStr UTF8String];
		int allowed = (self.openPanelCallback != NULL)
		    ? self.openPanelCallback(self.ctx, 0, originUtf8 != NULL ? originUtf8 : "")
		    : 0;
		if (!allowed) {
			completionHandler(nil);
			return;
		}
	}
	NSOpenPanel *panel = [NSOpenPanel openPanel];
	if (panel == nil) {
		completionHandler(nil);
		return;
	}
	BOOL allowDirs = NO;
	if (parameters != nil && [parameters respondsToSelector:@selector(allowsDirectories)]) {
		allowDirs = parameters.allowsDirectories;
	}
	panel.canChooseDirectories = allowDirs;
	panel.canChooseFiles = !allowDirs;
	panel.allowsMultipleSelection = (parameters != nil && parameters.allowsMultipleSelection) ? YES : NO;

	// Copy completionHandler under MRC and guarantee single invocation on OK, cancel, or window close.
	void (^handlerCopy)(NSArray<NSURL *> *) = [completionHandler copy];
	__block BOOL completed = NO;
	void (^finish)(NSModalResponse) = ^(NSModalResponse result) {
		if (completed) return;
		completed = YES;
		NSArray<NSURL *> *urls = (result == NSModalResponseOK) ? [panel URLs] : nil;
		handlerCopy(urls);
		[handlerCopy release];
	};
	if (webView != nil && webView.window != nil) {
		[panel beginSheetModalForWindow:webView.window completionHandler:finish];
	} else {
		[panel beginWithCompletionHandler:finish];
	}
}

- (void)webView:(WKWebView *)webView didStartProvisionalNavigation:(WKNavigation *)navigation {
	(void)navigation;
	if (self.pageLoadCallback == NULL || webView == nil) return;
	NSString *u = webView.URL.absoluteString;
	const char *utf8 = u != nil ? [u UTF8String] : "";
	self.pageLoadCallback(self.ctx, 0, utf8 != NULL ? utf8 : "");
}

- (void)webView:(WKWebView *)webView didCommitNavigation:(WKNavigation *)navigation {
	(void)navigation;
	if (self.pageLoadCallback == NULL || webView == nil) return;
	NSString *u = webView.URL.absoluteString;
	const char *utf8 = u != nil ? [u UTF8String] : "";
	self.pageLoadCallback(self.ctx, 1, utf8 != NULL ? utf8 : "");
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
	(void)navigation;
	if (self.pageLoadCallback == NULL || webView == nil) return;
	NSString *u = webView.URL.absoluteString;
	const char *utf8 = u != nil ? [u UTF8String] : "";
	self.pageLoadCallback(self.ctx, 2, utf8 != NULL ? utf8 : "");
}

- (void)webView:(WKWebView *)webView
    didFailProvisionalNavigation:(WKNavigation *)navigation
                       withError:(NSError *)error {
	(void)navigation;
	if (error != nil && [error.domain isEqualToString:NSURLErrorDomain] && error.code == NSURLErrorCancelled) {
		return;
	}
	if (error != nil && [error.domain isEqualToString:@"WebKitErrorDomain"] && error.code == 102) {
		return;
	}
	NSString *u = error.userInfo[NSURLErrorFailingURLStringErrorKey];
	if (u == nil && webView != nil) u = webView.URL.absoluteString;
	const char *urlUtf8 = u != nil ? [u UTF8String] : "";
	const char *errUtf8 = error != nil ? [error.localizedDescription UTF8String] : "provisional load failed";
	fprintf(stderr, "vulpi: darwin provisional load failed (%s): %s\n", // DevSkim: ignore DS154189 (static format string to stderr)
	    urlUtf8 != NULL ? urlUtf8 : "", errUtf8 != NULL ? errUtf8 : "unknown");
	if (self.loadFailedCallback != NULL) {
		self.loadFailedCallback(self.ctx,
		    urlUtf8 != NULL ? urlUtf8 : "",
		    errUtf8 != NULL ? errUtf8 : "provisional load failed",
		    error != nil ? (int)error.code : 0, 1);
	}
}

- (void)webView:(WKWebView *)webView
    didFailNavigation:(WKNavigation *)navigation
            withError:(NSError *)error {
	(void)navigation;
	if (error != nil && [error.domain isEqualToString:NSURLErrorDomain] && error.code == NSURLErrorCancelled) {
		return;
	}
	NSString *u = error.userInfo[NSURLErrorFailingURLStringErrorKey];
	if (u == nil && webView != nil) u = webView.URL.absoluteString;
	const char *urlUtf8 = u != nil ? [u UTF8String] : "";
	const char *errUtf8 = error != nil ? [error.localizedDescription UTF8String] : "navigation failed";
	fprintf(stderr, "vulpi: darwin load failed (%s): %s\n", // DevSkim: ignore DS154189 (static format string to stderr)
	    urlUtf8 != NULL ? urlUtf8 : "", errUtf8 != NULL ? errUtf8 : "unknown");
	if (self.loadFailedCallback != NULL) {
		self.loadFailedCallback(self.ctx,
		    urlUtf8 != NULL ? urlUtf8 : "",
		    errUtf8 != NULL ? errUtf8 : "navigation failed",
		    error != nil ? (int)error.code : 0, 0);
	}
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
	(void)webView;
	fprintf(stderr, "vulpi: darwin WKWebContent process terminated\n"); // DevSkim: ignore DS154189 (static format string to stderr)
	if (self.processTermCallback != NULL) {
		self.processTermCallback(self.ctx, 0);
	}
}
@end

static int vulpi_darwin_read_bool_selector(id target, SEL sel, BOOL *out_val) {
	if (target == nil || sel == NULL || ![target respondsToSelector:sel]) return 0;
	NSMethodSignature *sig = [target methodSignatureForSelector:sel];
	if (sig == nil || [sig methodReturnLength] < sizeof(BOOL)) return 0;
	NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
	[inv setTarget:target];
	[inv setSelector:sel];
	[inv invoke];
	BOOL val = YES;
	[inv getReturnValue:&val];
	if (out_val != NULL) *out_val = val;
	return 1;
}

static int vulpi_darwin_disable_and_verify_feature(WKPreferences *prefs, SEL setFeatSel,
    SEL getFeatSel, id feat) {
	if (prefs == nil || feat == nil) return 0;
	NSMethodSignature *setSig = [prefs methodSignatureForSelector:setFeatSel];
	NSMethodSignature *getSig = [prefs methodSignatureForSelector:getFeatSel];
	if (setSig == nil || getSig == nil || [getSig methodReturnLength] < sizeof(BOOL)) return 0;
	NSInvocation *setInv = [NSInvocation invocationWithMethodSignature:setSig];
	[setInv setTarget:prefs];
	[setInv setSelector:setFeatSel];
	BOOL val = NO;
	[setInv setArgument:&val atIndex:2];
	[setInv setArgument:&feat atIndex:3];
	[setInv invoke];

	NSInvocation *getInv = [NSInvocation invocationWithMethodSignature:getSig];
	[getInv setTarget:prefs];
	[getInv setSelector:getFeatSel];
	[getInv setArgument:&feat atIndex:2];
	[getInv invoke];
	BOOL enabled = YES;
	[getInv getReturnValue:&enabled];
	return enabled ? 0 : 1;
}

static int vulpi_darwin_harden_preferences_with_features(WKWebViewConfiguration *config,
    int disable_preconnect, int disable_webrtc,
    const char *preconnect_key, const char *webrtc_key) {
	if (config == nil || config.preferences == nil) return 0;
	int preconnect_ok = 0;
	int webrtc_ok = 0;
	NSString *reqPreconnect = (preconnect_key != NULL && preconnect_key[0] != '\0')
	    ? [NSString stringWithUTF8String:preconnect_key]
	    : @"LinkPreconnect";
	NSString *reqWebrtc = (webrtc_key != NULL && webrtc_key[0] != '\0')
	    ? [NSString stringWithUTF8String:webrtc_key]
	    : @"PeerConnectionEnabled";
	@try {
		int webrtc_setter_found = 0;
		int webrtc_setter_ok = 0;
		if (disable_webrtc) {
			SEL setSel = NSSelectorFromString(@"_setPeerConnectionEnabled:");
			SEL getSel = NSSelectorFromString(@"_isPeerConnectionEnabled");
			if (![config.preferences respondsToSelector:getSel]) {
				getSel = NSSelectorFromString(@"_peerConnectionEnabled");
			}
			if ([config.preferences respondsToSelector:setSel] &&
			    [config.preferences respondsToSelector:getSel]) {
				NSMethodSignature *sig = [config.preferences methodSignatureForSelector:setSel];
				if (sig != nil) {
					webrtc_setter_found = 1;
					NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
					[inv setTarget:config.preferences];
					[inv setSelector:setSel];
					BOOL val = NO;
					[inv setArgument:&val atIndex:2];
					[inv invoke];
					BOOL enabled = YES;
					if (vulpi_darwin_read_bool_selector(config.preferences, getSel, &enabled) && !enabled) {
						webrtc_setter_ok = 1;
					}
				}
			}
		}
		int has_feature_api = 0;
		int preconnect_found = 0;
		int preconnect_all_off = 1;
		int webrtc_feat_found = 0;
		int webrtc_feats_all_off = 1;
		SEL featListSel = NSSelectorFromString(@"_features");
		SEL setFeatSel = NSSelectorFromString(@"_setEnabled:forFeature:");
		SEL getFeatSel = NSSelectorFromString(@"_isEnabledForFeature:");
		Class wkPrefClass = [WKPreferences class];
		if ([wkPrefClass respondsToSelector:featListSel] &&
		    [config.preferences respondsToSelector:setFeatSel] &&
		    [config.preferences respondsToSelector:getFeatSel]) {
			NSArray *features = [wkPrefClass performSelector:featListSel];
			if (features != nil) {
				has_feature_api = 1;
				for (id feat in features) {
					NSString *ident = [feat valueForKey:@"key"];
					if (ident == nil && [feat respondsToSelector:NSSelectorFromString(@"identifier")]) {
						ident = [feat performSelector:NSSelectorFromString(@"identifier")];
					}
					if (ident == nil) continue;
					if (disable_preconnect) {
						BOOL isPrimary = [ident isEqualToString:reqPreconnect];
						BOOL isSecondary = [ident isEqualToString:@"LinkPreconnectEarlyHintsEnabled"] ||
						    [ident isEqualToString:@"LinkPreconnectEarlyHints"];
						if (isPrimary || isSecondary) {
							if (!vulpi_darwin_disable_and_verify_feature(config.preferences,
							    setFeatSel, getFeatSel, feat)) {
								preconnect_all_off = 0;
							} else if (isPrimary) {
								preconnect_found = 1;
							}
						}
					}
					if (disable_webrtc) {
						BOOL isPrimary = [ident isEqualToString:reqWebrtc];
						BOOL isSecondary = [ident isEqualToString:@"WebRTC"] ||
						    [ident isEqualToString:@"WebRTCEncodedTransformEnabled"];
						if (isPrimary || isSecondary) {
							if (!vulpi_darwin_disable_and_verify_feature(config.preferences,
							    setFeatSel, getFeatSel, feat)) {
								webrtc_feats_all_off = 0;
							} else if (isPrimary) {
								webrtc_feat_found = 1;
							}
						}
					}
				}
			}
		}
		if (disable_preconnect && has_feature_api && preconnect_found && preconnect_all_off) {
			preconnect_ok = 1;
		}
		if (disable_webrtc) {
			int setter_pass = !webrtc_setter_found || webrtc_setter_ok;
			if ((webrtc_setter_ok || webrtc_feat_found) && setter_pass && webrtc_feats_all_off) {
				webrtc_ok = 1;
			}
		}
	} @catch (NSException *ex) {
		(void)ex;
		preconnect_ok = 0;
		webrtc_ok = 0;
	}
	return (preconnect_ok ? 1 : 0) | (webrtc_ok ? 2 : 0);
}

static int vulpi_darwin_harden_preferences(WKWebViewConfiguration *config,
    int disable_preconnect, int disable_webrtc) {
	return vulpi_darwin_harden_preferences_with_features(config, disable_preconnect,
	    disable_webrtc, "LinkPreconnect", "PeerConnectionEnabled");
}

// vulpi_darwin_os_version writes the macOS major/minor/patch version used by
// WKWebView (the engine is updated with the OS).
void vulpi_darwin_os_version(int *major, int *minor, int *patch) {
	NSOperatingSystemVersion v = [[NSProcessInfo processInfo] operatingSystemVersion];
	*major = (int)v.majorVersion;
	*minor = (int)v.minorVersion;
	*patch = (int)v.patchVersion;
}

// vulpi_darwin_gui_available reports whether a main display exists.
int vulpi_darwin_gui_available(void) {
	return CGMainDisplayID() != 0 ? 1 : 0;
}

// Return a +1 retained dictionary with internal temporaries drained in a local
// @autoreleasepool so worker threads without an enclosing Cocoa pool never leak.
// Callers release the returned dictionary via vulpi_darwin_release_headers.
static void *vulpi_darwin_scheme_headers(const char *mime_type, const char *headers_block) {
	NSMutableDictionary *headers = [[NSMutableDictionary alloc] init];
	@autoreleasepool {
		NSString *mimeStr = (mime_type != NULL && mime_type[0] != '\0')
		    ? [NSString stringWithUTF8String:mime_type]
		    : nil;
		headers[@"Content-Type"] = mimeStr != nil ? mimeStr : @"application/octet-stream";
		headers[@"X-Content-Type-Options"] = @"nosniff";
		headers[@"Cache-Control"] = @"no-store";
		if (headers_block != NULL && headers_block[0] != '\0') {
			NSString *rawHdrs = [NSString stringWithUTF8String:headers_block];
			if (rawHdrs != nil) {
				NSArray<NSString *> *lines = [rawHdrs componentsSeparatedByString:@"\n"];
				for (NSString *rawLine in lines) {
					NSString *line = [rawLine stringByTrimmingCharactersInSet:
					    [NSCharacterSet whitespaceAndNewlineCharacterSet]];
					if ([line length] == 0) continue;
					NSRange sep = [line rangeOfString:@":"];
					if (sep.location == NSNotFound) continue;
					NSString *k = [[line substringToIndex:sep.location]
					    stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
					NSString *v = [[line substringFromIndex:sep.location + 1]
					    stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
					if ([k length] > 0) {
						headers[k] = v;
					}
				}
			}
		}
	}
	return headers;
}

static void vulpi_darwin_release_headers(void *headers) {
	if (headers != NULL) {
		[(id)headers release];
	}
}

static void vulpi_darwin_add_header(void *headers, const char *name, size_t name_len,
    const char *value, size_t value_len) {
	if (headers == NULL || name == NULL || value == NULL) return;
	NSString *key = [[NSString alloc] initWithBytes:name length:name_len encoding:NSUTF8StringEncoding];
	NSString *field = [[NSString alloc] initWithBytes:value length:value_len encoding:NSUTF8StringEncoding];
	if (key != nil && field != nil) {
		[(NSMutableDictionary *)headers setObject:field forKey:key];
	}
	if (field != nil) [field release];
	if (key != nil) [key release];
}

// vulpi_darwin_scheme_reply_ex completes a WKURLSchemeTask (sync or async),
// supporting already-open descriptors (`file_fd`), `O_NOFOLLOW` + dev/ino
// checks, and exact single-close descriptor ownership including on cancel.
void vulpi_darwin_scheme_reply_ex(void *task_ptr, int status, void *headers, const char *file_path,
    int file_fd, int file_nofollow, unsigned long long file_dev, unsigned long long file_inode,
    unsigned long long range_start, unsigned long long range_end, int is_partial,
    const void *body, int body_len) {
	(void)is_partial;
	if (task_ptr == NULL) {
		if (file_fd >= 0) {
			close(file_fd);
		}
		return;
	}
	@autoreleasepool {
		vulpi_darwin_ensure_globals();
		id<WKURLSchemeTask> task = (id<WKURLSchemeTask>)task_ptr;
		NSDictionary *hdrs = headers != NULL ? [(NSDictionary *)headers copy] : nil;
		NSString *fpCopy = (file_fd < 0 && file_path != NULL && file_path[0] != '\0')
		    ? [[NSString alloc] initWithUTF8String:file_path]
		    : nil;
		NSData *bodyCopy = (file_fd < 0 && fpCopy == nil && body != NULL && body_len > 0)
		    ? [[NSData alloc] initWithBytes:body length:(NSUInteger)body_len]
		    : nil;
		__block int ownedFd = file_fd;

		void (^finishBlock)(void) = ^{
			@autoreleasepool {
				BOOL isFileBacked = (ownedFd >= 0 || fpCopy != nil);
				if (isFileBacked) {
					// Keep `task` registered in `g_darwin_active_tasks` while streaming on
					// a background queue so `stopURLSchemeTask:` can interrupt it mid-stream.
					if (!vulpi_darwin_is_task_active(task)) {
						if (ownedFd >= 0) {
							close(ownedFd);
							ownedFd = -1;
						}
						if (hdrs != nil) [hdrs release];
						if (fpCopy != nil) [fpCopy release];
						if (bodyCopy != nil) [bodyCopy release];
						[task release];
						return;
					}
					NSURL *url = task.request.URL;
					if (url == nil) {
						url = [NSURL URLWithString:@"vulpi://app/"];
					}
					NSHTTPURLResponse *resp = [[NSHTTPURLResponse alloc]
					    initWithURL:url
					     statusCode:status
					    HTTPVersion:@"HTTP/1.1"
					   headerFields:hdrs];
					[task didReceiveResponse:resp];
					[resp release];
					if (hdrs != nil) [hdrs release];
					if (bodyCopy != nil) [bodyCopy release];

					int fdToStream = ownedFd;
					ownedFd = -1;
					NSString *pathForBg = fpCopy;
					dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
						@autoreleasepool {
							int fd = fdToStream;
							int openErr = 0;
							if (fd < 0 && pathForBg != nil) {
								const char *fpUtf8 = [pathForBg UTF8String];
								fd = fpUtf8 != NULL
								    ? vulpi_darwin_open_range_fd(fpUtf8, file_nofollow,
								        file_dev, file_inode, &openErr)
								    : -1;
								if (fd < 0 && openErr == 0) openErr = ENOENT;
							}
							if (pathForBg != nil) [pathForBg release];
							if (fd < 0) {
								int errCode = openErr != 0 ? openErr : EBADF;
								dispatch_async(dispatch_get_main_queue(), ^{
									@autoreleasepool {
										if (vulpi_darwin_claim_task_finish(task)) {
											[task didFailWithError:[NSError errorWithDomain:NSPOSIXErrorDomain
											                                           code:errCode
											                                       userInfo:nil]];
										}
										[task release];
									}
								});
								return;
							}
							vulpi_darwin_stream_range_fd_async(task, fd, range_start, range_end);
						}
					});
					return;
				}

				if (vulpi_darwin_claim_task_finish(task)) {
					NSURL *url = task.request.URL;
					if (url == nil) {
						url = [NSURL URLWithString:@"vulpi://app/"];
					}
					NSHTTPURLResponse *resp = [[NSHTTPURLResponse alloc]
					    initWithURL:url
					     statusCode:status
					    HTTPVersion:@"HTTP/1.1"
					   headerFields:hdrs];
					[task didReceiveResponse:resp];
					[resp release];

					NSData *sendData = bodyCopy != nil ? bodyCopy : [NSData data];
					[task didReceiveData:sendData];
					[task didFinish];
				}
				if (ownedFd >= 0) {
					close(ownedFd);
					ownedFd = -1;
				}
				if (hdrs != nil) [hdrs release];
				if (fpCopy != nil) [fpCopy release];
				if (bodyCopy != nil) [bodyCopy release];
				[task release];
			}
		};

		if ([NSThread isMainThread]) {
			finishBlock();
		} else {
			dispatch_async(dispatch_get_main_queue(), finishBlock);
		}
	}
}

// vulpi_darwin_scheme_reply completes a WKURLSchemeTask (sync or async),
// marshaling back to the main thread if invoked off-thread, guarding against
// `stopURLSchemeTask:` cancellation, and balancing `startURLSchemeTask:` retain.
void vulpi_darwin_scheme_reply(void *task_ptr, int status, void *headers, const char *file_path,
    unsigned long long range_start, unsigned long long range_end, int is_partial,
    const void *body, int body_len) {
	vulpi_darwin_scheme_reply_ex(task_ptr, status, headers, file_path, -1, 0, 0, 0,
	    range_start, range_end, is_partial, body, body_len);
}

// vulpi_darwin_scheme_fail fails a WKURLSchemeTask with an NSError safely.
void vulpi_darwin_scheme_fail(void *task_ptr, const char *err_msg) {
	if (task_ptr == NULL) {
		return;
	}
	@autoreleasepool {
		vulpi_darwin_ensure_globals();
		id<WKURLSchemeTask> task = (id<WKURLSchemeTask>)task_ptr;
		NSString *msgCopy = err_msg != NULL
		    ? [[NSString alloc] initWithUTF8String:err_msg]
		    : nil;
		if (msgCopy == nil) {
			msgCopy = [@"protocol error" retain];
		}
		void (^failBlock)(void) = ^{
			@autoreleasepool {
				[g_darwin_scheme_lock lock];
				BOOL active = [g_darwin_active_tasks containsObject:task];
				if (active) {
					[g_darwin_active_tasks removeObject:task];
				}
				[g_darwin_scheme_lock unlock];
				if (active) {
					NSError *err = [NSError errorWithDomain:@"vulpi.protocol"
					                                   code:400
					                               userInfo:@{NSLocalizedDescriptionKey: msgCopy != nil ? msgCopy : @"protocol error"}];
					[task didFailWithError:err];
				}
				if (msgCopy != nil) [msgCopy release];
				[task release];
			}
		};
		if ([NSThread isMainThread]) {
			failBlock();
		} else {
			dispatch_async(dispatch_get_main_queue(), failBlock);
		}
	}
}

static NSUUID *vulpi_darwin_uuid_for_string(const char *s) {
	uint64_t h1 = 0xcbf29ce484222325ULL;
	uint64_t h2 = 0xaf63bd4c8601b7dfULL;
	if (s != NULL) {
		for (const unsigned char *p = (const unsigned char *)s; *p; ++p) {
			h1 ^= *p;
			h1 *= 0x100000001b3ULL;
			h2 ^= (uint64_t)(*p + 17);
			h2 *= 0x100000001b3ULL;
		}
	}
	uuid_t bytes;
	memcpy(bytes, &h1, 8); // DevSkim: ignore DS121708 (fixed 8-byte UUID high half)
	memcpy(bytes + 8, &h2, 8); // DevSkim: ignore DS121708 (fixed 8-byte UUID low half)
	bytes[6] = (bytes[6] & 0x0f) | 0x40;
	bytes[8] = (bytes[8] & 0x3f) | 0x80;
	return [[[NSUUID alloc] initWithUUIDBytes:bytes] autorelease];
}

static void vulpi_darwin_install_signal_handlers(void) {
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		signal(SIGINT, SIG_IGN);
		signal(SIGTERM, SIG_IGN);
		dispatch_block_t quitAll = ^{
			vulpi_darwin_ensure_globals();
			NSArray<NSValue *> *copy = nil;
			@synchronized (g_darwin_live_handles) {
				copy = [g_darwin_live_handles copy];
			}
			for (NSValue *val in copy) {
				VulpiDarwinHandle *h = (VulpiDarwinHandle *)[val pointerValue];
				if (h != NULL && !h->closed && h->window != nil) {
					[h->window performClose:nil];
				}
			}
			[copy release];
		};
		g_darwin_sigint_src = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGINT, 0, dispatch_get_main_queue());
		if (g_darwin_sigint_src != NULL) {
			dispatch_source_set_event_handler(g_darwin_sigint_src, quitAll);
			dispatch_resume(g_darwin_sigint_src);
		}
		g_darwin_sigterm_src = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
		if (g_darwin_sigterm_src != NULL) {
			dispatch_source_set_event_handler(g_darwin_sigterm_src, quitAll);
			dispatch_resume(g_darwin_sigterm_src);
		}
	});
}

static NSUInteger vulpi_darwin_compute_style_mask(int decorations, int custom_titlebar,
    int resizable, int closable, int minimizable) {
	if (!decorations) {
		NSUInteger style = NSWindowStyleMaskBorderless;
		if (resizable) style |= NSWindowStyleMaskResizable;
		return style;
	}
	NSUInteger style = NSWindowStyleMaskTitled;
	if (closable) style |= NSWindowStyleMaskClosable;
	if (minimizable) style |= NSWindowStyleMaskMiniaturizable;
	if (resizable) style |= NSWindowStyleMaskResizable;
	if (custom_titlebar) style |= NSWindowStyleMaskFullSizeContentView;
	return style;
}

void vulpi_darwin_set_position(void *handle_ptr, int x, int y, int logical);

void *vulpi_darwin_create_with_options(const char *title, int width, int height,
    const char *bridge_script, const char *handler_name, const char *custom_schemes_csv,
    const char *data_dir, const VulpiWindowOptions *opts_in, int drag_drop_enabled,
    int debug, int allow_devtools_release, int visible, int exit_on_last, int allow_subframes,
    int automation, int disable_preconnect, int disable_webrtc, int graceful_signal_quit,
    int max_payload_bytes, VulpiDarwinMessageCallback callback,
    VulpiDarwinSchemeCallback scheme_cb, VulpiDarwinNavCallback nav_cb,
    VulpiDarwinPageLoadCallback page_load_cb, VulpiDarwinCloseCallback close_cb,
    VulpiDarwinGeometryCallback geo_cb, VulpiDarwinDndCallback dnd_cb,
    int *harden_mask_out, void *ctx) {
	VulpiWindowOptions opts;
	memset(&opts, 0, sizeof(opts));
	if (opts_in != NULL) {
		opts = *opts_in;
	} else {
		opts.resizable = 1;
		opts.decorations = 1;
		opts.focused = 1;
		opts.closable = 1;
		opts.minimizable = 1;
		opts.maximizable = 1;
		opts.element_fullscreen = 1;
	}
	vulpi_darwin_ensure_globals();
	NSApplication *app = [NSApplication sharedApplication];
	if (app == nil) {
		return NULL;
	}
	[app setActivationPolicy:NSApplicationActivationPolicyRegular];
	if (graceful_signal_quit) {
		vulpi_darwin_install_signal_handlers();
	}

	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)calloc(1, sizeof(VulpiDarwinHandle));
	if (handle == NULL) {
		return NULL;
	}
	handle->ctx = ctx;
	handle->exit_on_last = exit_on_last;
	handle->geoCallback = geo_cb;
	handle->dndCallback = dnd_cb;
	handle->closeCallback = close_cb;
	handle->closable = opts.closable ? 1 : 0;
	handle->minimizable = opts.minimizable ? 1 : 0;
	handle->maximizable = opts.maximizable ? 1 : 0;
	handle->decorations = opts.decorations ? 1 : 0;
	handle->custom_titlebar = opts.custom_titlebar ? 1 : 0;
	handle->resizable = opts.resizable ? 1 : 0;

	WKWebViewConfiguration *config = [[WKWebViewConfiguration alloc] init];
	if (opts.incognito) {
		config.websiteDataStore = [WKWebsiteDataStore nonPersistentDataStore];
	} else {
		const char *store_key = (opts.data_store_identifier != NULL && opts.data_store_identifier[0] != '\0')
		    ? opts.data_store_identifier
		    : data_dir;
		if (store_key != NULL && store_key[0] != '\0') {
			SEL storeSel = NSSelectorFromString(@"dataStoreForIdentifier:");
			Class storeCls = [WKWebsiteDataStore class];
			if ([storeCls respondsToSelector:storeSel]) {
				@try {
					NSUUID *uuid = vulpi_darwin_uuid_for_string(store_key);
					WKWebsiteDataStore *store = [storeCls performSelector:storeSel withObject:uuid];
					if (store != nil) {
						config.websiteDataStore = store;
					}
				} @catch (NSException *ex) {
					(void)ex;
				}
			}
		}
	}
#if defined(__MAC_14_0) && __MAC_OS_X_VERSION_MAX_ALLOWED >= __MAC_14_0
	if (opts.proxy_url != NULL && opts.proxy_url[0] != '\0') {
		if (@available(macOS 14.0, *)) {
			NSString *pstr = [NSString stringWithUTF8String:opts.proxy_url];
			NSURL *purl = pstr != nil ? [NSURL URLWithString:pstr] : nil;
			if (purl != nil && purl.host != nil && [purl.host length] > 0) {
				NSString *scheme = purl.scheme != nil ? [purl.scheme lowercaseString] : @"http";
				int portNum = purl.port != nil ? [purl.port intValue]
				    : ([scheme isEqualToString:@"https"] ? 443
				        : ([scheme hasPrefix:@"socks"] ? 1080 : 8080));
				char portBuf[16];
				snprintf(portBuf, sizeof portBuf, "%d", portNum);
				nw_endpoint_t ep = nw_endpoint_create_host([purl.host UTF8String], portBuf);
				if (ep != nil) {
					nw_proxy_config_t pcfg = nil;
					if ([scheme hasPrefix:@"socks"]) {
						pcfg = nw_proxy_config_create_socksv5(ep);
					} else {
						pcfg = nw_proxy_config_create_http_connect(ep, nil);
					}
					if (pcfg != nil && config.websiteDataStore != nil &&
					    [config.websiteDataStore respondsToSelector:@selector(setProxyConfigurations:)]) {
						config.websiteDataStore.proxyConfigurations = @[(id)pcfg];
					}
					if (pcfg != nil) [pcfg release];
					[ep release];
				}
			}
		}
	}
#endif
	WKUserContentController *controller = [[WKUserContentController alloc] init];
	config.userContentController = controller;

	VulpiDarwinBridgeHandler *handler = [[VulpiDarwinBridgeHandler alloc] init];
	handler.callback = callback;
	handler.ctx = ctx;
	handler.maxPayloadBytes = max_payload_bytes;
	handle->handler = handler;
	NSString *name = handler_name != NULL
	    ? [NSString stringWithUTF8String:handler_name]
	    : @"vulpi";
	if (name == nil) name = @"vulpi";
	handle->handlerName = [name retain];
	[controller addScriptMessageHandlerWithReply:handler contentWorld:[WKContentWorld pageWorld] name:name];

	if (scheme_cb != NULL) {
		VulpiDarwinSchemeHandler *schemeHandler = [[VulpiDarwinSchemeHandler alloc] init];
		schemeHandler.schemeCallback = scheme_cb;
		schemeHandler.ctx = ctx;
		handle->schemeHandler = schemeHandler;
		NSString *csv = (custom_schemes_csv != NULL && custom_schemes_csv[0] != '\0')
		    ? [NSString stringWithUTF8String:custom_schemes_csv]
		    : @"vulpi";
		NSArray<NSString *> *parts = [csv componentsSeparatedByString:@","];
		NSMutableSet<NSString *> *seen = [NSMutableSet set];
		for (NSString *rawScheme in parts) {
			NSString *s = [[rawScheme stringByTrimmingCharactersInSet:
			    [NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
			if ([s length] == 0 || [seen containsObject:s]) continue;
			[seen addObject:s];
			[config setURLSchemeHandler:schemeHandler forURLScheme:s];
		}
		if (![seen containsObject:@"vulpi"]) {
			[config setURLSchemeHandler:schemeHandler forURLScheme:@"vulpi"];
		}
	}

	if (bridge_script != NULL) {
		NSString *source = [NSString stringWithUTF8String:bridge_script];
		if (source != nil) {
			WKUserScript *script = [[WKUserScript alloc]
			    initWithSource:source
			     injectionTime:WKUserScriptInjectionTimeAtDocumentStart
			  forMainFrameOnly:(allow_subframes ? NO : YES)];
			[controller addUserScript:script];
			[script release];
		}
	}
	[controller release];

	(void)allow_devtools_release;
	BOOL enableDev = (debug || automation) ? YES : NO;
#ifdef VULPI_RELEASE
	enableDev = NO;
#endif
	if (enableDev) {
		@try {
			[config.preferences setValue:@YES forKey:@"developerExtrasEnabled"];
		} @catch (NSException *exception) {
			(void)exception;
		}
	}
	// Media autoplay policy (#225): allow audible autoplay only when opted in;
	// otherwise require user gesture for audio while allowing silent playback.
	config.mediaTypesRequiringUserActionForPlayback = opts.autoplay
	    ? WKAudiovisualMediaTypeNone
	    : WKAudiovisualMediaTypeAudio;
	// Element fullscreen (#225): WKPreferences.elementFullscreenEnabled (macOS 12.3+).
	SEL fsSel = NSSelectorFromString(@"setElementFullscreenEnabled:");
	if ([config.preferences respondsToSelector:fsSel]) {
		@try {
			[config.preferences setValue:@(opts.element_fullscreen ? YES : NO)
			                      forKey:@"elementFullscreenEnabled"];
		} @catch (NSException *exception) {
			(void)exception;
		}
	}
	int hardenMask = vulpi_darwin_harden_preferences(config, disable_preconnect, disable_webrtc);
	if (harden_mask_out != NULL) {
		*harden_mask_out = hardenMask;
	}

	NSRect frame = NSMakeRect(0, 0, width > 0 ? width : 1024,
	    height > 0 ? height : 768);
	VulpiWKWebView *webView = [[VulpiWKWebView alloc] initWithFrame:frame configuration:config];
	[config release];
	handle->webView = webView;
	if (webView == nil) {
		if (handle->schemeHandler != nil) [handle->schemeHandler release];
		if (handle->handlerName != nil) [handle->handlerName release];
		if (handle->menuClosedScript != nil) [handle->menuClosedScript release];
		[handler release];
		free(handle);
		return NULL;
	}
	webView.dndCallback = dnd_cb;
	webView.dndCtx = ctx;
	webView.vulpiDragDropEnabled = drag_drop_enabled;
	webView.vulpiZoomHotkeysEnabled = opts.zoom_hotkeys_enabled ? 1 : 0;
	webView.vulpiHandlePtr = (void *)handle;
	if (opts.user_agent != NULL && opts.user_agent[0] != '\0') {
		NSString *uaStr = [NSString stringWithUTF8String:opts.user_agent];
		if (uaStr != nil) {
			webView.customUserAgent = uaStr;
		}
	}
	if (opts.zoom > 0.0) {
		if (@available(macOS 11.0, *)) {
			webView.pageZoom = (CGFloat)opts.zoom;
		}
	}
	// Only append NSPasteboardTypeFileURL when native OS file-drop interception
	// is enabled. When disabled, leave WKWebView's own dragged types intact so
	// standard HTML5 dragover/drop events with files still reach the page (#228).
	if (drag_drop_enabled) {
		[webView registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
	}
	if (enableDev && [webView respondsToSelector:NSSelectorFromString(@"setInspectable:")]) {
		@try {
			[(id)webView setValue:@YES forKey:@"inspectable"];
		} @catch (NSException *ex) {
			(void)ex;
		}
	}
	if (opts.transparent) {
		@try {
			[webView setValue:@NO forKey:@"drawsBackground"];
		} @catch (NSException *ex) {
			(void)ex;
		}
	}

	VulpiDarwinNavDelegate *navDelegate = [[VulpiDarwinNavDelegate alloc] init];
	navDelegate.navCallback = nav_cb;
	navDelegate.pageLoadCallback = page_load_cb;
	navDelegate.ownerWebView = webView;
	navDelegate.ctx = ctx;
	handle->navDelegate = navDelegate;
	webView.navigationDelegate = navDelegate;
	webView.UIDelegate = navDelegate;

	NSUInteger style = vulpi_darwin_compute_style_mask(handle->decorations,
	    handle->custom_titlebar, handle->resizable, handle->closable, handle->minimizable);
	NSWindow *window = [[VulpiWindow alloc] initWithContentRect:frame
	                                                  styleMask:style
	                                                    backing:NSBackingStoreBuffered
	                                                      defer:NO];
	if (window == nil) {
		webView.navigationDelegate = nil;
		webView.UIDelegate = nil;
		[navDelegate release];
		[webView release];
		if (handle->schemeHandler != nil) [handle->schemeHandler release];
		if (handle->handlerName != nil) [handle->handlerName release];
		if (handle->menuClosedScript != nil) [handle->menuClosedScript release];
		[handler release];
		free(handle);
		return NULL;
	}
	// V owns the allocated window until destroy, including after red-button close.
	[window setReleasedWhenClosed:NO];
	handle->window = window;

	if (handle->decorations && handle->custom_titlebar) {
		window.titlebarAppearsTransparent = YES;
		window.titleVisibility = NSWindowTitleHidden;
	}
	if (opts.transparent) {
		[window setOpaque:NO];
		[window setBackgroundColor:[NSColor clearColor]];
		[window setHasShadow:handle->decorations ? YES : NO];
	}
	if (opts.title_bar_style == 1) {
		window.titlebarAppearsTransparent = YES;
	} else if (opts.title_bar_style == 2) {
		window.styleMask |= NSWindowStyleMaskFullSizeContentView;
		window.titlebarAppearsTransparent = YES;
		window.titleVisibility = NSWindowTitleHidden;
	}
	if (opts.hidden_title) {
		window.titleVisibility = NSWindowTitleHidden;
	}
	if (opts.has_traffic_light_position) {
		handle->hasTrafficLightPos = 1;
		handle->trafficLightX = opts.traffic_light_x;
		handle->trafficLightY = opts.traffic_light_y;
		vulpi_darwin_apply_traffic_lights(handle);
	}
	if (opts.has_background_color) {
		NSColor *bgColor = [NSColor colorWithSRGBRed:(CGFloat)opts.bg_r / 255.0
		                                       green:(CGFloat)opts.bg_g / 255.0
		                                        blue:(CGFloat)opts.bg_b / 255.0
		                                       alpha:(CGFloat)opts.bg_a / 255.0];
		[window setBackgroundColor:bgColor];
		if (opts.bg_a < 255) {
			[window setOpaque:NO];
			@try { [webView setValue:@NO forKey:@"drawsBackground"]; } @catch (NSException *e) { (void)e; }
		}
		if (@available(macOS 12.0, *)) {
			webView.underPageBackgroundColor = bgColor;
		}
	}
	if (opts.content_protected) {
		[window setSharingType:NSWindowSharingNone];
	}
	if (opts.has_shadow) {
		[window setHasShadow:opts.shadow_enabled ? YES : NO];
	}
	if (opts.visible_on_all_workspaces) {
		window.collectionBehavior |= NSWindowCollectionBehaviorCanJoinAllSpaces;
	}
	if (opts.theme == 1) {
		window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
	} else if (opts.theme == 2) {
		window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
	}
	handle->lastThemeIsDark = vulpi_darwin_window_is_dark(window);
	NSButton *zoomBtn = [window standardWindowButton:NSWindowZoomButton];
	if (zoomBtn != nil) {
		[zoomBtn setEnabled:handle->maximizable ? YES : NO];
	}
	if (!handle->maximizable) {
		window.collectionBehavior = (window.collectionBehavior & ~NSWindowCollectionBehaviorFullScreenPrimary)
		    | NSWindowCollectionBehaviorFullScreenNone;
	}
	if (opts.min_width > 0 || opts.min_height > 0) {
		[window setContentMinSize:NSMakeSize(
		    opts.min_width > 0 ? (CGFloat)opts.min_width : 1.0,
		    opts.min_height > 0 ? (CGFloat)opts.min_height : 1.0)];
	}
	if (opts.max_width > 0 || opts.max_height > 0) {
		[window setContentMaxSize:NSMakeSize(
		    opts.max_width > 0 ? (CGFloat)opts.max_width : (CGFloat)FLT_MAX,
		    opts.max_height > 0 ? (CGFloat)opts.max_height : (CGFloat)FLT_MAX)];
	}
	if (opts.always_on_top) {
		[window setLevel:NSFloatingWindowLevel];
	} else if (opts.always_on_bottom) {
		[window setLevel:CGWindowLevelForKey(kCGNormalWindowLevelKey) - 1];
	}

	VulpiDarwinWindowDelegate *delegate = [[VulpiDarwinWindowDelegate alloc] init];
	delegate.handle = handle;
	handle->delegate = delegate;
	window.delegate = delegate;

	if (title != NULL) {
		NSString *nsTitle = [NSString stringWithUTF8String:title];
		if (nsTitle != nil) {
			window.title = nsTitle;
		}
	}
	window.contentView = webView;
	if (opts.has_position) {
		vulpi_darwin_set_position((void *)handle, opts.x, opts.y, 1);
	} else {
		[window center];
	}
	if (opts.parent_window != NULL) {
		NSWindow *parentWin = (NSWindow *)opts.parent_window;
		handle->parentWindow = parentWin;
		[parentWin addChildWindow:window ordered:NSWindowAbove];
	}
	if (visible) {
		if (opts.focused) {
			[window makeKeyAndOrderFront:nil];
			[app activateIgnoringOtherApps:YES];
		} else {
			[window orderFront:nil];
		}
	}
	if (opts.maximized && ![window isZoomed]) {
		[window zoom:nil];
	}
	if (opts.fullscreen) {
		[window toggleFullScreen:nil];
	}
	@synchronized (g_darwin_live_handles) {
		[g_darwin_live_handles addObject:[NSValue valueWithPointer:handle]];
	}
	g_darwin_open_windows++;
	return (void *)handle;
}

void *vulpi_darwin_create_ex(const char *title, int width, int height,
    const char *bridge_script, const char *handler_name, const char *custom_schemes_csv,
    const char *data_dir, int min_width, int min_height, int resizable, int drag_drop_enabled,
    int debug, int allow_devtools_release, int visible, int exit_on_last, int allow_subframes,
    int automation, int disable_preconnect, int disable_webrtc, int graceful_signal_quit,
    int max_payload_bytes, VulpiDarwinMessageCallback callback,
    VulpiDarwinSchemeCallback scheme_cb, VulpiDarwinNavCallback nav_cb,
    VulpiDarwinPageLoadCallback page_load_cb, VulpiDarwinCloseCallback close_cb,
    VulpiDarwinGeometryCallback geo_cb, VulpiDarwinDndCallback dnd_cb,
    int *harden_mask_out, void *ctx) {
	VulpiWindowOptions opts;
	memset(&opts, 0, sizeof(opts));
	opts.min_width = min_width;
	opts.min_height = min_height;
	opts.resizable = resizable;
	opts.decorations = 1;
	opts.focused = 1;
	opts.closable = 1;
	opts.minimizable = 1;
	opts.maximizable = 1;
	opts.element_fullscreen = 1;
	return vulpi_darwin_create_with_options(title, width, height, bridge_script, handler_name,
	    custom_schemes_csv, data_dir, &opts, drag_drop_enabled, debug, allow_devtools_release,
	    visible, exit_on_last, allow_subframes, automation, disable_preconnect, disable_webrtc,
	    graceful_signal_quit, max_payload_bytes, callback, scheme_cb, nav_cb, page_load_cb,
	    close_cb, geo_cb, dnd_cb, harden_mask_out, ctx);
}

// vulpi_darwin_create builds NSApp, NSWindow and WKWebView, registers
// the `vulpi` script message handler and custom URI scheme handlers,
// hardens preferences, and injects the bridge script.
void *vulpi_darwin_create(const char *title, int width, int height,
    const char *bridge_script, const char *handler_name, const char *custom_schemes_csv,
    int min_width, int min_height, int resizable, int drag_drop_enabled,
    int debug, int visible, int exit_on_last, int allow_subframes,
    int automation, int disable_preconnect, int disable_webrtc,
    int max_payload_bytes, VulpiDarwinMessageCallback callback,
    VulpiDarwinSchemeCallback scheme_cb, VulpiDarwinNavCallback nav_cb,
    VulpiDarwinGeometryCallback geo_cb, VulpiDarwinDndCallback dnd_cb, void *ctx) {
	return vulpi_darwin_create_ex(title, width, height, bridge_script, handler_name,
	    custom_schemes_csv, NULL, min_width, min_height, resizable, drag_drop_enabled,
	    debug, 0, visible, exit_on_last, allow_subframes, automation, disable_preconnect,
	    disable_webrtc, 1, max_payload_bytes, callback, scheme_cb, nav_cb, NULL, NULL,
	    geo_cb, dnd_cb, NULL, ctx);
}

void vulpi_darwin_set_lifecycle_callbacks(void *handle_ptr,
    VulpiDarwinLoadFailedCallback load_failed_cb,
    VulpiDarwinProcessTermCallback process_term_cb) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->navDelegate == nil) return;
	handle->navDelegate.loadFailedCallback = load_failed_cb;
	handle->navDelegate.processTermCallback = process_term_cb;
}

void vulpi_darwin_set_open_panel_callback(void *handle_ptr, VulpiDarwinOpenPanelCallback cb) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->navDelegate == nil) return;
	handle->navDelegate.openPanelCallback = cb;
}

void vulpi_darwin_set_max_payload_bytes(void *handle_ptr, int max_payload_bytes) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->handler == nil) return;
	handle->handler.maxPayloadBytes = max_payload_bytes;
}

void vulpi_darwin_set_devtools_shortcut(void *handle_ptr, int enabled) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->webView == nil) return;
	if ([handle->webView isKindOfClass:[VulpiWKWebView class]]) {
		VulpiWKWebView *vwv = (VulpiWKWebView *)handle->webView;
		vwv.vulpiDevtoolsShortcutEnabled = enabled ? 1 : 0;
	}
}

void vulpi_darwin_register_terminate_hook(VulpiDarwinTerminateCallback cb) {
	g_darwin_terminate_cb = cb;
	if (g_darwin_terminate_observer == nil) {
		NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
		g_darwin_terminate_observer = [[nc addObserverForName:NSApplicationWillTerminateNotification
		                                               object:nil
		                                                queue:nil
		                                           usingBlock:^(NSNotification *note) {
			(void)note;
			if (__sync_bool_compare_and_swap(&g_darwin_terminate_fired, 0, 1)) {
				if (g_darwin_terminate_cb != NULL) {
					g_darwin_terminate_cb();
				}
			}
		}] retain];
	}
}

void vulpi_darwin_reset_terminate_hook_for_test(void) {
	__sync_lock_test_and_set(&g_darwin_terminate_fired, 0);
}

// vulpi_darwin_install_content_rules compiles and attaches a WKContentRuleList asynchronously.
void vulpi_darwin_install_content_rules(void *handle_ptr, const char *identifier,
    const char *store_dir, const char *rules_json,
    VulpiDarwinFilterReadyCallback cb, void *user_data) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->webView == nil || identifier == NULL || rules_json == NULL) {
		if (cb != NULL) cb(user_data, 0, "invalid content rules arguments");
		return;
	}
	NSString *nsIdent = [NSString stringWithUTF8String:identifier];
	NSString *nsRules = [NSString stringWithUTF8String:rules_json];
	if (nsIdent == nil || nsRules == nil) {
		if (cb != NULL) cb(user_data, 0, "invalid UTF-8 content rules input");
		return;
	}
	WKContentRuleListStore *store = [WKContentRuleListStore defaultStore];
	if (store_dir != NULL && store_dir[0] != '\0') {
		NSString *nsDir = [NSString stringWithUTF8String:store_dir];
		if (nsDir != nil) {
			NSURL *storeURL = [NSURL fileURLWithPath:nsDir isDirectory:YES];
			if (storeURL != nil) {
				WKContentRuleListStore *customStore = [WKContentRuleListStore storeWithURL:storeURL];
				if (customStore != nil) {
					store = customStore;
				}
			}
		}
	}
	WKWebView *webView = handle->webView;
	[store compileContentRuleListForIdentifier:nsIdent
	                    encodedContentRuleList:nsRules
	                         completionHandler:^(WKContentRuleList *ruleList, NSError *error) {
		NSString *errCopy = error != nil
		    ? [error.localizedDescription copy]
		    : nil;
		dispatch_async(dispatch_get_main_queue(), ^{
			int ok = 0;
			const char *errUtf8 = "";
			if (error == nil && ruleList != nil && webView != nil) {
				[webView.configuration.userContentController removeAllContentRuleLists];
				[webView.configuration.userContentController addContentRuleList:ruleList];
				ok = 1;
			} else if (errCopy != nil) {
				errUtf8 = [errCopy UTF8String];
				if (errUtf8 == NULL) errUtf8 = "WKContentRuleList compilation failed";
			} else {
				errUtf8 = "WKContentRuleList compilation failed";
			}
			if (cb != NULL) {
				cb(user_data, ok, errUtf8);
			}
			if (errCopy != nil) [errCopy release];
		});
	}];
}

// vulpi_darwin_destroy removes the handler, closes the window, stops the
// run loop only when the last window closes, and releases retained objects.
void vulpi_darwin_destroy(void *handle_ptr) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL) {
		return;
	}
	handle->closed = 1;
	handle->geoCallback = NULL;
	handle->dndCallback = NULL;
	handle->closeCallback = NULL;
	if (g_darwin_live_handles != nil) {
		@synchronized (g_darwin_live_handles) {
			[g_darwin_live_handles removeObject:[NSValue valueWithPointer:handle]];
		}
	}
	if (handle->webView != nil && [handle->webView isKindOfClass:[VulpiWKWebView class]]) {
		VulpiWKWebView *vwv = (VulpiWKWebView *)handle->webView;
		vwv.dndCallback = NULL;
		vwv.dndCtx = NULL;
	}
	if (handle->menu != nil) {
		if ([NSApp mainMenu] == handle->menu) [NSApp setMainMenu:nil];
		[handle->menu release];
		handle->menu = nil;
	}
	if (handle->menuIdMap != nil) {
		[handle->menuIdMap release];
		handle->menuIdMap = nil;
	}
	vulpi_darwin_remove_tray(handle);
	// Disable the bridge before releasing anything it can reach.
	if (handle->handler != nil) {
		handle->handler.callback = NULL;
		handle->handler.ctx = NULL;
	}
	if (handle->schemeHandler != nil) {
		handle->schemeHandler.schemeCallback = NULL;
		handle->schemeHandler.ctx = NULL;
	}
	if (handle->navDelegate != nil) {
		handle->navDelegate.navCallback = NULL;
		handle->navDelegate.pageLoadCallback = NULL;
		handle->navDelegate.loadFailedCallback = NULL;
		handle->navDelegate.processTermCallback = NULL;
		handle->navDelegate.ctx = NULL;
	}
	if (handle->webView != nil) {
		handle->webView.navigationDelegate = nil;
		handle->webView.UIDelegate = nil;
		NSString *name = handle->handlerName != nil ? handle->handlerName : @"vulpi";
		[handle->webView.configuration.userContentController
		    removeScriptMessageHandlerForName:name];
	}
	if (handle->window != nil) {
		handle->window.delegate = nil;
		[handle->window close];
	}
	vulpi_darwin_maybe_stop_app(handle);
	if (handle->delegate != nil) [handle->delegate release];
	if (handle->navDelegate != nil) [handle->navDelegate release];
	if (handle->schemeHandler != nil) [handle->schemeHandler release];
	if (handle->handlerName != nil) [handle->handlerName release];
	if (handle->menuClosedScript != nil) [handle->menuClosedScript release];
	if (handle->webView != nil) [handle->webView release];
	if (handle->window != nil) [handle->window release];
	if (handle->handler != nil) [handle->handler release];
	free(handle);
}

// vulpi_darwin_navigate loads `url` in the web view.
void vulpi_darwin_navigate(void *handle_ptr, const char *url) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->webView == nil || url == NULL) {
		return;
	}
	NSString *text = [NSString stringWithUTF8String:url];
	NSURL *nsUrl = text != nil ? [NSURL URLWithString:text] : nil;
	if (nsUrl == nil) {
		return;
	}
	[handle->webView loadRequest:[NSURLRequest requestWithURL:nsUrl]];
}

// vulpi_darwin_load_html loads raw HTML with `vulpi://app/` base URL.
void vulpi_darwin_load_html(void *handle_ptr, const char *html) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->webView == nil || html == NULL) {
		return;
	}
	NSString *src = [NSString stringWithUTF8String:html];
	if (src == nil) {
		return;
	}
	NSURL *baseUrl = [NSURL URLWithString:@"vulpi://app/"];
	[handle->webView loadHTMLString:src baseURL:baseUrl];
}

// vulpi_darwin_eval evaluates `script` fire-and-forget.
void vulpi_darwin_eval(void *handle_ptr, const char *script) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->webView == nil || script == NULL) {
		return;
	}
	NSString *source = [NSString stringWithUTF8String:script];
	if (source == nil) {
		fprintf(stderr, "vulpi: darwin eval skipped: invalid UTF-8 script\n"); // DevSkim: ignore DS154189 (static format string to stderr)
		return;
	}
	[handle->webView evaluateJavaScript:source // DevSkim: ignore DS165746
	                  completionHandler:^(id result, NSError *error) {
		(void)result;
		if (error != nil) {
			const char *errUtf8 = [error.localizedDescription UTF8String];
			fprintf(stderr, "vulpi: darwin eval failed: %s\n", // DevSkim: ignore DS154189 (static format string to stderr)
			    errUtf8 != NULL ? errUtf8 : "unknown error");
		}
	}];
}

// vulpi_darwin_eval_result evaluates `script` and invokes `cb` with result/error.
void vulpi_darwin_eval_result(void *handle_ptr, const char *script,
    VulpiDarwinEvalCallback cb, unsigned long long eval_id) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->webView == nil || script == NULL || cb == NULL) {
		return;
	}
	NSString *source = [NSString stringWithUTF8String:script];
	if (source == nil) {
		cb(eval_id, "", "webview: invalid UTF-8 script");
		return;
	}
	[handle->webView evaluateJavaScript:source // DevSkim: ignore DS165746
	                  completionHandler:^(id result, NSError *error) {
		if (error != nil) {
			const char *errUtf8 = [error.localizedDescription UTF8String];
			cb(eval_id, "", errUtf8 != NULL ? errUtf8 : "eval failed");
			return;
		}
		if (result == nil || result == [NSNull null]) {
			cb(eval_id, "", "");
			return;
		}
		NSString *str = [result isKindOfClass:[NSString class]]
		    ? (NSString *)result
		    : [result description];
		const char *resUtf8 = [str UTF8String];
		cb(eval_id, resUtf8 != NULL ? resUtf8 : "", "");
	}];
}

// vulpi_darwin_set_title sets the NSWindow title.
void vulpi_darwin_set_title(void *handle_ptr, const char *title) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil || title == NULL) {
		return;
	}
	NSString *text = [NSString stringWithUTF8String:title];
	if (text != nil) {
		handle->window.title = text;
	}
}

// vulpi_darwin_show shows the NSWindow.
void vulpi_darwin_show(void *handle_ptr) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) {
		return;
	}
	[handle->window makeKeyAndOrderFront:nil];
}

// vulpi_darwin_hide hides the NSWindow.
void vulpi_darwin_hide(void *handle_ptr) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) {
		return;
	}
	[handle->window orderOut:nil];
}

// vulpi_darwin_focus focuses the NSWindow and activates the app.
void vulpi_darwin_focus(void *handle_ptr) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) {
		return;
	}
	[handle->window makeKeyAndOrderFront:nil];
	[[NSApplication sharedApplication] activateIgnoringOtherApps:YES];
}

int vulpi_darwin_is_focused(void *handle_ptr) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) return 0;
	return [handle->window isKeyWindow] ? 1 : 0;
}

double vulpi_darwin_scale_factor(void *handle_ptr) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) return 1.0;
	CGFloat sf = handle->window.backingScaleFactor;
	return sf > 0.0 ? (double)sf : 1.0;
}

void vulpi_darwin_set_size(void *handle_ptr, int w, int h, int logical) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil || w <= 0 || h <= 0) return;
	double sf = logical ? 1.0 : vulpi_darwin_scale_factor(handle_ptr);
	CGFloat lw = (CGFloat)((double)w / sf);
	CGFloat lh = (CGFloat)((double)h / sf);
	if (lw < 1.0) lw = 1.0;
	if (lh < 1.0) lh = 1.0;
	[handle->window setContentSize:NSMakeSize(lw, lh)];
}

void vulpi_darwin_set_position(void *handle_ptr, int x, int y, int logical) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) return;
	double sf = logical ? 1.0 : vulpi_darwin_scale_factor(handle_ptr);
	CGFloat lx = (CGFloat)((double)x / sf);
	CGFloat ly = (CGFloat)((double)y / sf);
	CGFloat primaryH = vulpi_darwin_primary_screen_height();
	CGFloat topY = primaryH > 0.0 ? (primaryH - ly) : ly;
	[handle->window setFrameTopLeftPoint:NSMakePoint(lx, topY)];
}

void vulpi_darwin_maximize(void *handle_ptr) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) return;
	if (![handle->window isZoomed]) [handle->window zoom:nil];
}

void vulpi_darwin_unmaximize(void *handle_ptr) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) return;
	if ([handle->window isZoomed]) [handle->window zoom:nil];
}

void vulpi_darwin_minimize(void *handle_ptr) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) return;
	[handle->window miniaturize:nil];
}

void vulpi_darwin_unminimize(void *handle_ptr) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) return;
	if ([handle->window isMiniaturized]) {
		[handle->window deminiaturize:nil];
	}
}

int vulpi_darwin_is_maximized(void *handle_ptr) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) return 0;
	return [handle->window isZoomed] ? 1 : 0;
}

int vulpi_darwin_is_minimized(void *handle_ptr) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) return 0;
	return [handle->window isMiniaturized] ? 1 : 0;
}

int vulpi_darwin_is_fullscreen(void *handle_ptr) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) return 0;
	return (handle->window.styleMask & NSWindowStyleMaskFullScreen) ? 1 : 0;
}

void vulpi_darwin_set_fullscreen(void *handle_ptr, int enabled) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) return;
	int cur = vulpi_darwin_is_fullscreen(handle_ptr);
	if ((enabled ? 1 : 0) != cur) {
		[handle->window toggleFullScreen:nil];
	}
}

void vulpi_darwin_set_decorations(void *handle_ptr, int enabled) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) return;
	handle->decorations = enabled ? 1 : 0;
	NSString *savedTitle = [handle->window.title copy];
	NSUInteger style = vulpi_darwin_compute_style_mask(handle->decorations,
	    handle->custom_titlebar, handle->resizable, handle->closable, handle->minimizable);
	if (handle->window.styleMask & NSWindowStyleMaskFullScreen) {
		style |= NSWindowStyleMaskFullScreen;
	}
	[handle->window setStyleMask:style];
	if (savedTitle != nil) {
		handle->window.title = savedTitle;
		[savedTitle release];
	}
	NSButton *zoomBtn = [handle->window standardWindowButton:NSWindowZoomButton];
	if (zoomBtn != nil) {
		[zoomBtn setEnabled:handle->maximizable ? YES : NO];
	}
}

void vulpi_darwin_set_always_on_top(void *handle_ptr, int enabled) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) return;
	[handle->window setLevel:enabled ? NSFloatingWindowLevel : NSNormalWindowLevel];
}

void vulpi_darwin_set_always_on_bottom(void *handle_ptr, int enabled) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) return;
	[handle->window setLevel:enabled ? (CGWindowLevelForKey(kCGNormalWindowLevelKey) - 1) : NSNormalWindowLevel];
}

void vulpi_darwin_set_resizable(void *handle_ptr, int enabled) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) return;
	handle->resizable = enabled ? 1 : 0;
	NSUInteger style = handle->window.styleMask;
	if (enabled) style |= NSWindowStyleMaskResizable;
	else style &= ~NSWindowStyleMaskResizable;
	[handle->window setStyleMask:style];
}

void vulpi_darwin_set_closable(void *handle_ptr, int enabled) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) return;
	handle->closable = enabled ? 1 : 0;
	NSUInteger style = handle->window.styleMask;
	if (enabled) style |= NSWindowStyleMaskClosable;
	else style &= ~NSWindowStyleMaskClosable;
	[handle->window setStyleMask:style];
	NSButton *btn = [handle->window standardWindowButton:NSWindowCloseButton];
	if (btn != nil) [btn setEnabled:enabled ? YES : NO];
}

void vulpi_darwin_set_minimizable(void *handle_ptr, int enabled) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) return;
	handle->minimizable = enabled ? 1 : 0;
	NSUInteger style = handle->window.styleMask;
	if (enabled) style |= NSWindowStyleMaskMiniaturizable;
	else style &= ~NSWindowStyleMaskMiniaturizable;
	[handle->window setStyleMask:style];
	NSButton *btn = [handle->window standardWindowButton:NSWindowMiniaturizeButton];
	if (btn != nil) [btn setEnabled:enabled ? YES : NO];
}

void vulpi_darwin_set_maximizable(void *handle_ptr, int enabled) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) return;
	handle->maximizable = enabled ? 1 : 0;
	NSButton *btn = [handle->window standardWindowButton:NSWindowZoomButton];
	if (btn != nil) [btn setEnabled:enabled ? YES : NO];
	if (enabled) {
		handle->window.collectionBehavior = (handle->window.collectionBehavior & ~NSWindowCollectionBehaviorFullScreenNone)
		    | NSWindowCollectionBehaviorFullScreenPrimary;
	} else {
		handle->window.collectionBehavior = (handle->window.collectionBehavior & ~NSWindowCollectionBehaviorFullScreenPrimary)
		    | NSWindowCollectionBehaviorFullScreenNone;
	}
}

void vulpi_darwin_set_min_size(void *handle_ptr, int w, int h) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) return;
	[handle->window setContentMinSize:NSMakeSize(w > 0 ? (CGFloat)w : 1.0, h > 0 ? (CGFloat)h : 1.0)];
}

void vulpi_darwin_set_max_size(void *handle_ptr, int w, int h) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) return;
	[handle->window setContentMaxSize:NSMakeSize(
	    w > 0 ? (CGFloat)w : (CGFloat)FLT_MAX,
	    h > 0 ? (CGFloat)h : (CGFloat)FLT_MAX)];
}

void vulpi_darwin_center(void *handle_ptr) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) return;
	[handle->window center];
}

void vulpi_darwin_get_geometry(void *handle_ptr, int *inner_w, int *inner_h,
    int *outer_w, int *outer_h, int *outer_x, int *outer_y, double *out_scale) {
	*inner_w = 0; *inner_h = 0;
	*outer_w = 0; *outer_h = 0;
	*outer_x = 0; *outer_y = 0;
	*out_scale = 1.0;
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->window == nil) return;
	double sf = vulpi_darwin_scale_factor(handle_ptr);
	*out_scale = sf;
	NSRect frame = handle->window.frame;
	NSRect content = handle->webView != nil
	    ? handle->webView.bounds
	    : [handle->window contentRectForFrameRect:frame];
	CGFloat primaryH = vulpi_darwin_primary_screen_height();
	CGFloat topY = primaryH > 0.0 ? (primaryH - (frame.origin.y + frame.size.height)) : frame.origin.y;
	*inner_w = (int)(content.size.width * sf);
	*inner_h = (int)(content.size.height * sf);
	*outer_w = (int)(frame.size.width * sf);
	*outer_h = (int)(frame.size.height * sf);
	*outer_x = (int)(frame.origin.x * sf);
	*outer_y = (int)(topY * sf);
}

int vulpi_darwin_monitor_count(void) {
	NSArray<NSScreen *> *screens = [NSScreen screens];
	return screens != nil ? (int)[screens count] : 0;
}

int vulpi_darwin_monitor_at_ex(int idx, int *x, int *y, int *w, int *h,
    int *wx, int *wy, int *ww, int *wh, double *scale, int *is_primary,
    char *name_buf, int name_cap) {
	NSArray<NSScreen *> *screens = [NSScreen screens];
	if (screens == nil || idx < 0 || idx >= (int)[screens count]) return 0;
	NSScreen *screen = screens[(NSUInteger)idx];
	double sf = screen.backingScaleFactor > 0.0 ? (double)screen.backingScaleFactor : 1.0;
	CGFloat primaryH = screens[0].frame.size.height;
	NSRect f = screen.frame;
	NSRect vf = screen.visibleFrame;
	CGFloat topY = primaryH > 0.0 ? (primaryH - (f.origin.y + f.size.height)) : f.origin.y;
	CGFloat vTopY = primaryH > 0.0 ? (primaryH - (vf.origin.y + vf.size.height)) : vf.origin.y;
	*x = (int)(f.origin.x * sf);
	*y = (int)(topY * sf);
	*w = (int)(f.size.width * sf);
	*h = (int)(f.size.height * sf);
	if (wx != NULL) *wx = (int)(vf.origin.x * sf);
	if (wy != NULL) *wy = (int)(vTopY * sf);
	if (ww != NULL) *ww = (int)(vf.size.width * sf);
	if (wh != NULL) *wh = (int)(vf.size.height * sf);
	*scale = sf;
	*is_primary = (idx == 0) ? 1 : 0;
	if (name_buf != NULL && name_cap > 0) {
		NSString *name = [screen respondsToSelector:@selector(localizedName)]
		    ? [screen localizedName]
		    : @"Display";
		const char *utf8 = name != nil ? [name UTF8String] : "Display";
		snprintf(name_buf, (size_t)name_cap, "%s", utf8 != NULL ? utf8 : "Display");
	}
	return 1;
}

int vulpi_darwin_monitor_at(int idx, int *x, int *y, int *w, int *h,
    double *scale, int *is_primary, char *name_buf, int name_cap) {
	return vulpi_darwin_monitor_at_ex(idx, x, y, w, h, NULL, NULL, NULL, NULL,
	    scale, is_primary, name_buf, name_cap);
}

void vulpi_darwin_open_devtools_ex(void *handle_ptr, int allow_in_release) {
	(void)allow_in_release;
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->webView == nil) return;
#ifdef VULPI_RELEASE
	return;
#endif
	@try {
		[handle->webView.configuration.preferences setValue:@YES forKey:@"developerExtrasEnabled"];
		if ([handle->webView respondsToSelector:NSSelectorFromString(@"setInspectable:")]) {
			[(id)handle->webView setValue:@YES forKey:@"inspectable"];
		}
		SEL inspSel = NSSelectorFromString(@"_inspector");
		if ([handle->webView respondsToSelector:inspSel]) {
			id insp = [handle->webView performSelector:inspSel];
			SEL showSel = NSSelectorFromString(@"show");
			if (insp != nil && [insp respondsToSelector:showSel]) {
				[insp performSelector:showSel];
			}
		}
	} @catch (NSException *ex) {
		(void)ex;
	}
}

void vulpi_darwin_open_devtools(void *handle_ptr) {
	vulpi_darwin_open_devtools_ex(handle_ptr, 0);
}

void *vulpi_darwin_native_window(void *handle_ptr) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	return (handle != NULL && !handle->closed) ? (void *)handle->window : NULL;
}

void *vulpi_darwin_native_webview(void *handle_ptr) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	return (handle != NULL && !handle->closed) ? (void *)handle->webView : NULL;
}

int vulpi_darwin_is_visible(void *handle_ptr) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->window == nil) return 0;
	return [handle->window isVisible] ? 1 : 0;
}

static NSImage *vulpi_darwin_image_from_rgba(const unsigned char *rgba, int w, int h) {
	if (rgba == NULL || w <= 0 || h <= 0) return nil;
	NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
	    initWithBitmapDataPlanes:NULL
	                  pixelsWide:w
	                  pixelsHigh:h
	               bitsPerSample:8
	             samplesPerPixel:4
	                    hasAlpha:YES
	                    isPlanar:NO
	              colorSpaceName:NSDeviceRGBColorSpace
	                 bytesPerRow:w * 4
	                bitsPerPixel:32];
	if (rep == nil) return nil;
	unsigned char *dst = [rep bitmapData];
	if (dst != NULL) {
		memcpy(dst, rgba, (size_t)w * (size_t)h * 4U); // DevSkim: ignore DS121708 (exact RGBA bitmap size)
	}
	NSImage *img = [[NSImage alloc] initWithSize:NSMakeSize((CGFloat)w, (CGFloat)h)];
	[img addRepresentation:rep];
	[rep release];
	return img; // caller owns retained reference
}

void vulpi_darwin_set_app_icon_file(const char *path) {
	if (path == NULL || path[0] == '\0') return;
	NSString *nsPath = [NSString stringWithUTF8String:path];
	NSImage *img = nsPath != nil ? [[NSImage alloc] initWithContentsOfFile:nsPath] : nil;
	if (img != nil) {
		[[NSApplication sharedApplication] setApplicationIconImage:img];
		[img release];
	}
}

void vulpi_darwin_set_app_icon_rgba(const unsigned char *rgba, int w, int h) {
	NSImage *img = vulpi_darwin_image_from_rgba(rgba, w, h);
	if (img != nil) {
		[[NSApplication sharedApplication] setApplicationIconImage:img];
		[img release];
	}
}

// vulpi_darwin_is_closed reports the handle's closed flag.
int vulpi_darwin_is_closed(void *handle_ptr) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL) {
		return 1;
	}
	return handle->closed ? 1 : 0;
}

// vulpi_darwin_run runs the NSApplication run loop until stop/close.
void vulpi_darwin_run(void *handle_ptr) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed) {
		return;
	}
	NSApplication *app = [NSApplication sharedApplication];
	if (app == nil) {
		return;
	}
	handle->running = 1;
	[app run];
	handle->running = 0;
}

static VulpiMenuActionFn g_vulpi_darwin_menu_action_cb = NULL;

void vulpi_darwin_menu_set_action_cb(void *cb) {
	g_vulpi_darwin_menu_action_cb = (VulpiMenuActionFn)cb;
}

// NSMenuItem does not retain its target. Each action item is its own
// target, and owns the script and webview until its menu is released.
@interface VulpiDarwinMenuItem : NSMenuItem
@property(nonatomic, retain) WKWebView *menuView;
@property(nonatomic, copy) NSString *menuScript;
@property(nonatomic, copy) NSString *menuId;
@property(nonatomic, assign) int vulpiRole;
@property(nonatomic, assign) int vulpiIsCheck;
@property(nonatomic, assign) int vulpiEmitEventOnly;
@property(nonatomic, assign) VulpiMenuCheckToggleFn checkToggleFn;
@property(nonatomic, assign) void *checkToggleCtx;
@property(nonatomic, copy) NSString *aboutAppName;
@property(nonatomic, copy) NSString *aboutVersion;
@property(nonatomic, copy) NSString *aboutCopyright;
@property(nonatomic, copy) NSString *aboutWebsite;
@property(nonatomic, copy) NSString *aboutWebsiteLabel;
@property(nonatomic, copy) NSString *aboutIconPath;
@property(nonatomic, retain) NSImage *aboutIconImage;
- (void)invokeVulpiMenu:(id)sender;
@end

@implementation VulpiDarwinMenuItem
- (void)invokeVulpiMenu:(id)sender {
	(void)sender;
	if (!self.isEnabled) return;
	if (self.vulpiIsCheck) {
		NSControlStateValue nextState = (self.state == NSControlStateValueOn)
		    ? NSControlStateValueOff
		    : NSControlStateValueOn;
		[self setState:nextState];
		if (self.checkToggleFn != NULL && self.menuId != nil) {
			const char *idUtf8 = [self.menuId UTF8String];
			if (idUtf8 != NULL) {
				self.checkToggleFn(self.checkToggleCtx, idUtf8,
				    nextState == NSControlStateValueOn ? 1 : 0);
			}
		}
	}
	if (self.vulpiRole == 2) {
		NSMutableDictionary *opts = [NSMutableDictionary dictionary];
		if (self.aboutAppName.length > 0) opts[@"ApplicationName"] = self.aboutAppName;
		if (self.aboutVersion.length > 0) opts[@"ApplicationVersion"] = self.aboutVersion;
		if (self.aboutCopyright.length > 0) opts[@"Copyright"] = self.aboutCopyright;
		if (self.aboutWebsite.length > 0) {
			NSString *label = self.aboutWebsiteLabel.length > 0
			    ? self.aboutWebsiteLabel
			    : self.aboutWebsite;
			NSMutableAttributedString *credits = [[[NSMutableAttributedString alloc]
			    initWithString:label] autorelease];
			NSURL *url = [NSURL URLWithString:self.aboutWebsite];
			if (url != nil) {
				[credits addAttribute:NSLinkAttributeName
				                value:url
				                range:NSMakeRange(0, credits.length)];
			}
			opts[@"Credits"] = credits;
		}
		if (self.aboutIconImage != nil) {
			opts[@"ApplicationIcon"] = self.aboutIconImage;
		} else if (self.aboutIconPath.length > 0) {
			NSImage *icon = [[[NSImage alloc] initWithContentsOfFile:self.aboutIconPath] autorelease];
			if (icon != nil) opts[@"ApplicationIcon"] = icon;
		}
		[[NSApplication sharedApplication] orderFrontStandardAboutPanelWithOptions:opts];
		return;
	}
	if (self.vulpiEmitEventOnly || self.vulpiRole == 0) {
		if (g_vulpi_darwin_menu_action_cb != NULL && self.menuId != nil && self.menuId.length > 0) {
			const char *idUtf8 = [self.menuId UTF8String];
			if (idUtf8 != NULL) {
				g_vulpi_darwin_menu_action_cb(self.checkToggleCtx, idUtf8);
			}
		}
		// Always deliver JS action even when the window is hidden or minimized (#230).
		if (self.menuView != nil && self.menuScript.length > 0) {
			[self.menuView evaluateJavaScript:self.menuScript completionHandler:nil]; // DevSkim: ignore DS165746
		}
	}
}
- (void)dealloc {
	self.menuView = nil;
	self.menuScript = nil;
	self.menuId = nil;
	self.aboutAppName = nil;
	self.aboutVersion = nil;
	self.aboutCopyright = nil;
	self.aboutWebsite = nil;
	self.aboutWebsiteLabel = nil;
	self.aboutIconPath = nil;
	self.aboutIconImage = nil;
	[super dealloc];
}
@end

static NSString *vulpi_darwin_parse_accel(const char *canon, NSEventModifierFlags *outMods) {
	if (outMods != NULL) *outMods = 0;
	if (canon == NULL || canon[0] == '\0') return @"";
	NSString *str = [NSString stringWithUTF8String:canon];
	if (str == nil || str.length == 0) return @"";
	NSArray<NSString *> *parts = [str componentsSeparatedByString:@"+"];
	NSEventModifierFlags mods = 0;
	for (NSUInteger i = 0; i + 1 < parts.count; ++i) {
		NSString *m = [parts[i] lowercaseString];
		if ([m isEqualToString:@"cmdorctrl"] || [m isEqualToString:@"meta"]) {
			mods |= NSEventModifierFlagCommand;
		} else if ([m isEqualToString:@"ctrl"]) {
			mods |= NSEventModifierFlagControl;
		} else if ([m isEqualToString:@"alt"]) {
			mods |= NSEventModifierFlagOption;
		} else if ([m isEqualToString:@"shift"]) {
			mods |= NSEventModifierFlagShift;
		}
	}
	if (outMods != NULL) *outMods = mods;
	NSString *k = parts.lastObject;
	NSString *kl = [k lowercaseString];
	if (k.length == 1) return kl;
	if ([kl isEqualToString:@"space"]) return @" ";
	if ([kl isEqualToString:@"return"]) return @"\r";
	if ([kl isEqualToString:@"tab"]) return @"\t";
	if ([kl isEqualToString:@"escape"]) return @"\x1b";
	if ([kl isEqualToString:@"backspace"]) return @"\x08";
	if ([kl isEqualToString:@"insert"]) return [NSString stringWithFormat:@"%C", (unichar)NSInsertFunctionKey];
	if ([kl isEqualToString:@"printscreen"]) return [NSString stringWithFormat:@"%C", (unichar)NSPrintScreenFunctionKey];
	if ([kl isEqualToString:@"delete"]) return [NSString stringWithFormat:@"%C", (unichar)NSDeleteCharacter];
	if ([kl isEqualToString:@"up"]) return [NSString stringWithFormat:@"%C", (unichar)NSUpArrowFunctionKey];
	if ([kl isEqualToString:@"down"]) return [NSString stringWithFormat:@"%C", (unichar)NSDownArrowFunctionKey];
	if ([kl isEqualToString:@"left"]) return [NSString stringWithFormat:@"%C", (unichar)NSLeftArrowFunctionKey];
	if ([kl isEqualToString:@"right"]) return [NSString stringWithFormat:@"%C", (unichar)NSRightArrowFunctionKey];
	if ([kl isEqualToString:@"home"]) return [NSString stringWithFormat:@"%C", (unichar)NSHomeFunctionKey];
	if ([kl isEqualToString:@"end"]) return [NSString stringWithFormat:@"%C", (unichar)NSEndFunctionKey];
	if ([kl isEqualToString:@"pageup"]) return [NSString stringWithFormat:@"%C", (unichar)NSPageUpFunctionKey];
	if ([kl isEqualToString:@"pagedown"]) return [NSString stringWithFormat:@"%C", (unichar)NSPageDownFunctionKey];
	if ([kl isEqualToString:@"plus"]) return @"+";
	if ([kl isEqualToString:@"minus"]) return @"-";
	if ([kl isEqualToString:@"equal"]) return @"=";
	if ([kl isEqualToString:@"comma"]) return @",";
	if ([kl isEqualToString:@"period"]) return @".";
	if ([kl isEqualToString:@"slash"]) return @"/";
	if ([kl isEqualToString:@"semicolon"]) return @";";
	if ([kl isEqualToString:@"quote"]) return @"'";
	if ([kl isEqualToString:@"bracketleft"]) return @"[";
	if ([kl isEqualToString:@"bracketright"]) return @"]";
	if ([kl isEqualToString:@"backslash"]) return @"\\";
	if ([kl isEqualToString:@"backquote"]) return @"`";
	if ([kl hasPrefix:@"f"] && kl.length >= 2) {
		int fnum = [[kl substringFromIndex:1] intValue];
		if (fnum >= 1 && fnum <= 24) {
			return [NSString stringWithFormat:@"%C", (unichar)(NSF1FunctionKey + fnum - 1)];
		}
	}
	return kl;
}

// The returned root is owned by the caller. NSMenu owns its items,
// and a submenu is retained by its parent item.
static NSMenu *vulpi_darwin_menu_build(VulpiDarwinHandle *handle,
    const VulpiMenuEntry *entries, int count,
    NSMutableDictionary<NSString *, NSMenuItem *> *idMap) {
	WKWebView *view = handle != NULL ? handle->webView : nil;
	NSMenu *root = [[NSMenu alloc] initWithTitle:@""];
	[root setAutoenablesItems:NO];
	NSMenu **parents = (NSMenu **)calloc((size_t)count, sizeof(NSMenu *));
	if (parents == NULL) {
		[root release];
		return nil;
	}
	for (int i = 0; i < count; ++i) {
		const VulpiMenuEntry *entry = &entries[i];
		NSMenu *parent = entry->parent < 0 ? root : parents[entry->parent];
		if (entry->kind == 2 || entry->role == 1) {
			[parent addItem:[NSMenuItem separatorItem]];
			continue;
		}
		NSString *label = [NSString stringWithUTF8String:entry->label ? entry->label : ""];
		if (label == nil) {
			free(parents);
			[root release];
			return nil;
		}
		NSEventModifierFlags accelMods = 0;
		// When accelerator_mode is none (1) or display_only (2), do not bind an active
		// Cocoa keyEquivalent so default/explicit keys are not captured by the menu (#229).
		int suppressKey = (entry->accelerator_mode == 1 || entry->accelerator_mode == 2);
		NSString *keyEq = suppressKey ? @"" : vulpi_darwin_parse_accel(entry->accelerator, &accelMods);
		NSMenuItem *item = nil;
		if (entry->kind == 1) {
			item = [[NSMenuItem alloc] initWithTitle:label action:NULL keyEquivalent:@""];
			NSMenu *child = [[NSMenu alloc] initWithTitle:label];
			[child setAutoenablesItems:NO];
			[item setSubmenu:child];
			if (entry->role == 10) {
				[NSApp setServicesMenu:child];
			} else if (entry->role == 16) {
				[NSApp setWindowsMenu:child];
			} else if (entry->role == 17) {
				[NSApp setHelpMenu:child];
			}
			parents[i] = child;
			[child release];
		} else if (!entry->emit_event_only && entry->role == 3) {
			NSString *eq = suppressKey ? @"" : (keyEq.length > 0 ? keyEq : @"x");
			item = [[NSMenuItem alloc] initWithTitle:label action:@selector(cut:)
			    keyEquivalent:eq];
			if (suppressKey) [item setKeyEquivalentModifierMask:0];
			else if (keyEq.length > 0) [item setKeyEquivalentModifierMask:accelMods];
		} else if (!entry->emit_event_only && entry->role == 4) {
			NSString *eq = suppressKey ? @"" : (keyEq.length > 0 ? keyEq : @"c");
			item = [[NSMenuItem alloc] initWithTitle:label action:@selector(copy:)
			    keyEquivalent:eq];
			if (suppressKey) [item setKeyEquivalentModifierMask:0];
			else if (keyEq.length > 0) [item setKeyEquivalentModifierMask:accelMods];
		} else if (!entry->emit_event_only && entry->role == 5) {
			NSString *eq = suppressKey ? @"" : (keyEq.length > 0 ? keyEq : @"v");
			item = [[NSMenuItem alloc] initWithTitle:label action:@selector(paste:)
			    keyEquivalent:eq];
			if (suppressKey) [item setKeyEquivalentModifierMask:0];
			else if (keyEq.length > 0) [item setKeyEquivalentModifierMask:accelMods];
		} else if (!entry->emit_event_only && entry->role == 6) {
			NSString *eq = suppressKey ? @"" : (keyEq.length > 0 ? keyEq : @"a");
			item = [[NSMenuItem alloc] initWithTitle:label action:@selector(selectAll:)
			    keyEquivalent:eq];
			if (suppressKey) [item setKeyEquivalentModifierMask:0];
			else if (keyEq.length > 0) [item setKeyEquivalentModifierMask:accelMods];
		} else if (!entry->emit_event_only && entry->role == 7) {
			NSString *eq = suppressKey ? @"" : (keyEq.length > 0 ? keyEq : @"h");
			item = [[NSMenuItem alloc] initWithTitle:label action:@selector(hide:)
			    keyEquivalent:eq];
			item.target = NSApp;
			if (suppressKey) [item setKeyEquivalentModifierMask:0];
			else if (keyEq.length > 0) [item setKeyEquivalentModifierMask:accelMods];
		} else if (!entry->emit_event_only && entry->role == 8) {
			NSString *eq = suppressKey ? @"" : (keyEq.length > 0 ? keyEq : @"h");
			item = [[NSMenuItem alloc] initWithTitle:label action:@selector(hideOtherApplications:)
			    keyEquivalent:eq];
			item.target = NSApp;
			if (suppressKey) [item setKeyEquivalentModifierMask:0];
			else [item setKeyEquivalentModifierMask:(keyEq.length > 0 ? accelMods : (NSEventModifierFlagCommand | NSEventModifierFlagOption))];
		} else if (!entry->emit_event_only && entry->role == 9) {
			item = [[NSMenuItem alloc] initWithTitle:label action:@selector(unhideAllApplications:)
			    keyEquivalent:keyEq];
			item.target = NSApp;
			if (suppressKey) [item setKeyEquivalentModifierMask:0];
			else if (keyEq.length > 0) [item setKeyEquivalentModifierMask:accelMods];
		} else if (!entry->emit_event_only && entry->role == 11) {
			NSString *eq = suppressKey ? @"" : (keyEq.length > 0 ? keyEq : @"q");
			item = [[NSMenuItem alloc] initWithTitle:label action:@selector(terminate:)
			    keyEquivalent:eq];
			item.target = NSApp;
			if (suppressKey) [item setKeyEquivalentModifierMask:0];
			else if (keyEq.length > 0) [item setKeyEquivalentModifierMask:accelMods];
		} else if (!entry->emit_event_only && entry->role == 12) {
			NSString *eq = suppressKey ? @"" : (keyEq.length > 0 ? keyEq : @"m");
			item = [[NSMenuItem alloc] initWithTitle:label action:@selector(performMiniaturize:)
			    keyEquivalent:eq];
			if (suppressKey) [item setKeyEquivalentModifierMask:0];
			else if (keyEq.length > 0) [item setKeyEquivalentModifierMask:accelMods];
		} else if (!entry->emit_event_only && entry->role == 13) {
			item = [[NSMenuItem alloc] initWithTitle:label action:@selector(performZoom:)
			    keyEquivalent:keyEq];
			if (suppressKey) [item setKeyEquivalentModifierMask:0];
			else if (keyEq.length > 0) [item setKeyEquivalentModifierMask:accelMods];
		} else if (!entry->emit_event_only && entry->role == 14) {
			NSString *eq = suppressKey ? @"" : (keyEq.length > 0 ? keyEq : @"z");
			item = [[NSMenuItem alloc] initWithTitle:label action:@selector(undo:)
			    keyEquivalent:eq];
			if (suppressKey) [item setKeyEquivalentModifierMask:0];
			else if (keyEq.length > 0) [item setKeyEquivalentModifierMask:accelMods];
		} else if (!entry->emit_event_only && entry->role == 15) {
			NSString *eq = suppressKey ? @"" : (keyEq.length > 0 ? keyEq : @"z");
			item = [[NSMenuItem alloc] initWithTitle:label action:@selector(redo:)
			    keyEquivalent:eq];
			if (suppressKey) [item setKeyEquivalentModifierMask:0];
			else [item setKeyEquivalentModifierMask:(keyEq.length > 0 ? accelMods : (NSEventModifierFlagCommand | NSEventModifierFlagShift))];
		} else {
			NSString *script = [NSString stringWithUTF8String:entry->script ? entry->script : ""];
			if (script == nil) {
				free(parents);
				[root release];
				return nil;
			}
			VulpiDarwinMenuItem *action = [[VulpiDarwinMenuItem alloc]
			    initWithTitle:label action:@selector(invokeVulpiMenu:) keyEquivalent:keyEq];
			if (keyEq.length > 0) {
				[action setKeyEquivalentModifierMask:accelMods];
			}
			action.menuView = view;
			action.menuScript = script;
			if (entry->id != NULL && entry->id[0] != '\0')
				action.menuId = [NSString stringWithUTF8String:entry->id];
			action.vulpiRole = entry->role;
			action.vulpiIsCheck = entry->is_check;
			action.vulpiEmitEventOnly = entry->emit_event_only;
			if (handle != NULL) {
				action.checkToggleFn = handle->checkToggleFn;
				action.checkToggleCtx = handle->checkToggleCtx;
			}
			if (entry->about_app_name != NULL && entry->about_app_name[0] != '\0')
				action.aboutAppName = [NSString stringWithUTF8String:entry->about_app_name];
			if (entry->about_version != NULL && entry->about_version[0] != '\0')
				action.aboutVersion = [NSString stringWithUTF8String:entry->about_version];
			if (entry->about_copyright != NULL && entry->about_copyright[0] != '\0')
				action.aboutCopyright = [NSString stringWithUTF8String:entry->about_copyright];
			if (entry->about_website != NULL && entry->about_website[0] != '\0')
				action.aboutWebsite = [NSString stringWithUTF8String:entry->about_website];
			if (entry->about_website_label != NULL && entry->about_website_label[0] != '\0')
				action.aboutWebsiteLabel = [NSString stringWithUTF8String:entry->about_website_label];
			if (entry->about_icon_path != NULL && entry->about_icon_path[0] != '\0')
				action.aboutIconPath = [NSString stringWithUTF8String:entry->about_icon_path];
			if (entry->about_icon_png != NULL && entry->about_icon_png_len > 0) {
				NSData *pngData = [NSData dataWithBytes:entry->about_icon_png
				                                 length:(NSUInteger)entry->about_icon_png_len];
				NSImage *pngImg = pngData != nil ? [[NSImage alloc] initWithData:pngData] : nil;
				if (pngImg != nil) {
					action.aboutIconImage = pngImg;
					[pngImg release];
				}
			} else if (entry->about_icon_rgba != NULL && entry->about_icon_width > 0 && entry->about_icon_height > 0) {
				NSImage *rgbaImg = vulpi_darwin_image_from_rgba(entry->about_icon_rgba,
				    entry->about_icon_width, entry->about_icon_height);
				if (rgbaImg != nil) {
					action.aboutIconImage = rgbaImg;
					[rgbaImg release];
				}
			}
			action.target = action;
			item = action;
		}
		[item setEnabled:entry->enabled != 0];
		if (entry->is_check) {
			[item setState:entry->checked ? NSControlStateValueOn : NSControlStateValueOff];
		}
		if (!entry->visible) {
			[item setHidden:YES];
		}
		if (entry->icon_path != NULL && entry->icon_path[0] != '\0') {
			NSString *ipath = [NSString stringWithUTF8String:entry->icon_path];
			NSImage *img = ipath != nil ? [[NSImage alloc] initWithContentsOfFile:ipath] : nil;
			if (img != nil) {
				[img setSize:NSMakeSize(16.0, 16.0)];
				[item setImage:img];
				[img release];
			}
		}
		if (entry->id != NULL && entry->id[0] != '\0') {
			NSString *eid = [NSString stringWithUTF8String:entry->id];
			if (eid != nil) {
				[item setRepresentedObject:eid];
				if (idMap != nil) {
					idMap[eid] = item;
				}
			}
		}
		[parent addItem:item];
		[item release];
	}
	free(parents);
	return root;
}

static NSMenuItem *vulpi_darwin_find_menu_item_recursive(NSMenu *menu, NSString *targetId) {
	if (menu == nil || targetId == nil) return nil;
	for (NSMenuItem *item in [menu itemArray]) {
		id rep = [item representedObject];
		if ([rep isKindOfClass:[NSString class]] && [(NSString *)rep isEqualToString:targetId]) {
			return item;
		}
		if ([item hasSubmenu]) {
			NSMenuItem *found = vulpi_darwin_find_menu_item_recursive([item submenu], targetId);
			if (found != nil) return found;
		}
	}
	return nil;
}

static NSMenuItem *vulpi_darwin_lookup_menu_item(VulpiDarwinHandle *handle, const char *id) {
	if (handle == NULL || handle->closed || id == NULL || id[0] == '\0') return nil;
	NSString *targetId = [NSString stringWithUTF8String:id];
	if (targetId == nil) return nil;
	if (handle->menuIdMap != nil) {
		NSMenuItem *mapped = handle->menuIdMap[targetId];
		if (mapped != nil) return mapped;
	}
	if (handle->menu != nil) {
		return vulpi_darwin_find_menu_item_recursive(handle->menu, targetId);
	}
	return nil;
}

void vulpi_darwin_set_menu_hooks(void *handle_ptr, VulpiMenuCheckToggleFn check_fn,
    void *check_ctx, const char *closed_script) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL) return;
	handle->checkToggleFn = check_fn;
	handle->checkToggleCtx = check_ctx;
	if (handle->menuClosedScript != nil) {
		[handle->menuClosedScript release];
		handle->menuClosedScript = nil;
	}
	if (closed_script != NULL && closed_script[0] != '\0') {
		handle->menuClosedScript = [[NSString stringWithUTF8String:closed_script] retain];
	}
}

int vulpi_darwin_menu_set(void *handle_ptr, const VulpiMenuEntry *entries, int count) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed) return 0;
	@autoreleasepool {
		NSMutableDictionary<NSString *, NSMenuItem *> *idMap =
		    count > 0 ? [[NSMutableDictionary alloc] init] : nil;
		NSMenu *menu = count > 0 ? vulpi_darwin_menu_build(handle, entries, count, idMap) : nil;
		if (count > 0 && menu == nil) {
			[idMap release];
			return 0;
		}
		if (menu != nil || (handle->menu != nil && [NSApp mainMenu] == handle->menu)) {
			[NSApp setMainMenu:menu];
		}
		[handle->menu release];
		handle->menu = menu;
		[handle->menuIdMap release];
		handle->menuIdMap = idMap;
	}
	return 1;
}

int vulpi_darwin_menu_update_item_enabled(void *handle_ptr, const char *id, int enabled) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->menu == nil || id == NULL || id[0] == '\0') {
		return 0;
	}
	@autoreleasepool {
		NSMenuItem *item = vulpi_darwin_lookup_menu_item(handle, id);
		if (item == nil) return 0;
		[item setEnabled:(enabled != 0)];
	}
	return 1;
}

int vulpi_darwin_menu_update_item_checked(void *handle_ptr, const char *id, int checked) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->menu == nil || id == NULL || id[0] == '\0') {
		return 0;
	}
	@autoreleasepool {
		NSMenuItem *item = vulpi_darwin_lookup_menu_item(handle, id);
		if (item == nil || [item hasSubmenu]) return 0;
		[item setState:(checked != 0 ? NSControlStateValueOn : NSControlStateValueOff)];
	}
	return 1;
}

int vulpi_darwin_menu_update_item_accelerator(void *handle_ptr, const char *id, const char *accel) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->menu == nil || id == NULL || id[0] == '\0') {
		return 0;
	}
	@autoreleasepool {
		NSMenuItem *item = vulpi_darwin_lookup_menu_item(handle, id);
		if (item == nil || [item hasSubmenu]) return 0;
		NSEventModifierFlags mods = 0;
		NSString *keyEq = @"";
		if (accel != NULL && accel[0] != '\0') {
			keyEq = vulpi_darwin_parse_accel(accel, &mods);
			if (keyEq == nil || [keyEq length] == 0) return 0;
		}
		[item setKeyEquivalent:keyEq];
		[item setKeyEquivalentModifierMask:([keyEq length] > 0 ? mods : 0)];
	}
	return 1;
}

int vulpi_darwin_menu_update_accelerators(void *handle_ptr, const char * const *ids,
    const char * const *accels, int count) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->menu == nil) return 0;
	if (count <= 0) return 1;
	if (ids == NULL || accels == NULL) return 0;
	@autoreleasepool {
		NSMutableArray<NSMenuItem *> *items = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
		NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
		NSEventModifierFlags *mods = (NSEventModifierFlags *)calloc((size_t)count, sizeof(NSEventModifierFlags));
		if (mods == NULL) return 0;
		for (int i = 0; i < count; ++i) {
			NSMenuItem *item = vulpi_darwin_lookup_menu_item(handle, ids[i]);
			if (item == nil || [item hasSubmenu]) {
				free(mods);
				return 0;
			}
			NSEventModifierFlags itemMods = 0;
			NSString *keyEq = @"";
			const char *a = accels[i];
			if (a != NULL && a[0] != '\0') {
				keyEq = vulpi_darwin_parse_accel(a, &itemMods);
				if (keyEq == nil || [keyEq length] == 0) {
					free(mods);
					return 0;
				}
			}
			[items addObject:item];
			[keys addObject:keyEq];
			mods[i] = ([keyEq length] > 0) ? itemMods : 0;
		}
		for (int i = 0; i < count; ++i) {
			NSMenuItem *item = items[(NSUInteger)i];
			[item setKeyEquivalent:keys[(NSUInteger)i]];
			[item setKeyEquivalentModifierMask:mods[i]];
		}
		free(mods);
	}
	return 1;
}

int vulpi_darwin_menu_popup_at(void *handle_ptr, const VulpiMenuEntry *entries, int count,
    int has_pos, double x, double y, const char *closed_script) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || count <= 0) return 0;
	@autoreleasepool {
		WKWebView *view = handle->webView;
		NSMenu *menu = vulpi_darwin_menu_build(handle, entries, count, nil);
		if (menu == nil) return 0;
		NSString *closedJs = nil;
		if (closed_script != NULL && closed_script[0] != '\0') {
			closedJs = [[NSString stringWithUTF8String:closed_script] retain];
		} else if (handle->menuClosedScript != nil) {
			closedJs = [handle->menuClosedScript retain];
		}
		dispatch_async(dispatch_get_main_queue(), ^{
			NSWindow *window = view.window;
			if (window != nil && window.isVisible) {
				NSPoint point;
				if (has_pos) {
					CGFloat h = view.bounds.size.height;
					point = [view isFlipped] ? NSMakePoint((CGFloat)x, (CGFloat)y) : NSMakePoint((CGFloat)x, h - (CGFloat)y);
				} else {
					point = [view convertPoint:window.mouseLocationOutsideOfEventStream fromView:nil];
				}
				[menu popUpMenuPositioningItem:nil atLocation:point inView:view];
				if (closedJs != nil && view != nil && view.window.isVisible) {
					[view evaluateJavaScript:closedJs completionHandler:nil]; // DevSkim: ignore DS165746
				}
			}
			if (closedJs != nil) [closedJs release];
		});
		[menu release];
	}
	return 1;
}

int vulpi_darwin_menu_popup(void *handle_ptr, const VulpiMenuEntry *entries, int count) {
	return vulpi_darwin_menu_popup_at(handle_ptr, entries, count, 0, 0.0, 0.0, NULL);
}

static NSMenu *vulpi_darwin_build_tray_menu(VulpiDarwinHandle *handle, NSString *title,
                                            const VulpiTrayMenuItem *items, int count) {
	NSMenu *menu = [[NSMenu alloc] initWithTitle:(title != nil ? title : @"")];
	[menu setAutoenablesItems:NO];
	if (items == NULL || count <= 0) {
		NSMenuItem *show = [[NSMenuItem alloc] initWithTitle:@"Show"
		    action:@selector(trayShow:) keyEquivalent:@""];
		show.target = handle->delegate;
		[menu addItem:show];
		[show release];
		NSMenuItem *quit = [[NSMenuItem alloc] initWithTitle:@"Quit"
		    action:@selector(trayQuit:) keyEquivalent:@""];
		quit.target = handle->delegate;
		[menu addItem:quit];
		[quit release];
		return menu;
	}
	for (int i = 0; i < count; ++i) {
		const VulpiTrayMenuItem *it = &items[i];
		if (it->kind == 1) {
			[menu addItem:[NSMenuItem separatorItem]];
			continue;
		}
		NSString *lbl = (it->label != NULL) ? [NSString stringWithUTF8String:it->label] : @"";
		if (lbl == nil) lbl = @"";
		if (it->kind == 2 || it->enabled == 0) {
			NSMenuItem *mi = [[NSMenuItem alloc] initWithTitle:lbl action:nil keyEquivalent:@""];
			[mi setEnabled:NO];
			[menu addItem:mi];
			[mi release];
		} else {
			NSMenuItem *mi = [[NSMenuItem alloc] initWithTitle:lbl
			    action:@selector(trayAction:) keyEquivalent:@""];
			NSString *nsId = (it->id != NULL) ? [NSString stringWithUTF8String:it->id] : @"";
			if (nsId == nil) nsId = @"";
			[mi setRepresentedObject:nsId];
			[mi setTarget:handle->delegate];
			[mi setEnabled:YES];
			[menu addItem:mi];
			[mi release];
		}
	}
	return menu;
}

typedef struct {
	char *id;
	char *label;
	int kind;
	int enabled;
} VulpiDarwinTrayItemCopy;

typedef struct {
	VulpiDarwinTrayItemCopy *items;
	int count;
} VulpiDarwinTrayMenuUpdate;

static void vulpi_darwin_free_menu_update(VulpiDarwinTrayMenuUpdate *upd) {
	if (!upd) return;
	for (int i = 0; i < upd->count; ++i) {
		free(upd->items[i].id);
		free(upd->items[i].label);
	}
	free(upd->items);
	free(upd);
}

/* Run a regular Cocoa application with an optional menu-bar status item.
 * The existing delegate owns no extra window; the same WKWebView survives orderOut.
 */
int vulpi_darwin_run_tray_ex(void *handle_ptr, const char *icon_name,
                             const unsigned char *icon_png, int icon_png_len,
                             const char *tooltip,
                             const VulpiTrayMenuItem *items, int item_count,
                             int close_to_tray,
                             VulpiTrayActionCb action_cb, void *action_ctx) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->running
	    || handle->trayItem != nil || ![NSThread isMainThread]) return 0;
	NSString *tip = (tooltip != NULL) ? [NSString stringWithUTF8String:tooltip] : nil;
	if (tip == nil) return 0;
	NSImage *icon = nil;
	BOOL isTemplate = YES;
	if (icon_png != NULL && icon_png_len > 0) {
		NSData *pngData = [[NSData alloc] initWithBytes:icon_png length:(NSUInteger)icon_png_len];
		NSImage *decoded = [[NSImage alloc] initWithData:pngData];
		[pngData release];
		if (decoded != nil) {
			[decoded setSize:NSMakeSize(18.0, 18.0)];
			icon = decoded;
			isTemplate = NO;
		}
	}
	if (icon == nil) {
		NSString *name = (icon_name != NULL) ? [NSString stringWithUTF8String:icon_name] : nil;
		if (name == nil) return 0;
		if ([name isEqualToString:@"application-x-executable"]) name = @"app.fill";
		NSImage *image = [NSImage imageWithSystemSymbolName:name accessibilityDescription:tip];
		if (image == nil) image = [NSImage imageNamed:name];
		if (image == nil) image = [NSImage imageWithSystemSymbolName:@"app.fill" accessibilityDescription:tip];
		if (image == nil) return 0;
		icon = [image copy];
		isTemplate = YES;
	}
	NSStatusItem *item = [[NSStatusBar systemStatusBar]
	    statusItemWithLength:NSSquareStatusItemLength];
	if (item == nil || item.button == nil) {
		[icon release];
		if (item != nil) [[NSStatusBar systemStatusBar] removeStatusItem:item];
		return 0;
	}
	handle->trayItem = [item retain];
	handle->trayCloseToTray = close_to_tray ? 1 : 0;
	handle->trayActionCb = action_cb;
	handle->trayActionCtx = action_ctx;
	item.behavior = 0;
	[icon setTemplate:isTemplate];
	item.button.image = icon;
	[icon release];
	item.button.toolTip = tip;
	NSMenu *menu = vulpi_darwin_build_tray_menu(handle, tip, items, item_count);
	item.menu = menu;
	[menu release];
	pthread_mutex_lock(&g_vulpi_darwin_tray_mu);
	g_vulpi_darwin_active_tray = handle;
	pthread_mutex_unlock(&g_vulpi_darwin_tray_mu);
	vulpi_darwin_run(handle);
	vulpi_darwin_remove_tray(handle);
	return 1;
}

int vulpi_darwin_run_tray(void *handle_ptr, const char *icon_name,
                         const char *tooltip) {
	return vulpi_darwin_run_tray_ex(handle_ptr, icon_name, NULL, 0, tooltip, NULL, 0, 1, NULL, NULL);
}

int vulpi_darwin_tray_is_active(void) {
	pthread_mutex_lock(&g_vulpi_darwin_tray_mu);
	int active = (g_vulpi_darwin_active_tray != NULL) ? 1 : 0;
	pthread_mutex_unlock(&g_vulpi_darwin_tray_mu);
	return active;
}

void vulpi_darwin_tray_update_menu(const VulpiTrayMenuItem *items, int count) {
	if (!vulpi_darwin_tray_is_active()) return;
	VulpiDarwinTrayMenuUpdate *upd = (VulpiDarwinTrayMenuUpdate *)calloc(1, sizeof(VulpiDarwinTrayMenuUpdate));
	if (!upd) return;
	if (items != NULL && count > 0) {
		upd->items = (VulpiDarwinTrayItemCopy *)calloc((size_t)count, sizeof(VulpiDarwinTrayItemCopy));
		if (!upd->items) { free(upd); return; }
		upd->count = count;
		for (int i = 0; i < count; ++i) {
			upd->items[i].id = strdup(items[i].id ? items[i].id : "");
			upd->items[i].label = strdup(items[i].label ? items[i].label : "");
			upd->items[i].kind = items[i].kind;
			upd->items[i].enabled = items[i].enabled;
		}
	}
	dispatch_async(dispatch_get_main_queue(), ^{
		pthread_mutex_lock(&g_vulpi_darwin_tray_mu);
		VulpiDarwinHandle *handle = g_vulpi_darwin_active_tray;
		pthread_mutex_unlock(&g_vulpi_darwin_tray_mu);
		if (handle != NULL && handle->trayItem != nil && !handle->closed) {
			VulpiTrayMenuItem *tmp = NULL;
			if (upd->count > 0) {
				tmp = (VulpiTrayMenuItem *)calloc((size_t)upd->count, sizeof(VulpiTrayMenuItem));
				for (int i = 0; i < upd->count; ++i) {
					tmp[i].id = upd->items[i].id;
					tmp[i].label = upd->items[i].label;
					tmp[i].kind = upd->items[i].kind;
					tmp[i].enabled = upd->items[i].enabled;
				}
			}
			NSString *tip = handle->trayItem.button != nil ? handle->trayItem.button.toolTip : @"";
			NSMenu *menu = vulpi_darwin_build_tray_menu(handle, tip, tmp, upd->count);
			handle->trayItem.menu = menu;
			[menu release];
			free(tmp);
		}
		vulpi_darwin_free_menu_update(upd);
	});
}

void vulpi_darwin_tray_update_tooltip(const char *tooltip) {
	if (!vulpi_darwin_tray_is_active() || tooltip == NULL) return;
	char *copy = strdup(tooltip);
	if (!copy) return;
	dispatch_async(dispatch_get_main_queue(), ^{
		pthread_mutex_lock(&g_vulpi_darwin_tray_mu);
		VulpiDarwinHandle *handle = g_vulpi_darwin_active_tray;
		pthread_mutex_unlock(&g_vulpi_darwin_tray_mu);
		if (handle != NULL && handle->trayItem != nil && handle->trayItem.button != nil && !handle->closed) {
			NSString *tip = [NSString stringWithUTF8String:copy];
			if (tip != nil) handle->trayItem.button.toolTip = tip;
		}
		free(copy);
	});
}

void vulpi_darwin_tray_set_close_to_tray(int enabled) {
	if (!vulpi_darwin_tray_is_active()) return;
	dispatch_async(dispatch_get_main_queue(), ^{
		pthread_mutex_lock(&g_vulpi_darwin_tray_mu);
		VulpiDarwinHandle *handle = g_vulpi_darwin_active_tray;
		pthread_mutex_unlock(&g_vulpi_darwin_tray_mu);
		if (handle != NULL && !handle->closed) {
			handle->trayCloseToTray = enabled ? 1 : 0;
		}
	});
}

void vulpi_darwin_tray_show(void) {
	if (!vulpi_darwin_tray_is_active()) return;
	dispatch_async(dispatch_get_main_queue(), ^{
		pthread_mutex_lock(&g_vulpi_darwin_tray_mu);
		VulpiDarwinHandle *handle = g_vulpi_darwin_active_tray;
		pthread_mutex_unlock(&g_vulpi_darwin_tray_mu);
		if (handle != NULL && handle->delegate != nil && !handle->closed) {
			[handle->delegate trayShow:nil];
		}
	});
}

void vulpi_darwin_tray_hide(void) {
	if (!vulpi_darwin_tray_is_active()) return;
	dispatch_async(dispatch_get_main_queue(), ^{
		pthread_mutex_lock(&g_vulpi_darwin_tray_mu);
		VulpiDarwinHandle *handle = g_vulpi_darwin_active_tray;
		pthread_mutex_unlock(&g_vulpi_darwin_tray_mu);
		if (handle != NULL && handle->window != nil && handle->trayItem != nil
		    && [handle->trayItem isVisible] && !handle->closed) {
			[handle->window orderOut:nil];
		}
	});
}

void vulpi_darwin_tray_toggle(void) {
	if (!vulpi_darwin_tray_is_active()) return;
	dispatch_async(dispatch_get_main_queue(), ^{
		pthread_mutex_lock(&g_vulpi_darwin_tray_mu);
		VulpiDarwinHandle *handle = g_vulpi_darwin_active_tray;
		pthread_mutex_unlock(&g_vulpi_darwin_tray_mu);
		if (handle == NULL || handle->window == nil || handle->closed) return;
		if ([handle->window isVisible] && handle->trayItem != nil && [handle->trayItem isVisible]) {
			[handle->window orderOut:nil];
		} else if (handle->delegate != nil) {
			[handle->delegate trayShow:nil];
		}
	});
}

void vulpi_darwin_tray_quit(void) {
	if (!vulpi_darwin_tray_is_active()) return;
	dispatch_async(dispatch_get_main_queue(), ^{
		pthread_mutex_lock(&g_vulpi_darwin_tray_mu);
		VulpiDarwinHandle *handle = g_vulpi_darwin_active_tray;
		pthread_mutex_unlock(&g_vulpi_darwin_tray_mu);
		if (handle != NULL && handle->delegate != nil) {
			[handle->delegate trayQuit:nil];
		}
	});
}

// vulpi_darwin_dispatch_main schedules `fn(data)` on GCD's main queue.
void vulpi_darwin_dispatch_main(VulpiDarwinDispatchFn fn, void *data) {
	if (fn == NULL) {
		return;
	}
	dispatch_async(dispatch_get_main_queue(), ^{
		fn(data);
	});
}

int vulpi_darwin_bounds_get(void *ptr, int *x, int *y, int *w, int *h, int *position) {
    VulpiDarwinHandle *handle = (VulpiDarwinHandle *)ptr;
    if (!handle || handle->closed || !handle->window) return 0;
    NSWindow *window = handle->window;
    if (window.isMiniaturized || window.isZoomed ||
        (window.styleMask & NSWindowStyleMaskFullScreen)) return 0;
    NSRect frame = window.frame;
    *x = (int)frame.origin.x; *y = (int)frame.origin.y;
    *w = (int)frame.size.width; *h = (int)frame.size.height;
    *position = 1;
    return 1;
}
int vulpi_darwin_bounds_set(void *ptr, int x, int y, int w, int h, int position) {
    VulpiDarwinHandle *handle = (VulpiDarwinHandle *)ptr;
    if (!handle || handle->closed || !handle->window) return 0;
    NSWindow *window = handle->window;
    if (window.isMiniaturized || window.isZoomed ||
        (window.styleMask & NSWindowStyleMaskFullScreen)) return 0;
    NSScreen *screen = window.screen ?: [NSScreen mainScreen];
    NSRect desired = NSMakeRect(x, y, w, h);
    if (position) {
        CGFloat best = 0;
        for (NSScreen *candidate in [NSScreen screens]) {
            NSRect intersection = NSIntersectionRect(candidate.visibleFrame, desired);
            CGFloat area = intersection.size.width * intersection.size.height;
            if (area > best) { best = area; screen = candidate; }
        }
    }
    if (!screen) return 0;
    NSRect work = screen.visibleFrame;
    desired.size.width = MIN(w, work.size.width);
    desired.size.height = MIN(h, work.size.height);
    if (!position) desired.origin = window.frame.origin;
    desired.origin.x = MAX(work.origin.x, MIN(desired.origin.x, NSMaxX(work) - desired.size.width));
    desired.origin.y = MAX(work.origin.y, MIN(desired.origin.y, NSMaxY(work) - desired.size.height));
    [window setFrame:desired display:YES];
    return 1;
}

void vulpi_darwin_free_bytes(void *ptr) {
    if (ptr != NULL) free(ptr);
}

int vulpi_darwin_capture_snapshot(void *ptr, int format_code, int quality,
    int target_w, int target_h, void **out_ptr, int *out_len) {
    if (out_ptr != NULL) *out_ptr = NULL;
    if (out_len != NULL) *out_len = 0;
    VulpiDarwinHandle *handle = (VulpiDarwinHandle *)ptr;
    if (!handle || handle->closed || handle->webView == nil || out_ptr == NULL || out_len == NULL) {
        return 0;
    }
    if (@available(macOS 10.13, *)) {
        __block volatile int done = 0;
        __block NSData *imgData = nil;
        WKSnapshotConfiguration *cfg = [[WKSnapshotConfiguration alloc] init];
        if (target_w > 0) {
            cfg.snapshotWidth = @(target_w);
        }
        [handle->webView takeSnapshotWithConfiguration:cfg completionHandler:^(NSImage *snapshotImage, NSError *error) {
            if (snapshotImage != nil && error == nil) {
                NSImage *workImg = snapshotImage;
                if (target_w > 0 && target_h > 0) {
                    NSImage *resized = [[NSImage alloc] initWithSize:NSMakeSize(target_w, target_h)];
                    [resized lockFocus];
                    [snapshotImage drawInRect:NSMakeRect(0, 0, target_w, target_h)
                                     fromRect:NSZeroRect
                                    operation:NSCompositingOperationCopy
                                     fraction:1.0];
                    [resized unlockFocus];
                    workImg = [resized autorelease];
                }
                NSData *tiff = [workImg TIFFRepresentation];
                if (tiff != nil) {
                    NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:tiff];
                    if (rep != nil) {
                        if (format_code == 1) {
                            double q = (quality >= 1 && quality <= 100) ? ((double)quality / 100.0) : 0.9;
                            imgData = [[rep representationUsingType:NSBitmapImageFileTypeJPEG
                                                         properties:@{NSImageCompressionFactor: @(q)}] retain];
                        } else {
                            imgData = [[rep representationUsingType:NSBitmapImageFileTypePNG
                                                         properties:@{}] retain];
                        }
                    }
                }
            }
            done = 1;
        }];
        [cfg release];
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10.0];
        while (!done && [deadline timeIntervalSinceNow] > 0.0) {
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                     beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
        if (!done || imgData == nil || [imgData length] == 0) {
            [imgData release];
            return 0;
        }
        NSUInteger n = [imgData length];
        void *buf = calloc((size_t)n, 1);
        if (buf == NULL) {
            [imgData release];
            return 0;
        }
        [imgData getBytes:buf length:n];
        [imgData release];
        *out_ptr = buf;
        *out_len = (int)n;
        return 1;
    }
    return 0;
}

// --- Wave 4 Track 1: macOS Window Polish, Events, Theme, Dock, and Attributes ---

void vulpi_darwin_set_polish_callbacks(void *handle_ptr,
    void (*focus_cb)(void *ctx, int focused),
    void (*scale_cb)(void *ctx, double scale, int w, int h),
    void (*theme_cb)(void *ctx, int is_dark),
    void (*destroyed_cb)(void *ctx)) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL) return;
	handle->focusCallback = focus_cb;
	handle->scaleCallback = scale_cb;
	handle->themeCallback = theme_cb;
	handle->destroyedCallback = destroyed_cb;
	if (theme_cb != NULL && handle->themeObserver == nil) {
		VulpiDarwinHandle *h = handle;
		handle->themeObserver = [[NSDistributedNotificationCenter defaultCenter]
		    addObserverForName:@"AppleInterfaceThemeChangedNotification"
		                object:nil
		                 queue:[NSOperationQueue mainQueue]
		            usingBlock:^(NSNotification *note) {
			            (void)note;
			            if (h->closed || h->window == nil || h->themeCallback == NULL) return;
			            int dark = vulpi_darwin_window_is_dark(h->window);
			            if (dark != h->lastThemeIsDark) {
				            h->lastThemeIsDark = dark;
				            h->themeCallback(h->ctx, dark);
			            }
		            }];
	}
}

int vulpi_darwin_start_dragging(void *handle_ptr) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->window == nil) return 0;
	NSEvent *ev = [NSApp currentEvent];
	if (ev == nil) return 0;
	[handle->window performWindowDragWithEvent:ev];
	return 1;
}

int vulpi_darwin_start_resize_dragging(void *handle_ptr, int dir) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->window == nil) return 0;
	NSWindow *win = handle->window;
	NSPoint startPt = [NSEvent mouseLocation];
	NSRect startFrame = win.frame;
	NSSize minSz = win.contentMinSize;
	NSSize maxSz = win.contentMaxSize;
	if (minSz.width < 1.0) minSz.width = 50.0;
	if (minSz.height < 1.0) minSz.height = 50.0;
	BOOL dragEast = (dir == 0 || dir == 2 || dir == 5);
	BOOL dragWest = (dir == 7 || dir == 3 || dir == 6);
	BOOL dragNorth = (dir == 1 || dir == 2 || dir == 3);
	BOOL dragSouth = (dir == 4 || dir == 5 || dir == 6);
	while (YES) {
		NSEvent *ev = [win nextEventMatchingMask:(NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp)
		                               untilDate:[NSDate distantFuture]
		                                  inMode:NSEventTrackingRunLoopMode
		                                 dequeue:YES];
		if (ev == nil || ev.type == NSEventTypeLeftMouseUp) break;
		NSPoint cur = [NSEvent mouseLocation];
		CGFloat dx = cur.x - startPt.x;
		CGFloat dy = cur.y - startPt.y;
		NSRect f = startFrame;
		if (dragEast) {
			CGFloat nw = f.size.width + dx;
			if (nw < minSz.width) nw = minSz.width;
			if (maxSz.width > 0.0 && nw > maxSz.width) nw = maxSz.width;
			f.size.width = nw;
		} else if (dragWest) {
			CGFloat nw = f.size.width - dx;
			if (nw < minSz.width) nw = minSz.width;
			if (maxSz.width > 0.0 && nw > maxSz.width) nw = maxSz.width;
			f.origin.x = NSMaxX(startFrame) - nw;
			f.size.width = nw;
		}
		if (dragNorth) {
			CGFloat nh = f.size.height + dy;
			if (nh < minSz.height) nh = minSz.height;
			if (maxSz.height > 0.0 && nh > maxSz.height) nh = maxSz.height;
			f.size.height = nh;
		} else if (dragSouth) {
			CGFloat nh = f.size.height - dy;
			if (nh < minSz.height) nh = minSz.height;
			if (maxSz.height > 0.0 && nh > maxSz.height) nh = maxSz.height;
			f.origin.y = NSMaxY(startFrame) - nh;
			f.size.height = nh;
		}
		[win setFrame:f display:YES];
	}
	return 1;
}

void vulpi_darwin_set_title_bar_style(void *handle_ptr, int style) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->window == nil) return;
	NSWindow *window = handle->window;
	if (style == 0) {
		window.styleMask &= ~NSWindowStyleMaskFullSizeContentView;
		window.titlebarAppearsTransparent = NO;
		window.titleVisibility = NSWindowTitleVisible;
	} else if (style == 1) {
		window.styleMask &= ~NSWindowStyleMaskFullSizeContentView;
		window.titlebarAppearsTransparent = YES;
	} else if (style == 2) {
		window.styleMask |= NSWindowStyleMaskFullSizeContentView;
		window.titlebarAppearsTransparent = YES;
		window.titleVisibility = NSWindowTitleHidden;
	}
	vulpi_darwin_apply_traffic_lights(handle);
}

void vulpi_darwin_set_hidden_title(void *handle_ptr, int hidden) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->window == nil) return;
	handle->window.titleVisibility = hidden ? NSWindowTitleHidden : NSWindowTitleVisible;
}

void vulpi_darwin_set_traffic_light_position(void *handle_ptr, double x, double y) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->window == nil) return;
	handle->hasTrafficLightPos = 1;
	handle->trafficLightX = x;
	handle->trafficLightY = y;
	vulpi_darwin_apply_traffic_lights(handle);
}

int vulpi_darwin_get_theme(void *handle_ptr) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	NSWindow *win = (handle != NULL && !handle->closed) ? handle->window : nil;
	return vulpi_darwin_window_is_dark(win) ? 2 : 1;
}

void vulpi_darwin_set_theme(void *handle_ptr, int theme_code) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->window == nil) return;
	if (theme_code == 1) {
		handle->window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
	} else if (theme_code == 2) {
		handle->window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
	} else {
		handle->window.appearance = nil;
	}
	int dark = vulpi_darwin_window_is_dark(handle->window);
	if (dark != handle->lastThemeIsDark) {
		handle->lastThemeIsDark = dark;
		if (handle->themeCallback != NULL) {
			handle->themeCallback(handle->ctx, dark);
		}
	}
}

int vulpi_darwin_set_progress_bar(void *handle_ptr, int status, int progress) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed) return 0;
	NSDockTile *tile = [[NSApplication sharedApplication] dockTile];
	if (tile == nil) return 0;
	if (status == 0) {
		[tile setContentView:nil];
		[tile display];
		return 1;
	}
	if (status == 3 || status == 4) {
		// macOS NSDockTile has no native paused/error progress style.
		return -1;
	}
	NSSize sz = tile.size;
	if (sz.width <= 0.0 || sz.height <= 0.0) sz = NSMakeSize(128.0, 128.0);
	NSImageView *iv = [[NSImageView alloc] initWithFrame:NSMakeRect(0, 0, sz.width, sz.height)];
	iv.image = [NSApp applicationIconImage];
	NSProgressIndicator *bar = [[NSProgressIndicator alloc]
	    initWithFrame:NSMakeRect(8.0, 8.0, sz.width - 16.0, 14.0)];
	bar.style = NSProgressIndicatorStyleBar;
	bar.minValue = 0.0;
	bar.maxValue = 100.0;
	if (status == 2) {
		bar.indeterminate = YES;
		[bar startAnimation:nil];
	} else {
		bar.indeterminate = NO;
		double v = (double)progress;
		if (v < 0.0) v = 0.0;
		if (v > 100.0) v = 100.0;
		bar.doubleValue = v;
	}
	[iv addSubview:bar];
	[bar release];
	[tile setContentView:iv];
	[iv release];
	[tile display];
	return 1;
}

void vulpi_darwin_set_badge_label(void *handle_ptr, const char *label) {
	(void)handle_ptr;
	NSDockTile *tile = [[NSApplication sharedApplication] dockTile];
	if (tile == nil) return;
	if (label == NULL || label[0] == '\0') {
		[tile setBadgeLabel:nil];
	} else {
		[tile setBadgeLabel:[NSString stringWithUTF8String:label]];
	}
	[tile display];
}

void vulpi_darwin_request_user_attention(void *handle_ptr, int kind) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed) return;
	if (handle->attentionRequestId != 0) {
		[[NSApplication sharedApplication] cancelUserAttentionRequest:handle->attentionRequestId];
		handle->attentionRequestId = 0;
	}
	if (kind == 1) {
		handle->attentionRequestId = [[NSApplication sharedApplication]
		    requestUserAttention:NSCriticalRequest];
	} else if (kind == 2) {
		handle->attentionRequestId = [[NSApplication sharedApplication]
		    requestUserAttention:NSInformationalRequest];
	}
}

int vulpi_darwin_set_effects(void *handle_ptr, int effect, double radius, int state_code) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->window == nil || handle->webView == nil) return 0;
	NSWindow *win = handle->window;
	if (effect == 0) {
		if (handle->effectView != nil) {
			[handle->effectView removeFromSuperview];
			[handle->effectView release];
			handle->effectView = nil;
		}
		return 1;
	}
	NSVisualEffectMaterial mat = NSVisualEffectMaterialSidebar;
	switch (effect) {
		case 7: mat = NSVisualEffectMaterialSidebar; break;
		case 8: mat = NSVisualEffectMaterialHUDWindow; break;
		case 9: mat = NSVisualEffectMaterialPopover; break;
		case 10: mat = NSVisualEffectMaterialSheet; break;
		case 11: mat = NSVisualEffectMaterialUnderWindowBackground; break;
		case 12: mat = NSVisualEffectMaterialHeaderView; break;
		case 13: mat = NSVisualEffectMaterialMenu; break;
		case 14: mat = NSVisualEffectMaterialTitlebar; break;
		default: return -1;
	}
	NSVisualEffectState st = NSVisualEffectStateFollowsWindowActiveState;
	if (state_code == 1) st = NSVisualEffectStateActive;
	else if (state_code == 2) st = NSVisualEffectStateInactive;
	if (handle->effectView == nil) {
		NSView *container = [[NSView alloc] initWithFrame:win.contentView.bounds];
		container.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
		NSVisualEffectView *ev = [[NSVisualEffectView alloc] initWithFrame:container.bounds];
		ev.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
		ev.blendingMode = NSVisualEffectBlendingModeBehindWindow;
		handle->webView.frame = container.bounds;
		handle->webView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
		[container addSubview:ev];
		[container addSubview:handle->webView];
		win.contentView = container;
		[container release];
		handle->effectView = ev;
	}
	handle->effectView.material = mat;
	handle->effectView.state = st;
	if (radius > 0.0) {
		handle->effectView.wantsLayer = YES;
		handle->effectView.layer.cornerRadius = (CGFloat)radius;
		handle->effectView.layer.masksToBounds = YES;
	}
	[win setOpaque:NO];
	[win setBackgroundColor:[NSColor clearColor]];
	@try { [handle->webView setValue:@NO forKey:@"drawsBackground"]; } @catch (NSException *e) { (void)e; }
	return 1;
}

void vulpi_darwin_set_content_protected(void *handle_ptr, int enabled) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->window == nil) return;
	[handle->window setSharingType:enabled ? NSWindowSharingNone : NSWindowSharingReadOnly];
}

void vulpi_darwin_set_background_color(void *handle_ptr, int r, int g, int b, int a) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->window == nil) return;
	NSColor *color = [NSColor colorWithSRGBRed:(CGFloat)r / 255.0
	                                     green:(CGFloat)g / 255.0
	                                      blue:(CGFloat)b / 255.0
	                                     alpha:(CGFloat)a / 255.0];
	[handle->window setBackgroundColor:color];
	if (a < 255) {
		[handle->window setOpaque:NO];
		@try { [handle->webView setValue:@NO forKey:@"drawsBackground"]; } @catch (NSException *e) { (void)e; }
	} else {
		[handle->window setOpaque:YES];
	}
	if (@available(macOS 12.0, *)) {
		handle->webView.underPageBackgroundColor = color;
	}
}

void vulpi_darwin_set_cursor_icon(void *handle_ptr, const char *icon) {
	(void)handle_ptr;
	NSCursor *cur = [NSCursor arrowCursor];
	if (icon != NULL) {
		if (strcmp(icon, "hand") == 0 || strcmp(icon, "pointer") == 0) cur = [NSCursor pointingHandCursor];
		else if (strcmp(icon, "crosshair") == 0) cur = [NSCursor crosshairCursor];
		else if (strcmp(icon, "text") == 0) cur = [NSCursor IBeamCursor];
		else if (strcmp(icon, "vertical_text") == 0) cur = [NSCursor IBeamCursorForVerticalLayout];
		else if (strcmp(icon, "grab") == 0) cur = [NSCursor openHandCursor];
		else if (strcmp(icon, "grabbing") == 0 || strcmp(icon, "move") == 0) cur = [NSCursor closedHandCursor];
		else if (strcmp(icon, "not_allowed") == 0 || strcmp(icon, "no_drop") == 0) cur = [NSCursor operationNotAllowedCursor];
		else if (strcmp(icon, "context_menu") == 0) cur = [NSCursor contextualMenuCursor];
		else if (strcmp(icon, "copy") == 0) cur = [NSCursor dragCopyCursor];
		else if (strcmp(icon, "alias") == 0) cur = [NSCursor dragLinkCursor];
		else if (strcmp(icon, "e_resize") == 0) cur = [NSCursor resizeRightCursor];
		else if (strcmp(icon, "w_resize") == 0) cur = [NSCursor resizeLeftCursor];
		else if (strcmp(icon, "n_resize") == 0) cur = [NSCursor resizeUpCursor];
		else if (strcmp(icon, "s_resize") == 0) cur = [NSCursor resizeDownCursor];
		else if (strcmp(icon, "ew_resize") == 0 || strcmp(icon, "col_resize") == 0) cur = [NSCursor resizeLeftRightCursor];
		else if (strcmp(icon, "ns_resize") == 0 || strcmp(icon, "row_resize") == 0) cur = [NSCursor resizeUpDownCursor];
	}
	[cur set];
}

void vulpi_darwin_set_cursor_visible(void *handle_ptr, int visible) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed) return;
	if (!visible && !handle->cursorHidden) {
		[NSCursor hide];
		handle->cursorHidden = 1;
	} else if (visible && handle->cursorHidden) {
		[NSCursor unhide];
		handle->cursorHidden = 0;
	}
}

int vulpi_darwin_set_cursor_position(void *handle_ptr, double x, double y, int logical) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->window == nil) return 0;
	NSWindow *win = handle->window;
	CGFloat sf = logical ? 1.0 : (win.backingScaleFactor > 0.0 ? win.backingScaleFactor : 1.0);
	CGFloat lx = (CGFloat)x / sf;
	CGFloat ly = (CGFloat)y / sf;
	NSRect frame = win.frame;
	CGFloat primaryH = vulpi_darwin_primary_screen_height();
	CGFloat gx = frame.origin.x + lx;
	CGFloat gy = (primaryH - NSMaxY(frame)) + ly;
	CGError err = CGWarpMouseCursorPosition(CGPointMake(gx, gy));
	return err == kCGErrorSuccess ? 1 : 0;
}

int vulpi_darwin_set_cursor_grab(void *handle_ptr, int grab) {
	(void)handle_ptr;
	CGError err = CGAssociateMouseAndMouseCursorPosition(grab ? false : true);
	return err == kCGErrorSuccess ? 1 : 0;
}

void vulpi_darwin_set_ignore_cursor_events(void *handle_ptr, int ignore) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->window == nil) return;
	[handle->window setIgnoresMouseEvents:ignore ? YES : NO];
}

void vulpi_darwin_set_visible_on_all_workspaces(void *handle_ptr, int visible) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->window == nil) return;
	if (visible) {
		handle->window.collectionBehavior |= NSWindowCollectionBehaviorCanJoinAllSpaces;
	} else {
		handle->window.collectionBehavior &= ~NSWindowCollectionBehaviorCanJoinAllSpaces;
	}
}

void vulpi_darwin_set_shadow(void *handle_ptr, int enabled) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->window == nil) return;
	[handle->window setHasShadow:enabled ? YES : NO];
}

void vulpi_darwin_set_simple_fullscreen(void *handle_ptr, int enabled) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->window == nil) return;
	NSWindow *win = handle->window;
	if (enabled && !handle->simpleFullscreen) {
		handle->savedFrame = win.frame;
		handle->savedStyleMask = win.styleMask;
		handle->savedPresentationOptions = [NSApp presentationOptions];
		NSScreen *scr = win.screen != nil ? win.screen : [NSScreen mainScreen];
		[NSApp setPresentationOptions:(NSApplicationPresentationAutoHideDock | NSApplicationPresentationAutoHideMenuBar)];
		win.styleMask = NSWindowStyleMaskBorderless;
		if (scr != nil) {
			[win setFrame:scr.frame display:YES];
		}
		[win makeKeyAndOrderFront:nil];
		handle->simpleFullscreen = 1;
	} else if (!enabled && handle->simpleFullscreen) {
		win.styleMask = handle->savedStyleMask;
		[win setFrame:handle->savedFrame display:YES];
		[NSApp setPresentationOptions:handle->savedPresentationOptions];
		handle->simpleFullscreen = 0;
	}
}

// --- Wave 5 Track 1 (#266-#269): macOS WKWebView Advanced Features ---

void vulpi_darwin_set_zoom(void *handle_ptr, double factor) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->webView == nil) return;
	if (factor < 0.1) factor = 0.1;
	if (factor > 10.0) factor = 10.0;
	if (@available(macOS 11.0, *)) {
		handle->webView.pageZoom = (CGFloat)factor;
	}
}

double vulpi_darwin_get_zoom(void *handle_ptr) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->webView == nil) return 1.0;
	if (@available(macOS 11.0, *)) {
		return (double)handle->webView.pageZoom;
	}
	return 1.0;
}

void vulpi_darwin_set_zoom_hotkeys(void *handle_ptr, int enabled) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->webView == nil) return;
	if ([handle->webView isKindOfClass:[VulpiWKWebView class]]) {
		((VulpiWKWebView *)handle->webView).vulpiZoomHotkeysEnabled = enabled ? 1 : 0;
	}
}

void vulpi_darwin_set_user_agent(void *handle_ptr, const char *ua) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->webView == nil) return;
	if (ua == NULL || ua[0] == '\0') {
		handle->webView.customUserAgent = nil;
		return;
	}
	NSString *uaStr = [NSString stringWithUTF8String:ua];
	if (uaStr != nil) {
		handle->webView.customUserAgent = uaStr;
	}
}

void vulpi_darwin_add_init_script(void *handle_ptr, const char *source, int for_all_frames) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->webView == nil || source == NULL || source[0] == '\0') return;
	WKUserContentController *ucc = handle->webView.configuration.userContentController;
	if (ucc == nil) return;
	NSString *src = [NSString stringWithUTF8String:source];
	if (src == nil) return;
	WKUserScript *script = [[WKUserScript alloc]
	    initWithSource:src
	     injectionTime:WKUserScriptInjectionTimeAtDocumentStart
	  forMainFrameOnly:(for_all_frames ? NO : YES)];
	if (script != nil) {
		[ucc addUserScript:script];
		[script release];
	}
}

void vulpi_darwin_set_download_callbacks(void *handle_ptr,
    VulpiDarwinDownloadDecideCallback decide_cb,
    VulpiDarwinDownloadProgressCallback progress_cb,
    VulpiDarwinDownloadFinishedCallback finished_cb) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->navDelegate == nil) return;
	handle->navDelegate.downloadDecideCallback = decide_cb;
	handle->navDelegate.downloadProgressCallback = progress_cb;
	handle->navDelegate.downloadFinishedCallback = finished_cb;
}

static NSString *vulpi_darwin_cookies_to_json(NSArray<NSHTTPCookie *> *cookies) {
	NSMutableArray *items = [NSMutableArray arrayWithCapacity:[cookies count]];
	for (NSHTTPCookie *c in cookies) {
		NSString *ss = @"lax";
		if (@available(macOS 10.15, *)) {
			if (c.sameSitePolicy != nil) {
				if ([c.sameSitePolicy isEqualToString:NSHTTPCookieSameSiteStrict]) {
					ss = @"strict";
				} else if ([c.sameSitePolicy isEqualToString:NSHTTPCookieSameSiteLax]) {
					ss = @"lax";
				} else {
					ss = @"none";
				}
			}
		}
		long long expUnix = 0;
		if (c.expiresDate != nil) {
			expUnix = (long long)[c.expiresDate timeIntervalSince1970];
		}
		NSDictionary *entry = @{
			@"name": c.name != nil ? c.name : @"",
			@"value": c.value != nil ? c.value : @"",
			@"domain": c.domain != nil ? c.domain : @"",
			@"path": c.path != nil ? c.path : @"/",
			@"http_only": @(c.isHTTPOnly ? YES : NO),
			@"secure": @(c.isSecure ? YES : NO),
			@"same_site": ss,
			@"expires": @(expUnix)
		};
		[items addObject:entry];
	}
	NSData *data = [NSJSONSerialization dataWithJSONObject:items options:0 error:nil];
	if (data == nil) return @"[]";
	NSString *str = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
	return str != nil ? str : @"[]";
}

int vulpi_darwin_cookies_get_all(void *handle_ptr, unsigned long long op_id, VulpiDarwinCookiesCallback cb) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->webView == nil || cb == NULL) return 0;
	WKHTTPCookieStore *store = handle->webView.configuration.websiteDataStore.httpCookieStore;
	if (store == nil) return 0;
	[store getAllCookies:^(NSArray<NSHTTPCookie *> *cookies) {
		@autoreleasepool {
			NSString *json = vulpi_darwin_cookies_to_json(cookies != nil ? cookies : @[]);
			const char *utf8 = [json UTF8String];
			cb(op_id, utf8 != NULL ? utf8 : "[]", "");
		}
	}];
	return 1;
}

static NSHTTPCookie *vulpi_darwin_build_cookie(const char *name, const char *value,
    const char *domain, const char *path, int http_only, int secure,
    const char *same_site, long long expires) {
	if (name == NULL || domain == NULL) return nil;
	NSMutableDictionary *props = [NSMutableDictionary dictionary];
	props[NSHTTPCookieName] = [NSString stringWithUTF8String:name];
	props[NSHTTPCookieValue] = value != nil ? [NSString stringWithUTF8String:value] : @"";
	props[NSHTTPCookieDomain] = [NSString stringWithUTF8String:domain];
	props[NSHTTPCookiePath] = (path != NULL && path[0] != '\0')
	    ? [NSString stringWithUTF8String:path] : @"/";
	if (secure) props[NSHTTPCookieSecure] = @"TRUE";
	if (http_only) props[@"HttpOnly"] = @"TRUE";
	if (expires > 0) {
		props[NSHTTPCookieExpires] = [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)expires];
	}
	if (@available(macOS 10.15, *)) {
		if (same_site != NULL) {
			if (strcasecmp(same_site, "strict") == 0) {
				props[NSHTTPCookieSameSitePolicy] = NSHTTPCookieSameSiteStrict;
			} else if (strcasecmp(same_site, "lax") == 0) {
				props[NSHTTPCookieSameSitePolicy] = NSHTTPCookieSameSiteLax;
			}
		}
	}
	return [NSHTTPCookie cookieWithProperties:props];
}

int vulpi_darwin_cookie_set(void *handle_ptr, const char *name, const char *value,
    const char *domain, const char *path, int http_only, int secure,
    const char *same_site, long long expires, unsigned long long op_id, VulpiDarwinVoidCallback cb) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->webView == nil || cb == NULL) return 0;
	WKHTTPCookieStore *store = handle->webView.configuration.websiteDataStore.httpCookieStore;
	if (store == nil) return 0;
	NSHTTPCookie *cookie = vulpi_darwin_build_cookie(name, value, domain, path, http_only, secure, same_site, expires);
	if (cookie == nil) return 0;
	[store setCookie:cookie completionHandler:^{
		cb(op_id, "");
	}];
	return 1;
}

int vulpi_darwin_cookie_delete(void *handle_ptr, const char *name, const char *value,
    const char *domain, const char *path, int http_only, int secure,
    const char *same_site, long long expires, unsigned long long op_id, VulpiDarwinVoidCallback cb) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->webView == nil || cb == NULL) return 0;
	WKHTTPCookieStore *store = handle->webView.configuration.websiteDataStore.httpCookieStore;
	if (store == nil) return 0;
	NSHTTPCookie *cookie = vulpi_darwin_build_cookie(name, value, domain, path, http_only, secure, same_site, expires);
	if (cookie == nil) return 0;
	[store deleteCookie:cookie completionHandler:^{
		cb(op_id, "");
	}];
	return 1;
}

int vulpi_darwin_clear_browsing_data(void *handle_ptr, unsigned long long op_id, VulpiDarwinVoidCallback cb) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->webView == nil || cb == NULL) return 0;
	WKWebsiteDataStore *ds = handle->webView.configuration.websiteDataStore;
	if (ds == nil) return 0;
	[ds removeDataOfTypes:[WKWebsiteDataStore allWebsiteDataTypes]
	        modifiedSince:[NSDate distantPast]
	    completionHandler:^{
		cb(op_id, "");
	}];
	return 1;
}

// --- #269: Child WebView Embedded Inside Host NSWindow ---

typedef struct VulpiDarwinChildHandle {
	NSWindow *hostWindow;
	VulpiWKWebView *webView;
	VulpiDarwinBridgeHandler *handler;
	VulpiDarwinSchemeHandler *schemeHandler;
	NSString *handlerName;
	int closed;
} VulpiDarwinChildHandle;

static NSRect vulpi_darwin_child_frame(NSWindow *win, double x, double y, double w, double h) {
	CGFloat ch = (win != nil && win.contentView != nil) ? win.contentView.bounds.size.height : (CGFloat)(y + h);
	CGFloat flippedY = ch - (CGFloat)y - (CGFloat)h;
	return NSMakeRect((CGFloat)x, flippedY, w > 1.0 ? (CGFloat)w : 1.0, h > 1.0 ? (CGFloat)h : 1.0);
}

void *vulpi_darwin_child_create(void *parent_handle_ptr, double x, double y, double w, double h,
    int visible, int focused, int transparent, int has_bg, int bg_r, int bg_g, int bg_b, int bg_a,
    int incognito, const char *data_dir, const char *data_store_id, const char *proxy_url,
    const char *user_agent, double zoom, int zoom_hotkeys,
    const char *bridge_script, const char *handler_name, const char *custom_schemes_csv,
    int debug, int max_payload_bytes,
    VulpiDarwinMessageCallback callback, VulpiDarwinSchemeCallback scheme_cb, void *ctx) {
	VulpiDarwinHandle *parent = (VulpiDarwinHandle *)parent_handle_ptr;
	if (parent == NULL || parent->closed || parent->window == nil || parent->window.contentView == nil) {
		return NULL;
	}
	VulpiDarwinChildHandle *ch = (VulpiDarwinChildHandle *)calloc(1, sizeof(VulpiDarwinChildHandle));
	if (ch == NULL) return NULL;
	ch->hostWindow = parent->window;

	WKWebViewConfiguration *config = [[WKWebViewConfiguration alloc] init];
	if (incognito) {
		config.websiteDataStore = [WKWebsiteDataStore nonPersistentDataStore];
	} else {
		const char *sk = (data_store_id != NULL && data_store_id[0] != '\0') ? data_store_id : data_dir;
		if (sk != NULL && sk[0] != '\0') {
			SEL storeSel = NSSelectorFromString(@"dataStoreForIdentifier:");
			Class storeCls = [WKWebsiteDataStore class];
			if ([storeCls respondsToSelector:storeSel]) {
				@try {
					NSUUID *uuid = vulpi_darwin_uuid_for_string(sk);
					WKWebsiteDataStore *store = [storeCls performSelector:storeSel withObject:uuid];
					if (store != nil) config.websiteDataStore = store;
				} @catch (NSException *ex) { (void)ex; }
			}
		}
	}
#if defined(__MAC_14_0) && __MAC_OS_X_VERSION_MAX_ALLOWED >= __MAC_14_0
	if (proxy_url != NULL && proxy_url[0] != '\0') {
		if (@available(macOS 14.0, *)) {
			NSString *pstr = [NSString stringWithUTF8String:proxy_url];
			NSURL *purl = pstr != nil ? [NSURL URLWithString:pstr] : nil;
			if (purl != nil && purl.host != nil && [purl.host length] > 0) {
				NSString *scheme = purl.scheme != nil ? [purl.scheme lowercaseString] : @"http";
				int portNum = purl.port != nil ? [purl.port intValue]
				    : ([scheme isEqualToString:@"https"] ? 443 : ([scheme hasPrefix:@"socks"] ? 1080 : 8080));
				char portBuf[16];
				snprintf(portBuf, sizeof portBuf, "%d", portNum);
				nw_endpoint_t ep = nw_endpoint_create_host([purl.host UTF8String], portBuf);
				if (ep != nil) {
					nw_proxy_config_t pcfg = [scheme hasPrefix:@"socks"]
					    ? nw_proxy_config_create_socksv5(ep)
					    : nw_proxy_config_create_http_connect(ep, nil);
					if (pcfg != nil && config.websiteDataStore != nil &&
					    [config.websiteDataStore respondsToSelector:@selector(setProxyConfigurations:)]) {
						config.websiteDataStore.proxyConfigurations = @[(id)pcfg];
					}
					if (pcfg != nil) [pcfg release];
					[ep release];
				}
			}
		}
	}
#else
	(void)proxy_url;
#endif
	WKUserContentController *ucc = [[WKUserContentController alloc] init];
	config.userContentController = ucc;

	VulpiDarwinBridgeHandler *handler = [[VulpiDarwinBridgeHandler alloc] init];
	handler.callback = callback;
	handler.ctx = ctx;
	handler.maxPayloadBytes = max_payload_bytes;
	ch->handler = handler;
	NSString *hname = (handler_name != NULL && handler_name[0] != '\0')
	    ? [NSString stringWithUTF8String:handler_name] : @"vulpi";
	ch->handlerName = [hname retain];
	[ucc addScriptMessageHandlerWithReply:handler contentWorld:[WKContentWorld pageWorld] name:hname];

	if (scheme_cb != NULL) {
		VulpiDarwinSchemeHandler *sh = [[VulpiDarwinSchemeHandler alloc] init];
		sh.schemeCallback = scheme_cb;
		sh.ctx = ctx;
		ch->schemeHandler = sh;
		NSString *csv = (custom_schemes_csv != NULL && custom_schemes_csv[0] != '\0')
		    ? [NSString stringWithUTF8String:custom_schemes_csv] : @"vulpi";
		NSArray<NSString *> *parts = [csv componentsSeparatedByString:@","];
		NSMutableSet<NSString *> *seen = [NSMutableSet set];
		for (NSString *rawScheme in parts) {
			NSString *s = [[rawScheme stringByTrimmingCharactersInSet:
			    [NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
			if ([s length] == 0 || [seen containsObject:s]) continue;
			[seen addObject:s];
			[config setURLSchemeHandler:sh forURLScheme:s];
		}
		if (![seen containsObject:@"vulpi"]) {
			[config setURLSchemeHandler:sh forURLScheme:@"vulpi"];
		}
	}
	if (bridge_script != NULL && bridge_script[0] != '\0') {
		NSString *src = [NSString stringWithUTF8String:bridge_script];
		if (src != nil) {
			WKUserScript *us = [[WKUserScript alloc]
			    initWithSource:src
			     injectionTime:WKUserScriptInjectionTimeAtDocumentStart
			  forMainFrameOnly:YES];
			[ucc addUserScript:us];
			[us release];
		}
	}
	[ucc release];

#ifndef VULPI_RELEASE
	if (debug) {
		@try { [config.preferences setValue:@YES forKey:@"developerExtrasEnabled"]; }
		@catch (NSException *ex) { (void)ex; }
	}
#else
	(void)debug;
#endif
	NSRect frame = vulpi_darwin_child_frame(parent->window, x, y, w, h);
	VulpiWKWebView *wv = [[VulpiWKWebView alloc] initWithFrame:frame configuration:config];
	[config release];
	if (wv == nil) {
		if (ch->schemeHandler != nil) [ch->schemeHandler release];
		if (ch->handlerName != nil) [ch->handlerName release];
		[handler release];
		free(ch);
		return NULL;
	}
	ch->webView = wv;
	wv.vulpiZoomHotkeysEnabled = zoom_hotkeys ? 1 : 0;
	if (user_agent != NULL && user_agent[0] != '\0') {
		NSString *ua = [NSString stringWithUTF8String:user_agent];
		if (ua != nil) wv.customUserAgent = ua;
	}
	if (zoom > 0.0) {
		if (@available(macOS 11.0, *)) wv.pageZoom = (CGFloat)zoom;
	}
	if (transparent) {
		@try { [wv setValue:@NO forKey:@"drawsBackground"]; }
		@catch (NSException *ex) { (void)ex; }
	} else if (has_bg) {
		@try {
			if (@available(macOS 12.0, *)) {
				wv.underPageBackgroundColor = [NSColor colorWithSRGBRed:bg_r / 255.0
				    green:bg_g / 255.0 blue:bg_b / 255.0 alpha:bg_a / 255.0];
			}
		} @catch (NSException *ex) { (void)ex; }
	}
	wv.hidden = visible ? NO : YES;
	[parent->window.contentView addSubview:wv];
	if (focused) {
		[parent->window makeFirstResponder:wv];
	}
	return (void *)ch;
}

void vulpi_darwin_child_add_init_script(void *child_ptr, const char *source, int for_all_frames) {
	VulpiDarwinChildHandle *ch = (VulpiDarwinChildHandle *)child_ptr;
	if (ch == NULL || ch->closed || ch->webView == nil || source == NULL || source[0] == '\0') return;
	WKUserContentController *ucc = ch->webView.configuration.userContentController;
	if (ucc == nil) return;
	NSString *src = [NSString stringWithUTF8String:source];
	if (src == nil) return;
	WKUserScript *us = [[WKUserScript alloc]
	    initWithSource:src
	     injectionTime:WKUserScriptInjectionTimeAtDocumentStart
	  forMainFrameOnly:(for_all_frames ? NO : YES)];
	if (us != nil) {
		[ucc addUserScript:us];
		[us release];
	}
}

void vulpi_darwin_child_navigate(void *child_ptr, const char *url) {
	VulpiDarwinChildHandle *ch = (VulpiDarwinChildHandle *)child_ptr;
	if (ch == NULL || ch->closed || ch->webView == nil || url == NULL) return;
	NSString *u = [NSString stringWithUTF8String:url];
	NSURL *nsu = u != nil ? [NSURL URLWithString:u] : nil;
	if (nsu != nil) {
		[ch->webView loadRequest:[NSURLRequest requestWithURL:nsu]];
	}
}

void vulpi_darwin_child_eval(void *child_ptr, const char *script) {
	VulpiDarwinChildHandle *ch = (VulpiDarwinChildHandle *)child_ptr;
	if (ch == NULL || ch->closed || ch->webView == nil || script == NULL) return;
	NSString *s = [NSString stringWithUTF8String:script];
	if (s != nil) {
		[ch->webView evaluateJavaScript:s completionHandler:nil]; // DevSkim: ignore DS165746 (host-initiated eval API)
	}
}

void vulpi_darwin_child_set_bounds(void *child_ptr, double x, double y, double w, double h) {
	VulpiDarwinChildHandle *ch = (VulpiDarwinChildHandle *)child_ptr;
	if (ch == NULL || ch->closed || ch->webView == nil) return;
	ch->webView.frame = vulpi_darwin_child_frame(ch->hostWindow, x, y, w, h);
}

void vulpi_darwin_child_focus(void *child_ptr) {
	VulpiDarwinChildHandle *ch = (VulpiDarwinChildHandle *)child_ptr;
	if (ch == NULL || ch->closed || ch->webView == nil || ch->hostWindow == nil) return;
	[ch->hostWindow makeFirstResponder:ch->webView];
}

int vulpi_darwin_child_is_focused(void *child_ptr) {
	VulpiDarwinChildHandle *ch = (VulpiDarwinChildHandle *)child_ptr;
	if (ch == NULL || ch->closed || ch->webView == nil || ch->hostWindow == nil) return 0;
	NSResponder *fr = ch->hostWindow.firstResponder;
	if (fr == ch->webView) return 1;
	if ([fr isKindOfClass:[NSView class]] && [(NSView *)fr isDescendantOf:ch->webView]) return 1;
	return 0;
}

void vulpi_darwin_child_set_visible(void *child_ptr, int visible) {
	VulpiDarwinChildHandle *ch = (VulpiDarwinChildHandle *)child_ptr;
	if (ch == NULL || ch->closed || ch->webView == nil) return;
	ch->webView.hidden = visible ? NO : YES;
}

void vulpi_darwin_child_set_zoom(void *child_ptr, double factor) {
	VulpiDarwinChildHandle *ch = (VulpiDarwinChildHandle *)child_ptr;
	if (ch == NULL || ch->closed || ch->webView == nil) return;
	if (@available(macOS 11.0, *)) ch->webView.pageZoom = (CGFloat)factor;
}

double vulpi_darwin_child_get_zoom(void *child_ptr) {
	VulpiDarwinChildHandle *ch = (VulpiDarwinChildHandle *)child_ptr;
	if (ch == NULL || ch->closed || ch->webView == nil) return 1.0;
	if (@available(macOS 11.0, *)) return (double)ch->webView.pageZoom;
	return 1.0;
}

void vulpi_darwin_child_set_background_color(void *child_ptr, int r, int g, int b, int a) {
	VulpiDarwinChildHandle *ch = (VulpiDarwinChildHandle *)child_ptr;
	if (ch == NULL || ch->closed || ch->webView == nil) return;
	@try {
		if (@available(macOS 12.0, *)) {
			ch->webView.underPageBackgroundColor = [NSColor colorWithSRGBRed:r / 255.0
			    green:g / 255.0 blue:b / 255.0 alpha:a / 255.0];
		}
	} @catch (NSException *ex) { (void)ex; }
}

void vulpi_darwin_child_destroy(void *child_ptr) {
	VulpiDarwinChildHandle *ch = (VulpiDarwinChildHandle *)child_ptr;
	if (ch == NULL || ch->closed) return;
	ch->closed = 1;
	if (ch->webView != nil) {
		if (ch->handlerName != nil && ch->webView.configuration.userContentController != nil) {
			[ch->webView.configuration.userContentController
			    removeScriptMessageHandlerForName:ch->handlerName
			                         contentWorld:[WKContentWorld pageWorld]];
		}
		[ch->webView removeFromSuperview];
		[ch->webView release];
		ch->webView = nil;
	}
	if (ch->schemeHandler != nil) { [ch->schemeHandler release]; ch->schemeHandler = nil; }
	if (ch->handlerName != nil) { [ch->handlerName release]; ch->handlerName = nil; }
	if (ch->handler != nil) { [ch->handler release]; ch->handler = nil; }
	free(ch);
}

void vulpi_darwin_focus_primary_webview(void *handle_ptr) {
	VulpiDarwinHandle *handle = (VulpiDarwinHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->window == nil || handle->webView == nil) return;
	[handle->window makeFirstResponder:handle->webView];
}
