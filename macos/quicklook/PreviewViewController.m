/* ngPlayer - Quick Look preview of a module: what the file says about itself, its first pattern, the waveform of the render and a player */
#import <Cocoa/Cocoa.h>
#import <Quartz/Quartz.h>
#import <AVFoundation/AVFoundation.h>
#include "song.h"

#define RATE 44100
#define MAX_SEC 180
#define MAX_CH 16
#define NPEAK 800

@interface NGWaveView : NSView
@property (nonatomic, strong) NSData *peaks;   /* NPEAK floats 0..1 */
@property (nonatomic) double progress;         /* 0..1 */
@property (nonatomic, copy) void (^onSeek)(double);
@end

@implementation NGWaveView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    NSRect b = self.bounds;
    [[NSColor colorWithWhite:0.10 alpha:1] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:b xRadius:8 yRadius:8] fill];
    const float *pk = self.peaks.bytes; NSUInteger n = self.peaks.length / sizeof(float);
    if (!n) return;
    CGFloat mid = NSMidY(b), h = b.size.height / 2 - 6, w = b.size.width / n, px = b.size.width * self.progress;
    NSColor *played = [NSColor colorWithRed:0.36 green:0.78 blue:1 alpha:1], *rest = [NSColor colorWithWhite:0.45 alpha:1];
    for (NSUInteger i = 0; i < n; i++) {
        CGFloat x = i * w, a = MAX(1, pk[i] * h);
        [(x < px ? played : rest) setFill];
        NSRectFill(NSMakeRect(x, mid - a, MAX(1, w - 0.5), 2 * a));
    }
    [[NSColor whiteColor] setFill];
    NSRectFill(NSMakeRect(px - 1, 0, 2, b.size.height));
}
- (void)mouseDown:(NSEvent *)e { [self seekTo:e]; }
- (void)mouseDragged:(NSEvent *)e { [self seekTo:e]; }
- (void)seekTo:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    if (self.onSeek) self.onSeek(MIN(1, MAX(0, p.x / self.bounds.size.width)));
}
@end

@interface NGPreviewViewController : NSViewController <QLPreviewingController>
@end

@implementation NGPreviewViewController {
    AVAudioPlayer *_player;
    NGWaveView *_wave;
    NSButton *_play;
    NSTextField *_time;
    NSTimer *_timer;
}

- (void)loadView {
    NSView *v = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 900, 600)];
    v.wantsLayer = YES;
    v.layer.backgroundColor = [NSColor colorWithRed:0.06 green:0.07 blue:0.09 alpha:1].CGColor;
    self.view = v;
}

static NSTextField *label(NSString *s, CGFloat size, NSFontWeight wgt, NSColor *c) {
    NSTextField *t = [NSTextField labelWithString:s ?: @""];
    t.font = [NSFont systemFontOfSize:size weight:wgt];
    t.textColor = c;
    t.lineBreakMode = NSLineBreakByTruncatingTail;
    t.translatesAutoresizingMaskIntoConstraints = NO;
    return t;
}

static NSString *str(const char *s) { return s ? ([NSString stringWithUTF8String:s] ?: [NSString stringWithCString:s encoding:NSISOLatin1StringEncoding]) : @""; }

static NSColor *fxcolor(int cls) {
    switch (cls) {
    case 1: return [NSColor colorWithRed:0.45 green:0.85 blue:0.45 alpha:1];
    case 2: return [NSColor colorWithRed:0.95 green:0.80 blue:0.35 alpha:1];
    case 3: return [NSColor colorWithRed:0.75 green:0.55 blue:0.95 alpha:1];
    case 4: return [NSColor colorWithRed:0.95 green:0.45 blue:0.45 alpha:1];
    case 5: return [NSColor colorWithRed:0.40 green:0.80 blue:0.90 alpha:1];
    default: return [NSColor colorWithWhite:0.35 alpha:1];
    }
}

static NSAttributedString *pattern_text(Song *s) {
    if (song_is_midi(s)) return nil;
    int pat = -1;
    for (int o = 0; o < song_norders(s) && pat < 0; o++) pat = song_order_pattern(s, o);
    if (pat < 0) return nil;
    int rows = song_pattern_rows(s, pat), nch = MIN(song_channels(s), MAX_CH);
    if (rows <= 0 || nch <= 0) return nil;
    NSFont *f = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
    NSColor *dim = [NSColor colorWithWhite:0.35 alpha:1], *note = [NSColor colorWithWhite:0.92 alpha:1], *inst = [NSColor colorWithRed:0.55 green:0.70 blue:1 alpha:1], *sep = [NSColor colorWithWhite:0.22 alpha:1];
    NSMutableAttributedString *out = [NSMutableAttributedString new];
    void (^add)(NSString *, NSColor *) = ^(NSString *t, NSColor *c) {
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:t attributes:@{ NSFontAttributeName: f, NSForegroundColorAttributeName: c }]];
    };
    for (int r = 0; r < rows; r++) {
        add([NSString stringWithFormat:@"%02X ", r], r % 4 ? dim : [NSColor colorWithWhite:0.6 alpha:1]);
        for (int ch = 0; ch < nch; ch++) {
            SongCell c; memset(&c, 0, sizeof c);
            song_cell(s, pat, r, ch, &c);
            add(@"\u2502", sep);
            add([NSString stringWithFormat:@"%.3s ", c.note], c.has_note ? note : dim);
            add([NSString stringWithFormat:@"%.2s ", c.inst], c.inst[0] == '.' ? dim : inst);
            add([NSString stringWithFormat:@"%.3s ", c.vol], c.vol[0] == '.' ? dim : fxcolor(c.volclass ? c.volclass : 1));
            add([NSString stringWithFormat:@"%.3s", c.fx], c.fx[0] == '.' ? dim : fxcolor(c.fxclass));
        }
        add(@"\n", dim);
    }
    return out;
}

