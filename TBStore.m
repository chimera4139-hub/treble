#import "TBStore.h"
#import "TBTheme.h"
#import "TBRemux.h"
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <ImageIO/ImageIO.h>
#import <unistd.h>

NSString *const TBChanged = @"TBChanged";
NSString *TBRoot(void) { return @"/var/mobile/Media/Treble"; }
float TBClampRate(float r) { if (!(r > 0)) return 1; return r < .7f ? .7f : (r > 1.3f ? 1.3f : r); }

void TBLogMsg(NSString *m) {
    static dispatch_queue_t q; static dispatch_once_t o;
    dispatch_once(&o, ^{ q = dispatch_queue_create("treble.log", DISPATCH_QUEUE_SERIAL); });
    NSString *line = [NSString stringWithFormat:@"%@  %@\n", [NSDate date], m];
    dispatch_async(q, ^{
        NSString *p = [TBRoot() stringByAppendingPathComponent:@".data/log.txt"];
        NSFileManager *fm = [NSFileManager defaultManager];
        NSDictionary *at = [fm attributesOfItemAtPath:p error:nil];
        if (!at || [at fileSize] > 200000) [@"" writeToFile:p atomically:NO encoding:NSUTF8StringEncoding error:nil];
        NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:p]; if (!h) return;
        [h seekToEndOfFile]; [h writeData:[line dataUsingEncoding:NSUTF8StringEncoding]]; [h closeFile];
    });
}

NSArray *TBPresetNames(void) {
    return @[@"Flat",@"Bass Boost",@"Bass Reducer",@"Treble Boost",@"Treble Reducer",@"Rock",@"Pop",@"Jazz",
             @"Classical",@"Vocal Boost",@"Electronic",@"Hip-Hop",@"Acoustic",@"Loudness",@"Late Night"];
}
NSArray *TBPresetGains(NSString *n) {
    static NSDictionary *d;
    if (!d) d = @{
        @"Flat":@[@0,@0,@0,@0,@0,@0,@0,@0,@0,@0],
        @"Bass Boost":@[@7,@6,@5,@3,@1,@0,@0,@0,@0,@0],
        @"Bass Reducer":@[@-6,@-5,@-4,@-2,@0,@0,@0,@0,@0,@0],
        @"Treble Boost":@[@0,@0,@0,@0,@0,@1,@3,@5,@6,@7],
        @"Treble Reducer":@[@0,@0,@0,@0,@0,@-1,@-3,@-5,@-6,@-7],
        @"Rock":@[@5,@4,@2,@-1,@-2,@-1,@2,@4,@5,@5],
        @"Pop":@[@-1,@1,@3,@4,@3,@0,@-1,@-1,@1,@2],
        @"Jazz":@[@3,@2,@1,@2,@-2,@-2,@0,@1,@2,@3],
        @"Classical":@[@4,@3,@2,@2,@-1,@-1,@0,@2,@3,@4],
        @"Vocal Boost":@[@-3,@-2,@-1,@1,@4,@4,@3,@1,@0,@-1],
        @"Electronic":@[@5,@4,@1,@0,@-2,@2,@1,@2,@4,@5],
        @"Hip-Hop":@[@5,@5,@2,@3,@-1,@-1,@2,@0,@2,@3],
        @"Acoustic":@[@4,@3,@2,@1,@2,@2,@3,@3,@3,@2],
        @"Loudness":@[@6,@4,@0,@0,@-1,@0,@0,@-1,@4,@2],
        @"Late Night":@[@-4,@-2,@0,@2,@3,@3,@2,@0,@-2,@-4]};
    return d[n];
}

