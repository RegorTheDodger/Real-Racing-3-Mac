// Native macOS launcher for the RR3 port (replaces the Win32 Configurator UI).
//
// Same job as configurator.cpp on Windows: point the port at your APK and
// com.ea.games.r3_row data folder, extract the ARM64 libraries, move saves in
// and out, pick display/quality options, then launch the game.
//
// Layout is frame-based on purpose: NSStackView/NSBox auto layout collapsed to a
// pile of overlapping controls here, and a fixed, computed layout is both
// predictable and testable (see RR3_LAUNCHER_LAYOUT_CHECK).
#import <Cocoa/Cocoa.h>
#include <SDL.h>
#include <SDL_syswm.h>

#include "config.h"
#include "configurator.h"
#include "dist_tools.h"
#include "platform_mac.h"
#include "updater.h"

#include <mach-o/dyld.h>

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

namespace {

std::string PathString(const std::filesystem::path& p) {
    return p.lexically_normal().string();
}

NSString* ToNSString(const std::filesystem::path& p) {
    return [NSString stringWithUTF8String:PathString(p).c_str()] ?: @"";
}

std::filesystem::path FromNSString(NSString* s) {
    if (!s) return {};
    return std::filesystem::path([s UTF8String]);
}

} // namespace

void* Rr3GetRenderLayerForSDLWindow(SDL_Window* win) {
    if (!win) return nullptr;
    SDL_SysWMinfo info;
    SDL_VERSION(&info.version);
    if (!SDL_GetWindowWMInfo(win, &info)) return nullptr;
    NSWindow* ns_window = (NSWindow*)info.info.cocoa.window;
    if (!ns_window) return nullptr;

    NSView* view = [ns_window contentView];
    if (!view) return nullptr;

    // ANGLE's Metal backend requires a CALayer as EGLNativeWindowType and attaches
    // its own CAMetalLayer as a sublayer, so make the content view layer-backed.
    [view setWantsLayer:YES];
    CALayer* layer = view.layer;
    if (!layer) {
        layer = [CALayer layer];
        view.layer = layer;
    }

    // A hidden or not-yet-laid-out window can report an empty layer, which would
    // give ANGLE a 0x0 drawable. Seed it from the window size in points.
    int w = 0, h = 0;
    SDL_GetWindowSize(win, &w, &h);
    if (layer.bounds.size.width <= 0.0 || layer.bounds.size.height <= 0.0) {
        layer.frame = CGRectMake(0, 0, w > 0 ? w : 1280, h > 0 ? h : 720);
    }

    NSScreen* screen = ns_window.screen ?: [NSScreen mainScreen];
    if (screen) layer.contentsScale = screen.backingScaleFactor;

    return (__bridge void*)layer;
}

// ---------------------------------------------------------------------------
// Layout helpers
// ---------------------------------------------------------------------------

// A view whose origin is the top-left corner: rows can then be positioned with a
// running y offset, like a console UI.
@interface Rr3TopDownView : NSView
@property(nonatomic, assign) BOOL paintsBackground;
@end

@implementation Rr3TopDownView
- (BOOL)isFlipped { return YES; }
// The window background is painted by the root view only, so a section interior
// keeps the box's own fill instead of covering it.
- (void)drawRect:(NSRect)dirtyRect {
    if (!self.paintsBackground) return;
    [[NSColor windowBackgroundColor] setFill];
    NSRectFill(dirtyRect);
}
@end

namespace {

constexpr CGFloat kWindowWidth = 780.0;
constexpr CGFloat kMargin = 24.0;
constexpr CGFloat kContentWidth = kWindowWidth - 2 * kMargin;
constexpr CGFloat kRowHeight = 24.0;
constexpr CGFloat kSectionGap = 12.0;

NSFont* LabelFont() { return [NSFont systemFontOfSize:12.0]; }
NSFont* FieldFont() { return [NSFont userFixedPitchFontOfSize:11.0]; }

CGFloat TextHeight(NSString* text, NSFont* font, CGFloat width, NSInteger max_lines) {
    NSMutableParagraphStyle* style = [[NSMutableParagraphStyle alloc] init];
    style.lineBreakMode = NSLineBreakByWordWrapping;
    NSRect r = [text boundingRectWithSize:NSMakeSize(width, CGFLOAT_MAX)
                                  options:(NSStringDrawingUsesLineFragmentOrigin |
                                           NSStringDrawingUsesFontLeading)
                               attributes:@{
                                   NSFontAttributeName : font,
                                   NSParagraphStyleAttributeName : style
                               }];
    const CGFloat line = std::ceil(font.ascender - font.descender + font.leading);
    CGFloat h = std::max<CGFloat>(std::ceil(r.size.height), line);
    if (max_lines > 0) h = std::min<CGFloat>(h, line * static_cast<CGFloat>(max_lines));
    return h;
}

} // namespace