static NSData *wav_data(const int16_t *pcm, size_t frames) {
    uint32_t dl = (uint32_t)(frames * 4);
    NSMutableData *d = [NSMutableData dataWithCapacity:44 + dl];
    struct __attribute__((packed)) { char riff[4]; uint32_t size; char wavefmt[8]; uint32_t fl; uint16_t fmt, ch; uint32_t rate, bps; uint16_t align, bits; char data[4]; uint32_t dl; } h = {
        {'R','I','F','F'}, 36 + dl, {'W','A','V','E','f','m','t',' '}, 16, 1, 2, RATE, RATE * 4, 4, 16, {'d','a','t','a'}, dl };
    [d appendBytes:&h length:sizeof h];
    [d appendBytes:pcm length:dl];
    return d;
}

- (void)preparePreviewOfFileAtURL:(NSURL *)url completionHandler:(void (^)(NSError *))handler {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        char err[200] = "";
        Song *s = song_open(url.fileSystemRepresentation, RATE, err, sizeof err);
        if (!s) { handler([NSError errorWithDomain:@"org.ngplayer" code:1 userInfo:@{ NSLocalizedDescriptionKey: str(err) }]); return; }
        SongInfo si; memset(&si, 0, sizeof si);
        song_info(s, &si);
        NSString *title = si.title[0] ? str(si.title) : (song_title(s)[0] ? str(song_title(s)) : url.lastPathComponent);
        NSMutableString *sub = [NSMutableString stringWithString:str(si.format[0] ? si.format : song_format(s))];
        if (si.tracker[0]) [sub appendFormat:@"  \u00b7  %@", str(si.tracker)];
        [sub appendFormat:@"  \u00b7  %d %@", si.voices ? si.voices : song_channels(s), si.voice_unit[0] ? str(si.voice_unit) : @"channels"];
        NSMutableArray *extra = [NSMutableArray array];
        for (int i = 0; i < si.nextra && i < SONG_INFO_LINES; i++) [extra addObject:str(si.extra[i])];
        NSAttributedString *pat = pattern_text(s);

        size_t cap = (size_t)RATE * MAX_SEC, tot = 0;
        int16_t *pcm = malloc(cap * 4);
        while (pcm && tot < cap) {
            int k = song_render(s, pcm + tot * 2, (int)MIN((size_t)4096, cap - tot));
            if (k <= 0) break;
            tot += (size_t)k;
        }
        song_close(s);
        NSMutableData *peaks = [NSMutableData dataWithLength:NPEAK * sizeof(float)];
        float *pk = peaks.mutableBytes, top = 1e-6f;
        for (size_t i = 0; tot && i < tot; i++) {
            size_t b = i * NPEAK / tot;
            float a = (abs(pcm[2 * i]) + abs(pcm[2 * i + 1])) / 65536.0f;
            if (a > pk[b]) pk[b] = a;
            if (a > top) top = a;
        }
        for (int i = 0; i < NPEAK; i++) pk[i] /= top;
        NSData *wav = tot ? wav_data(pcm, tot) : nil;
        free(pcm);

        dispatch_async(dispatch_get_main_queue(), ^{
            [self buildWithTitle:title sub:sub extra:extra pattern:pat peaks:peaks wav:wav];
            handler(nil);
        });
    });
}