#pragma mark ID3 fallback (for files iOS can't read tags from)
static NSString *ID3Text(const unsigned char *b, size_t n) {
    if (n < 2) return nil;
    unsigned char enc = b[0];
    NSStringEncoding e = enc == 0 ? NSISOLatin1StringEncoding : enc == 1 ? NSUTF16StringEncoding : enc == 2 ? NSUTF16BigEndianStringEncoding : NSUTF8StringEncoding;
    NSString *s = [[NSString alloc] initWithBytes:b + 1 length:n - 1 encoding:e];
    if (!s) return nil;
    NSRange z = [s rangeOfString:@"\0"]; if (z.location != NSNotFound) s = [s substringToIndex:z.location];
    s = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return s.length ? s : nil;
}
static NSData *ID3Picture(const char *fid, const unsigned char *b, size_t n) {
    if (n < 8) return nil;
    unsigned char enc = b[0]; size_t p = 1;
    if (!strcmp(fid, "PIC")) p += 3; else { while (p < n && b[p]) p++; p++; }
    p++;   // picture type
    if (enc == 1 || enc == 2) { while (p + 1 < n && (b[p] || b[p + 1])) p += 2; p += 2; }
    else { while (p < n && b[p]) p++; p++; }
    return p < n ? [NSData dataWithBytes:b + p length:n - p] : nil;
}
static void ID3CB(void *ctx, const char *fid, const unsigned char *b, size_t n) {
    NSMutableDictionary *d = (__bridge NSMutableDictionary *)ctx;
    NSString *k = nil;
    if (!strcmp(fid, "TIT2") || !strcmp(fid, "TT2")) k = @"title";
    else if (!strcmp(fid, "TPE1") || !strcmp(fid, "TP1")) k = @"artist";
    else if (!strcmp(fid, "TALB") || !strcmp(fid, "TAL")) k = @"album";
    else if (!strcmp(fid, "TYER") || !strcmp(fid, "TDRC") || !strcmp(fid, "TYE")) k = @"year";
    if (k && !d[k]) { NSString *v = ID3Text(b, n); if (v) d[k] = v; }
    if ((!strcmp(fid, "APIC") || !strcmp(fid, "PIC")) && !d[@"art"]) { NSData *a = ID3Picture(fid, b, n); if (a.length > 100) d[@"art"] = a; }
}
static NSDictionary *ReadID3(NSString *path) {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    tb_id3_frames(path.fileSystemRepresentation, ID3CB, (__bridge void *)d);
    return d;
}

@implementation TBStore {
    NSCache *_cache, *_big; int _uid; BOOL _scanning, _savePending;
    dispatch_queue_t _ioQ, _artQ; NSMutableDictionary *_sortCache; int _sortVer; NSMutableSet *_noArt;
}

+ (TBStore *)shared {
    static TBStore *s; static dispatch_once_t o;
    dispatch_once(&o, ^{ s = [TBStore new]; [s load]; });
    return s;
}
- (NSString *)dataDir { return [TBRoot() stringByAppendingPathComponent:@".data"]; }

- (void)load {
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *d in @[@"Inbox", @".data/art", @".data/covers", @".data/conv"])
        [fm createDirectoryAtPath:[TBRoot() stringByAppendingPathComponent:d] withIntermediateDirectories:YES attributes:nil error:nil];
    _cache = [NSCache new]; _cache.countLimit = 300;
    _big = [NSCache new]; _big.totalCostLimit = 10 * 1024 * 1024;   // big covers are capped by memory, not count
    _ioQ = dispatch_queue_create("treble.save", DISPATCH_QUEUE_SERIAL);
    _artQ = dispatch_queue_create("treble.art", DISPATCH_QUEUE_SERIAL);
    dispatch_set_target_queue(_artQ, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0));
    _sortCache = [NSMutableDictionary dictionary]; _noArt = [NSMutableSet set];
    NSData *dt = [NSData dataWithContentsOfFile:[[self dataDir] stringByAppendingPathComponent:@"state.plist"]];
    NSDictionary *d = dt ? [NSPropertyListSerialization propertyListWithData:dt options:NSPropertyListMutableContainersAndLeaves format:NULL error:nil] : nil;
    if (dt && !d) TBLogMsg(@"state.plist could not be read");
    self.songs  = d[@"songs"]  ?: [NSMutableDictionary dictionary];
    self.pls    = d[@"pls"]    ?: [NSMutableArray array];
    self.queue  = [NSMutableDictionary dictionaryWithObject:(d[@"queue"] ?: [NSMutableArray array]) forKey:@"ids"];
    self.plays  = d[@"plays"]  ?: [NSMutableDictionary dictionary];
    self.recent = d[@"recent"] ?: [NSMutableArray array];
    self.searches = d[@"searches"] ?: [NSMutableArray array];
    self.sorts  = d[@"sorts"]  ?: [NSMutableDictionary dictionary];
    self.secs = [d[@"secs"] doubleValue];
    _uid = [d[@"uid"] intValue];
    self.theme = [d[@"theme"] intValue]; self.mode = [d[@"mode"] intValue];
    self.impMode = [d[@"impMode"] intValue];
    self.impKind = d[@"impKind"] ?: @"music";
    self.eqOn = d[@"eqOn"] ? [d[@"eqOn"] boolValue] : YES;
    self.keepPitch = d[@"keep"] ? [d[@"keep"] boolValue] : YES;
    self.eqPreset = d[@"eqPreset"] ?: @"Flat";
    self.eqGains = d[@"eqGains"] ?: [TBPresetGains(@"Flat") mutableCopy];
    self.kind = d[@"kind"] ?: @"all";
    for (NSMutableDictionary *s in [self.songs allValues]) { float r = [s[@"rate"] floatValue]; if (r != TBClampRate(r)) s[@"rate"] = @(TBClampRate(r)); }
    _version = 1;
}