// Height an NSBox spends on its title and insets, measured once so section boxes
// cannot silently clip their contents when the system chrome changes.
static CGFloat BoxChromeHeight() {
    static CGFloat chrome = -1;
    if (chrome < 0) {
        NSBox* probe = [[NSBox alloc] initWithFrame:NSMakeRect(0, 0, 200, 120)];
        chrome = 120 - probe.contentView.frame.size.height;
    }
    return chrome;
}

static std::filesystem::path ExecutableDir() {
    uint32_t size = 0;
    _NSGetExecutablePath(nullptr, &size);
    std::vector<char> buffer(size + 1, '\0');
    if (_NSGetExecutablePath(buffer.data(), &size) != 0) return {};
    return std::filesystem::path(buffer.data()).parent_path();
}

// ---------------------------------------------------------------------------
// Launcher window
// ---------------------------------------------------------------------------
@interface Rr3MacLauncher : NSObject <NSWindowDelegate>
@property(nonatomic, assign) BOOL playPressed;
@end

@implementation Rr3MacLauncher {
    NSWindow* _window;
    NSTextField* _status;
    NSTextField* _dataField;
    NSTextField* _apkField;
    NSPopUpButton* _modePopup;
    NSPopUpButton* _qualityPopup;
    NSPopUpButton* _motionBlurPopup;
    NSButton* _vsyncCheck;
    NSButton* _verboseCheck;
    NSMutableArray<NSView*>* _layoutRoots;
    BOOL _launcherDone;
    PcConfig _cfg;
    LauncherOptions _opts;
}

- (instancetype)initWithConfig:(const PcConfig&)cfg options:(const LauncherOptions&)opts {
    if ((self = [super init])) {
        _cfg = cfg;
        _opts = opts;
        _playPressed = NO;
    }
    return self;
}

// A non-editable, word-wrapping text block placed at (x, y) measured from the
// top of `parent`. Returns its height.
- (void)addText:(NSString*)text
           font:(NSFont*)font
          color:(NSColor*)color
         toView:(NSView*)parent
              x:(CGFloat)x
              y:(CGFloat)y
          width:(CGFloat)width
          lines:(NSInteger)max_lines {
    NSTextField* f = [NSTextField labelWithString:text];
    f.font = font;
    f.textColor = color;
    f.alignment = NSTextAlignmentLeft;
    f.lineBreakMode = NSLineBreakByWordWrapping;
    f.maximumNumberOfLines = max_lines;
    f.cell.wraps = YES;
    const CGFloat h = TextHeight(text, font, width, max_lines);
    f.frame = NSMakeRect(x, y, width, h);
    [parent addSubview:f];
}

- (NSTextField*)pathField:(const std::string&)value
              placeholder:(NSString*)placeholder
                     x:(CGFloat)x
                     y:(CGFloat)y
                   width:(CGFloat)width {
    NSTextField* f = [[NSTextField alloc] initWithFrame:NSMakeRect(x, y, width, kRowHeight)];
    f.stringValue = [NSString stringWithUTF8String:value.c_str()] ?: @"";
    f.placeholderString = placeholder;
    f.lineBreakMode = NSLineBreakByTruncatingMiddle;
    f.font = FieldFont();
    f.controlSize = NSControlSizeSmall;
    [f setEditable:YES];
    [f setSelectable:YES];
    return f;
}

- (NSBox*)addSection:(NSString*)title
              toView:(NSView*)parent
                   x:(CGFloat)x
                   y:(CGFloat)y
               width:(CGFloat)width
              height:(CGFloat)height {
    NSBox* box = [[NSBox alloc] initWithFrame:NSMakeRect(x, y, width, height)];
    box.title = title;
    box.titleFont = [NSFont systemFontOfSize:11.0 weight:NSFontWeightSemibold];
    [parent addSubview:box];

    // The box's own contentView is bottom-up; put a top-down view inside it.
    Rr3TopDownView* inner = [[Rr3TopDownView alloc] initWithFrame:box.contentView.bounds];
    inner.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [box.contentView addSubview:inner];
    return box;
}

- (NSView*)innerViewOf:(NSBox*)box {
    return box.contentView.subviews.firstObject ?: box.contentView;
}

