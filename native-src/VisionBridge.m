#import "VisionBridge.h"
#import <Vision/Vision.h>
#import <CoreVideo/CoreVideo.h>

static void releasePixelData(void *info, const void *data, size_t size) {
  free((void *)data);
}

static CGImageRef _Nullable imageFromPixelBuffer(CVPixelBufferRef pb) {
  CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
  void *base = CVPixelBufferGetBaseAddress(pb);
  if (!base) { CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly); return NULL; }
  size_t w = CVPixelBufferGetWidth(pb);
  size_t h = CVPixelBufferGetHeight(pb);
  size_t bpr = CVPixelBufferGetBytesPerRow(pb);
  OSType fmt = CVPixelBufferGetPixelFormatType(pb);
  size_t len = bpr * h;
  uint8_t *copy = (uint8_t *)malloc(len);
  memcpy(copy, base, len);
  CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);

  CGColorSpaceRef cs = NULL;
  CGBitmapInfo info = 0;
  size_t bpp = 4;
  if (fmt == kCVPixelFormatType_32BGRA || fmt == kCVPixelFormatType_32ARGB) {
    cs = CGColorSpaceCreateDeviceRGB();
    info = kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst;
    if (fmt == kCVPixelFormatType_32ARGB) info = kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedFirst;
  } else if (fmt == kCVPixelFormatType_OneComponent8) {
    cs = CGColorSpaceCreateDeviceGray();
    bpp = 1;
    info = 0;
  } else {
    free(copy);
    return NULL;
  }
  CGDataProviderRef prov = CGDataProviderCreateWithData(NULL, copy, len, releasePixelData);
  CGImageRef out = CGImageCreate(w, h, 8, bpp * 8, bpr, cs, info, prov, NULL, false, kCGRenderingIntentDefault);
  CGDataProviderRelease(prov);
  CGColorSpaceRelease(cs);
  return out;
}

@implementation VisionBridge

+ (NSImage * _Nullable)foregroundCutoutForImage:(NSImage * _Nonnull)image error:(NSError * _Nullable * _Nullable)error {
  CGImageRef cg = [image CGImageForProposedRect:NULL context:nil hints:nil];
  if (!cg) {
    if (error) *error = [NSError errorWithDomain:@"VisionBridge" code:0 userInfo:@{NSLocalizedDescriptionKey:@"无法读取图片像素"}];
    return nil;
  }
  Class reqClass = NSClassFromString(@"VNGenerateForegroundInstanceMaskRequest");
  if (!reqClass) {
    if (error) *error = [NSError errorWithDomain:@"VisionBridge" code:1 userInfo:@{NSLocalizedDescriptionKey:@"系统不支持 AI 前景分割"}];
    return nil;
  }
  id request = [[reqClass alloc] init];
  VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:cg options:@{}];
  NSError *err = nil;
  if (![handler performRequests:@[request] error:&err]) {
    if (error) *error = err;
    return nil;
  }
  NSArray *results = [request valueForKey:@"results"];
  if (!results || results.count == 0) {
    if (error) *error = [NSError errorWithDomain:@"VisionBridge" code:2 userInfo:@{NSLocalizedDescriptionKey:@"未识别到前景主体"}];
    return nil;
  }
  id obs = results.firstObject;
  NSIndexSet *instances = [obs valueForKey:@"allInstances"];
  if (!instances || instances.count == 0) {
    if (error) *error = [NSError errorWithDomain:@"VisionBridge" code:3 userInfo:@{NSLocalizedDescriptionKey:@"未检测到主体实例"}];
    return nil;
  }
  SEL sel = sel_registerName("generateMaskedImageOfInstances:fromRequestHandler:croppedToInstancesExtent:error:");
  NSMethodSignature *sig = [obs methodSignatureForSelector:sel];
  if (!sig) {
    if (error) *error = [NSError errorWithDomain:@"VisionBridge" code:4 userInfo:@{NSLocalizedDescriptionKey:@"系统分割接口不匹配"}];
    return nil;
  }
  NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
  inv.target = obs;
  inv.selector = sel;
  [inv setArgument:&instances atIndex:2];
  [inv setArgument:&handler atIndex:3];
  BOOL crop = NO;
  [inv setArgument:&crop atIndex:4];
  [inv setArgument:&err atIndex:5];
  [inv invoke];
  CVPixelBufferRef pb = NULL;
  [inv getReturnValue:&pb];
  if (!pb || err) {
    if (error) *error = err ?: [NSError errorWithDomain:@"VisionBridge" code:5 userInfo:@{NSLocalizedDescriptionKey:@"生成透明主体失败"}];
    return nil;
  }
  CGImageRef out = imageFromPixelBuffer(pb);
  CVPixelBufferRelease(pb);
  if (!out) return nil;
  NSImage *result = [[NSImage alloc] initWithCGImage:out size:NSMakeSize(CGImageGetWidth(out), CGImageGetHeight(out))];
  CGImageRelease(out);
  return result;
}

@end