#pragma mark saving
- (NSDictionary *)stateDict {
    return @{@"songs":self.songs, @"pls":self.pls, @"queue":self.queue[@"ids"], @"plays":self.plays,
        @"recent":self.recent, @"searches":self.searches, @"sorts":self.sorts, @"kind":self.kind ?: @"all",
        @"theme":@(self.theme), @"mode":@(self.mode), @"secs":@(self.secs), @"uid":@(_uid), @"impMode":@(self.impMode), @"impKind":self.impKind,
        @"eqOn":@(self.eqOn), @"keep":@(self.keepPitch), @"eqPreset":self.eqPreset, @"eqGains":self.eqGains};
}
- (void)write:(BOOL)sync {
    NSError *e = nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:[self stateDict] format:NSPropertyListBinaryFormat_v1_0 options:0 error:&e];
    if (!data) { TBLogMsg([NSString stringWithFormat:@"SAVE FAILED (bad data): %@", e]); return; }
    NSString *path = [[self dataDir] stringByAppendingPathComponent:@"state.plist"];
    void (^w)(void) = ^{ if (![data writeToFile:path atomically:YES]) TBLogMsg(@"SAVE FAILED: could not write state.plist (folder permissions?)"); };
    if (sync) dispatch_sync(_ioQ, w); else dispatch_async(_ioQ, w);
}
- (void)save {
    if (_savePending) return;
    _savePending = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!self->_savePending) return;
        self->_savePending = NO; [self write:NO];
    });
}
- (void)saveNow { _savePending = NO; [self write:YES]; }
- (void)libraryChanged { _version++; [self save]; [[NSNotificationCenter defaultCenter] postNotificationName:TBChanged object:nil]; }

#pragma mark queries
- (NSDictionary *)song:(NSString *)sid { return sid ? self.songs[sid] : nil; }
- (NSString *)path:(NSDictionary *)s { return [[TBRoot() stringByAppendingPathComponent:@"Inbox"] stringByAppendingPathComponent:s[@"path"]]; }
- (NSString *)playPath:(NSDictionary *)s { NSString *c = s[@"play"]; return c.length ? [[self dataDir] stringByAppendingPathComponent:c] : [self path:s]; }

- (NSArray *)allIds {
    NSMutableArray *a = [NSMutableArray arrayWithCapacity:self.songs.count];
    BOOL all = [self.kind isEqualToString:@"all"];
    for (NSString *k in self.songs) if (all || [self.songs[k][@"kind"] isEqualToString:self.kind]) [a addObject:k];
    return a;
}
static NSStringCompareOptions CMP = NSCaseInsensitiveSearch | NSNumericSearch | NSDiacriticInsensitiveSearch;
- (NSComparator)comparator:(NSString *)k {
    NSDictionary *S = self.songs;
    return ^NSComparisonResult(NSString *a, NSString *b) {
        NSDictionary *x = S[a], *y = S[b];
        if ([k isEqualToString:@"added"]) return [y[@"added"] compare:x[@"added"]];
        if ([k isEqualToString:@"year"])  { NSComparisonResult r = [y[@"year"] compare:x[@"year"]]; return r ?: [x[@"title"] compare:y[@"title"] options:CMP]; }
        NSComparisonResult r = [x[k] ?: @"" compare:y[k] ?: @"" options:CMP];
        if (r) return r;
        if (![k isEqualToString:@"album"]) { r = [x[@"album"] ?: @"" compare:y[@"album"] ?: @"" options:CMP]; if (r) return r; }
        return [x[@"title"] ?: @"" compare:y[@"title"] ?: @"" options:CMP];
    };
}
- (NSArray *)sorted:(NSArray *)ids by:(NSString *)k {
    if (!k.length || [k isEqualToString:@"custom"]) return ids;
    return [ids sortedArrayUsingComparator:[self comparator:k]];
}
- (NSArray *)sortedIndexes:(NSArray *)ids by:(NSString *)k {
    NSMutableArray *ix = [NSMutableArray arrayWithCapacity:ids.count];
    for (NSUInteger i = 0; i < ids.count; i++) [ix addObject:@(i)];
    if (!k.length || [k isEqualToString:@"custom"]) return ix;
    NSComparator c = [self comparator:k];
    [ix sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) { return c(ids[a.unsignedIntegerValue], ids[b.unsignedIntegerValue]); }];
    return ix;
}
- (NSArray *)sortedAll:(NSString *)key {
    if (_sortVer != _version) { [_sortCache removeAllObjects]; _sortVer = _version; }
    NSString *ck = [NSString stringWithFormat:@"%@|%@", self.kind, key];
    NSArray *hit = _sortCache[ck]; if (hit) return hit;
    NSArray *r = [self sorted:[self allIds] by:key]; _sortCache[ck] = r; return r;
}
- (NSString *)sortFor:(NSString *)screen { return self.sorts[screen] ?: @"title"; }
- (void)setSort:(NSString *)k for:(NSString *)screen { self.sorts[screen] = k; [self save]; }