// Prefill the path fields from game files placed next to the binary or in the
// working directory (the layout the docs use: run/com.ea.games.r3_row,
// run/downloads/*.apk). Anything already configured wins.
- (void)autodetectPathsIfNeeded {
    if (!_cfg.apk_path.empty() && !_cfg.readonly_files_dir.empty()) return;

    std::vector<std::filesystem::path> bases;
    const std::filesystem::path exe_dir = ExecutableDir();
    if (!exe_dir.empty()) bases.push_back(exe_dir);
    std::error_code ec;
    const std::filesystem::path cwd = std::filesystem::current_path(ec);
    if (!ec) bases.push_back(cwd);

    if (_cfg.readonly_files_dir.empty()) {
        for (const auto& base : bases) {
            std::filesystem::path files_dir;
            std::string why;
            if (NormalizeGameDataDir(base / "run" / "com.ea.games.r3_row", files_dir, why) ||
                NormalizeGameDataDir(base / "com.ea.games.r3_row", files_dir, why)) {
                _cfg.readonly_files_dir = files_dir.string();
                break;
            }
        }
    }
    if (_cfg.apk_path.empty()) {
        for (const auto& base : bases) {
            for (const std::filesystem::path& dir :
                 {base / "run" / "downloads", base / "downloads", base / "run", base}) {
                std::error_code iter_ec;
                for (auto it = std::filesystem::directory_iterator(dir, iter_ec);
                     !iter_ec && it != std::filesystem::directory_iterator(); ++it) {
                    if (it->is_regular_file(iter_ec) && it->path().extension() == ".apk") {
                        _cfg.apk_path = it->path().string();
                        break;
                    }
                }
                if (!_cfg.apk_path.empty()) break;
            }
            if (!_cfg.apk_path.empty()) break;
        }
    }
}

