#ifndef VULPI_CAMERA_IOS_H
#define VULPI_CAMERA_IOS_H

#if defined(__APPLE__) && defined(__OBJC__)
#import <AVFoundation/AVFoundation.h>
#import <Foundation/Foundation.h>
#import <Photos/Photos.h>
#import <UIKit/UIKit.h>
#include <dispatch/dispatch.h>
#include <stdint.h>
#include <string.h>

@interface VulpiCameraCoordinator : NSObject <UIImagePickerControllerDelegate, UINavigationControllerDelegate, AVCaptureMetadataOutputObjectsDelegate>
@property (nonatomic, assign) dispatch_semaphore_t sem;
@property (nonatomic, assign) int resultCode;
@property (nonatomic, assign) int quality;
@property (nonatomic, copy) NSString *outputPath;
@property (nonatomic, assign) int width;
@property (nonatomic, assign) int height;
@property (nonatomic, assign) int64_t sizeBytes;
@property (nonatomic, copy) NSString *barcodeValue;
@property (nonatomic, copy) NSString *barcodeFormat;
@property (nonatomic, strong) AVCaptureSession *session;
@property (nonatomic, strong) UIViewController *scannerVC;
@end

@implementation VulpiCameraCoordinator
- (void)imagePickerController:(UIImagePickerController *)picker
    didFinishPickingMediaWithInfo:(NSDictionary<UIImagePickerControllerInfoKey, id> *)info {
	UIImage *img = [info objectForKey:UIImagePickerControllerEditedImage];
	if (img == nil) img = [info objectForKey:UIImagePickerControllerOriginalImage];
	if (img != nil) {
		CGFloat q = (CGFloat)(self.quality > 0 ? self.quality : 85) / 100.0;
		NSData *jpg = UIImageJPEGRepresentation(img, q);
		if (jpg != nil) {
			NSString *fname = [NSString stringWithFormat:@"vulpi-cam-%@.jpg", [[NSUUID UUID] UUIDString]];
			NSString *dest = [NSTemporaryDirectory() stringByAppendingPathComponent:fname];
			if ([jpg writeToFile:dest atomically:YES]) {
				self.outputPath = dest;
				self.width = (int)(img.size.width * img.scale);
				self.height = (int)(img.size.height * img.scale);
				self.sizeBytes = (int64_t)jpg.length;
				self.resultCode = 1;
			}
		}
	}
	[picker dismissViewControllerAnimated:YES completion:^{
		if (self.sem != NULL) dispatch_semaphore_signal(self.sem);
	}];
}

- (void)imagePickerControllerDidCancel:(UIImagePickerController *)picker {
	self.resultCode = 3;
	[picker dismissViewControllerAnimated:YES completion:^{
		if (self.sem != NULL) dispatch_semaphore_signal(self.sem);
	}];
}

- (void)captureOutput:(AVCaptureMetadataOutput *)output
    didOutputMetadataObjects:(NSArray<__kindof AVMetadataObject *> *)metadataObjects
    fromConnection:(AVCaptureConnection *)connection {
	(void)output;
	(void)connection;
	for (AVMetadataObject *obj in metadataObjects) {
		if ([obj isKindOfClass:[AVMetadataMachineReadableCodeObject class]]) {
			AVMetadataMachineReadableCodeObject *code = (AVMetadataMachineReadableCodeObject *)obj;
			if (code.stringValue != nil && code.stringValue.length > 0) {
				self.barcodeValue = code.stringValue;
				self.barcodeFormat = code.type != nil ? code.type : @"qr";
				self.resultCode = 1;
				[self.session stopRunning];
				dispatch_async(dispatch_get_main_queue(), ^{
					if (self.scannerVC != nil) {
						[self.scannerVC dismissViewControllerAnimated:YES completion:^{
							if (self.sem != NULL) dispatch_semaphore_signal(self.sem);
						}];
					} else if (self.sem != NULL) {
						dispatch_semaphore_signal(self.sem);
					}
				});
				return;
			}
		}
	}
}
@end

