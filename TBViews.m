#import "TBViews.h"
#import "TBTheme.h"
#import <QuartzCore/QuartzCore.h>

@implementation TBIndexBar
- (id)initWithFrame:(CGRect)f { self = [super initWithFrame:f]; self.backgroundColor = [UIColor clearColor]; self.opaque = NO; self.contentMode = UIViewContentModeRedraw; return self; }
- (void)setCurrent:(NSInteger)c { if (c != _current) { _current = c; [self setNeedsDisplay]; } }
- (void)setLetters:(NSArray *)l { _letters = [l copy]; [self setNeedsDisplay]; }
- (NSInteger)step { CGFloat slot = self.bounds.size.height / MAX(1, (NSInteger)_letters.count); return slot >= 11 ? 1 : (NSInteger)ceil(11 / MAX(slot, .1)); }
- (void)drawRect:(CGRect)r {
    NSInteger n = _letters.count; if (!n) return;
    CGFloat h = self.bounds.size.height, w = self.bounds.size.width; NSInteger st = [self step];
    NSInteger shown = (n + st - 1) / st; CGFloat slot = h / shown;
    UIFont *f = [UIFont boldSystemFontOfSize:10]; CGContextRef c = UIGraphicsGetCurrentContext();
    for (NSInteger k = 0; k < shown; k++) {
        NSInteger i = k * st; BOOL cur = (_current >= i && _current < i + st);
        CGFloat y = k * slot + (slot - 12) / 2;
        if (cur) { [_hiColor setFill]; CGContextFillEllipseInRect(c, CGRectMake((w - 15) / 2, y - 1.5, 15, 15)); }
        [(cur ? _hiText : _color) set];
        NSString *t = (st > 1 && k % 2 == 1) ? @"•" : _letters[i];
        [t drawInRect:CGRectMake(0, y, w, 12) withFont:f lineBreakMode:NSLineBreakByClipping alignment:NSTextAlignmentCenter];
    }
}
- (void)touch:(NSSet *)ts {
    CGFloat y = [[ts anyObject] locationInView:self].y, h = self.bounds.size.height;
    NSInteger n = _letters.count; if (!n || h <= 0) return;
    NSInteger i = (NSInteger)floor(MAX(0, MIN(h - 1, y)) / h * n);
    if (i != _current) { self.current = i; if (_onPick) _onPick(i); }
}
- (void)touchesBegan:(NSSet *)t withEvent:(UIEvent *)e { self.backgroundColor = [UIColor colorWithWhite:.5 alpha:.15]; self.layer.cornerRadius = 8; _current = -1; [self touch:t]; }
- (void)touchesMoved:(NSSet *)t withEvent:(UIEvent *)e { [self touch:t]; }
- (void)touchesEnded:(NSSet *)t withEvent:(UIEvent *)e { self.backgroundColor = [UIColor clearColor]; }
- (void)touchesCancelled:(NSSet *)t withEvent:(UIEvent *)e { self.backgroundColor = [UIColor clearColor]; }
@end

@implementation TBTiles { NSArray *_items; UIScrollView *_sv; }
+ (CGFloat)heightForTile:(CGFloat)t { return t + 52; }
- (void)tapped:(UIButton *)b { if (_tap) _tap(b.tag); }
- (void)setItems:(NSArray *)items horizontal:(BOOL)hz {
    _items = items; for (UIView *v in [self.subviews copy]) [v removeFromSuperview];
    TBTheme *T = [TBTheme cur]; CGFloat t = _tile > 0 ? _tile : 140, gap = hz ? 12 : 12, x = 16;
    UIView *host = self;
    if (hz) {
        _sv = [[UIScrollView alloc] initWithFrame:self.bounds]; _sv.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        _sv.showsHorizontalScrollIndicator = NO; _sv.scrollsToTop = NO; _sv.backgroundColor = [UIColor clearColor]; [self addSubview:_sv]; host = _sv;
    }
    UIFont *ft = [UIFont fontWithName:@"HelveticaNeue-Medium" size:13] ?: [UIFont boldSystemFontOfSize:13], *fs = [UIFont fontWithName:@"HelveticaNeue" size:13] ?: [UIFont systemFontOfSize:13];
    for (NSUInteger i = 0; i < items.count; i++) {
        NSDictionary *it = items[i];
        UIView *cell = [[UIView alloc] initWithFrame:CGRectMake(x, 4, t, t + 44)]; cell.backgroundColor = [UIColor clearColor];
        UIImageView *iv = [[UIImageView alloc] initWithFrame:CGRectMake(0, 0, t, t)]; iv.backgroundColor = [UIColor clearColor];
        if ([it[@"round"] boolValue]) { iv.layer.cornerRadius = t / 2; iv.clipsToBounds = YES; }
        [cell addSubview:iv];
        UILabel *a = [[UILabel alloc] initWithFrame:CGRectMake(0, t + 6, t, 17)]; a.font = ft; a.textColor = T.text; a.backgroundColor = [UIColor clearColor]; a.text = it[@"title"];
        UILabel *b = [[UILabel alloc] initWithFrame:CGRectMake(0, t + 23, t, 17)]; b.font = fs; b.textColor = T.sub; b.backgroundColor = [UIColor clearColor]; b.text = it[@"sub"];
        if ([it[@"round"] boolValue]) { a.textAlignment = NSTextAlignmentCenter; b.textAlignment = NSTextAlignmentCenter; }
        [cell addSubview:a]; [cell addSubview:b];
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom]; btn.frame = cell.bounds; btn.tag = i;
        [btn addTarget:self action:@selector(tapped:) forControlEvents:UIControlEventTouchUpInside]; [cell addSubview:btn];
        [host addSubview:cell];
        if (_load) _load(i, iv);
        x += t + gap;
    }
    if (hz) _sv.contentSize = CGSizeMake(x + 4, self.bounds.size.height);
}
@end
