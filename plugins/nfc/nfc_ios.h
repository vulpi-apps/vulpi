#ifndef VULPI_NFC_IOS_H
#define VULPI_NFC_IOS_H

#if defined(__APPLE__) && defined(__OBJC__)
#import <Foundation/Foundation.h>
#import <TargetConditionals.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#if !TARGET_OS_SIMULATOR
#import <CoreNFC/CoreNFC.h>

@interface VulpiNfcDelegate : NSObject <NFCNDEFReaderSessionDelegate>
@property(nonatomic, assign) volatile int done;
@property(nonatomic, assign) int success;
@property(nonatomic, assign) BOOL writeMode;
@property(nonatomic, assign) BOOL makeReadOnly;
@property(nonatomic, retain) NSData *writePayload;
@property(nonatomic, copy) NSString *resultText;
@property(nonatomic, retain) NFCNDEFReaderSession *activeSession;
@end

static VulpiNfcDelegate *g_vulpi_nfc_active = nil;

@implementation VulpiNfcDelegate
- (void)dealloc {
	[_writePayload release];
	[_resultText release];
	[_activeSession release];
	[super dealloc];
}

- (void)readerSession:(NFCNDEFReaderSession *)session didInvalidateWithError:(NSError *)error {
	if (!self.done) {
		self.success = 0;
		self.resultText = error != nil ? error.localizedDescription : @"NFC session invalidated";
		self.done = 1;
	}
	(void)session;
}

- (void)readerSession:(NFCNDEFReaderSession *)session didDetectNDEFs:(NSArray<NFCNDEFMessage *> *)messages {
	if (self.writeMode || self.done) return;
	NFCNDEFMessage *msg = messages.firstObject;
	NSString *b64 = @"";
	if (msg != nil) {
		NSMutableData *raw = [NSMutableData data];
		NSUInteger count = msg.records.count;
		for (NSUInteger i = 0; i < count; i++) {
			NFCNDEFPayload *rec = msg.records[i];
			uint8_t hdr = (uint8_t)(rec.typeNameFormat & 0x07);
			if (i == 0) hdr |= 0x80;
			if (i == count - 1) hdr |= 0x40;
			BOOL sr = rec.payload.length <= 255;
			if (sr) hdr |= 0x10;
			BOOL il = rec.identifier.length > 0;
			if (il) hdr |= 0x08;
			[raw appendBytes:&hdr length:1];
			uint8_t tlen = (uint8_t)rec.type.length;
			[raw appendBytes:&tlen length:1];
			if (sr) {
				uint8_t plen = (uint8_t)rec.payload.length;
				[raw appendBytes:&plen length:1];
			} else {
				uint32_t plen = (uint32_t)rec.payload.length;
				uint8_t be[4] = {
					(uint8_t)((plen >> 24) & 0xff),
					(uint8_t)((plen >> 16) & 0xff),
					(uint8_t)((plen >> 8) & 0xff),
					(uint8_t)(plen & 0xff)
				};
				[raw appendBytes:be length:4];
			}
			if (il) {
				uint8_t ilen = (uint8_t)rec.identifier.length;
				[raw appendBytes:&ilen length:1];
			}
			[raw appendData:rec.type];
			[raw appendData:rec.identifier];
			[raw appendData:rec.payload];
		}
		b64 = [raw base64EncodedStringWithOptions:0];
	}
	self.resultText = [NSString stringWithFormat:@"{\"id\":\"\",\"tech\":[\"Ndef\"],\"writable\":true,\"max_size\":0,\"ndef_b64\":\"%@\"}", b64];
	self.success = 1;
	self.done = 1;
	[session invalidateSession];
}

