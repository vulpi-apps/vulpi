// iOS UIKit + WKWebView shim for vulpi.webview (real Objective-C).
//
// Textually included by webview_ios.c.v into V's generated translation
// unit on iOS only, compiled with `-x objective-c` (manual retain/release,
// ARC disabled, matching webview_darwin_shim.m).
//
// Plain-C ABI (`vulpi_ios_*`) for V; UIKit/WebKit objects stay inside this
// file. Callback parameter types match V 0.5.3's emitted C types (`int64_t`,
// `uint64_t`, `char *`) 1:1 to satisfy `-Wincompatible-function-pointer-types`.

#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <Foundation/Foundation.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define VULPI_IOS_LOG(fmt, ...) do { fprintf(stderr, fmt, ##__VA_ARGS__); fflush(stderr); } while (0) // DevSkim: ignore DS154189

// V's iOS builtin logger (`@VEXEROOT/thirdparty/ios/ios.m`).
void WrappedNSLog(const char *const_format, ...);

void vulpi_ios_close(void *handle_ptr);
void vulpi_ios_destroy(void *handle_ptr);

typedef void *(*VulpiIosMessageCallback)(void *ctx, char *text, uint64_t text_len,
    char *origin, int64_t is_main_frame);
typedef void (*VulpiIosSchemeCallback)(void *ctx, void *task_ptr, char *uri,
    char *method, char *range_hdr);
typedef int64_t (*VulpiIosNavCallback)(void *ctx, char *url, int64_t is_main_frame);
typedef void (*VulpiIosEvalCallback)(uint64_t eval_id, char *result, char *err_msg);
typedef void (*VulpiIosDispatchFn)(void *data);
typedef void (*VulpiIosFilterReadyCallback)(void *user_data, int64_t ok);
typedef void (*VulpiIosLifecycleCallback)(void *ctx, int64_t event_code);

typedef struct VulpiIosHandle VulpiIosHandle;

@interface VulpiIosPendingRule : NSObject
@property(nonatomic, copy) NSString *identifier;
@property(nonatomic, copy) NSString *rulesJson;
@property(nonatomic, assign) VulpiIosFilterReadyCallback cb;
@property(nonatomic, assign) void *userData;
@end

@implementation VulpiIosPendingRule
- (void)dealloc {
	[_identifier release];
	[_rulesJson release];
	[super dealloc];
}
@end

@interface VulpiIosBridgeHandler : NSObject <WKScriptMessageHandlerWithReply>
@property(nonatomic, assign) VulpiIosMessageCallback callback;
@property(nonatomic, assign) void *ctx;
@property(nonatomic, assign) int maxPayloadBytes;
@end

@interface VulpiIosSchemeHandler : NSObject <WKURLSchemeHandler>
@property(nonatomic, assign) VulpiIosSchemeCallback schemeCallback;
@property(nonatomic, assign) void *ctx;
@end

@interface VulpiIosNavDelegate : NSObject <WKNavigationDelegate, WKUIDelegate>
@property(nonatomic, assign) VulpiIosNavCallback navCallback;
@property(nonatomic, assign) void *ctx;
@end

@interface VulpiIosViewController : UIViewController
@property(nonatomic, retain) WKWebView *webView;
@end

@interface VulpiIosAppDelegate : UIResponder <UIApplicationDelegate>
@property(nonatomic, retain) UIWindow *window;
@end

struct VulpiIosHandle {
	UIWindow *window;
	VulpiIosViewController *viewController;
	WKWebView *webView;
	VulpiIosBridgeHandler *handler;
	VulpiIosSchemeHandler *schemeHandler;
	VulpiIosNavDelegate *navDelegate;
	NSString *title;
	NSString *bridgeScript;
	NSString *handlerName;
	NSString *customSchemesCsv;
	NSString *pendingUrl;
	NSString *pendingHtml;
	NSMutableArray<VulpiIosPendingRule *> *pendingRules;
	VulpiIosMessageCallback msgCallback;
	VulpiIosSchemeCallback schemeCallback;
	VulpiIosNavCallback navCallback;
	void *ctx;
	int debug;
	int allowSubframes;
	int automation;
	int disablePreconnect;
	int disableWebrtc;
	int maxPayloadBytes;
	int pendingRuleCount;
	int closed;
};

static VulpiIosHandle *g_ios_primary_handle = NULL;
static int g_ios_launched = 0;
static VulpiIosLifecycleCallback g_ios_lifecycle_cb = NULL;
static void *g_ios_lifecycle_ctx = NULL;
static NSLock *g_ios_active_tasks_lock = nil;
static NSHashTable *g_ios_active_tasks = nil;
static NSMutableSet<NSValue *> *g_ios_alive_handles = nil;

static void vulpi_ios_register_handle(VulpiIosHandle *handle) {
	if (handle == NULL) return;
	if (g_ios_alive_handles == nil) {
		g_ios_alive_handles = [[NSMutableSet alloc] init];
	}
	[g_ios_alive_handles addObject:[NSValue valueWithPointer:handle]];
}

static void vulpi_ios_unregister_handle(VulpiIosHandle *handle) {
	if (handle == NULL || g_ios_alive_handles == nil) return;
	[g_ios_alive_handles removeObject:[NSValue valueWithPointer:handle]];
}

static BOOL vulpi_ios_is_handle_alive(VulpiIosHandle *handle) {
	if (handle == NULL || g_ios_alive_handles == nil) return NO;
	return [g_ios_alive_handles containsObject:[NSValue valueWithPointer:handle]];
}

