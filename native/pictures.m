// Reads pictures with ImageIO, so every format macOS knows works, turned the right way up. The size
// comes from the header alone. Pixels are made on another thread, which writes a byte to a pipe when
// it's done, so the app can sleep until then. `src/pictures.blood` is the only caller.
#import <Accelerate/Accelerate.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <fcntl.h>
#import <stdatomic.h>
#import <unistd.h>

// More than this isn't a photo. Opening it could use up all the memory.
static const uint64_t MOST_PIXELS = 400000000;

enum { WAITING = 0, READY = 1, BROKEN = -1 };

typedef struct {
    _Atomic int state;
    uint32_t w, h;
    uint8_t *pixels;
} Job;

static int wake_ends[2] = { -1, -1 };

static void open_wake(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (pipe(wake_ends) != 0) return;
        for (int i = 0; i < 2; i++) {
            fcntl(wake_ends[i], F_SETFL, O_NONBLOCK);
            fcntl(wake_ends[i], F_SETFD, FD_CLOEXEC);
        }
    });
}

static CGImageSourceRef open_picture(NSString *path) CF_RETURNS_RETAINED {
    if (path == nil) return NULL;
    NSDictionary *how = @{ (id)kCGImageSourceShouldCache: @NO };
    return CGImageSourceCreateWithURL((CFURLRef)[NSURL fileURLWithPath:path], (CFDictionaryRef)how);
}

static NSString *text(const uint8_t *bytes, size_t len) {
    return [[NSString alloc] initWithBytes:bytes length:len encoding:NSUTF8StringEncoding];
}

// Its width and height in pixels, the right way up. Answers 0 if it isn't a picture.
int32_t bloodliner_picture_size(const uint8_t *path, size_t path_len, uint32_t *w, uint32_t *h) {
    @autoreleasepool {
        CGImageSourceRef source = open_picture(text(path, path_len));
        if (!source) return 0;
        size_t which = CGImageSourceGetPrimaryImageIndex(source);
        NSDictionary *about = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, which, NULL));
        CFRelease(source);
        uint64_t wide = [about[(id)kCGImagePropertyPixelWidth] unsignedLongLongValue];
        uint64_t high = [about[(id)kCGImagePropertyPixelHeight] unsignedLongLongValue];
        if (wide == 0 || high == 0 || wide > MOST_PIXELS / high) return 0;
        // 5 to 8 are lying on their side.
        bool side = [about[(id)kCGImagePropertyOrientation] intValue] >= 5;
        *w = (uint32_t)(side ? high : wide);
        *h = (uint32_t)(side ? wide : high);
        return 1;
    }
}

// The window wants plain colour next to alpha, and Core Graphics only draws them multiplied.
static uint8_t *draw(CGImageRef image, uint32_t w, uint32_t h) {
    size_t row = (size_t)w * 4;
    uint8_t *pixels = calloc(h, row);
    if (!pixels) return NULL;
    CGColorSpaceRef colors = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef page = CGBitmapContextCreate(pixels, w, h, 8, row, colors, (uint32_t)kCGImageAlphaPremultipliedLast | (uint32_t)kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(colors);
    if (!page) { free(pixels); return NULL; }
    CGContextSetInterpolationQuality(page, kCGInterpolationHigh);
    CGContextSetBlendMode(page, kCGBlendModeCopy);
    CGContextDrawImage(page, CGRectMake(0, 0, w, h), image);
    CGContextRelease(page);
    vImage_Buffer all = { pixels, h, w, row };
    vImageUnpremultiplyData_RGBA8888(&all, &all, kvImageNoFlags);
    return pixels;
}

static uint8_t *decode(NSString *path, uint32_t w, uint32_t h) {
    CGImageSourceRef source = open_picture(path);
    if (!source) return NULL;
    // Asking for a small one lets JPEG and HEIC skip most of the work.
    NSDictionary *how = @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (id)kCGImageSourceShouldCacheImmediately: @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize: @(MAX(w, h)),
    };
    CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), (CFDictionaryRef)how);
    CFRelease(source);
    if (!image) return NULL;
    uint8_t *pixels = draw(image, w, h);
    CGImageRelease(image);
    return pixels;
}

// Starts making the pixels of a picture, w by h. Whoever starts one has to take it when it's done.
uint64_t bloodliner_picture_start(const uint8_t *path, size_t path_len, uint32_t w, uint32_t h) {
    open_wake();
    NSString *file = text(path, path_len);
    Job *job = calloc(1, sizeof(Job));
    if (!job) return 0;
    job->w = w;
    job->h = h;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool { job->pixels = decode(file, w, h); }
        atomic_store(&job->state, job->pixels ? READY : BROKEN);
        (void)!write(wake_ends[1], "", 1);
    });
    return (uint64_t)(uintptr_t)job;
}

int32_t bloodliner_picture_state(uint64_t job) {
    return job ? atomic_load(&((Job *)(uintptr_t)job)->state) : BROKEN;
}

// Copies the pixels out, red green blue alpha, and forgets the job. Only once it isn't waiting.
void bloodliner_picture_take(uint64_t ticket, uint8_t *out, size_t out_len) {
    Job *job = (Job *)(uintptr_t)ticket;
    if (!job) return;
    if (job->pixels) memcpy(out, job->pixels, MIN(out_len, (size_t)job->w * job->h * 4));
    free(job->pixels);
    free(job);
}

// Can be read from as soon as a picture is done.
int32_t bloodliner_picture_wake(void) { open_wake(); return wake_ends[0]; }

void bloodliner_picture_hush(void) {
    char bytes[64];
    open_wake();
    while (read(wake_ends[0], bytes, sizeof bytes) > 0) {}
}