- (void)readerSession:(NFCNDEFReaderSession *)session didDetectTags:(NSArray<__kindof id<NFCNDEFTag>> *)tags API_AVAILABLE(ios(13.0)) {
	if (tags.count == 0 || self.done) return;
	id<NFCNDEFTag> tag = tags.firstObject;
	[session connectToTag:tag completionHandler:^(NSError *connErr) {
		if (connErr != nil) {
			self.success = 0;
			self.resultText = connErr.localizedDescription ?: @"NFC tag connection failed";
			self.done = 1;
			[session invalidateSessionWithErrorMessage:self.resultText];
			return;
		}
		[tag queryNDEFStatusWithCompletionHandler:^(NFCNDEFStatus status, NSUInteger capacity, NSError *qErr) {
			if (qErr != nil || status == NFCNDEFStatusNotSupported) {
				self.success = 0;
				self.resultText = qErr != nil ? qErr.localizedDescription : @"tag does not support NDEF";
				self.done = 1;
				[session invalidateSessionWithErrorMessage:self.resultText];
				return;
			}
			if (!self.writeMode) {
				[tag readNDEFWithCompletionHandler:^(NFCNDEFMessage *msg, NSError *rErr) {
					if (rErr != nil) {
						self.success = 0;
						self.resultText = rErr.localizedDescription ?: @"NFC read failed";
						self.done = 1;
						[session invalidateSessionWithErrorMessage:self.resultText];
						return;
					}
					NSString *b64 = @"";
					if (msg != nil) {
						NSMutableData *raw = [NSMutableData data];
						NSUInteger count = msg.records.count;
						for (NSUInteger i = 0; i < count; i++) {
							NFCNDEFPayload *rec = msg.records[i];
							uint8_t hdr = (uint8_t)(rec.typeNameFormat & 0x07);
							if (i == 0) hdr |= 0x80;
							if (i == count - 1) hdr |= 0x40;
							BOOL sr = rec.payload.length <= 255;
							if (sr) hdr |= 0x10;
							BOOL il = rec.identifier.length > 0;
							if (il) hdr |= 0x08;
							[raw appendBytes:&hdr length:1];
							uint8_t tlen = (uint8_t)rec.type.length;
							[raw appendBytes:&tlen length:1];
							if (sr) {
								uint8_t plen = (uint8_t)rec.payload.length;
								[raw appendBytes:&plen length:1];
							} else {
								uint32_t plen = (uint32_t)rec.payload.length;
								uint8_t be[4] = {
									(uint8_t)((plen >> 24) & 0xff),
									(uint8_t)((plen >> 16) & 0xff),
									(uint8_t)((plen >> 8) & 0xff),
									(uint8_t)(plen & 0xff)
								};
								[raw appendBytes:be length:4];
							}
							if (il) {
								uint8_t ilen = (uint8_t)rec.identifier.length;
								[raw appendBytes:&ilen length:1];
							}
							[raw appendData:rec.type];
							[raw appendData:rec.identifier];
							[raw appendData:rec.payload];
						}
						b64 = [raw base64EncodedStringWithOptions:0];
					}
					self.resultText = [NSString stringWithFormat:@"{\"id\":\"\",\"tech\":[\"Ndef\"],\"writable\":%@,\"max_size\":%lu,\"ndef_b64\":\"%@\"}",
					    status == NFCNDEFStatusReadWrite ? @"true" : @"false",
					    (unsigned long)capacity, b64];
					self.success = 1;
					self.done = 1;
					[session invalidateSession];
				}];
				return;
			}
			if (status != NFCNDEFStatusReadWrite) {
				self.success = 0;
				self.resultText = @"NFC tag is read-only";
				self.done = 1;
				[session invalidateSessionWithErrorMessage:self.resultText];
				return;
			}
			// Decode encoded NDEF bytes into NFCNDEFPayload array for CoreNFC writeNDEF.
			const uint8_t *bytes = (const uint8_t *)self.writePayload.bytes;
			NSUInteger total = self.writePayload.length;
			NSMutableArray<NFCNDEFPayload *> *recs = [NSMutableArray array];
			NSUInteger pos = 0;
			while (pos + 3 <= total) {
				uint8_t hdr = bytes[pos++];
				BOOL me = (hdr & 0x40) != 0;
				BOOL sr = (hdr & 0x10) != 0;
				BOOL il = (hdr & 0x08) != 0;
				NFCTypeNameFormat tnf = (NFCTypeNameFormat)(hdr & 0x07);
				NSUInteger tlen = bytes[pos++];
				NSUInteger plen = 0;
				if (sr) {
					if (pos >= total) break;
					plen = bytes[pos++];
				} else {
					if (pos + 4 > total) break;
					plen = ((NSUInteger)bytes[pos] << 24) | ((NSUInteger)bytes[pos+1] << 16)
					     | ((NSUInteger)bytes[pos+2] << 8) | (NSUInteger)bytes[pos+3];
					pos += 4;
				}
				NSUInteger ilen = 0;
				if (il) {
					if (pos >= total) break;
					ilen = bytes[pos++];
				}
				if (pos + tlen + ilen + plen > total) break;
				NSData *typeData = [NSData dataWithBytes:bytes + pos length:tlen];
				pos += tlen;
				NSData *idData = [NSData dataWithBytes:bytes + pos length:ilen];
				pos += ilen;
				NSData *payData = [NSData dataWithBytes:bytes + pos length:plen];
				pos += plen;
				NFCNDEFPayload *p = [[[NFCNDEFPayload alloc] initWithFormat:tnf type:typeData identifier:idData payload:payData] autorelease];
				if (p != nil) [recs addObject:p];
				if (me) break;
			}
			NFCNDEFMessage *ndefMsg = [[[NFCNDEFMessage alloc] initWithNDEFRecords:recs] autorelease];
			[tag writeNDEF:ndefMsg completionHandler:^(NSError *wErr) {
				if (wErr != nil) {
					self.success = 0;
					self.resultText = wErr.localizedDescription ?: @"NFC write failed";
					self.done = 1;
					[session invalidateSessionWithErrorMessage:self.resultText];
					return;
				}
				if (self.makeReadOnly) {
					[tag writeLockWithCompletionHandler:^(NSError *lockErr) {
						(void)lockErr;
						self.resultText = [NSString stringWithFormat:@"{\"written\":true,\"bytes_written\":%lu,\"tag_id\":\"\"}", (unsigned long)total];
						self.success = 1;
						self.done = 1;
						[session invalidateSession];
					}];
				} else {
					self.resultText = [NSString stringWithFormat:@"{\"written\":true,\"bytes_written\":%lu,\"tag_id\":\"\"}", (unsigned long)total];
					self.success = 1;
					self.done = 1;
					[session invalidateSession];
				}
			}];
		}];
	}];
}
@end
#endif

