/* ngPlayer - Quick Look preview of a module: plays it at once, with what the file says about itself, its first pattern and the waveform */
#import <Cocoa/Cocoa.h>
#import <Quartz/Quartz.h>
#import <AVFoundation/AVFoundation.h>
#include <stdatomic.h>
#include "song.h"

#define RATE 44100
#define MAX_SEC 600
#define MAX_CH 16
#define CHUNK (RATE / 10)                 /* one waveform peak per chunk */
#define NPEAK (MAX_SEC * 10)

typedef struct {
    int16_t *pcm;                         /* stereo frames, rendered ahead of the playback */
    float peaks[NPEAK];
    _Atomic size_t frames, pos;
    _Atomic int done, playing, cancel;
} NGStream;

@interface NGWaveView : NSView
@property (nonatomic) NGStream *stream;
@property (nonatomic, copy) void (^onSeek)(double);
@end

@implementation NGWaveView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    NSRect b = self.bounds;
    [[NSColor colorWithWhite:0.10 alpha:1] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:b xRadius:8 yRadius:8] fill];
    NGStream *st = self.stream;
    size_t frames = st ? st->frames : 0, n = (frames + CHUNK - 1) / CHUNK;
    if (!n) return;
    float top = 1e-6f;
    for (size_t i = 0; i < n; i++) if (st->peaks[i] > top) top = st->peaks[i];
    CGFloat mid = NSMidY(b), h = b.size.height / 2 - 6, w = b.size.width / n, px = b.size.width * (double)st->pos / frames;
    NSColor *played = [NSColor colorWithRed:0.36 green:0.78 blue:1 alpha:1], *rest = [NSColor colorWithWhite:0.45 alpha:1];
    for (size_t i = 0; i < n; i++) {
        CGFloat x = i * w, a = MAX(1, st->peaks[i] / top * h);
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
    NGStream *_st;
    AVAudioEngine *_engine;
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
        dispatch_async(dispatch_get_main_queue(), ^{
            [self buildWithTitle:title sub:sub extra:extra pattern:pat];
            [self startSong:s];
            handler(nil);
        });
    });
}

- (void)startSong:(Song *)s {
    _st = calloc(1, sizeof *_st);
    size_t cap = (size_t)RATE * MAX_SEC;
    _st->pcm = malloc(cap * 4);
    _wave.stream = _st;
    NGStream *st = _st;

    /* render ahead in the background; the playback starts as soon as the first chunk is there */
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        while (!st->cancel && st->frames < cap) {
            size_t f0 = st->frames; int want = (int)MIN((size_t)CHUNK, cap - f0), got = 0;
            while (got < want) { int k = song_render(s, st->pcm + (f0 + got) * 2, want - got); if (k <= 0) break; got += k; }
            float pk = 0;
            for (int i = 0; i < got * 2; i++) { float a = abs(st->pcm[f0 * 2 + i]) / 32768.0f; if (a > pk) pk = a; }
            st->peaks[f0 / CHUNK] = pk;
            st->frames = f0 + got;
            if (got < want) break;
        }
        song_close(s);
        st->done = 1;
        (void)self;                       /* keeps the controller (and the stream it frees) alive until the render ends */
    });

    AVAudioFormat *fmt = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:RATE channels:2];
    AVAudioSourceNode *src = [[AVAudioSourceNode alloc] initWithFormat:fmt renderBlock:^OSStatus(BOOL *silence, const AudioTimeStamp *ts, AVAudioFrameCount n, AudioBufferList *abl) {
        float *L = abl->mBuffers[0].mData, *R = abl->mNumberBuffers > 1 ? abl->mBuffers[1].mData : NULL;
        size_t pos0 = st->pos, pos = pos0, have = st->frames;
        int play = st->playing;
        for (AVAudioFrameCount i = 0; i < n; i++) {
            float l = 0, r = 0;
            if (play && pos < have) { l = st->pcm[pos * 2] / 32768.0f; r = st->pcm[pos * 2 + 1] / 32768.0f; pos++; }
            L[i] = l; if (R) R[i] = r;
        }
        if (play) {
            atomic_compare_exchange_strong(&st->pos, &pos0, pos);      /* a seek in between wins */
            if (pos >= have && st->done) st->playing = 0;
        }
        return noErr;
    }];
    _engine = [AVAudioEngine new];
    [_engine attachNode:src];
    [_engine connect:src to:_engine.mainMixerNode format:fmt];
    NSError *e = nil;
    if ([_engine startAndReturnError:&e]) st->playing = 1;
    else NSLog(@"ngplayer-quicklook: audio: %@", e);

    __weak NGPreviewViewController *ws = self;
    _wave.onSeek = ^(double p) { NGPreviewViewController *ss = ws; if (ss) { ss->_st->pos = (size_t)(p * ss->_st->frames); [ss tick]; } };
    _timer = [NSTimer scheduledTimerWithTimeInterval:1.0 / 30 repeats:YES block:^(NSTimer *t) { [ws tick]; }];
    [self tick];
}

- (void)buildWithTitle:(NSString *)title sub:(NSString *)sub extra:(NSArray *)extra pattern:(NSAttributedString *)pat {
    NSView *v = self.view;
    NSTextField *t = label(title, 22, NSFontWeightBold, [NSColor whiteColor]);
    NSTextField *st = label(sub, 13, NSFontWeightMedium, [NSColor colorWithRed:0.36 green:0.78 blue:1 alpha:1]);
    NSTextField *ex = label([extra componentsJoinedByString:@"   "], 11, NSFontWeightRegular, [NSColor colorWithWhite:0.6 alpha:1]);
    [v addSubview:t]; [v addSubview:st]; [v addSubview:ex];

    _play = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"pause.fill" accessibilityDescription:@"Pause"] target:self action:@selector(toggle:)];
    _play.bezelStyle = NSBezelStyleCircular;
    _play.translatesAutoresizingMaskIntoConstraints = NO;
    _wave = [NGWaveView new];
    _wave.translatesAutoresizingMaskIntoConstraints = NO;
    _time = label(@"", 11, NSFontWeightRegular, [NSColor colorWithWhite:0.7 alpha:1]);
    _time.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
    [v addSubview:_play]; [v addSubview:_wave]; [v addSubview:_time];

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
    if (!_st) return;
    [_wave setNeedsDisplay:YES];
    _time.stringValue = [NSString stringWithFormat:@"%@ / %@%@", mmss((double)_st->pos / RATE), mmss((double)_st->frames / RATE), _st->done ? @"" : @"+"];
    _play.image = [NSImage imageWithSystemSymbolName:_st->playing ? @"pause.fill" : @"play.fill" accessibilityDescription:nil];
}

- (void)toggle:(id)sender {
    if (!_st) return;
    if (!_st->playing && _st->done && _st->pos >= _st->frames) _st->pos = 0;
    _st->playing = !_st->playing;
    [self tick];
}

- (void)viewWillDisappear {
    if (_st) { _st->playing = 0; _st->cancel = 1; }
    [_engine stop];
    [_timer invalidate]; _timer = nil;
}

- (void)dealloc {
    [_timer invalidate];
    [_engine stop];
    if (_st) { free(_st->pcm); free(_st); }
}
@end
