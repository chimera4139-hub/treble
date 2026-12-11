#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
extern NSString *const TBChanged;
NSString *TBRoot(void);
NSArray *TBPresetNames(void);
NSArray *TBPresetGains(NSString *name);
float TBClampRate(float r);              // speed is limited to 0.70x - 1.30x
void TBLogMsg(NSString *m);              // appends to Treble/.data/log.txt

// Artwork sizes: S = list rows (120px), M = tiles (300px), L = player + lock screen (640px)
typedef NS_ENUM(int, TBArtSize) { TBArtS = 0, TBArtM = 1, TBArtL = 2 };

@interface TBStore : NSObject
@property NSMutableDictionary *songs;   // id -> song dict
@property NSMutableArray *pls;          // playlist dicts
@property NSMutableDictionary *queue;   // {ids:[...]}
@property NSMutableDictionary *plays;   // id -> count
@property NSMutableArray *recent;
@property NSMutableArray *searches;
@property NSMutableDictionary *sorts;   // remembered sort per screen ("songs", "grp")
@property double secs;
@property int impMode;                  // 0 = folders become playlists, 1 = songs only
@property NSString *impKind;            // music / podcast / book
@property NSString *kind;               // UI filter: all / music / podcast / book
@property int theme;                    // 0 Old Apple, 1 Modern, 2 Spotify, 3 FM, 4 Poster
@property int mode;                     // 0 light, 1 dark, 2 auto (dark 7pm-7am)
@property BOOL eqOn, keepPitch;
@property NSString *eqPreset;
@property NSMutableArray *eqGains;
@property (readonly) int version;       // bumps whenever the song list changes
+ (TBStore *)shared;
- (void)save;                           // batched: writes ~0.6s later, off the main thread
- (void)saveNow;                        // immediate (app going to background)
- (void)libraryChanged;                 // bump version + save + notify
- (void)scan;
- (void)purge;
- (NSDictionary *)song:(NSString *)sid;
- (NSArray *)allIds;                    // filtered by .kind
- (NSArray *)sortedAll:(NSString *)key; // cached, filtered by .kind
- (NSArray *)sorted:(NSArray *)ids by:(NSString *)key;
- (NSArray *)sortedIndexes:(NSArray *)ids by:(NSString *)key;   // indexes into ids (keeps duplicates distinct)
- (NSString *)sortFor:(NSString *)screen;
- (void)setSort:(NSString *)k for:(NSString *)screen;
- (NSMutableDictionary *)newPlaylistNamed:(NSString *)n ids:(NSArray *)ids kind:(NSString *)k;
- (NSString *)path:(NSDictionary *)song;        // file in the Inbox
- (NSString *)playPath:(NSDictionary *)song;    // file the player opens (converted copy if needed)
- (void)makePlayable:(NSString *)sid done:(void (^)(BOOL ok, NSString *why))done;
- (BOOL)needsFix:(NSString *)sid;     // first play only: is the file secretly another format?
- (void)deleteSong:(NSString *)sid;
// artwork
- (UIImage *)placeholder;
- (UIImage *)thumbForSong:(NSDictionary *)s;                    // S, synchronous
- (UIImage *)thumbForPlaylist:(NSDictionary *)p;                // S, synchronous
- (UIImage *)art:(NSDictionary *)s size:(TBArtSize)sz themed:(BOOL)th done:(void (^)(UIImage *im))done;      // cached now, or nil + done later
- (UIImage *)plArt:(NSDictionary *)p size:(TBArtSize)sz themed:(BOOL)th done:(void (^)(UIImage *im))done;
- (void)saveCover:(UIImage *)im forPlaylist:(NSMutableDictionary *)p;
@end