static inline int vulpi_nfc_ios_available(void) {
#if !TARGET_OS_SIMULATOR
	if (@available(iOS 13.0, *)) {
		if ([NFCNDEFReaderSession class] != nil && [NFCNDEFReaderSession readingAvailable]) {
			return 1;
		}
	}
#endif
	return 0;
}

static inline int vulpi_nfc_ios_scan(const char *alert_msg, int timeout_ms, char *out_buf, int out_cap) {
	if (out_buf && out_cap > 0) out_buf[0] = '\0';
#if !TARGET_OS_SIMULATOR
	if (@available(iOS 13.0, *)) {
		if ([NFCNDEFReaderSession class] == nil || ![NFCNDEFReaderSession readingAvailable]) {
			if (out_buf && out_cap > 0) snprintf(out_buf, (size_t)out_cap, "%s", "unavailable: CoreNFC reading unavailable");
			return 0;
		}
		@autoreleasepool {
			VulpiNfcDelegate *del = [[VulpiNfcDelegate alloc] init];
			del.writeMode = NO;
			NFCNDEFReaderSession *session = [[NFCNDEFReaderSession alloc] initWithDelegate:del queue:nil invalidateAfterFirstRead:NO];
			if (alert_msg && alert_msg[0] != '\0') {
				session.alertMessage = [NSString stringWithUTF8String:alert_msg];
			}
			del.activeSession = session;
			g_vulpi_nfc_active = del;
			[session beginSession];
			double secs = (timeout_ms > 0 ? (double)timeout_ms : 30000.0) / 1000.0;
			NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:secs];
			while (!del.done && [[NSDate date] compare:deadline] == NSOrderedAscending) {
				if ([NSThread isMainThread]) {
					[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
				} else {
					usleep(10000);
				}
			}
			if (!del.done) {
				[session invalidateSession];
				del.resultText = @"NFC scan timed out";
				del.success = 0;
			}
			if (g_vulpi_nfc_active == del) g_vulpi_nfc_active = nil;
			int ok = del.success;
			if (out_buf && out_cap > 0 && del.resultText != nil) {
				snprintf(out_buf, (size_t)out_cap, "%s", [del.resultText UTF8String] ?: "");
			}
			[session release];
			[del release];
			return ok;
		}
	}
#endif
	(void)alert_msg;
	(void)timeout_ms;
	if (out_buf && out_cap > 0) snprintf(out_buf, (size_t)out_cap, "%s", "unavailable: CoreNFC requires physical iOS 13+ device");
	return 0;
}

