// Cocoa Apple event open-document inbox (`kAEOpenDocuments`).
#ifndef VULPI_OPEN_FILE_DARWIN_H
#define VULPI_OPEN_FILE_DARWIN_H
#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>
#include <stdlib.h>
#include <string.h>

@interface VulpiOpenFileInbox : NSObject
@property(nonatomic, retain) NSMutableArray *paths;
- (void)handleOpenDocuments:(NSAppleEventDescriptor *)event reply:(NSAppleEventDescriptor *)reply;
@end
@implementation VulpiOpenFileInbox
- (void)handleOpenDocuments:(NSAppleEventDescriptor *)event reply:(NSAppleEventDescriptor *)reply {
    (void)reply;
    NSAppleEventDescriptor *list = [event paramDescriptorForKeyword:keyDirectObject];
    if (!list) return;
    NSInteger count = [list numberOfItems];
    if (count == 0) {
        NSAppleEventDescriptor *urlDesc = [list coerceToDescriptorType:typeFileURL];
        NSString *urlStr = urlDesc ? [urlDesc stringValue] : [list stringValue];
        if (urlStr && [urlStr lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= 8192 &&
            self.paths.count < 64) {
            [self.paths addObject:urlStr];
        }
        return;
    }
    for (NSInteger i = 1; i <= count && self.paths.count < 64; i++) {
        NSAppleEventDescriptor *item = [list descriptorAtIndex:i];
        if (!item) continue;
        NSAppleEventDescriptor *urlDesc = [item coerceToDescriptorType:typeFileURL];
        NSString *urlStr = urlDesc ? [urlDesc stringValue] : [item stringValue];
        if (urlStr && [urlStr lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= 8192) {
            [self.paths addObject:urlStr];
        }
    }
}
- (void)dealloc { self.paths = nil; [super dealloc]; }
@end

static VulpiOpenFileInbox *vulpi_active_open_file_inbox = nil;
static void *vulpi_open_file_inbox_open(void) {
    if (![NSThread isMainThread] || vulpi_active_open_file_inbox) return NULL;
    [NSApplication sharedApplication];
    VulpiOpenFileInbox *inbox = [[VulpiOpenFileInbox alloc] init];
    inbox.paths = [NSMutableArray arrayWithCapacity:64];
    if (!inbox || !inbox.paths) { [inbox release]; return NULL; }
    [[NSAppleEventManager sharedAppleEventManager] setEventHandler:inbox
        andSelector:@selector(handleOpenDocuments:reply:) forEventClass:kCoreEventClass
        andEventID:kAEOpenDocuments];
    vulpi_active_open_file_inbox = inbox;
    return inbox;
}
static char *vulpi_open_file_inbox_take(void *handle) {
    VulpiOpenFileInbox *inbox = (VulpiOpenFileInbox *)handle;
    if (![NSThread isMainThread] || inbox != vulpi_active_open_file_inbox || !inbox.paths.count)
        return NULL;
    @autoreleasepool {
        NSString *value = [inbox.paths objectAtIndex:0];
        const char *utf8 = value.UTF8String;
        char *copy = NULL;
        if (utf8 && strnlen(utf8, 8193) == [value lengthOfBytesUsingEncoding:NSUTF8StringEncoding])
            copy = strdup(utf8);
        [inbox.paths removeObjectAtIndex:0];
        return copy;
    }
}
static void vulpi_open_file_inbox_free(char *value) { free(value); }
static void vulpi_open_file_inbox_close(void *handle) {
    VulpiOpenFileInbox *inbox = (VulpiOpenFileInbox *)handle;
    if (![NSThread isMainThread] || !inbox || inbox != vulpi_active_open_file_inbox) return;
    [[NSAppleEventManager sharedAppleEventManager] removeEventHandlerForEventClass:kCoreEventClass
        andEventID:kAEOpenDocuments];
    vulpi_active_open_file_inbox = nil;
    [inbox release];
}
#endif