- (NSMutableDictionary *)newPlaylistNamed:(NSString *)n ids:(NSArray *)ids kind:(NSString *)k {
    NSMutableDictionary *p = [@{@"id":[NSString stringWithFormat:@"p%d", __sync_add_and_fetch(&_uid, 1)],
        @"name":n ?: @"", @"desc":@"", @"cover":@"", @"kind":k ?: @"music",
        @"added":@([[NSDate date] timeIntervalSince1970]), @"sort":@"custom",
        @"ids":(ids ? [ids mutableCopy] : [NSMutableArray array])} mutableCopy];
    [self.pls addObject:p]; [self save];
    return p;
}

- (void)removeFilesFor:(NSDictionary *)s {
    NSFileManager *fm = [NSFileManager defaultManager]; NSString *sid = s[@"id"], *art = [[self dataDir] stringByAppendingPathComponent:@"art"];
    for (NSString *suf in @[@".jpg", @"_m.jpg", @"_l.jpg"]) [fm removeItemAtPath:[art stringByAppendingPathComponent:[sid stringByAppendingString:suf]] error:nil];
    if ([s[@"play"] length]) [fm removeItemAtPath:[[self dataDir] stringByAppendingPathComponent:s[@"play"]] error:nil];
}
- (void)forget:(NSString *)sid {
    NSDictionary *s = self.songs[sid]; if (!s) return;
    [self removeFilesFor:s];
    [self.songs removeObjectForKey:sid]; [self.queue[@"ids"] removeObject:sid]; [self.recent removeObject:sid]; [self.plays removeObjectForKey:sid];
    for (NSMutableDictionary *p in self.pls) [p[@"ids"] removeObject:sid];
}
- (void)deleteSong:(NSString *)sid {
    NSDictionary *s = self.songs[sid]; if (!s) return;
    [[NSFileManager defaultManager] removeItemAtPath:[self path:s] error:nil];
    [self forget:sid]; [self libraryChanged];
}

