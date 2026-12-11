#import <UIKit/UIKit.h>

// A-Z strip on the right of long lists. Lives below the header, follows the scroll, highlights the current letter.
@interface TBIndexBar : UIView
@property (nonatomic, copy) NSArray *letters;
@property (nonatomic) NSInteger current;
@property (nonatomic, strong) UIColor *color, *hiColor, *hiText;
@property (nonatomic, copy) void (^onPick)(NSInteger index);
@end

// One tile = {title, sub, round(bool)}; the image is filled in by the owner through `load`.
@interface TBTiles : UIView
@property (nonatomic) CGFloat tile;                       // tile width/height in points
@property (nonatomic, copy) void (^load)(NSInteger i, UIImageView *iv);
@property (nonatomic, copy) void (^tap)(NSInteger i);
- (void)setItems:(NSArray *)items horizontal:(BOOL)h;    // horizontal = carousel, otherwise a 2-column row
+ (CGFloat)heightForTile:(CGFloat)t;
@end
