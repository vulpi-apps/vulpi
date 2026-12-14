// Test-only receiver. Retain each NSData beyond its per-chunk autorelease pool.
#import <Foundation/Foundation.h>

@interface VulpiRangeTestReceiver : NSObject
@property(nonatomic, retain) NSMutableArray<NSData *> *chunks;
@end

@implementation VulpiRangeTestReceiver
- (void)didReceiveData:(NSData *)data {
	[_chunks addObject:data];
}
- (void)dealloc {
	[_chunks release];
	[super dealloc];
}
@end

static void *vulpi_range_test_receiver(void) {
	VulpiRangeTestReceiver *receiver = [VulpiRangeTestReceiver new];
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