- (void)buildWindow {
    // Measure the text blocks first so the window is exactly tall enough.
    NSString* title = @"Real Racing 3 (Apple Silicon)";
    NSString* subtitle =
        @"A native macOS port powered by Dynarmic + ANGLE (Metal). You supply your own "
        @"ARM64 Real Racing 3 APK and com.ea.games.r3_row data folder.";
    NSFont* titleFont = [NSFont boldSystemFontOfSize:22.0];
    NSFont* subFont = [NSFont systemFontOfSize:12.0];
    NSFont* statusFont = [NSFont systemFontOfSize:13.0];

    const CGFloat titleH = TextHeight(title, titleFont, kContentWidth, 1);
    const CGFloat subH = TextHeight(subtitle, subFont, kContentWidth, 2);
    const CGFloat statusH = std::ceil(statusFont.pointSize * 1.35) * 3.0;

    // Rows plus whatever NSBox spends on its title/insets (measured, not guessed).
    // 142pt of content = two rows + buttons + the download-links row; 51pt = controls + hint.
    const CGFloat dataBoxH = 142 + BoxChromeHeight();
    const CGFloat displayBoxH = 76 + BoxChromeHeight();

    CGFloat y = 18;
    const CGFloat titleY = y;
    y += titleH + 6;
    const CGFloat subY = y;
    y += subH + 12;
    const CGFloat statusY = y;
    y += statusH + 14;
    const CGFloat dataY = y;
    y += dataBoxH + kSectionGap;
    const CGFloat displayY = y;
    y += displayBoxH + 18;
    const CGFloat actionsY = y;
    y += 34 + 18;

    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, kWindowWidth, y)
                                          styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                     NSWindowStyleMaskMiniaturizable)
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    _window.title = @"Real Racing 3 — macOS Launcher";
    _window.delegate = self;
    _window.releasedWhenClosed = NO;
    [_window center];

    Rr3TopDownView* content = [[Rr3TopDownView alloc] initWithFrame:NSMakeRect(0, 0, kWindowWidth, y)];
    content.paintsBackground = YES;
    _window.contentView = content;
    _layoutRoots = [NSMutableArray arrayWithObject:content];

    [self addText:title font:titleFont color:[NSColor labelColor] toView:content
                x:kMargin y:titleY width:kContentWidth lines:1];
    [self addText:subtitle font:subFont color:[NSColor secondaryLabelColor] toView:content
                x:kMargin y:subY width:kContentWidth lines:2];

    // ---- Status ----
    NSTextField* status = [NSTextField labelWithString:@"Checking game data…"];
    status.font = statusFont;
    status.lineBreakMode = NSLineBreakByTruncatingTail;
    status.maximumNumberOfLines = 3;
    status.cell.wraps = YES;
    status.frame = NSMakeRect(kMargin, statusY, kContentWidth, statusH);
    [content addSubview:status];
    _status = status;

    // ---- Game data ----
    NSBox* dataBox = [self addSection:@"Game data" toView:content
                                    x:kMargin y:dataY width:kContentWidth height:dataBoxH];
    NSView* dataInner = [self innerViewOf:dataBox];
    [_layoutRoots addObject:dataInner];

    const CGFloat labelW = 120.0;
    const CGFloat fieldX = 12 + labelW + 8;
    const CGFloat browseW = 96.0;
    const CGFloat fieldW = kContentWidth - 8 - fieldX - 8 - browseW - 12;
    CGFloat rowY = 4;

    [self addText:@"Data folder" font:LabelFont() color:[NSColor labelColor] toView:dataInner
                x:12 y:rowY + 4 width:labelW lines:1];
    _dataField = [self pathField:_cfg.readonly_files_dir
                    placeholder:@"…/com.ea.games.r3_row" x:fieldX y:rowY width:fieldW];
    [dataInner addSubview:_dataField];
    NSButton* dataBrowse = [NSButton buttonWithTitle:@"Browse…" target:self action:@selector(browseData:)];
    dataBrowse.frame = NSMakeRect(fieldX + fieldW + 8, rowY, browseW, kRowHeight);
    dataBrowse.bezelStyle = NSBezelStyleRounded;
    dataBrowse.controlSize = NSControlSizeSmall;
    [dataInner addSubview:dataBrowse];

    rowY += kRowHeight + 8;
    [self addText:@"APK (arm64-v8a)" font:LabelFont() color:[NSColor labelColor] toView:dataInner
                x:12 y:rowY + 4 width:labelW lines:1];
    _apkField = [self pathField:_cfg.apk_path
                   placeholder:@"…/Real Racing 3.apk" x:fieldX y:rowY width:fieldW];
    [dataInner addSubview:_apkField];
    NSButton* apkBrowse = [NSButton buttonWithTitle:@"Browse…" target:self action:@selector(browseApk:)];
    apkBrowse.frame = NSMakeRect(fieldX + fieldW + 8, rowY, browseW, kRowHeight);
    apkBrowse.bezelStyle = NSBezelStyleRounded;
    apkBrowse.controlSize = NSControlSizeSmall;
    [dataInner addSubview:apkBrowse];

    rowY += kRowHeight + 10;
    struct { NSString* title; SEL action; CGFloat width; } buttons[] = {
        {@"Extract libraries", @selector(extractLibs:), 150.0},
        {@"Import save…", @selector(importSave:), 118.0},
        {@"Export save…", @selector(exportSave:), 118.0},
        {@"Open saves folder", @selector(openSaves:), 160.0},
    };
    CGFloat buttonX = 12;
    for (const auto& b : buttons) {
        NSButton* button = [NSButton buttonWithTitle:b.title target:self action:b.action];
        button.frame = NSMakeRect(buttonX, rowY, b.width, 28);
        button.bezelStyle = NSBezelStyleRounded;
        button.controlSize = NSControlSizeSmall;
        [dataInner addSubview:button];
        buttonX += b.width + 8;
    }

    // ---- Where to get the game files (browser, not the launcher) ----
    rowY += 28 + 10;
    NSButton* getFiles = [NSButton buttonWithTitle:@"Get game files…"
                                            target:self
                                            action:@selector(showGameFileLinks:)];
    getFiles.frame = NSMakeRect(12, rowY, 150, 28);
    getFiles.bezelStyle = NSBezelStyleRounded;
    getFiles.controlSize = NSControlSizeSmall;
    [dataInner addSubview:getFiles];
    [self addText:@"Opens the APK + data pack download pages in your browser"
             font:[NSFont systemFontOfSize:11.0]
            color:[NSColor secondaryLabelColor]
           toView:dataInner
                x:170 y:rowY + 7 width:kContentWidth - 170 - 12 lines:1];

    // ---- Display / graphics ----
    NSBox* displayBox = [self addSection:@"Display & graphics" toView:content
                                       x:kMargin y:displayY width:kContentWidth height:displayBoxH];
    NSView* displayInner = [self innerViewOf:displayBox];
    [_layoutRoots addObject:displayInner];

    _modePopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(104, 4, 118, kRowHeight) pullsDown:NO];
    [_modePopup addItemsWithTitles:@[@"Windowed", @"Borderless", @"Fullscreen"]];
    [_modePopup selectItemAtIndex:static_cast<NSInteger>(_cfg.window_mode)];
    _modePopup.controlSize = NSControlSizeSmall;
    [displayInner addSubview:_modePopup];
    [self addText:@"Window mode" font:LabelFont() color:[NSColor labelColor] toView:displayInner
                x:12 y:8 width:88 lines:1];

    _qualityPopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(282, 4, 104, kRowHeight) pullsDown:NO];
    [_qualityPopup addItemsWithTitles:@[@"Low", @"Medium", @"High", @"Ultra"]];
    [_qualityPopup selectItemAtIndex:static_cast<NSInteger>(_cfg.quality_preset)];
    _qualityPopup.controlSize = NSControlSizeSmall;
    [displayInner addSubview:_qualityPopup];
    [self addText:@"Quality" font:LabelFont() color:[NSColor labelColor] toView:displayInner
                x:232 y:8 width:48 lines:1];

    _vsyncCheck = [NSButton checkboxWithTitle:@"V-Sync" target:nil action:nil];
    _vsyncCheck.frame = NSMakeRect(398, 4, 84, kRowHeight);
    _vsyncCheck.state = _cfg.vsync ? NSControlStateValueOn : NSControlStateValueOff;
    _vsyncCheck.controlSize = NSControlSizeSmall;
    [displayInner addSubview:_vsyncCheck];

    _verboseCheck = [NSButton checkboxWithTitle:@"Verbose logs" target:nil action:nil];
    _verboseCheck.frame = NSMakeRect(486, 4, 130, kRowHeight);
    _verboseCheck.state = _cfg.verbose_logs ? NSControlStateValueOn : NSControlStateValueOff;
    _verboseCheck.controlSize = NSControlSizeSmall;
    [displayInner addSubview:_verboseCheck];

    _motionBlurPopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(104, 36, 118, kRowHeight) pullsDown:NO];
    [_motionBlurPopup addItemsWithTitles:@[@"Off", @"Low", @"Medium", @"High"]];
    [_motionBlurPopup selectItemAtIndex:static_cast<NSInteger>(_cfg.motion_blur)];
    _motionBlurPopup.controlSize = NSControlSizeSmall;
    [displayInner addSubview:_motionBlurPopup];
    [self addText:@"Motion blur" font:LabelFont() color:[NSColor labelColor] toView:displayInner
                x:12 y:40 width:88 lines:1];

    [self addText:@"F10 cycles window mode · F11 toggles fullscreen · Esc pauses"
             font:[NSFont systemFontOfSize:11.0]
            color:[NSColor secondaryLabelColor]
           toView:displayInner
                x:232 y:41 width:kContentWidth - 232 - 12 lines:1];

    // ---- Actions ----
    NSButton* quit = [NSButton buttonWithTitle:@"Quit" target:self action:@selector(quitTapped:)];
    quit.frame = NSMakeRect(kMargin + kContentWidth - 90, actionsY, 90, 32);
    quit.bezelStyle = NSBezelStyleRounded;
    [content addSubview:quit];

    NSButton* play = [NSButton buttonWithTitle:@"Play" target:self action:@selector(playTapped:)];
    play.frame = NSMakeRect(kMargin + kContentWidth - 90 - 12 - 120, actionsY, 120, 32);
    play.bezelStyle = NSBezelStyleRounded;
    play.keyEquivalent = @"\r";
    [content addSubview:play];

    [self refreshStatus];
}