static inline int vulpi_nfc_ios_write(const unsigned char *ndef_bytes, int ndef_len,
    const char *alert_msg, int timeout_ms, int make_read_only, char *out_buf, int out_cap) {
	if (out_buf && out_cap > 0) out_buf[0] = '\0';
#if !TARGET_OS_SIMULATOR
	if (@available(iOS 13.0, *)) {
		if ([NFCNDEFReaderSession class] == nil || ![NFCNDEFReaderSession readingAvailable]) {
			if (out_buf && out_cap > 0) snprintf(out_buf, (size_t)out_cap, "%s", "unavailable: CoreNFC writing unavailable");
			return 0;
		}
		@autoreleasepool {
			VulpiNfcDelegate *del = [[VulpiNfcDelegate alloc] init];
			del.writeMode = YES;
			del.makeReadOnly = make_read_only != 0;
			del.writePayload = [NSData dataWithBytes:ndef_bytes length:(NSUInteger)ndef_len];
			NFCNDEFReaderSession *session = [[NFCNDEFReaderSession alloc] initWithDelegate:del queue:nil invalidateAfterFirstRead:NO];
			if (alert_msg && alert_msg[0] != '\0') {
				session.alertMessage = [NSString stringWithUTF8String:alert_msg];
			}
			del.activeSession = session;
			g_vulpi_nfc_active = del;
			[session beginSession];
			double secs = (timeout_ms > 0 ? (double)timeout_ms : 30000.0) / 1000.0;
			NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:secs];
			while (!del.done && [[NSDate date] compare:deadline] == NSOrderedAscending) {
				if ([NSThread isMainThread]) {
					[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
				} else {
					usleep(10000);
				}
			}
			if (!del.done) {
				[session invalidateSession];
				del.resultText = @"NFC write timed out";
				del.success = 0;
			}
			if (g_vulpi_nfc_active == del) g_vulpi_nfc_active = nil;
			int ok = del.success;
			if (out_buf && out_cap > 0 && del.resultText != nil) {
				snprintf(out_buf, (size_t)out_cap, "%s", [del.resultText UTF8String] ?: "");
			}
			[session release];
			[del release];
			return ok;
		}
	}
#endif
	(void)ndef_bytes;
	(void)ndef_len;
	(void)alert_msg;
	(void)timeout_ms;
	(void)make_read_only;
	if (out_buf && out_cap > 0) snprintf(out_buf, (size_t)out_cap, "%s", "unavailable: CoreNFC requires physical iOS 13+ device");
	return 0;
}

static inline int vulpi_nfc_ios_cancel(void) {
#if !TARGET_OS_SIMULATOR
	if (g_vulpi_nfc_active != nil && g_vulpi_nfc_active.activeSession != nil) {
		[g_vulpi_nfc_active.activeSession invalidateSession];
		g_vulpi_nfc_active.done = 1;
		return 1;
	}
#endif
	return 0;
}
#endif

#endif