static inline UIViewController *vulpi_cam_top_vc(void) {
	UIWindow *win = [UIApplication sharedApplication].keyWindow;
	UIViewController *vc = win != nil ? win.rootViewController : nil;
	while (vc.presentedViewController != nil) {
		vc = vc.presentedViewController;
	}
	return vc;
}

static inline void vulpi_cam_copy_str(NSString *s, char *dst, int cap) {
	if (dst == NULL || cap <= 0) return;
	dst[0] = '\0';
	if (s == nil) return;
	const char *u = [s UTF8String];
	if (u == NULL) return;
	size_t n = strlen(u);
	if (n >= (size_t)cap) n = (size_t)cap - 1;
	memcpy(dst, u, n);
	dst[n] = '\0';
}

static inline int vulpi_camera_ios_capture(int quality, int front, int allow_edit,
    int max_w, int max_h, char *out_path, int path_cap, int *out_w, int *out_h, int64_t *out_size) {
	(void)max_w;
	(void)max_h;
	AVAuthorizationStatus auth = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
	if (auth == AVAuthorizationStatusDenied || auth == AVAuthorizationStatusRestricted) {
		return 2;
	}
	if (![UIImagePickerController isSourceTypeAvailable:UIImagePickerControllerSourceTypeCamera]) {
		return 0;
	}
	if ([NSThread isMainThread]) return 0;
	dispatch_semaphore_t sem = dispatch_semaphore_create(0);
	VulpiCameraCoordinator *coord = [[VulpiCameraCoordinator alloc] init];
	coord.sem = sem;
	coord.quality = quality;
	coord.resultCode = 0;
	dispatch_async(dispatch_get_main_queue(), ^{
		@autoreleasepool {
			UIViewController *host = vulpi_cam_top_vc();
			if (host == nil) {
				dispatch_semaphore_signal(sem);
				return;
			}
			UIImagePickerController *picker = [[UIImagePickerController alloc] init];
			picker.sourceType = UIImagePickerControllerSourceTypeCamera;
			picker.cameraDevice = front ? UIImagePickerControllerCameraDeviceFront : UIImagePickerControllerCameraDeviceRear;
			picker.allowsEditing = allow_edit ? YES : NO;
			picker.delegate = coord;
			[host presentViewController:picker animated:YES completion:nil];
			[picker release];
		}
	});
	dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_SEC));
	int rc = coord.resultCode;
	if (rc == 1 && coord.outputPath != nil) {
		vulpi_cam_copy_str(coord.outputPath, out_path, path_cap);
		if (out_w) *out_w = coord.width;
		if (out_h) *out_h = coord.height;
		if (out_size) *out_size = coord.sizeBytes;
	}
	[coord release];
	dispatch_release(sem);
	return rc;
}

static inline int vulpi_camera_ios_pick(int quality, int multiple, int limit,
    char *out_paths, int paths_cap) {
	(void)multiple;
	(void)limit;
	PHAuthorizationStatus pauth = [PHPhotoLibrary authorizationStatus];
	if (pauth == PHAuthorizationStatusDenied || pauth == PHAuthorizationStatusRestricted) {
		return 2;
	}
	if ([NSThread isMainThread]) return 0;
	dispatch_semaphore_t sem = dispatch_semaphore_create(0);
	VulpiCameraCoordinator *coord = [[VulpiCameraCoordinator alloc] init];
	coord.sem = sem;
	coord.quality = quality;
	coord.resultCode = 0;
	dispatch_async(dispatch_get_main_queue(), ^{
		@autoreleasepool {
			UIViewController *host = vulpi_cam_top_vc();
			if (host == nil) {
				dispatch_semaphore_signal(sem);
				return;
			}
			UIImagePickerController *picker = [[UIImagePickerController alloc] init];
			picker.sourceType = UIImagePickerControllerSourceTypePhotoLibrary;
			picker.delegate = coord;
			[host presentViewController:picker animated:YES completion:nil];
			[picker release];
		}
	});
	dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_SEC));
	int rc = coord.resultCode;
	if (rc == 1 && coord.outputPath != nil) {
		vulpi_cam_copy_str(coord.outputPath, out_paths, paths_cap);
	}
	[coord release];
	dispatch_release(sem);
	return rc;
}