#pragma mark artwork
- (UIImage *)placeholder {
    static UIImage *p;
    if (!p) {
        UIGraphicsBeginImageContextWithOptions(CGSizeMake(60,60), YES, 2);
        [[UIColor colorWithRed:.72 green:.76 blue:.82 alpha:1] setFill]; UIRectFill(CGRectMake(0,0,60,60));
        [[UIColor whiteColor] set];
        [@"♪" drawInRect:CGRectMake(0,8,60,50) withFont:[UIFont boldSystemFontOfSize:34] lineBreakMode:NSLineBreakByClipping alignment:NSTextAlignmentCenter];
        p = UIGraphicsGetImageFromCurrentImageContext(); UIGraphicsEndImageContext();
    }
    return p;
}
static const int PX[3] = {120, 300, 640};
- (NSString *)artFile:(NSString *)sid size:(TBArtSize)sz {
    NSString *n = sz == TBArtS ? [sid stringByAppendingString:@".jpg"] : [NSString stringWithFormat:@"%@_%@.jpg", sid, sz == TBArtM ? @"m" : @"l"];
    return [[[self dataDir] stringByAppendingPathComponent:@"art"] stringByAppendingPathComponent:n];
}
// Shrinks a cover with ImageIO (never decodes the full-size picture) and saves it as a square JPEG.
static BOOL WriteSquare(CGImageSourceRef src, int px, NSString *file) {
    NSDictionary *opt = @{(id)kCGImageSourceCreateThumbnailFromImageAlways:@YES, (id)kCGImageSourceThumbnailMaxPixelSize:@(px * 1.4), (id)kCGImageSourceCreateThumbnailWithTransform:@YES};
    CGImageRef th = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opt);
    if (!th) return NO;
    CGFloat w = CGImageGetWidth(th), h = CGImageGetHeight(th); BOOL ok = NO;
    if (w > 0 && h > 0) {
        UIGraphicsBeginImageContextWithOptions(CGSizeMake(px, px), YES, 1);
        CGFloat sc = MAX(px / w, px / h);
        [[UIImage imageWithCGImage:th] drawInRect:CGRectMake((px - w * sc) / 2, (px - h * sc) / 2, w * sc, h * sc)];
        UIImage *im = UIGraphicsGetImageFromCurrentImageContext(); UIGraphicsEndImageContext();
        ok = [UIImageJPEGRepresentation(im, px > 200 ? .82 : .8) writeToFile:file atomically:YES];
    }
    CGImageRelease(th); return ok;
}
- (BOOL)writeArt:(NSData *)raw sid:(NSString *)sid {
    if (raw.length < 100) return NO;
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)raw, NULL); if (!src) return NO;
    BOOL ok = NO;
    for (int i = 2; i >= 0; i--) @autoreleasepool { ok = WriteSquare(src, PX[i], [self artFile:sid size:(TBArtSize)i]) || ok; }
    CFRelease(src); return ok;
}
static NSData *AssetArt(NSString *path) {
    AVURLAsset *a = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:path] options:nil];
    for (AVMetadataItem *i in a.commonMetadata)
        if ([i.commonKey isEqualToString:AVMetadataCommonKeyArtwork]) {
            id v = i.value; NSData *d = [v isKindOfClass:[NSData class]] ? v : ([v isKindOfClass:[NSDictionary class]] ? v[@"data"] : nil);
            if (d.length) return d;
        }
    return nil;
}
- (UIImage *)decode:(NSString *)file pt:(CGFloat)pt {
    UIImage *im = [UIImage imageWithContentsOfFile:file]; if (!im) return nil;
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(pt, pt), YES, 2);   // forces the JPEG decode here, off the main thread
    [im drawInRect:CGRectMake(0, 0, pt, pt)];
    UIImage *out = UIGraphicsGetImageFromCurrentImageContext(); UIGraphicsEndImageContext();
    return out;
}
// Runs on the art queue.
- (UIImage *)loadArtSid:(NSString *)sid src:(NSString *)src alt:(NSString *)alt size:(TBArtSize)sz {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *f = [self artFile:sid size:sz];
    BOOL tried; @synchronized (_noArt) { tried = [_noArt containsObject:sid]; }
    if (![fm fileExistsAtPath:f] && !tried) {   // older imports only kept a tiny thumbnail: pull the real cover out of the audio file once
        NSData *raw = nil;
        @autoreleasepool {
            raw = AssetArt(src);
            if (!raw && alt && ![alt isEqualToString:src]) raw = AssetArt(alt);
            if (!raw) raw = ReadID3(src)[@"art"];
            if (raw) [self writeArt:raw sid:sid];
        }
        if (!raw) @synchronized (_noArt) { [_noArt addObject:sid]; }
    }
    CGFloat pt = PX[sz] / 2;
    if ([fm fileExistsAtPath:f]) return [self decode:f pt:pt];
    NSString *small = [self artFile:sid size:TBArtS];
    if (sz != TBArtS && [fm fileExistsAtPath:small]) return [self decode:small pt:pt];
    return nil;
}
- (UIImage *)finish:(UIImage *)im size:(TBArtSize)sz themed:(BOOL)th {
    if (!im) {
        if (sz == TBArtS) im = [self placeholder];
        else { UIGraphicsBeginImageContextWithOptions(CGSizeMake(PX[sz] / 2, PX[sz] / 2), YES, 2); [[self placeholder] drawInRect:CGRectMake(0, 0, PX[sz] / 2, PX[sz] / 2)]; im = UIGraphicsGetImageFromCurrentImageContext(); UIGraphicsEndImageContext(); }
    }
    if (!th) return im;
    return sz == TBArtS ? [[TBTheme cur] art:im] : [[TBTheme cur] tile:im];
}
- (UIImage *)art:(NSDictionary *)s size:(TBArtSize)sz themed:(BOOL)th done:(void (^)(UIImage *))done {
    NSString *sid = s[@"id"];
    if (!sid) { return [self finish:nil size:sz themed:th]; }
    NSString *key = [NSString stringWithFormat:@"%@|%d|%d", sid, sz, th ? [TBTheme stamp] : -1];
    NSCache *c = sz == TBArtS ? _cache : _big;
    UIImage *hit = [c objectForKey:key]; if (hit || !done) return hit;
    NSString *src = [self path:s], *alt = [self playPath:s];
    dispatch_async(_artQ, ^{ @autoreleasepool {
        UIImage *im = [self finish:[self loadArtSid:sid src:src alt:alt size:sz] size:sz themed:th];
        [c setObject:im forKey:key cost:(NSUInteger)(im.size.width * im.size.height * im.scale * im.scale * 4)];
        dispatch_async(dispatch_get_main_queue(), ^{ done(im); });
    } });
    return nil;
}
- (UIImage *)plArt:(NSDictionary *)p size:(TBArtSize)sz themed:(BOOL)th done:(void (^)(UIImage *))done {
    if (![p[@"cover"] length]) { NSArray *ids = p[@"ids"]; return [self art:ids.count ? self.songs[ids[0]] : nil size:sz themed:th done:done]; }
    NSString *key = [NSString stringWithFormat:@"c%@|%@|%d|%d", p[@"id"], p[@"cover"], sz, th ? [TBTheme stamp] : -1];
    NSCache *c = sz == TBArtS ? _cache : _big;
    UIImage *hit = [c objectForKey:key]; if (hit || !done) return hit;
    NSString *f = [[[self dataDir] stringByAppendingPathComponent:@"covers"] stringByAppendingPathComponent:[p[@"id"] stringByAppendingString:@".jpg"]];
    dispatch_async(_artQ, ^{ @autoreleasepool {
        UIImage *im = [self finish:[self decode:f pt:PX[sz] / 2] size:sz themed:th];
        [c setObject:im forKey:key cost:(NSUInteger)(im.size.width * im.size.height * im.scale * im.scale * 4)];
        dispatch_async(dispatch_get_main_queue(), ^{ done(im); });
    } });
    return nil;
}
- (UIImage *)thumbForSong:(NSDictionary *)s {
    if (!s) return [self placeholder];
    NSString *key = [NSString stringWithFormat:@"%@|0|-1", s[@"id"]];
    UIImage *i = [_cache objectForKey:key]; if (i) return i;
    i = [self decode:[self artFile:s[@"id"] size:TBArtS] pt:60] ?: [self placeholder];
    [_cache setObject:i forKey:key]; return i;
}
- (UIImage *)thumbForPlaylist:(NSDictionary *)p {
    if ([p[@"cover"] length]) {
        UIImage *i = [self decode:[[[self dataDir] stringByAppendingPathComponent:@"covers"] stringByAppendingPathComponent:[p[@"id"] stringByAppendingString:@".jpg"]] pt:60];
        if (i) return i;
    }
    NSArray *ids = p[@"ids"];
    return [self thumbForSong:ids.count ? self.songs[ids[0]] : nil];
}
- (void)saveCover:(UIImage *)im forPlaylist:(NSMutableDictionary *)p {
    CGFloat S = 300;
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(S, S), YES, 2);
    CGFloat sc = MAX(S / im.size.width, S / im.size.height), w = im.size.width * sc, h = im.size.height * sc;
    [im drawInRect:CGRectMake((S - w) / 2, (S - h) / 2, w, h)];
    UIImage *sm = UIGraphicsGetImageFromCurrentImageContext(); UIGraphicsEndImageContext();
    [UIImageJPEGRepresentation(sm, .85) writeToFile:[[[self dataDir] stringByAppendingPathComponent:@"covers"] stringByAppendingPathComponent:[p[@"id"] stringByAppendingString:@".jpg"]] atomically:YES];
    p[@"cover"] = [NSString stringWithFormat:@"%d", (int)[[NSDate date] timeIntervalSince1970]];   // new value = fresh cache key
    [self save];
}
- (void)purge { [_cache removeAllObjects]; [_big removeAllObjects]; }