- (void)refreshStatus {
    GameDataStatus st = CheckGameDataStatus(_cfg);
    NSMutableString* text = [NSMutableString string];
    if (st.has_libs && st.has_depot) {
        [text appendString:@"Ready to launch."];
    } else {
        [text appendString:@"Not ready — "];
        if (!st.has_libs) {
            [text appendString:@"game libraries missing (choose an APK, then click Extract libraries). "];
        }
        if (!st.has_depot) {
            [text appendString:@"data folder missing (choose com.ea.games.r3_row)."];
        }
    }
    [text appendFormat:@"\nGPU pack: %s · GUI assets: %s · build: %s",
                        DepotGpuFormatToString(st.depot_profile.gpu_format),
                        DepotGuiTierToDirName(st.depot_profile.gui_tier),
                        st.depot_profile.cache_build_id.empty() ? "unknown"
                                                              : st.depot_profile.cache_build_id.c_str()];
    _status.stringValue = text;
    _status.textColor = (st.has_libs && st.has_depot) ? [NSColor systemGreenColor]
                                                      : [NSColor systemOrangeColor];
}

// Print every control we placed, checking siblings for overlap and for controls
// that fall outside their container. Used by RR3_LAUNCHER_LAYOUT_CHECK=1 to
// verify the layout without a human looking at the window.
- (int)dumpLayout {
    int problems = 0;
    for (NSView* root in _layoutRoots) {
        const NSRect bounds = root.bounds;
        std::printf("[layout] container %.0fx%.0f (%lu controls)\n", bounds.size.width,
                    bounds.size.height, (unsigned long)root.subviews.count);
        NSArray<NSView*>* siblings = root.subviews;
        for (NSUInteger i = 0; i < siblings.count; ++i) {
            NSView* a = siblings[i];
            NSString* label = @"";
            if ([a isKindOfClass:[NSButton class]]) label = [(NSButton*)a title];
            if ([a isKindOfClass:[NSTextField class]]) label = [(NSTextField*)a stringValue];
            if (label.length > 40) label = [[label substringToIndex:40] stringByAppendingString:@"…"];
            std::printf("[layout]   %-14s (%4.0f,%4.0f %4.0fx%-3.0f) %s\n",
                        NSStringFromClass([a class]).UTF8String, a.frame.origin.x, a.frame.origin.y,
                        a.frame.size.width, a.frame.size.height, label.UTF8String);
            if (a.frame.size.width < 1 || a.frame.size.height < 1) {
                std::printf("[layout] ZERO-SIZE control\n");
                problems++;
            }
            if (NSMinX(a.frame) < -0.5 || NSMinY(a.frame) < -0.5 ||
                NSMaxX(a.frame) > bounds.size.width + 0.5 ||
                NSMaxY(a.frame) > bounds.size.height + 0.5) {
                std::printf("[layout] OUT OF BOUNDS: control extends past its container\n");
                problems++;
            }
            for (NSUInteger j = i + 1; j < siblings.count; ++j) {
                NSView* b = siblings[j];
                if (NSIntersectsRect(a.frame, b.frame)) {
                    std::printf("[layout] OVERLAP: %s vs %s\n",
                                NSStringFromClass([a class]).UTF8String,
                                NSStringFromClass([b class]).UTF8String);
                    problems++;
                }
            }
        }
    }
    return problems;
}

