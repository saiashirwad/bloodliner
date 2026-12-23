// Saves a file so that it stays the same file to Finder. `src/files.blood` is the only caller.
#import <Foundation/Foundation.h>
#import <copyfile.h>
#import <errno.h>
#import <fcntl.h>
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
