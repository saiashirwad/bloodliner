// What only macOS can do for us: saving a file so it stays the same file to Finder, telling when
// another app changes one, and taking files that are dropped on the window. `src/files.blood` is the
// only caller.
#import <AppKit/AppKit.h>
#import <CoreServices/CoreServices.h>
#import <copyfile.h>
#import <errno.h>
#import <fcntl.h>
#import <pthread.h>
#import <stdatomic.h>
#import <sys/attr.h>
#import <sys/stat.h>
#import <sys/time.h>
#import <unistd.h>

// Saving

// Finder shows and sorts by when a file was made and when it came to its folder. `which` is one of
// those two. Not every disk knows the second, so they're asked for one at a time.
typedef struct __attribute__((packed)) { uint32_t size; struct timespec when; } Date;

static Date read_date(int file, attrgroup_t which) {
    struct attrlist want = { .bitmapcount = ATTR_BIT_MAP_COUNT, .commonattr = which };
    Date date = { 0 };
    if (fgetattrlist(file, &want, &date, sizeof date, 0) != 0) date.size = 0;
    return date;
}

static void write_date(int file, attrgroup_t which, Date date) {
    struct attrlist want = { .bitmapcount = ATTR_BIT_MAP_COUNT, .commonattr = which };
    struct timespec when = date.when;
    if (date.size == sizeof date) (void)fsetattrlist(file, &want, &when, sizeof when, 0);
}

// Tags, comments and everything else apps attach to a file, who may read it, and its dates. Not every
// disk can hold all of it. What you wrote matters more, so what doesn't fit is left behind.
static void copy_belongings(int from, int to) {
    if (fcopyfile(from, to, NULL, COPYFILE_METADATA) == 0) return;
    (void)fcopyfile(from, to, NULL, COPYFILE_XATTR);
    (void)fcopyfile(from, to, NULL, COPYFILE_ACL);
    (void)fcopyfile(from, to, NULL, COPYFILE_STAT);
}

static int write_all(int file, const uint8_t *bytes, size_t len) {
    while (len > 0) {
        ssize_t wrote = write(file, bytes, len);
        if (wrote < 0 && errno == EINTR) continue;
        if (wrote < 0) return errno;
        bytes += wrote;
        len -= (size_t)wrote;
    }
    return 0;
}

// Makes sure the text reaches the disk before the new name does. After a power cut the file has the
// old text or the new, and never half of it. Waiting until it's all really there takes much longer.
static int keep_in_order(int file) {
    if (fcntl(file, F_BARRIERFSYNC) == 0 || fcntl(file, F_FULLFSYNC) == 0 || fsync(file) == 0) return 0;
    return errno;
}

static int fill(int file, int old, const uint8_t *bytes, size_t len) {
    if (old >= 0) copy_belongings(old, file);
    int wrong = write_all(file, bytes, len);
    if (wrong) return wrong;
    // It was changed just now, even if there's nothing in it.
    (void)futimes(file, NULL);
    if (old >= 0) {
        write_date(file, ATTR_CMN_CRTIME, read_date(old, ATTR_CMN_CRTIME));
        write_date(file, ATTR_CMN_ADDEDTIME, read_date(old, ATTR_CMN_ADDEDTIME));
    }
    return keep_in_order(file);
}

// Closes the old file too.
static int replace(const char *path, int old, const uint8_t *bytes, size_t len) {
    static _Atomic unsigned count;
    const char *slash = strrchr(path, '/');
    int folder = slash ? (int)(slash - path) + 1 : 0;
    char *spare = NULL;
    // Not named after the note, whose name can already be as long as names get.
    if (asprintf(&spare, "%.*s.bloodliner-%d-%u-%08x.tmp", folder, path, getpid(), atomic_fetch_add(&count, 1), arc4random()) < 0) spare = NULL;
    // Until it has the old file's permissions, it's only ours to read.
    int file = spare ? open(spare, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, old >= 0 ? 0600 : 0666) : -1;
    int wrong = file < 0 ? (spare ? errno : ENOMEM) : fill(file, old, bytes, len);
    // Some network disks won't replace a file that's open.
    if (old >= 0) close(old);
    if (file < 0) { free(spare); return wrong; }
    // They may also only say now that they're full.
    if (close(file) != 0 && !wrong) wrong = errno;
    if (!wrong && rename(spare, path) != 0) wrong = errno;
    if (wrong) unlink(spare);
    free(spare);
    return wrong;
}