- (void)alert:(NSString*)message title:(NSString*)title {
    NSAlert* a = [[NSAlert alloc] init];
    a.messageText = title;
    a.informativeText = message ?: @"";
    [a runModal];
}

// Launch-time update prompt. The check runs off the main thread so a slow or
// offline network never delays the launcher; when a newer release exists, the
// alert points at the GitHub release page where the new DMG lives.
- (void)presentUpdate:(const ReleaseInfo&)info {
    const bool test = std::getenv("RR3_LAUNCHER_UPDATE_PROMPT_TEST") != nullptr;
    if (test) std::printf("[update] presenting alert latest=v%s\n", info.latest_version.c_str());
    std::fflush(stdout);
    NSAlert* a = [[NSAlert alloc] init];
    a.messageText = @"Update available";
    a.informativeText = [NSString stringWithFormat:
        @"Real Racing 3 for macOS v%s is available — you have v%s.\n\n"
         "Download the new DMG from the release page. Your APK, data folder, "
         "saves and settings stay where they are.",
        info.latest_version.c_str(), info.current_version.c_str()];
    [a addButtonWithTitle:@"Download"];
    [a addButtonWithTitle:@"Later"];
    [a addButtonWithTitle:@"Skip This Version"];

    if (test) {
        NSTimer* timer = [NSTimer timerWithTimeInterval:1.5 repeats:NO block:^(NSTimer*) {
            std::printf("[update] prompt shown, auto-dismissing\n");
            std::fflush(stdout);
            [NSApp abortModal];
        }];
        [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSModalPanelRunLoopMode];
        [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSDefaultRunLoopMode];
    }

    const NSModalResponse choice = [a runModal];
    if (test) {
        std::printf("[update] prompt dismissed\n");
        std::fflush(stdout);
        std::exit(0);
    }
    if (choice == NSAlertFirstButtonReturn) {
        std::string url = info.html_url;
        if (!IsTrustedGithubUrl(url)) {
            url = "https://github.com/" + std::string(kGithubRepoSlug) + "/releases/latest";
        }
        NSString* s = [NSString stringWithUTF8String:url.c_str()];
        if (s) [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:s]];
    } else if (choice == NSAlertThirdButtonReturn) {
        _cfg.skipped_update_version = info.latest_version;
        SaveConfig(_opts.config_path, _cfg);
    }
}

- (void)checkForLauncherUpdate {
    if (_opts.disable_update_check || !_cfg.auto_check_updates) return;
    const std::string current = _opts.simulate_version.empty() ? std::string(kPortVersion)
                                                               : _opts.simulate_version;
    const std::string skipped = _cfg.skipped_update_version;
    const bool test = std::getenv("RR3_LAUNCHER_UPDATE_PROMPT_TEST") != nullptr;
    if (test) {
        std::printf("[update] check start current=%s auto=%d disabled=%d\n",
                    current.c_str(), _cfg.auto_check_updates ? 1 : 0,
                    _opts.disable_update_check ? 1 : 0);
        std::fflush(stdout);
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        ReleaseInfo info = CheckForUpdates(current, kGithubRepoSlug);
        if (test) {
            std::printf("[update] result ok=%d available=%d latest=v%s\n",
                        info.ok ? 1 : 0, info.update_available ? 1 : 0,
                        info.latest_version.c_str());
            std::fflush(stdout);
        }
        if (!info.ok || !info.update_available) return;
        if (!skipped.empty() && info.latest_version == skipped) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (test) std::printf("[update] delivering to main\n");
            std::fflush(stdout);
            if (_launcherDone) return;
            [self presentUpdate:info];
        });
    });
}

- (void)browseData:(id)sender {
    NSOpenPanel* panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = NO;
    panel.canChooseDirectories = YES;
    panel.allowsMultipleSelection = NO;
    panel.prompt = @"Use folder";
    panel.message = @"Select the com.ea.games.r3_row folder (or its files folder)";
    if ([panel runModal] != NSModalResponseOK) return;

    std::filesystem::path files_dir;
    std::string status;
    if (NormalizeGameDataDir(FromNSString(panel.URL.path), files_dir, status)) {
        _cfg.readonly_files_dir = files_dir.string();
        _dataField.stringValue = ToNSString(files_dir);
    } else {
        [self alert:[NSString stringWithUTF8String:status.c_str()] title:@"Data folder"];
    }
    [self refreshStatus];
}