static void vulpi_ios_ensure_task_tracker(void) {
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		g_ios_active_tasks_lock = [[NSLock alloc] init];
		g_ios_active_tasks = [[NSHashTable hashTableWithOptions:
		    NSPointerFunctionsOpaqueMemory | NSPointerFunctionsObjectPointerPersonality] retain];
	});
}

static void vulpi_ios_track_task(id<WKURLSchemeTask> task) {
	if (task == nil) return;
	vulpi_ios_ensure_task_tracker();
	[g_ios_active_tasks_lock lock];
	[g_ios_active_tasks addObject:task];
	[g_ios_active_tasks_lock unlock];
}

static BOOL vulpi_ios_is_task_active(id<WKURLSchemeTask> task) {
	if (task == nil) return NO;
	vulpi_ios_ensure_task_tracker();
	[g_ios_active_tasks_lock lock];
	BOOL active = [g_ios_active_tasks containsObject:task];
	[g_ios_active_tasks_lock unlock];
	return active;
}

static void vulpi_ios_finish_task(id<WKURLSchemeTask> task) {
	if (task == nil) return;
	vulpi_ios_ensure_task_tracker();
	[g_ios_active_tasks_lock lock];
	[g_ios_active_tasks removeObject:task];
	[g_ios_active_tasks_lock unlock];
}

static void vulpi_ios_attach_webview_to_window(VulpiIosHandle *handle, UIWindow *win);

void vulpi_ios_free_cstr(char *p) {
	if (p != NULL) {
		free(p);
	}
}

void vulpi_ios_set_lifecycle_callback(VulpiIosLifecycleCallback cb, void *ctx) {
	g_ios_lifecycle_cb = cb;
	g_ios_lifecycle_ctx = ctx;
}

static void vulpi_ios_emit_lifecycle(int64_t code) {
	if (g_ios_lifecycle_cb != NULL) {
		g_ios_lifecycle_cb(g_ios_lifecycle_ctx, code);
	}
}

// Include status byte '+' / '-' synchronously without retaining V memory.
void *vulpi_ios_reply_string(int ok, const char *bytes, uint64_t length) {
	if (length > INT32_MAX || (length && !bytes)) {
		return @"-vulpi: invalid reply length";
	}
	char small[256];
	char *data = length < sizeof(small) ? small : (char *)calloc((size_t)length + 1, 1);
	if (data == NULL) {
		return @"-vulpi: reply allocation failed";
	}
	data[0] = ok ? '+' : '-';
	for (uint64_t i = 0; i < length; ++i) {
		data[i + 1] = bytes[i];
	}
	NSString *reply = nil;
	if (data == small) {
		reply = [[[NSString alloc] initWithBytes:data
		                                  length:(NSUInteger)(length + 1)
		                                encoding:NSUTF8StringEncoding] autorelease];
	} else {
		reply = [[[NSString alloc] initWithBytesNoCopy:data
		                                        length:(NSUInteger)(length + 1)
		                                      encoding:NSUTF8StringEncoding
		                                  freeWhenDone:YES] autorelease];
	}
	return reply != nil ? reply : @"-vulpi: invalid UTF-8 reply";
}

