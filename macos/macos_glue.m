/* ngPlayer - macOS glue: File menu (Open...), media keys / Now Playing, AirPlay button */
#import <Cocoa/Cocoa.h>
#import <AVKit/AVKit.h>
#import <MediaPlayer/MediaPlayer.h>
#include <SDL2/SDL.h>
#include <SDL2/SDL_syswm.h>

#define MQ 16
static int g_mq[MQ], g_mq_r, g_mq_w;
static AVRoutePickerView *g_picker;

static void mq_push(int c) {
    @synchronized ([NSApplication sharedApplication]) {
        int n = (g_mq_w + 1) % MQ;
        if (n != g_mq_r) { g_mq[g_mq_w] = c; g_mq_w = n; }
    }
}

int mac_media_poll(void) {
    int c = -1;
    @synchronized ([NSApplication sharedApplication]) {
        if (g_mq_r != g_mq_w) { c = g_mq[g_mq_r]; g_mq_r = (g_mq_r + 1) % MQ; }
    }
    return c;
}

@interface NGMenuTarget : NSObject
- (void)openFiles:(id)sender;
@end

@implementation NGMenuTarget
- (void)openFiles:(id)sender {
    NSOpenPanel *p = [NSOpenPanel openPanel];
    p.canChooseFiles = YES;
    p.canChooseDirectories = YES;
    p.allowsMultipleSelection = YES;
    if ([p runModal] != NSModalResponseOK) return;
    for (NSURL *u in p.URLs) {
        SDL_Event e; SDL_zero(e);
        e.type = SDL_DROPFILE;
        e.drop.file = SDL_strdup(u.fileSystemRepresentation);
        SDL_PushEvent(&e);
    }
}
@end

static NGMenuTarget *g_target;

void mac_setup(void) {
    @autoreleasepool {
        g_target = [NGMenuTarget new];
        NSMenu *bar = [NSApp mainMenu];
        if (bar) {
            NSMenuItem *fileItem = [[NSMenuItem alloc] initWithTitle:@"File" action:nil keyEquivalent:@""];
            NSMenu *file = [[NSMenu alloc] initWithTitle:@"File"];
            NSMenuItem *open = [[NSMenuItem alloc] initWithTitle:@"Open\u2026" action:@selector(openFiles:) keyEquivalent:@"o"];
            open.target = g_target;
            [file addItem:open];
            fileItem.submenu = file;
            [bar insertItem:fileItem atIndex:bar.numberOfItems > 0 ? 1 : 0];
        }

        MPRemoteCommandCenter *cc = [MPRemoteCommandCenter sharedCommandCenter];
        [cc.playCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *ev) { mq_push(0); return MPRemoteCommandHandlerStatusSuccess; }];
        [cc.pauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *ev) { mq_push(1); return MPRemoteCommandHandlerStatusSuccess; }];
        [cc.togglePlayPauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *ev) {
            mq_push([MPNowPlayingInfoCenter defaultCenter].playbackState == MPNowPlayingPlaybackStatePlaying ? 1 : 0);
            return MPRemoteCommandHandlerStatusSuccess;
        }];
        [cc.nextTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *ev) { mq_push(2); return MPRemoteCommandHandlerStatusSuccess; }];
        [cc.previousTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *ev) { mq_push(3); return MPRemoteCommandHandlerStatusSuccess; }];
    }
}

void mac_media_update(const char *title, const char *artist, const char *album, int playing, double pos, double duration) {
    @autoreleasepool {
        NSMutableDictionary *d = [NSMutableDictionary dictionary];
        d[MPMediaItemPropertyTitle] = [NSString stringWithUTF8String:title ? title : ""] ?: @"";
        d[MPMediaItemPropertyArtist] = [NSString stringWithUTF8String:artist ? artist : ""] ?: @"";
        d[MPMediaItemPropertyAlbumTitle] = [NSString stringWithUTF8String:album ? album : ""] ?: @"";
        d[MPNowPlayingInfoPropertyElapsedPlaybackTime] = @(pos);
        d[MPNowPlayingInfoPropertyPlaybackRate] = @(playing ? 1.0 : 0.0);
        if (duration > 0) d[MPMediaItemPropertyPlaybackDuration] = @(duration);
        MPNowPlayingInfoCenter *c = [MPNowPlayingInfoCenter defaultCenter];
        c.nowPlayingInfo = d;
        c.playbackState = playing ? MPNowPlayingPlaybackStatePlaying : MPNowPlayingPlaybackStatePaused;
    }
}

/* x, y: centre of the button in points from the top left of the window; size: its diameter */
void mac_airplay_place(SDL_Window *win, float x, float y, float size, int visible) {
    if (!visible) { if (g_picker) g_picker.hidden = YES; return; }
    SDL_SysWMinfo info; SDL_VERSION(&info.version);
    if (!SDL_GetWindowWMInfo(win, &info) || info.subsystem != SDL_SYSWM_COCOA) return;
    NSView *cv = info.info.cocoa.window.contentView;
    if (!cv) return;
    if (!g_picker || g_picker.superview != cv) {
        [g_picker removeFromSuperview];
        g_picker = [[AVRoutePickerView alloc] initWithFrame:NSZeroRect];
        [g_picker setRoutePickerButtonBordered:NO];
        [cv addSubview:g_picker];
    }
    float top = cv.isFlipped ? y - size / 2 : cv.bounds.size.height - y - size / 2;
    NSRect r = NSMakeRect(x - size / 2, top, size, size);
    if (!NSEqualRects(g_picker.frame, r)) g_picker.frame = r;
    g_picker.hidden = NO;
}