static inline int vulpi_camera_ios_scan_barcode(const char *formats_csv, int timeout_ms, int front,
    char *out_val, int val_cap, char *out_fmt, int fmt_cap) {
	(void)formats_csv;
	AVAuthorizationStatus auth = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
	if (auth == AVAuthorizationStatusDenied || auth == AVAuthorizationStatusRestricted) {
		return 2;
	}
	if ([NSThread isMainThread]) return 0;
	dispatch_semaphore_t sem = dispatch_semaphore_create(0);
	VulpiCameraCoordinator *coord = [[VulpiCameraCoordinator alloc] init];
	coord.sem = sem;
	coord.resultCode = 3;
	dispatch_async(dispatch_get_main_queue(), ^{
		@autoreleasepool {
			UIViewController *host = vulpi_cam_top_vc();
			AVCaptureDevicePosition pos = front ? AVCaptureDevicePositionFront : AVCaptureDevicePositionBack;
			AVCaptureDeviceDiscoverySession *ds = [AVCaptureDeviceDiscoverySession
			    discoverySessionWithDeviceTypes:@[AVCaptureDeviceTypeBuiltInWideAngleCamera]
			    mediaType:AVMediaTypeVideo position:pos];
			AVCaptureDevice *dev = [ds.devices firstObject];
			if (host == nil || dev == nil) {
				coord.resultCode = 0;
				dispatch_semaphore_signal(sem);
				return;
			}
			NSError *err = nil;
			AVCaptureDeviceInput *inp = [AVCaptureDeviceInput deviceInputWithDevice:dev error:&err];
			if (inp == nil) {
				coord.resultCode = 0;
				dispatch_semaphore_signal(sem);
				return;
			}
			AVCaptureSession *sess = [[AVCaptureSession alloc] init];
			if ([sess canAddInput:inp]) [sess addInput:inp];
			AVCaptureMetadataOutput *out = [[AVCaptureMetadataOutput alloc] init];
			if ([sess canAddOutput:out]) {
				[sess addOutput:out];
				[out setMetadataObjectsDelegate:coord queue:dispatch_get_main_queue()];
				out.metadataObjectTypes = out.availableMetadataObjectTypes;
			}
			UIViewController *svc = [[UIViewController alloc] init];
			AVCaptureVideoPreviewLayer *layer = [AVCaptureVideoPreviewLayer layerWithSession:sess];
			layer.frame = svc.view.bounds;
			layer.videoGravity = AVLayerVideoGravityResizeAspectFill;
			[svc.view.layer addSublayer:layer];
			coord.session = sess;
			coord.scannerVC = svc;
			[host presentViewController:svc animated:YES completion:nil];
			dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
				[sess startRunning];
			});
			[out release];
			[sess release];
			[svc release];
		}
	});
	int64_t wait_ns = (int64_t)(timeout_ms > 0 ? timeout_ms : 15000) * NSEC_PER_MSEC;
	dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, wait_ns));
	int rc = coord.resultCode;
	if (rc == 1) {
		vulpi_cam_copy_str(coord.barcodeValue, out_val, val_cap);
		vulpi_cam_copy_str(coord.barcodeFormat, out_fmt, fmt_cap);
	}
	dispatch_async(dispatch_get_main_queue(), ^{
		[coord.session stopRunning];
		if (coord.scannerVC != nil && coord.scannerVC.presentingViewController != nil) {
			[coord.scannerVC dismissViewControllerAnimated:YES completion:nil];
		}
		[coord release];
	});
	dispatch_release(sem);
	return rc;
}
#endif

#endif