@implementation VulpiIosBridgeHandler
- (NSString *)dispatchMessage:(WKScriptMessage *)message {
	NSString *bodyStr = (NSString *)message.body;
	if (![bodyStr isKindOfClass:[NSString class]]) {
		return nil;
	}
	if (self.callback == NULL || self.ctx == NULL) {
		return nil;
	}
	NSUInteger byteCount = [bodyStr lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
	if (self.maxPayloadBytes > 0 && byteCount > (NSUInteger)self.maxPayloadBytes) {
		return nil;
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
	int64_t isMainFrame = (frameInfo != nil && frameInfo.isMainFrame) ? 1 : 0;
	const char *originUtf8 = [originStr UTF8String];
	return (NSString *)self.callback(self.ctx, (char *)utf8, (uint64_t)byteCount,
	    (char *)(originUtf8 != NULL ? originUtf8 : ""), isMainFrame);
}

- (void)userContentController:(WKUserContentController *)controller
       didReceiveScriptMessage:(WKScriptMessage *)message
                  replyHandler:(void (^)(id, NSString *))replyHandler {
	(void)controller;
	replyHandler([self dispatchMessage:message], nil);
}
@end

@implementation VulpiIosSchemeHandler
- (void)webView:(WKWebView *)webView startURLSchemeTask:(id<WKURLSchemeTask>)urlSchemeTask {
	(void)webView;
	if (self.schemeCallback == NULL) {
		NSError *err = [NSError errorWithDomain:@"vulpi.protocol"
		                                   code:500
		                               userInfo:@{NSLocalizedDescriptionKey: @"scheme handler not configured"}];
		[urlSchemeTask didFailWithError:err];
		return;
	}
	vulpi_ios_track_task(urlSchemeTask);
	NSString *uri = urlSchemeTask.request.URL.absoluteString;
	NSString *method = urlSchemeTask.request.HTTPMethod != nil
	    ? urlSchemeTask.request.HTTPMethod
	    : @"GET";
	NSString *rangeHdr = [urlSchemeTask.request valueForHTTPHeaderField:@"Range"];
	const char *uriUtf8 = uri != nil ? [uri UTF8String] : "";
	const char *methodUtf8 = [method UTF8String];
	const char *rangeUtf8 = rangeHdr != nil ? [rangeHdr UTF8String] : "";
	VULPI_IOS_LOG("[vulpi-ios] startURLSchemeTask: %s %s\n",
	    methodUtf8 != NULL ? methodUtf8 : "GET",
	    uriUtf8 != NULL ? uriUtf8 : "");
	self.schemeCallback(self.ctx, (void *)urlSchemeTask,
	    (char *)(uriUtf8 != NULL ? uriUtf8 : ""),
	    (char *)(methodUtf8 != NULL ? methodUtf8 : "GET"),
	    (char *)(rangeUtf8 != NULL ? rangeUtf8 : ""));
	vulpi_ios_finish_task(urlSchemeTask);
}

- (void)webView:(WKWebView *)webView stopURLSchemeTask:(id<WKURLSchemeTask>)urlSchemeTask {
	(void)webView;
	vulpi_ios_finish_task(urlSchemeTask);
}
@end

static int vulpi_ios_stream_range(id<WKURLSchemeTask> task, const char *path,
    uint64_t start, uint64_t end) {
	if (end < start || end > INT64_MAX) {
		return EINVAL;
	}
	int fd = open(path, O_RDONLY | O_CLOEXEC);
	if (fd < 0) {
		return errno;
	}
	int error = 0;
	while (start <= end) {
		if (!vulpi_ios_is_task_active(task)) {
			error = ECANCELED;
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
			if (!vulpi_ios_is_task_active(task)) {
				free(bytes);
				error = ECANCELED;
				break;
			}
			NSData *chunk = [NSData dataWithBytesNoCopy:bytes length:(NSUInteger)n freeWhenDone:YES];
			[task didReceiveData:chunk];
			start += (uint64_t)n;
		}
	}
	close(fd);
	return error;
}

@implementation VulpiIosNavDelegate
- (void)webView:(WKWebView *)webView
    decidePolicyForNavigationAction:(WKNavigationAction *)navigationAction
                    decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
	(void)webView;
	if (self.navCallback == NULL) {
		decisionHandler(WKNavigationActionPolicyAllow);
		return;
	}
	NSString *url = navigationAction.request.URL.absoluteString;
	const char *utf8 = url != nil ? [url UTF8String] : "";
	BOOL isMain = (navigationAction.targetFrame != nil && navigationAction.targetFrame.isMainFrame);
	int64_t allowed = self.navCallback(self.ctx, (char *)(utf8 != NULL ? utf8 : ""),
	    isMain ? 1 : 0);
	decisionHandler(allowed ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (WKWebView *)webView:(WKWebView *)webView
    createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration
               forNavigationAction:(WKNavigationAction *)navigationAction
                    windowFeatures:(WKWindowFeatures *)windowFeatures {
	(void)configuration;
	(void)windowFeatures;
	if (self.navCallback != NULL) {
		NSString *url = navigationAction.request.URL.absoluteString;
		const char *utf8 = url != nil ? [url UTF8String] : "";
		int64_t allowed = self.navCallback(self.ctx, (char *)(utf8 != NULL ? utf8 : ""), 0);
		if (allowed && navigationAction.request != nil) {
			[webView loadRequest:navigationAction.request];
		}
	}
	return nil;
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
	(void)navigation;
	NSString *url = webView.URL.absoluteString;
	VULPI_IOS_LOG("[vulpi-ios] didFinishNavigation: %s\n",
	    url != nil && url.UTF8String != NULL ? url.UTF8String : "");
}

- (void)webView:(WKWebView *)webView
    didFailProvisionalNavigation:(WKNavigation *)navigation
                       withError:(NSError *)error {
	(void)navigation;
	NSString *url = webView.URL.absoluteString;
	NSString *desc = error != nil ? error.localizedDescription : @"unknown error";
	VULPI_IOS_LOG("[vulpi-ios] didFailProvisionalNavigation: %s err=%s\n",
	    url != nil && url.UTF8String != NULL ? url.UTF8String : "",
	    desc != nil && desc.UTF8String != NULL ? desc.UTF8String : "");
}

- (void)webView:(WKWebView *)webView
    didFailNavigation:(WKNavigation *)navigation
            withError:(NSError *)error {
	(void)navigation;
	NSString *url = webView.URL.absoluteString;
	NSString *desc = error != nil ? error.localizedDescription : @"unknown error";
	VULPI_IOS_LOG("[vulpi-ios] didFailNavigation: %s err=%s\n",
	    url != nil && url.UTF8String != NULL ? url.UTF8String : "",
	    desc != nil && desc.UTF8String != NULL ? desc.UTF8String : "");
}
@end

@implementation VulpiIosViewController
- (void)viewDidLoad {
	[super viewDidLoad];
	self.view.backgroundColor = [UIColor systemBackgroundColor];
	if (self.webView != nil && self.webView.superview != self.view) {
		self.webView.frame = self.view.bounds;
		self.webView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
		[self.view addSubview:self.webView];
	}
}

- (void)dealloc {
	[_webView release];
	[super dealloc];
}
@end

static void vulpi_ios_harden_preferences(WKWebViewConfiguration *config,
    int disable_preconnect, int disable_webrtc) {
	if (config == nil || config.preferences == nil) {
		return;
	}
	@try {
		if (disable_webrtc) {
			SEL sel = NSSelectorFromString(@"_setPeerConnectionEnabled:");
			if ([config.preferences respondsToSelector:sel]) {
				NSMethodSignature *sig = [config.preferences methodSignatureForSelector:sel];
				if (sig != nil) {
					NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
					[inv setTarget:config.preferences];
					[inv setSelector:sel];
					BOOL val = NO;
					[inv setArgument:&val atIndex:2];
					[inv invoke];
				}
			}
		}
		(void)disable_preconnect;
	} @catch (NSException *ex) {
		(void)ex;
	}
}

static void vulpi_ios_load_pending_content(VulpiIosHandle *handle) {
	if (handle == NULL || !vulpi_ios_is_handle_alive(handle) || handle->closed
	    || handle->webView == nil || handle->pendingRuleCount > 0) {
		return;
	}
	if (handle->pendingUrl != nil && [handle->pendingUrl length] > 0) {
		NSURL *nsUrl = [NSURL URLWithString:handle->pendingUrl];
		if (nsUrl != nil) {
			VULPI_IOS_LOG("[vulpi-ios] loadRequest: %s\n",
			    handle->pendingUrl.UTF8String != NULL ? handle->pendingUrl.UTF8String : "");
			[handle->webView loadRequest:[NSURLRequest requestWithURL:nsUrl]];
		}
	} else if (handle->pendingHtml != nil) {
		NSURL *baseUrl = [NSURL URLWithString:@"vulpi://app/"];
		VULPI_IOS_LOG("[vulpi-ios] loadHTMLString\n");
		[handle->webView loadHTMLString:handle->pendingHtml baseURL:baseUrl];
	}
}

static void vulpi_ios_compile_rule_on_handle(VulpiIosHandle *handle, NSString *identifier,
    NSString *rulesJson, VulpiIosFilterReadyCallback cb, void *user_data) {
	if (handle == NULL || handle->webView == nil || identifier == nil || rulesJson == nil) {
		if (cb != NULL) cb(user_data, 0);
		if (handle != NULL && vulpi_ios_is_handle_alive(handle) && handle->pendingRuleCount > 0) {
			handle->pendingRuleCount--;
			if (handle->pendingRuleCount == 0) {
				vulpi_ios_load_pending_content(handle);
			}
		}
		return;
	}
	WKWebView *webView = handle->webView;
	[[WKContentRuleListStore defaultStore]
	    compileContentRuleListForIdentifier:identifier
	                 encodedContentRuleList:rulesJson
	                      completionHandler:^(WKContentRuleList *ruleList, NSError *error) {
		dispatch_async(dispatch_get_main_queue(), ^{
			int64_t ok = 0;
			if (error == nil && ruleList != nil && webView != nil) {
				[webView.configuration.userContentController addContentRuleList:ruleList];
				ok = 1;
			}
			if (cb != NULL) {
				cb(user_data, ok);
			}
			if (vulpi_ios_is_handle_alive(handle) && handle->pendingRuleCount > 0) {
				handle->pendingRuleCount--;
				if (handle->pendingRuleCount == 0) {
					vulpi_ios_load_pending_content(handle);
				}
			}
		});
	}];
}

static void vulpi_ios_attach_webview_to_window(VulpiIosHandle *handle, UIWindow *win) {
	if (handle == NULL || handle->closed || win == nil) {
		return;
	}
	if (handle->webView != nil) {
		return;
	}
	WKWebViewConfiguration *config = [[WKWebViewConfiguration alloc] init];
	WKUserContentController *controller = [[WKUserContentController alloc] init];
	config.userContentController = controller;
	[controller release];

	VulpiIosBridgeHandler *handler = [[VulpiIosBridgeHandler alloc] init];
	handler.callback = handle->msgCallback;
	handler.ctx = handle->ctx;
	handler.maxPayloadBytes = handle->maxPayloadBytes;
	handle->handler = handler;
	NSString *name = handle->handlerName != nil ? handle->handlerName : @"vulpi";
	[config.userContentController addScriptMessageHandlerWithReply:handler
	                                                  contentWorld:[WKContentWorld pageWorld]
	                                                          name:name];

	if (handle->schemeCallback != NULL) {
		VulpiIosSchemeHandler *schemeHandler = [[VulpiIosSchemeHandler alloc] init];
		schemeHandler.schemeCallback = handle->schemeCallback;
		schemeHandler.ctx = handle->ctx;
		handle->schemeHandler = schemeHandler;
		NSString *csv = (handle->customSchemesCsv != nil && [handle->customSchemesCsv length] > 0)
		    ? handle->customSchemesCsv
		    : @"vulpi";
		NSArray<NSString *> *parts = [csv componentsSeparatedByString:@","];
		NSMutableSet<NSString *> *seen = [NSMutableSet set];
		for (NSString *rawScheme in parts) {
			NSString *s = [[rawScheme stringByTrimmingCharactersInSet:
			    [NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
			if ([s length] == 0 || [seen containsObject:s]) {
				continue;
			}
			[seen addObject:s];
			[config setURLSchemeHandler:schemeHandler forURLScheme:s];
		}
		if (![seen containsObject:@"vulpi"]) {
			[config setURLSchemeHandler:schemeHandler forURLScheme:@"vulpi"];
		}
	}

	if (handle->bridgeScript != nil && [handle->bridgeScript length] > 0) {
		WKUserScript *script = [[WKUserScript alloc]
		    initWithSource:handle->bridgeScript
		     injectionTime:WKUserScriptInjectionTimeAtDocumentStart
		  forMainFrameOnly:(handle->allowSubframes ? NO : YES)];
		[config.userContentController addUserScript:script];
		[script release];
	}

	vulpi_ios_harden_preferences(config, handle->disablePreconnect, handle->disableWebrtc);

	CGRect bounds = win.bounds;
	WKWebView *webView = [[WKWebView alloc] initWithFrame:bounds configuration:config];
	[config release];
	handle->webView = webView;
	if (webView == nil) {
		return;
	}
	if ((handle->debug || handle->automation)
	    && [webView respondsToSelector:NSSelectorFromString(@"setInspectable:")]) {
		@try {
			[(id)webView setValue:@YES forKey:@"inspectable"];
		} @catch (NSException *ex) {
			(void)ex;
		}
	}

	VulpiIosNavDelegate *navDelegate = [[VulpiIosNavDelegate alloc] init];
	navDelegate.navCallback = handle->navCallback;
	navDelegate.ctx = handle->ctx;
	handle->navDelegate = navDelegate;
	webView.navigationDelegate = navDelegate;
	webView.UIDelegate = navDelegate;

	VulpiIosViewController *vc = [[VulpiIosViewController alloc] init];
	vc.title = handle->title != nil ? handle->title : @"Vulpi";
	vc.webView = webView;
	handle->viewController = vc;

	win.rootViewController = vc;
	[win makeKeyAndVisible];

	if (handle->pendingRules != nil && [handle->pendingRules count] > 0) {
		handle->pendingRuleCount += (int)[handle->pendingRules count];
		NSUInteger idx = 0;
		for (VulpiIosPendingRule *rule in handle->pendingRules) {
			NSString *ident = (rule.identifier != nil && [rule.identifier length] > 0)
			    ? rule.identifier
			    : [NSString stringWithFormat:@"vulpi-ios-rule-%lu", (unsigned long)idx];
			idx++;
			VulpiIosFilterReadyCallback rcb = rule.cb;
			void *rdata = rule.userData;
			rule.cb = NULL;
			rule.userData = NULL;
			vulpi_ios_compile_rule_on_handle(handle, ident, rule.rulesJson, rcb, rdata);
		}
	} else {
		vulpi_ios_load_pending_content(handle);
	}
}

@implementation VulpiIosAppDelegate
- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
	(void)launchOptions;
	g_ios_launched = 1;

	VULPI_IOS_LOG("[vulpi-ios] didFinishLaunchingWithOptions\n");

	UIWindow *win = nil;
	if (@available(iOS 13.0, *)) {
		if (application != nil) {
			for (UIScene *scene in application.connectedScenes) {
				if ([scene isKindOfClass:[UIWindowScene class]]) {
					win = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
					break;
				}
			}
		}
	}
	if (win == nil) {
		win = [[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
	}
	self.window = win;
	if (g_ios_primary_handle != NULL && !g_ios_primary_handle->closed) {
		g_ios_primary_handle->window = [win retain];
		vulpi_ios_attach_webview_to_window(g_ios_primary_handle, win);
	} else {
		UIViewController *vc = [[UIViewController alloc] init];
		win.rootViewController = vc;
		[vc release];
		[win makeKeyAndVisible];
	}
	[win release];
	vulpi_ios_emit_lifecycle(0);

	const char *headless_ms_env = getenv("VULPI_IOS_HEADLESS_EXIT_MS"); // DevSkim: ignore DS154189
	if (headless_ms_env != NULL && headless_ms_env[0] != '\0') {
		long ms = strtol(headless_ms_env, NULL, 10);
		if (ms > 0) {
			dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)ms * NSEC_PER_MSEC),
			    dispatch_get_main_queue(), ^{
				VULPI_IOS_LOG("[vulpi-ios] headless exit (%ld ms)\n", ms);
				if (g_ios_primary_handle != NULL) {
					vulpi_ios_destroy((void *)g_ios_primary_handle);
					g_ios_primary_handle = NULL;
				}
				fflush(stdout);
				fflush(stderr);
				exit(0);
			});
		}
	}
	return YES;
}

- (void)applicationWillEnterForeground:(UIApplication *)application {
	(void)application;
	vulpi_ios_emit_lifecycle(1);
}

- (void)applicationDidBecomeActive:(UIApplication *)application {
	(void)application;
	vulpi_ios_emit_lifecycle(2);
}

- (void)applicationWillResignActive:(UIApplication *)application {
	(void)application;
	vulpi_ios_emit_lifecycle(3);
}

- (void)applicationDidEnterBackground:(UIApplication *)application {
	(void)application;
	vulpi_ios_emit_lifecycle(4);
}

- (void)applicationWillTerminate:(UIApplication *)application {
	(void)application;
	vulpi_ios_emit_lifecycle(5);
}

- (void)applicationDidReceiveMemoryWarning:(UIApplication *)application {
	(void)application;
	vulpi_ios_emit_lifecycle(6);
}

- (void)dealloc {
	[_window release];
	[super dealloc];
}
@end

// ---------------------------------------------------------------------------
// Scheme response helpers
// ---------------------------------------------------------------------------

void *vulpi_ios_scheme_headers(const char *mime_type, const char *headers_block) {
	NSString *mimeStr = (mime_type != NULL && mime_type[0] != '\0')
	    ? [NSString stringWithUTF8String:mime_type]
	    : @"application/octet-stream";
	if (mimeStr == nil) {
		mimeStr = @"application/octet-stream";
	}
	NSMutableDictionary *headers = [NSMutableDictionary dictionary];
	headers[@"Content-Type"] = mimeStr;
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
	return headers;
}

void vulpi_ios_add_header(void *headers, const char *name, uint64_t name_len,
    const char *value, uint64_t value_len) {
	if (headers == NULL || name == NULL || value == NULL) {
		return;
	}
	NSString *key = [[NSString alloc] initWithBytes:name length:(NSUInteger)name_len encoding:NSUTF8StringEncoding];
	NSString *field = [[NSString alloc] initWithBytes:value length:(NSUInteger)value_len encoding:NSUTF8StringEncoding];
	if (key != nil && field != nil) {
		[(NSMutableDictionary *)headers setObject:field forKey:key];
	}
	[field release];
	[key release];
}

void vulpi_ios_scheme_reply(void *task_ptr, int64_t status, void *headers, const char *file_path,
    uint64_t range_start, uint64_t range_end, int64_t is_partial,
    const void *body, int64_t body_len) {
	(void)is_partial;
	if (task_ptr == NULL) {
		return;
	}
	id<WKURLSchemeTask> task = (id<WKURLSchemeTask>)task_ptr;
	if (!vulpi_ios_is_task_active(task)) {
		return;
	}
	NSURL *url = task.request.URL;
	if (url == nil) {
		url = [NSURL URLWithString:@"vulpi://app/"];
	}
	NSHTTPURLResponse *resp = [[NSHTTPURLResponse alloc]
	    initWithURL:url
	     statusCode:(NSInteger)status
	    HTTPVersion:@"HTTP/1.1"
	   headerFields:(NSDictionary *)headers];
	[task didReceiveResponse:resp];
	[resp release];

	if (file_path != NULL && file_path[0] != '\0') {
		int error = vulpi_ios_stream_range(task, file_path, range_start, range_end);
		if (error != 0) {
			if (error != ECANCELED && vulpi_ios_is_task_active(task)) {
				[task didFailWithError:[NSError errorWithDomain:NSPOSIXErrorDomain code:error userInfo:nil]];
			}
			return;
		}
	} else {
		if (!vulpi_ios_is_task_active(task)) {
			return;
		}
		NSData *data = (body != NULL && body_len > 0)
		    ? [NSData dataWithBytes:body length:(NSUInteger)body_len]
		    : [NSData data];
		[task didReceiveData:data];
	}
	if (vulpi_ios_is_task_active(task)) {
		[task didFinish];
	}
}

void vulpi_ios_scheme_fail(void *task_ptr, const char *err_msg) {
	if (task_ptr == NULL) {
		return;
	}
	id<WKURLSchemeTask> task = (id<WKURLSchemeTask>)task_ptr;
	if (!vulpi_ios_is_task_active(task)) {
		return;
	}
	NSString *msg = err_msg != NULL ? [NSString stringWithUTF8String:err_msg] : nil;
	if (msg == nil) {
		msg = @"protocol error";
	}
	NSError *err = [NSError errorWithDomain:@"vulpi.protocol"
	                                   code:400
	                               userInfo:@{NSLocalizedDescriptionKey: msg}];
	[task didFailWithError:err];
}

// ---------------------------------------------------------------------------
// Public C ABI for `webview_ios.c.v`
// ---------------------------------------------------------------------------

void *vulpi_ios_create(const char *title, const char *bridge_script,
    const char *handler_name, const char *custom_schemes_csv,
    int64_t debug, int64_t allow_subframes, int64_t automation,
    int64_t disable_preconnect, int64_t disable_webrtc, int64_t max_payload_bytes,
    VulpiIosMessageCallback callback, VulpiIosSchemeCallback scheme_cb,
    VulpiIosNavCallback nav_cb, void *ctx) {
	VulpiIosHandle *handle = (VulpiIosHandle *)calloc(1, sizeof(VulpiIosHandle));
	if (handle == NULL) {
		return NULL;
	}
	handle->title = [(title != NULL ? [NSString stringWithUTF8String:title] : @"Vulpi") retain];
	handle->bridgeScript = [(bridge_script != NULL ? [NSString stringWithUTF8String:bridge_script] : @"") retain];
	handle->handlerName = [(handler_name != NULL ? [NSString stringWithUTF8String:handler_name] : @"vulpi") retain];
	handle->customSchemesCsv = [(custom_schemes_csv != NULL ? [NSString stringWithUTF8String:custom_schemes_csv] : @"vulpi") retain];
	handle->pendingRules = [[NSMutableArray alloc] init];
	handle->msgCallback = callback;
	handle->schemeCallback = scheme_cb;
	handle->navCallback = nav_cb;
	handle->ctx = ctx;
	handle->debug = (int)debug;
	handle->allowSubframes = (int)allow_subframes;
	handle->automation = (int)automation;
	handle->disablePreconnect = (int)disable_preconnect;
	handle->disableWebrtc = (int)disable_webrtc;
	handle->maxPayloadBytes = (int)max_payload_bytes;
	handle->closed = 0;

	vulpi_ios_register_handle(handle);
	g_ios_primary_handle = handle;
	if (g_ios_launched) {
		UIApplication *app = [UIApplication sharedApplication];
		UIWindow *win = app.delegate != nil ? app.delegate.window : nil;
		if (win != nil) {
			handle->window = [win retain];
			vulpi_ios_attach_webview_to_window(handle, win);
		}
	}
	return (void *)handle;
}

void vulpi_ios_set_message_callback(void *handle_ptr, VulpiIosMessageCallback cb, void *ctx) {
	VulpiIosHandle *handle = (VulpiIosHandle *)handle_ptr;
	if (handle == NULL) return;
	handle->msgCallback = cb;
	if (ctx != NULL) handle->ctx = ctx;
	if (handle->handler != nil) {
		handle->handler.callback = cb;
		if (ctx != NULL) handle->handler.ctx = ctx;
	}
}

void vulpi_ios_set_scheme_callback(void *handle_ptr, VulpiIosSchemeCallback cb, void *ctx) {
	VulpiIosHandle *handle = (VulpiIosHandle *)handle_ptr;
	if (handle == NULL) return;
	handle->schemeCallback = cb;
	if (ctx != NULL) handle->ctx = ctx;
	if (handle->schemeHandler != nil) {
		handle->schemeHandler.schemeCallback = cb;
		if (ctx != NULL) handle->schemeHandler.ctx = ctx;
	}
}

void vulpi_ios_set_nav_filter_callback(void *handle_ptr, VulpiIosNavCallback cb, void *ctx) {
	VulpiIosHandle *handle = (VulpiIosHandle *)handle_ptr;
	if (handle == NULL) return;
	handle->navCallback = cb;
	if (ctx != NULL) handle->ctx = ctx;
	if (handle->navDelegate != nil) {
		handle->navDelegate.navCallback = cb;
		if (ctx != NULL) handle->navDelegate.ctx = ctx;
	}
}

void vulpi_ios_add_content_rule(void *handle_ptr, const char *rules_json) {
	VulpiIosHandle *handle = (VulpiIosHandle *)handle_ptr;
	if (handle == NULL || rules_json == NULL) return;
	NSString *nsRules = [NSString stringWithUTF8String:rules_json];
	if (nsRules == nil) return;
	VulpiIosPendingRule *entry = [[VulpiIosPendingRule alloc] init];
	entry.identifier = [NSString stringWithFormat:@"vulpi-ios-rule-%lu",
	    (unsigned long)[handle->pendingRules count]];
	entry.rulesJson = nsRules;
	[handle->pendingRules addObject:entry];
	if (handle->webView != nil) {
		handle->pendingRuleCount++;
		vulpi_ios_compile_rule_on_handle(handle, entry.identifier, nsRules, NULL, NULL);
	}
	[entry release];
}

void vulpi_ios_clear_content_rules(void *handle_ptr) {
	VulpiIosHandle *handle = (VulpiIosHandle *)handle_ptr;
	if (handle == NULL) return;
	[handle->pendingRules removeAllObjects];
	if (handle->webView != nil) {
		[handle->webView.configuration.userContentController removeAllContentRuleLists];
	}
}

void vulpi_ios_install_content_rules(void *handle_ptr, const char *identifier,
    const char *rules_json, VulpiIosFilterReadyCallback cb, void *user_data) {
	VulpiIosHandle *handle = (VulpiIosHandle *)handle_ptr;
	if (handle == NULL || identifier == NULL || rules_json == NULL) {
		if (cb != NULL) cb(user_data, 0);
		return;
	}
	NSString *nsIdent = [NSString stringWithUTF8String:identifier];
	NSString *nsRules = [NSString stringWithUTF8String:rules_json];
	if (nsIdent == nil || nsRules == nil) {
		if (cb != NULL) cb(user_data, 0);
		return;
	}
	VulpiIosPendingRule *entry = [[VulpiIosPendingRule alloc] init];
	entry.identifier = nsIdent;
	entry.rulesJson = nsRules;
	if (handle->webView != nil) {
		[handle->pendingRules addObject:entry];
		[entry release];
		handle->pendingRuleCount++;
		vulpi_ios_compile_rule_on_handle(handle, nsIdent, nsRules, cb, user_data);
	} else {
		// Defer cb until UIApplicationMain launches and compilation finishes.
		entry.cb = cb;
		entry.userData = user_data;
		[handle->pendingRules addObject:entry];
		[entry release];
	}
}

void vulpi_ios_navigate(void *handle_ptr, const char *url) {
	VulpiIosHandle *handle = (VulpiIosHandle *)handle_ptr;
	if (handle == NULL || handle->closed || url == NULL) return;
	NSString *text = [NSString stringWithUTF8String:url];
	if (text == nil) return;
	[handle->pendingUrl release];
	handle->pendingUrl = [text retain];
	[handle->pendingHtml release];
	handle->pendingHtml = nil;
	if (handle->webView != nil && handle->pendingRuleCount == 0) {
		vulpi_ios_load_pending_content(handle);
	}
}

void vulpi_ios_load_html(void *handle_ptr, const char *html) {
	VulpiIosHandle *handle = (VulpiIosHandle *)handle_ptr;
	if (handle == NULL || handle->closed || html == NULL) return;
	NSString *src = [NSString stringWithUTF8String:html];
	if (src == nil) return;
	[handle->pendingHtml release];
	handle->pendingHtml = [src retain];
	[handle->pendingUrl release];
	handle->pendingUrl = nil;
	if (handle->webView != nil && handle->pendingRuleCount == 0) {
		vulpi_ios_load_pending_content(handle);
	}
}

void vulpi_ios_eval(void *handle_ptr, const char *script) {
	VulpiIosHandle *handle = (VulpiIosHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->webView == nil || script == NULL) return;
	NSString *source = [NSString stringWithUTF8String:script];
	if (source == nil) return;
	[handle->webView evaluateJavaScript:source completionHandler:nil]; // DevSkim: ignore DS165746
}

void vulpi_ios_eval_result(void *handle_ptr, const char *script,
    VulpiIosEvalCallback cb, uint64_t eval_id) {
	VulpiIosHandle *handle = (VulpiIosHandle *)handle_ptr;
	if (handle == NULL || handle->closed || handle->webView == nil || script == NULL || cb == NULL) {
		if (cb != NULL) cb(eval_id, (char *)"", (char *)"webview: ios webview not active");
		return;
	}
	NSString *source = [NSString stringWithUTF8String:script];
	if (source == nil) {
		cb(eval_id, (char *)"", (char *)"webview: invalid UTF-8 script");
		return;
	}
	[handle->webView evaluateJavaScript:source // DevSkim: ignore DS165746
	                  completionHandler:^(id result, NSError *error) {
		if (error != nil) {
			const char *errUtf8 = [error.localizedDescription UTF8String];
			cb(eval_id, (char *)"", (char *)(errUtf8 != NULL ? errUtf8 : "eval failed"));
			return;
		}
		if (result == nil || result == [NSNull null]) {
			cb(eval_id, (char *)"", (char *)"");
			return;
		}
		NSString *str = [result isKindOfClass:[NSString class]]
		    ? (NSString *)result
		    : [result description];
		const char *resUtf8 = [str UTF8String];
		cb(eval_id, (char *)(resUtf8 != NULL ? resUtf8 : ""), (char *)"");
	}];
}

void vulpi_ios_set_title(void *handle_ptr, const char *title) {
	VulpiIosHandle *handle = (VulpiIosHandle *)handle_ptr;
	if (handle == NULL || title == NULL) return;
	NSString *text = [NSString stringWithUTF8String:title];
	if (text == nil) return;
	[handle->title release];
	handle->title = [text retain];
	if (handle->viewController != nil) {
		handle->viewController.title = text;
	}
}

double vulpi_ios_scale_factor(void *handle_ptr) {
	VulpiIosHandle *handle = (VulpiIosHandle *)handle_ptr;
	if (handle != NULL && handle->window != nil && handle->window.screen != nil) {
		return (double)handle->window.screen.scale;
	}
	UIScreen *main = [UIScreen mainScreen];
	return main != nil ? (double)main.scale : 1.0;
}

void vulpi_ios_get_geometry(void *handle_ptr, int64_t *inner_w, int64_t *inner_h) {
	*inner_w = 0;
	*inner_h = 0;
	VulpiIosHandle *handle = (VulpiIosHandle *)handle_ptr;
	if (handle == NULL) return;
	double sf = vulpi_ios_scale_factor(handle_ptr);
	CGRect b = handle->webView != nil
	    ? handle->webView.bounds
	    : [[UIScreen mainScreen] bounds];
	*inner_w = (int64_t)(b.size.width * sf);
	*inner_h = (int64_t)(b.size.height * sf);
}

int64_t vulpi_ios_is_closed(void *handle_ptr) {
	VulpiIosHandle *handle = (VulpiIosHandle *)handle_ptr;
	if (handle == NULL) return 1;
	return handle->closed ? 1 : 0;
}

void vulpi_ios_run(void *handle_ptr) {
	VulpiIosHandle *handle = (VulpiIosHandle *)handle_ptr;
	if (handle == NULL || handle->closed) return;
	if (!g_ios_launched) {
		UIApplicationMain(0, NULL, nil, @"VulpiIosAppDelegate");
	}
}

void vulpi_ios_close(void *handle_ptr) {
	VulpiIosHandle *handle = (VulpiIosHandle *)handle_ptr;
	if (handle == NULL || handle->closed) {
		return;
	}
	handle->closed = 1;
	handle->msgCallback = NULL;
	handle->schemeCallback = NULL;
	handle->navCallback = NULL;
	handle->ctx = NULL;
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
		handle->navDelegate.ctx = NULL;
	}
	if (handle->webView != nil) {
		handle->webView.navigationDelegate = nil;
		handle->webView.UIDelegate = nil;
		NSString *name = handle->handlerName != nil ? handle->handlerName : @"vulpi";
		[handle->webView.configuration.userContentController
		    removeScriptMessageHandlerForName:name];
		[handle->webView removeFromSuperview];
	}
}

void vulpi_ios_destroy(void *handle_ptr) {
	VulpiIosHandle *handle = (VulpiIosHandle *)handle_ptr;
	if (handle == NULL) {
		return;
	}
	vulpi_ios_close(handle_ptr);
	vulpi_ios_unregister_handle(handle);
	if (g_ios_primary_handle == handle) {
		g_ios_primary_handle = NULL;
	}
	if (handle->navDelegate != nil) [handle->navDelegate release];
	if (handle->schemeHandler != nil) [handle->schemeHandler release];
	if (handle->handler != nil) [handle->handler release];
	if (handle->webView != nil) [handle->webView release];
	if (handle->viewController != nil) [handle->viewController release];
	if (handle->window != nil) [handle->window release];
	if (handle->title != nil) [handle->title release];
	if (handle->bridgeScript != nil) [handle->bridgeScript release];
	if (handle->handlerName != nil) [handle->handlerName release];
	if (handle->customSchemesCsv != nil) [handle->customSchemesCsv release];
	if (handle->pendingUrl != nil) [handle->pendingUrl release];
	if (handle->pendingHtml != nil) [handle->pendingHtml release];
	if (handle->pendingRules != nil) [handle->pendingRules release];
	free(handle);
}

void vulpi_ios_dispatch_main(VulpiIosDispatchFn fn, void *data) {
	if (fn == NULL) {
		return;
	}
	dispatch_async(dispatch_get_main_queue(), ^{
		fn(data);
	});
}

void vulpi_ios_os_version(int *major, int *minor, int *patch) {
	NSOperatingSystemVersion v = [[NSProcessInfo processInfo] operatingSystemVersion];
	if (major != NULL) *major = (int)v.majorVersion;
	if (minor != NULL) *minor = (int)v.minorVersion;
	if (patch != NULL) *patch = (int)v.patchVersion;
}