- (void)browseApk:(id)sender {
    NSOpenPanel* panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = YES;
    panel.canChooseDirectories = NO;
    panel.allowsMultipleSelection = NO;
    panel.allowedFileTypes = @[ @"apk", @"xapk", @"zip" ];
    panel.prompt = @"Select APK";
    if ([panel runModal] != NSModalResponseOK) return;
    _cfg.apk_path = [panel.URL.path UTF8String] ?: "";
    _apkField.stringValue = panel.URL.path ?: @"";
    [self refreshStatus];
}

- (void)extractLibs:(id)sender {
    if (_cfg.apk_path.empty()) {
        [self alert:@"Choose your Real Racing 3 APK (arm64-v8a) first." title:@"Extract libraries"];
        return;
    }
    std::string status;
    bool ok = ExtractArm64LibsFromApk(_cfg.apk_path, _cfg.work_bins_dir, status);
    [self alert:[NSString stringWithUTF8String:status.c_str()]
          title:ok ? @"Extraction complete" : @"Extraction failed"];
    [self refreshStatus];
}

- (void)importSave:(id)sender {
    NSOpenPanel* panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = YES;
    panel.canChooseDirectories = NO;
    panel.allowsMultipleSelection = YES;
    panel.allowedFileTypes = @[ @"dat", @"bin", @"pld", @"zip" ];
    panel.prompt = @"Import";
    if ([panel runModal] != NSModalResponseOK) return;

    std::vector<std::filesystem::path> files;
    for (NSURL* url in panel.URLs) files.push_back(FromNSString(url.path));
    std::string status;
    bool ok = ImportSaveFiles(files, _cfg.userdata_dir, status);
    [self alert:[NSString stringWithUTF8String:status.c_str()]
          title:ok ? @"Import complete" : @"Import failed"];
    [self refreshStatus];
}

- (void)exportSave:(id)sender {
    NSSavePanel* panel = [NSSavePanel savePanel];
    panel.nameFieldStringValue = @"rr3-save.zip";
    panel.prompt = @"Export";
    if ([panel runModal] != NSModalResponseOK) return;
    std::string status;
    bool ok = ExportSaveFile(_cfg.userdata_dir, FromNSString(panel.URL.path), status);
    [self alert:[NSString stringWithUTF8String:status.c_str()]
          title:ok ? @"Export complete" : @"Export failed"];
}

- (void)openSaves:(id)sender {
    std::error_code ec;
    std::filesystem::create_directories(std::filesystem::path(_cfg.userdata_dir) / "doc", ec);
    NSString* path = ToNSString(std::filesystem::path(_cfg.userdata_dir) / "doc");
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:path]];
}

// Game files are not redistributed with the port, so the launcher only points at the
// mirror pages and lets the user download in their own browser.
- (void)showGameFileLinks:(id)sender {
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = @"Game files you need";
    alert.informativeText =
        @"The port ships without game files. Download both in your browser:\n\n"
        @"• APK (arm64-v8a) — the game's ARM64 libraries. Pick it with “APK (arm64-v8a)” → Browse…, "
        @"then click Extract libraries.\n"
        @"• Data pack — the com.ea.games.r3_row asset folder (Adreno, ~4.7 GB). "
        @"Unzip it, then pick its files folder with “Data folder” → Browse….";
    [alert addButtonWithTitle:@"Open APK link"];
    [alert addButtonWithTitle:@"Open data pack link"];
    [alert addButtonWithTitle:@"Close"];

    NSString* url = nil;
    const NSModalResponse choice = [alert runModal];
    if (choice == NSAlertFirstButtonReturn) {
        url = @"https://rr3-apk.devel60.net/rr3-b62.apk";
    } else if (choice == NSAlertSecondButtonReturn) {
        url = @"https://rr3-upload.devel60.net/asset_zips/com.ea.games.r3_row_adreno.zip";
    }
    if (url) [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:url]];
}

- (void)playTapped:(id)sender {
    // Accept either com.ea.games.r3_row or its files/ folder in the text field.
    std::filesystem::path files_dir;
    std::string why;
    if (NormalizeGameDataDir(FromNSString(_dataField.stringValue), files_dir, why)) {
        _cfg.readonly_files_dir = files_dir.string();
    } else {
        _cfg.readonly_files_dir = PathString(FromNSString(_dataField.stringValue));
    }
    _cfg.apk_path = PathString(FromNSString(_apkField.stringValue));
    _cfg.window_mode = static_cast<WindowMode>(_modePopup.indexOfSelectedItem);
    _cfg.quality_preset = static_cast<QualityPreset>(_qualityPopup.indexOfSelectedItem);
    _cfg.motion_blur = static_cast<MotionBlurMode>(_motionBlurPopup.indexOfSelectedItem);
    _cfg.vsync = (_vsyncCheck.state == NSControlStateValueOn);
    _cfg.verbose_logs = (_verboseCheck.state == NSControlStateValueOn);
    _cfg.high_quality_preset = (_cfg.quality_preset == QualityPreset::Ultra);
    _cfg.fullscreen = (_cfg.window_mode == WindowMode::Fullscreen);
    _cfg.borderless = (_cfg.window_mode == WindowMode::Borderless);

    GameDataStatus st = CheckGameDataStatus(_cfg);
    if (!st.has_libs || !st.has_depot) {
        [self alert:@"Set the APK and data folder first (then Extract libraries)." title:@"Not ready"];
        return;
    }

    SaveConfig(_opts.config_path, _cfg);
    _playPressed = YES;
    _launcherDone = YES;
    [NSApp stopModalWithCode:1];
}