- (void)buildWithTitle:(NSString *)title sub:(NSString *)sub extra:(NSArray *)extra pattern:(NSAttributedString *)pat peaks:(NSData *)peaks wav:(NSData *)wav {
    NSView *v = self.view;
    NSTextField *t = label(title, 22, NSFontWeightBold, [NSColor whiteColor]);
    NSTextField *st = label(sub, 13, NSFontWeightMedium, [NSColor colorWithRed:0.36 green:0.78 blue:1 alpha:1]);
    NSTextField *ex = label([extra componentsJoinedByString:@"   "], 11, NSFontWeightRegular, [NSColor colorWithWhite:0.6 alpha:1]);
    [v addSubview:t]; [v addSubview:st]; [v addSubview:ex];

    _play = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"play.fill" accessibilityDescription:@"Play"] target:self action:@selector(toggle:)];
    _play.bezelStyle = NSBezelStyleCircular;
    _play.translatesAutoresizingMaskIntoConstraints = NO;
    _play.enabled = wav != nil;
    _wave = [NGWaveView new];
    _wave.translatesAutoresizingMaskIntoConstraints = NO;
    _wave.peaks = peaks;
    _time = label(@"", 11, NSFontWeightRegular, [NSColor colorWithWhite:0.7 alpha:1]);
    _time.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
    [v addSubview:_play]; [v addSubview:_wave]; [v addSubview:_time];

    if (wav) {
        _player = [[AVAudioPlayer alloc] initWithData:wav error:nil];
        [_player prepareToPlay];
        __weak NGPreviewViewController *ws = self;
        _wave.onSeek = ^(double p) { NGPreviewViewController *ss = ws; if (!ss) return; ss->_player.currentTime = p * ss->_player.duration; [ss tick]; };
    }
    [self tick];

    NSScrollView *sv = [NSScrollView new];
    sv.translatesAutoresizingMaskIntoConstraints = NO;
    sv.hasVerticalScroller = YES; sv.hasHorizontalScroller = YES; sv.autohidesScrollers = YES;
    sv.drawsBackground = NO;
    NSTextView *tv = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 800, 400)];
    tv.editable = NO; tv.drawsBackground = NO;
    tv.horizontallyResizable = YES;
    tv.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
    tv.textContainer.widthTracksTextView = NO;
    tv.textContainer.containerSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
    if (pat) [tv.textStorage setAttributedString:pat];
    else [tv.textStorage setAttributedString:[[NSAttributedString alloc] initWithString:@"no pattern view for this format" attributes:@{ NSForegroundColorAttributeName: [NSColor colorWithWhite:0.5 alpha:1], NSFontAttributeName: [NSFont systemFontOfSize:12] }]];
    sv.documentView = tv;
    [v addSubview:sv];

    [NSLayoutConstraint activateConstraints:@[
        [t.topAnchor constraintEqualToAnchor:v.topAnchor constant:16],
        [t.leadingAnchor constraintEqualToAnchor:v.leadingAnchor constant:20],
        [t.trailingAnchor constraintLessThanOrEqualToAnchor:v.trailingAnchor constant:-20],
        [st.topAnchor constraintEqualToAnchor:t.bottomAnchor constant:4],
        [st.leadingAnchor constraintEqualToAnchor:t.leadingAnchor],
        [st.trailingAnchor constraintLessThanOrEqualToAnchor:v.trailingAnchor constant:-20],
        [ex.topAnchor constraintEqualToAnchor:st.bottomAnchor constant:4],
        [ex.leadingAnchor constraintEqualToAnchor:t.leadingAnchor],
        [ex.trailingAnchor constraintLessThanOrEqualToAnchor:v.trailingAnchor constant:-20],
        [_play.leadingAnchor constraintEqualToAnchor:t.leadingAnchor],
        [_play.centerYAnchor constraintEqualToAnchor:_wave.centerYAnchor],
        [_wave.topAnchor constraintEqualToAnchor:ex.bottomAnchor constant:12],
        [_wave.leadingAnchor constraintEqualToAnchor:_play.trailingAnchor constant:10],
        [_wave.heightAnchor constraintEqualToConstant:64],
        [_time.leadingAnchor constraintEqualToAnchor:_wave.trailingAnchor constant:10],
        [_time.trailingAnchor constraintEqualToAnchor:v.trailingAnchor constant:-20],
        [_time.centerYAnchor constraintEqualToAnchor:_wave.centerYAnchor],
        [_time.widthAnchor constraintEqualToConstant:90],
        [sv.topAnchor constraintEqualToAnchor:_wave.bottomAnchor constant:12],
        [sv.leadingAnchor constraintEqualToAnchor:v.leadingAnchor constant:16],
        [sv.trailingAnchor constraintEqualToAnchor:v.trailingAnchor constant:-16],
        [sv.bottomAnchor constraintEqualToAnchor:v.bottomAnchor constant:-12],
    ]];
}

static NSString *mmss(double s) { int i = (int)s; return [NSString stringWithFormat:@"%d:%02d", i / 60, i % 60]; }

- (void)tick {
    double d = _player.duration, c = _player.currentTime;
    _wave.progress = d > 0 ? c / d : 0;
    [_wave setNeedsDisplay:YES];
    _time.stringValue = [NSString stringWithFormat:@"%@ / %@", mmss(c), mmss(d)];
    _play.image = [NSImage imageWithSystemSymbolName:_player.playing ? @"pause.fill" : @"play.fill" accessibilityDescription:nil];
    if (!_player.playing) { [_timer invalidate]; _timer = nil; }
}

- (void)toggle:(id)sender {
    if (_player.playing) [_player pause];
    else {
        [_player play];
        if (!_timer) _timer = [NSTimer scheduledTimerWithTimeInterval:1.0 / 30 target:self selector:@selector(tick) userInfo:nil repeats:YES];
    }
    [self tick];
}

- (void)viewWillDisappear {
    [_player stop];
    [_timer invalidate]; _timer = nil;
}
@end