#pragma mark making files playable
// Some downloads are not what their name says (e.g. YouTube audio saved as ".mp3" is really fragmented MP4/AAC).
// This repackages them, without re-encoding, into a copy iOS 6 can open. Runs off the main thread.
- (NSDictionary *)fixFile:(NSString *)full sid:(NSString *)sid {
    long off = 0; int fmt = tb_sniff(full.fileSystemRepresentation, &off);
    NSString *ext = full.pathExtension.lowercaseString, *rel = nil, *dst = nil;
    NSString *conv = [[self dataDir] stringByAppendingPathComponent:@"conv"];
    BOOL mp4ext = [@[@"m4a", @"m4b", @"mp4"] containsObject:ext];
    if (fmt == TB_FMT_MP4_FRAGMENTED) {
        rel = [NSString stringWithFormat:@"conv/%@.aac", sid]; dst = [conv stringByAppendingPathComponent:[sid stringByAppendingString:@".aac"]];
        double secs = 0; int rc = tb_remux_fmp4_to_adts(full.fileSystemRepresentation, off, dst.fileSystemRepresentation, &secs);
        if (rc != 0) { TBLogMsg([NSString stringWithFormat:@"remux failed %d: %@", rc, full]); return @{@"bad":@"This file is a streaming-format download Treble couldn't repackage."}; }
        return @{@"play":rel, @"dur":@(secs)};
    }
    if (fmt == TB_FMT_MP4 && (off > 0 || !mp4ext)) {
        rel = [NSString stringWithFormat:@"conv/%@.m4a", sid]; dst = [conv stringByAppendingPathComponent:[sid stringByAppendingString:@".m4a"]];
        int rc = (off == 0 && link(full.fileSystemRepresentation, dst.fileSystemRepresentation) == 0) ? 0 : tb_copy_from(full.fileSystemRepresentation, off, dst.fileSystemRepresentation);
        return rc == 0 ? @{@"play":rel} : @{@"bad":@"Couldn't make a playable copy of this file."};
    }
    if ((fmt == TB_FMT_ADTS && ![ext isEqualToString:@"aac"]) || (fmt == TB_FMT_MP3 && ![ext isEqualToString:@"mp3"])) {
        NSString *e = fmt == TB_FMT_ADTS ? @"aac" : @"mp3";
        rel = [NSString stringWithFormat:@"conv/%@.%@", sid, e]; dst = [conv stringByAppendingPathComponent:[sid stringByAppendingPathExtension:e]];
        int rc = link(full.fileSystemRepresentation, dst.fileSystemRepresentation) == 0 ? 0 : tb_copy_from(full.fileSystemRepresentation, 0, dst.fileSystemRepresentation);
        return rc == 0 ? @{@"play":rel} : @{};
    }
    if (fmt == TB_FMT_WEBM) return @{@"bad":@"This file is WebM/Opus audio, which iOS 6 can't play. Convert it to MP3 or M4A on your PC."};
    return @{};
}
- (BOOL)needsFix:(NSString *)sid {
    NSMutableDictionary *s = self.songs[sid]; if (!s || s[@"chk"] || [s[@"play"] length]) return NO;
    s[@"chk"] = @1; [self save];
    NSString *full = [self path:s], *ext = full.pathExtension.lowercaseString; long off = 0;
    int fmt = tb_sniff(full.fileSystemRepresentation, &off);
    BOOL mp4ext = [@[@"m4a", @"m4b", @"mp4"] containsObject:ext];
    return fmt == TB_FMT_MP4_FRAGMENTED || fmt == TB_FMT_WEBM || (fmt == TB_FMT_MP4 && (off > 0 || !mp4ext)) ||
           (fmt == TB_FMT_ADTS && ![ext isEqualToString:@"aac"]) || (fmt == TB_FMT_MP3 && ![ext isEqualToString:@"mp3"]);
}
- (void)makePlayable:(NSString *)sid done:(void (^)(BOOL, NSString *))done {
    NSDictionary *s = self.songs[sid]; if (!s) { done(NO, @"Song not found."); return; }
    NSString *full = [self path:s];
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        NSDictionary *fix; @autoreleasepool { fix = [self fixFile:full sid:sid]; }
        dispatch_async(dispatch_get_main_queue(), ^{
            NSMutableDictionary *m = self.songs[sid];
            if (fix[@"play"]) { m[@"play"] = fix[@"play"]; if ([fix[@"dur"] doubleValue] > 0) m[@"dur"] = fix[@"dur"]; [self save]; done(YES, nil); }
            else { if (fix[@"bad"]) m[@"bad"] = fix[@"bad"]; [self save]; done(NO, fix[@"bad"] ?: @"iOS can't open this file. It may be damaged or in an unsupported format."); }
        });
    });
}