- (void)quitTapped:(id)sender {
    _playPressed = NO;
    _launcherDone = YES;
    [NSApp stopModalWithCode:0];
}

// Red X: quit the app outright. Hiding it was what broke the Dock icon — a
// running app with no windows swallowed the click and there was nothing left to
// bring back. Quitting means the app icon simply starts a fresh launcher, which
// re-reads the saved APK, data folder and display settings.
- (BOOL)windowShouldClose:(NSWindow*)sender {
    _playPressed = NO;
    _launcherDone = YES;
    [NSApp stopModalWithCode:0];
    [NSApp terminate:nil];
    return YES;
}

// Render the launcher window's own view hierarchy to a PNG without showing it on
// screen: cacheDisplay draws every subview (PDF rendering skips most controls).
- (BOOL)writeSnapshot:(NSString*)path {
    NSView* view = _window.contentView;
    // Layer-backed (glass) controls only draw once the window has a backing store.
    // Park it far off-screen so nothing ever appears on the user's display.
    [_window setFrameOrigin:NSMakePoint(-30000, -30000)];
    [_window orderFront:nil];
    [view layoutSubtreeIfNeeded];
    // cacheDisplay only draws views that need display, so mark the whole tree.
    NSMutableArray<NSView*>* stack = [NSMutableArray arrayWithObject:view];
    while (stack.count > 0) {
        NSView* v = stack.lastObject;
        [stack removeLastObject];
        [v setNeedsDisplay:YES];
        for (NSView* child in v.subviews) [stack addObject:child];
    }
    [view displayIfNeeded];
    NSBitmapImageRep* rep = [view bitmapImageRepForCachingDisplayInRect:view.bounds];
    if (!rep) return NO;
    [view cacheDisplayInRect:view.bounds toBitmapImageRep:rep];
    NSData* png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    [_window orderOut:nil];
    return png && [png writeToFile:path atomically:YES];
}

- (BOOL)runWithConfig:(PcConfig*)outCfg {
    [self autodetectPathsIfNeeded];
    [self buildWindow];

    if (std::getenv("RR3_LAUNCHER_LAYOUT_CHECK")) {
        const int problems = [self dumpLayout];
        if (const char* shot = std::getenv("RR3_LAUNCHER_SNAPSHOT")) {
            NSString* path = [NSString stringWithUTF8String:shot];
            const BOOL written = [self writeSnapshot:path];
            std::printf("[layout] snapshot %s: %s\n", written ? "written" : "FAILED", shot);
        }
        std::printf("[layout] %d problem(s)\n", problems);
        std::fflush(stdout);
        std::exit(problems == 0 ? 0 : 1);
    }

    [_window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [self checkForLauncherUpdate];

    // Red-X check: pressing close must quit the whole app, so that the app icon
    // starts a visible launcher instead of activating a windowless process.
    // If the process is still alive after the close, the watchdog fails the run.
    if (std::getenv("RR3_LAUNCHER_CLOSE_CHECK")) {
        [_window setFrameOrigin:NSMakePoint(-30000, -30000)];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
                         std::printf("[close] pressing the red X\n");
                         std::fflush(stdout);
                         [_window performClose:nil];
                         dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)),
                                        dispatch_get_main_queue(), ^{
                                          std::printf("[close] app still running after red X: FAILED\n");
                                          std::fflush(stdout);
                                          std::_Exit(1);
                                        });
                       });
    }

    [NSApp runModalForWindow:_window];
    [_window orderOut:nil];

    if (_playPressed) {
        *outCfg = _cfg;
        return YES;
    }
    return NO;
}

@end

bool RunLauncherUi(const LauncherOptions& opts, PcConfig& out_cfg) {
    // Screenshot/automation modes are Windows-only (they drive the Win32 UI).
    if (!opts.screenshot_out.empty() || !opts.update_popup_screenshot.empty()) {
        std::fprintf(stderr, "[RR3] Screenshot automation is not available on macOS.\n");
        return false;
    }

    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];

        Rr3MacLauncher* launcher = [[Rr3MacLauncher alloc] initWithConfig:out_cfg options:opts];
        BOOL played = [launcher runWithConfig:&out_cfg];
        return played ? true : false;
    }
}