// Puts new text in a file, or makes one. Answers 0, or what went wrong as macOS numbers it, and then
// the file is as it was. The path has to be the real one, because a link would be replaced.
int32_t bloodliner_file_save(const uint8_t *path, size_t path_len, const uint8_t *bytes, size_t len) {
    if (path_len == 0 || memchr(path, 0, path_len)) return EINVAL;
    char *name = strndup((const char *)path, path_len);
    if (!name) return ENOMEM;
    // A new file could replace one we may not write to. Opening it that way asks macOS first.
    int old = open(name, O_RDWR | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    int wrong = old < 0 && errno != ENOENT ? errno : 0;
    struct stat about;
    if (old >= 0 && fstat(old, &about) != 0) wrong = errno;
    else if (old >= 0 && !S_ISREG(about.st_mode)) wrong = EINVAL;
    if (!wrong) wrong = replace(name, old, bytes, len);
    else if (old >= 0) close(old);
    free(name);
    return wrong;
}

// Names

// Puts accents together with their letters, which only ever makes a name shorter. Answers how long it
// is now, or 0 if it can't be done.
uint64_t bloodliner_file_compose(const uint8_t *name, size_t name_len, uint8_t *out, size_t out_len) {
    @autoreleasepool {
        NSString *text = [[NSString alloc] initWithBytes:name length:name_len encoding:NSUTF8StringEncoding];
        NSData *data = [text.precomposedStringWithCanonicalMapping dataUsingEncoding:NSUTF8StringEncoding];
        if (data.length == 0 || data.length > out_len) return 0;
        memcpy(out, data.bytes, data.length);
        return data.length;
    }
}

// A pipe wakes the window up from another thread, or from in between its turns.
static void open_pipe(int ends[2]) {
    if (ends[0] >= 0 || pipe(ends) != 0) return;
    for (int i = 0; i < 2; i++) {
        fcntl(ends[i], F_SETFL, O_NONBLOCK);
        fcntl(ends[i], F_SETFD, FD_CLOEXEC);
    }
}

static void empty_pipe(int ends[2]) {
    char bytes[64];
    while (read(ends[0], bytes, sizeof bytes) > 0) {}
}

// Watching

static FSEventStreamRef watching;
static _Atomic uint64_t changes;
static int change_ends[2] = { -1, -1 };

// `start` is where a path goes on after the folder we watch.
static void something_changed(ConstFSEventStreamRef stream, void *start, size_t count, void *paths, const FSEventStreamEventFlags *flags, const FSEventStreamEventId *ids) {
    (void)stream, (void)flags, (void)ids;
    for (size_t i = 0; i < count; i++) {
        const char *path = ((const char **)paths)[i];
        const char *inside = strlen(path) > (size_t)start ? path + (size_t)start : "";
        // Finder and Git write hidden files all the time, and they're never notes.
        if (strstr(inside, "/.") || strstr(inside, "/node_modules")) continue;
        atomic_fetch_add(&changes, 1);
        (void)!write(change_ends[1], "", 1);
        return;
    }
}

// Watches a folder and everything in it, and no longer the folder before it. What this app changes
// itself doesn't count.
void bloodliner_file_watch(const uint8_t *path, size_t path_len) {
    open_pipe(change_ends);
    if (watching) {
        FSEventStreamStop(watching);
        FSEventStreamInvalidate(watching);
        FSEventStreamRelease(watching);
        watching = NULL;
    }
    @autoreleasepool {
        NSString *folder = [[NSString alloc] initWithBytes:path length:path_len encoding:NSUTF8StringEncoding];
        // It tells us real paths, so any links on the way there have to be followed.
        char *real = folder ? realpath(folder.fileSystemRepresentation, NULL) : NULL;
        if (!real) return;
        FSEventStreamContext about = { .info = (void *)strlen(real) };
        FSEventStreamCreateFlags how = kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagIgnoreSelf | kFSEventStreamCreateFlagFileEvents;
        watching = FSEventStreamCreate(NULL, something_changed, &about, (__bridge CFArrayRef)@[ @(real) ], kFSEventStreamEventIdSinceNow, 0.2, how);
        free(real);
        if (!watching) return;
        FSEventStreamSetDispatchQueue(watching, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        FSEventStreamStart(watching);
    }
}

// Can be read from as soon as something has changed.
int32_t bloodliner_file_change_wake(void) { open_pipe(change_ends); return change_ends[0]; }

// How often something has changed since the app started.
uint64_t bloodliner_file_changes(void) {
    if (change_ends[0] >= 0) empty_pipe(change_ends);
    return atomic_load(&changes);
}

// Dropping

// The UI kit doesn't pass on dropped files, but macOS lets any view in a window take them. So ours
// lies underneath everything the kit draws, where it's never seen or clicked. A drop goes to the
// front view that asked for files, and the kit's views don't ask.
//
// All of this happens on the main thread, in between the app's turns.

@interface BloodlinerDrop : NSObject
@property NSData *paths;
@property NSPoint place;
@end
@implementation BloodlinerDrop
@end

static NSMutableArray<BloodlinerDrop *> *drops;
static int drop_ends[2] = { -1, -1 };

static void open_drops(void) {
    if (!drops) drops = [NSMutableArray new];
    open_pipe(drop_ends);
}

static NSArray<NSURL *> *files_on(NSPasteboard *board) {
    return [board readObjectsForClasses:@[ NSURL.class ] options:@{ NSPasteboardURLReadingFileURLsOnlyKey: @YES }];
}

@interface BloodlinerDropView : NSView
@end

@implementation BloodlinerDropView
// The kit counts from the top left.
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)drag {
    if (files_on(drag.draggingPasteboard).count == 0) return NSDragOperationNone;
    // A copy, or whatever else the other app allows. We never take the file away from it.
    for (NSNumber *way in @[ @(NSDragOperationCopy), @(NSDragOperationLink), @(NSDragOperationGeneric) ]) {
        if (drag.draggingSourceOperationMask & way.unsignedIntegerValue) return way.unsignedIntegerValue;
    }
    return NSDragOperationNone;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)drag {
    NSMutableData *paths = [NSMutableData data];
    for (NSURL *url in files_on(drag.draggingPasteboard)) {
        // Finder can give a number instead of a path.
        NSString *path = url.filePathURL.path;
        if (path.length == 0) continue;
        if (paths.length > 0) [paths appendBytes:"" length:1];
        [paths appendData:[path dataUsingEncoding:NSUTF8StringEncoding]];
    }
    if (paths.length == 0) return NO;
    BloodlinerDrop *drop = [BloodlinerDrop new];
    drop.paths = paths;
    drop.place = [self convertPoint:drag.draggingLocation fromView:nil];
    [drops addObject:drop];
    (void)!write(drop_ends[1], "", 1);
    return YES;
}
@end

// Puts our view in the app's window. It's there already on every turn but the first.
static void lie_in_wait(void) {
    static __weak BloodlinerDropView *ours;
    if (ours.window || !NSApp) return;
    for (NSWindow *window in NSApp.windows) {
        // Dialogs are panels.
        if ([window isKindOfClass:NSPanel.class] || !(window.styleMask & NSWindowStyleMaskTitled) || !window.contentView) continue;
        BloodlinerDropView *view = [[BloodlinerDropView alloc] initWithFrame:window.contentView.bounds];
        view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [view registerForDraggedTypes:@[ NSPasteboardTypeFileURL ]];
        [window.contentView addSubview:view positioned:NSWindowBelow relativeTo:nil];
        ours = view;
        return;
    }
}

// Can be read from as soon as something is dropped.
int32_t bloodliner_file_drop_wake(void) { open_drops(); return drop_ends[0]; }

// How many bytes the paths of the next drop take up. 0 means nothing was dropped.
uint64_t bloodliner_file_drop_size(void) {
    if (!pthread_main_np()) return 0;
    open_drops();
    @autoreleasepool { lie_in_wait(); }
    empty_pipe(drop_ends);
    return drops.firstObject.paths.length;
}

// The paths of the next drop with a zero byte in between, and where it landed. Then it's forgotten.
void bloodliner_file_drop_take(uint8_t *out, size_t out_len, float *x, float *y) {
    BloodlinerDrop *drop = drops.firstObject;
    if (!drop) return;
    memcpy(out, drop.paths.bytes, MIN(out_len, drop.paths.length));
    *x = (float)drop.place.x;
    *y = (float)drop.place.y;
    [drops removeObjectAtIndex:0];
}