#pragma mark scanning
- (NSMutableDictionary *)readSong:(NSString *)rel inbox:(NSString *)inbox kind:(NSString *)defKind {
    NSString *sid = [NSString stringWithFormat:@"s%d", __sync_add_and_fetch(&_uid, 1)];
    NSString *full = [inbox stringByAppendingPathComponent:rel];
    NSDictionary *fix = [self fixFile:full sid:sid];
    NSString *playFile = fix[@"play"] ? [[self dataDir] stringByAppendingPathComponent:fix[@"play"]] : full;
    NSString *t = nil, *ar = nil, *al = nil; int yr = 0; NSData *art = nil;
    for (NSString *path in [NSOrderedSet orderedSetWithObjects:full, playFile, nil]) {
        AVURLAsset *a = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:path] options:nil];
        for (AVMetadataItem *i in a.commonMetadata) {
            NSString *k = i.commonKey;
            if ([k isEqualToString:AVMetadataCommonKeyTitle] && !t) t = i.stringValue;
            else if ([k isEqualToString:AVMetadataCommonKeyArtist] && !ar) ar = i.stringValue;
            else if ([k isEqualToString:AVMetadataCommonKeyAlbumName] && !al) al = i.stringValue;
            else if ([k isEqualToString:AVMetadataCommonKeyCreationDate] && !yr) { NSString *v = i.stringValue; if (v.length >= 4) yr = [[v substringToIndex:4] intValue]; }
            else if ([k isEqualToString:AVMetadataCommonKeyArtwork] && !art) { id v = i.value; art = [v isKindOfClass:[NSData class]] ? v : ([v isKindOfClass:[NSDictionary class]] ? v[@"data"] : nil); }
        }
        if (t && ar && al && art) break;
    }
    if (!t || !ar || !al || !art || !yr) {   // tags iOS couldn't see (e.g. ID3 glued onto an MP4)
        NSDictionary *id3 = ReadID3(full);
        if (!t) t = id3[@"title"]; if (!ar) ar = id3[@"artist"]; if (!al) al = id3[@"album"];
        if (!art) art = id3[@"art"]; if (!yr && [id3[@"year"] length] >= 4) yr = [[id3[@"year"] substringToIndex:4] intValue];
    }
    double dur = [fix[@"dur"] doubleValue];
    if (dur <= 0) { dur = CMTimeGetSeconds([AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:playFile] options:nil].duration); if (isnan(dur) || dur < 0) dur = 0; }
    if (art) [self writeArt:art sid:sid]; else @synchronized (_noArt) { [_noArt addObject:sid]; }
    NSString *fn = [[rel lastPathComponent] stringByDeletingPathExtension];
    NSString *kind = ([[rel pathExtension] caseInsensitiveCompare:@"m4b"] == NSOrderedSame) ? @"book" : defKind;
    NSMutableDictionary *s = [@{@"id":sid, @"path":rel, @"title":t.length ? t : fn, @"artist":ar.length ? ar : @"Unknown Artist",
        @"album":al.length ? al : @"Unknown Album", @"year":@(yr), @"dur":@(dur),
        @"added":@([[NSDate date] timeIntervalSince1970]), @"kind":kind, @"rate":@1.0} mutableCopy];
    if (fix[@"play"]) s[@"play"] = fix[@"play"];
    if (fix[@"bad"]) s[@"bad"] = fix[@"bad"];
    s[@"chk"] = @1;
    return s;
}

