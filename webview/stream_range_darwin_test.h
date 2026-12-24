// Test-only receiver. Retain each NSData beyond its per-chunk autorelease pool.
#import <Foundation/Foundation.h>
#import <WebKit/WebKit.h>

@interface VulpiRangeTestReceiver : NSObject
@property(nonatomic, retain) NSURLRequest *request;
@property(nonatomic, retain) NSMutableArray<NSData *> *chunks;
@property(nonatomic, assign) int responseCount;
@property(nonatomic, assign) int finishCount;
@property(nonatomic, assign) int failCount;
@property(nonatomic, assign) int stopAfterChunks;
@property(nonatomic, assign) int receivedAfterStop;
@property(nonatomic, assign) BOOL stopped;
@property(nonatomic, assign) BOOL receivedOffMainThread;
@end

@implementation VulpiRangeTestReceiver
- (void)didReceiveResponse:(NSURLResponse *)response {
	(void)response;
	if (![NSThread isMainThread]) self.receivedOffMainThread = YES;
	if (self.stopped) {
		self.receivedAfterStop++;
		return;
	}
	self.responseCount++;
}

- (void)didReceiveData:(NSData *)data {
	if (![NSThread isMainThread]) self.receivedOffMainThread = YES;
	if (self.stopped) {
		self.receivedAfterStop++;
		return;
	}
	[_chunks addObject:data];
	if (self.stopAfterChunks > 0 && (int)[_chunks count] >= self.stopAfterChunks) {
		self.stopped = YES;
		[g_darwin_scheme_lock lock];
		[g_darwin_active_tasks removeObject:self];
		[g_darwin_scheme_lock unlock];
	}
}

- (void)didFinish {
	if (![NSThread isMainThread]) self.receivedOffMainThread = YES;
	if (self.stopped) {
		self.receivedAfterStop++;
		return;
	}
	self.finishCount++;
}

- (void)didFailWithError:(NSError *)error {
	(void)error;
	if (![NSThread isMainThread]) self.receivedOffMainThread = YES;
	if (self.stopped) {
		self.receivedAfterStop++;
		return;
	}
	self.failCount++;
}

- (void)dealloc {
	[_request release];
	[_chunks release];
	[super dealloc];
}
@end

static void *vulpi_range_test_receiver(void) {
	VulpiRangeTestReceiver *receiver = [VulpiRangeTestReceiver new];
	receiver.request = [NSURLRequest requestWithURL:[NSURL URLWithString:@"vulpi://app/video.bin"]];
	receiver.chunks = [NSMutableArray array];
	return receiver;
}

static void vulpi_range_test_release(void *receiver) {
	[(VulpiRangeTestReceiver *)receiver release];
}

static int vulpi_range_test_matches(void *receiver, const unsigned char *expected, size_t length) {
	for (NSData *chunk in [(VulpiRangeTestReceiver *)receiver chunks]) {
		if (!chunk.length || chunk.length > 262144 || chunk.length > length) return 0;
		if (memcmp(chunk.bytes, expected, chunk.length) != 0) return 0;
		expected += chunk.length;
		length -= chunk.length;
	}
	return length == 0;
}

static void vulpi_range_test_start_async_reply(void *receiver_ptr, const char *path,
    unsigned long long start, unsigned long long end, int stop_after_chunks) {
	vulpi_darwin_ensure_globals();
	VulpiRangeTestReceiver *receiver = (VulpiRangeTestReceiver *)receiver_ptr;
	receiver.stopAfterChunks = stop_after_chunks;
	[g_darwin_scheme_lock lock];
	[g_darwin_active_tasks addObject:receiver];
	[receiver retain];
	[g_darwin_scheme_lock unlock];
	void *hdrs = vulpi_darwin_scheme_headers("application/octet-stream", "");
	vulpi_darwin_scheme_reply_ex(receiver_ptr, 206, hdrs, path, -1, 0, 0, 0,
	    start, end, 1, NULL, 0);
	vulpi_darwin_release_headers(hdrs);
}

static int vulpi_range_test_pump_until_done(void *receiver_ptr, double timeout_sec) {
	VulpiRangeTestReceiver *receiver = (VulpiRangeTestReceiver *)receiver_ptr;
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout_sec];
	while ([deadline timeIntervalSinceNow] > 0) {
		BOOL active = vulpi_darwin_is_task_active((id<WKURLSchemeTask>)receiver);
		if (!active && (receiver.finishCount > 0 || receiver.failCount > 0 || receiver.stopped)) {
			// Pump briefly to catch any stray post-stop callbacks.
			[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
			return 1;
		}
		[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
	}
	return 0;
}

static int vulpi_range_test_async_stats(void *receiver_ptr, int *out_finished, int *out_failed,
    int *out_after_stop, int *out_off_main, int *out_chunk_count) {
	VulpiRangeTestReceiver *r = (VulpiRangeTestReceiver *)receiver_ptr;
	if (r == nil) return 0;
	if (out_finished) *out_finished = r.finishCount;
	if (out_failed) *out_failed = r.failCount;
	if (out_after_stop) *out_after_stop = r.receivedAfterStop;
	if (out_off_main) *out_off_main = r.receivedOffMainThread ? 1 : 0;
	if (out_chunk_count) *out_chunk_count = (int)[r.chunks count];
	return 1;
}

static int vulpi_darwin_nav_delegate_supports_open_panel(void) {
	VulpiDarwinNavDelegate *del = [[VulpiDarwinNavDelegate alloc] init];
	BOOL ok = [del respondsToSelector:@selector(webView:runOpenPanelWithParameters:initiatedByFrame:completionHandler:)];
	[del release];
	return ok ? 1 : 0;
}