- (void)mergeBatch:(NSArray *)batch mode:(int)mode kind:(NSString *)kind groups:(NSMutableDictionary *)fpl {
    for (NSMutableDictionary *s in batch) {
        self.songs[s[@"id"]] = s;
        NSArray *c = [s[@"path"] pathComponents];
        if (c.count > 1 && mode == 0) {
            NSString *f = c[0]; NSMutableDictionary *p = fpl[f];
            if (!p) { p = [self newPlaylistNamed:@"" ids:nil kind:kind]; p[@"folder"] = f; fpl[f] = p; }
            [p[@"ids"] addObject:s[@"id"]];
        }
    }
    _version++; [self save];
}

- (void)scan {
    if (_scanning) return;
    _scanning = YES;
    NSMutableSet *known = [NSMutableSet set];
    for (NSDictionary *s in [self.songs allValues]) [known addObject:s[@"path"]];
    NSString *defKind = self.impKind; int mode = self.impMode; NSMutableDictionary *fpl = [NSMutableDictionary dictionary];
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *inbox = [TBRoot() stringByAppendingPathComponent:@"Inbox"];
        NSSet *ext = [NSSet setWithObjects:@"mp3",@"m4a",@"m4b",@"aac",@"wav",@"aif",@"aiff",@"caf",@"mp4",nil];
        NSMutableArray *files = [NSMutableArray array]; NSMutableSet *onDisk = [NSMutableSet set];
        BOOL inboxOK = [fm fileExistsAtPath:inbox];
        @autoreleasepool {
            for (NSString *rel in [fm enumeratorAtPath:inbox])
                if ([ext containsObject:[[rel pathExtension] lowercaseString]]) { [onDisk addObject:rel]; if (![known containsObject:rel]) [files addObject:rel]; }
        }
        [files sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) { return [a compare:b options:NSNumericSearch | NSCaseInsensitiveSearch]; }];
        NSUInteger total = files.count;
        for (NSUInteger off = 0; off < total; off += 12) {
            NSMutableArray *batch = [NSMutableArray array];
            @autoreleasepool {
                for (NSUInteger i = off; i < MIN(off + 12, total); i++) { @autoreleasepool { [batch addObject:[self readSong:files[i] inbox:inbox kind:defKind]]; } }
            }
            NSString *msg = [NSString stringWithFormat:@"Importing %d / %d…", (int)MIN(off + 12, total), (int)total];
            dispatch_sync(dispatch_get_main_queue(), ^{
                [self mergeBatch:batch mode:mode kind:defKind groups:fpl];
                [[NSNotificationCenter defaultCenter] postNotificationName:@"TBScanProgress" object:msg];
            });
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (inboxOK) {   // songs whose files were deleted from the Inbox disappear from the library
                NSMutableArray *gone = [NSMutableArray array];
                for (NSString *k in self.songs) if (![onDisk containsObject:self.songs[k][@"path"]]) [gone addObject:k];
                for (NSString *k in gone) [self forget:k];
                for (NSMutableDictionary *p in [self.pls copy]) if ([p[@"folder"] length] && ![p[@"ids"] count]) [self.pls removeObject:p];
            }
            self->_scanning = NO;
            if (total) [[NSNotificationCenter defaultCenter] postNotificationName:@"TBScanProgress" object:[NSString stringWithFormat:@"Imported %d songs", (int)total]];
            [self libraryChanged];
        });
    });
}
@end
