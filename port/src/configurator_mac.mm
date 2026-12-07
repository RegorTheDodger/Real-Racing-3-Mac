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
#include <signal.h>
#include <unistd.h>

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
    (void)dirtyRect;
    if (!self.paintsBackground) return;
    [[NSColor windowBackgroundColor] setFill];
    // Fill our own bounds only. AppKit can hand a flipped view a dirty rect in
    // the enclosing view's coordinates; filling that painted over every sibling
    // below us (the entire launcher content).
    NSRectFill(self.bounds);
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
@interface Rr3MacLauncher : NSObject <NSWindowDelegate, NSApplicationDelegate>
@end

// Primary/secondary keyboard bindings exposed in the Controls section.
struct KeyBindingRow {
    const char* label;
    std::string PcConfig::*primary;
    std::string PcConfig::*secondary;
};

static const KeyBindingRow kKeyBindingRows[] = {
    {"Throttle", &PcConfig::key_throttle, &PcConfig::key_throttle_2},
    {"Brake", &PcConfig::key_brake, &PcConfig::key_brake_2},
    {"Steer left", &PcConfig::key_left, &PcConfig::key_left_2},
    {"Steer right", &PcConfig::key_right, &PcConfig::key_right_2},
    {"Camera", &PcConfig::key_camera, &PcConfig::key_camera_2},
    {"Look back", &PcConfig::key_rear_view, &PcConfig::key_rear_view_2},
    {"Pause", &PcConfig::key_pause, &PcConfig::key_pause_2},
};

static NSArray<NSString*>* KeyChoices() {
    static NSArray<NSString*>* choices = @[
        @"W", @"A", @"S", @"D", @"Q", @"E", @"C", @"V", @"P", @"R", @"T", @"F", @"G",
        @"Space", @"Up", @"Down", @"Left", @"Right", @"Return", @"Tab", @"Escape", @"None"
    ];
    return choices;
}

static NSString* KeyDisplay(const std::string& key) {
    return key.empty() ? @"None" : ([NSString stringWithUTF8String:key.c_str()] ?: @"None");
}

static void SelectKey(NSPopUpButton* popup, const std::string& key) {
    NSString* want = KeyDisplay(key);
    NSInteger idx = [popup indexOfItemWithTitle:want];
    if (idx < 0) {
        [popup addItemWithTitle:want];
        idx = popup.numberOfItems - 1;
    }
    [popup selectItemAtIndex:idx];
}

static std::string PopupKey(NSPopUpButton* popup) {
    NSString* title = popup.titleOfSelectedItem;
    if (!title || [title isEqualToString:@"None"]) return {};
    return std::string([title UTF8String] ?: "");
}

@implementation Rr3MacLauncher {
    NSWindow* _window;
    NSTextField* _status;
    NSTextField* _dataField;
    NSTextField* _apkField;
    NSPopUpButton* _modePopup;
    NSPopUpButton* _qualityPopup;
    NSPopUpButton* _blurPopup;
    NSButton* _vsyncCheck;
    NSButton* _verboseCheck;
    NSPopUpButton* _aaPopup;
    NSPopUpButton* _msaaPopup;
    NSPopUpButton* _scalingPopup;
    NSPopUpButton* _upscalePopup;
    NSPopUpButton* _tonemapPopup;
    NSSlider* _fovSlider;
    NSSlider* _sharpenSlider;
    NSSlider* _gammaSlider;
    NSSlider* _contrastSlider;
    NSSlider* _vibranceSlider;
    NSPopUpButton* _versionPopup;
    NSMutableArray<NSString*>* _versionIds;
    NSMutableArray<NSPopUpButton*>* _keyPriPopups;
    NSMutableArray<NSPopUpButton*>* _keySecPopups;
    NSButton* _rumbleCheck;
    NSSlider* _rumbleSlider;
    NSSlider* _deadzoneSlider;
    NSSlider* _padSensSlider;
    NSButton* _mouseSteerCheck;
    NSSlider* _mouseSensSlider;
    NSButton* _wheelScrollCheck;
    NSButton* _autoUpdateCheck;
    NSButton* _playButton;
    NSButton* _quitGameButton;
    NSTask* _gameTask;
    NSMutableArray<NSView*>* _layoutRoots;
    BOOL _launcherDone;
    PcConfig _cfg;
    LauncherOptions _opts;
}

- (instancetype)initWithConfig:(const PcConfig&)cfg options:(const LauncherOptions&)opts {
    if ((self = [super init])) {
        _cfg = cfg;
        _opts = opts;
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

- (NSSlider*)sliderAt:(CGFloat)x y:(CGFloat)y width:(CGFloat)w
                   min:(double)minValue max:(double)maxValue value:(double)value {
    NSSlider* slider = [[NSSlider alloc] initWithFrame:NSMakeRect(x, y, w, 20)];
    slider.minValue = minValue;
    slider.maxValue = maxValue;
    slider.doubleValue = value;
    slider.continuous = YES;
    slider.controlSize = NSControlSizeSmall;
    return slider;
}

- (std::filesystem::path)versionBaseDir {
    return _opts.config_path.parent_path();
}

- (void)syncPathFields {
    _dataField.stringValue = ToNSString(std::filesystem::path(_cfg.readonly_files_dir));
    _apkField.stringValue = ToNSString(std::filesystem::path(_cfg.apk_path));
}

// Rebuild the version dropdown from versions/* plus the legacy root, keeping
// the active profile selected.
- (void)reloadVersionProfiles {
    [_versionPopup removeAllItems];
    _versionIds = [NSMutableArray array];
    [_versionPopup addItemWithTitle:@"Default (legacy)"];
    [_versionIds addObject:@""];

    const auto base = [self versionBaseDir];
    for (const VersionProfileInfo& profile : ListVersionProfiles(base)) {
        if (profile.id.empty()) continue; // legacy is added above, first
        NSString* label = [NSString stringWithUTF8String:profile.display_name.c_str()];
        [_versionPopup addItemWithTitle:(label ?: @"Version")];
        [_versionIds addObject:[NSString stringWithUTF8String:profile.id.c_str()]];
        _versionPopup.lastItem.toolTip = ToNSString(profile.root_dir);
    }
    _versionPopup.lastItem.toolTip = ToNSString(base);

    NSInteger selected = 0;
    for (NSUInteger i = 1; i < _versionIds.count; ++i) {
        if (std::string([_versionIds[i] UTF8String]) == _cfg.active_version) {
            selected = static_cast<NSInteger>(i);
            break;
        }
    }
    [_versionPopup selectItemAtIndex:selected];
}

- (void)applyVersionAtIndex:(NSInteger)index {
    if (index < 0 || static_cast<NSUInteger>(index) >= _versionIds.count) return;
    const std::string id([_versionIds[static_cast<NSUInteger>(index)] UTF8String] ?: "");
    LoadVersionProfileMeta([self versionBaseDir], id, _cfg);
    [self syncPathFields];
    [self refreshStatus];
}

- (void)versionChanged:(id)sender {
    [self applyVersionAtIndex:_versionPopup.indexOfSelectedItem];
}

- (void)newVersion:(id)sender {
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = @"New game version";
    alert.informativeText =
        @"Creates versions/<name>/ with its own userdata, extracted libraries, APK and data "
        @"folder, so you can keep Project Resurrection and stock builds side by side.";
    [alert addButtonWithTitle:@"Create"];
    [alert addButtonWithTitle:@"Cancel"];
    NSTextField* input = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)];
    input.placeholderString = @"e.g. Project Resurrection, RR3 7.6.0";
    alert.accessoryView = input;
    if ([alert runModal] != NSAlertFirstButtonReturn) return;

    std::string id;
    std::string status;
    if (!CreateVersionProfile([self versionBaseDir], [input.stringValue UTF8String] ?: "", _cfg, id, status)) {
        [self alert:[NSString stringWithUTF8String:status.c_str()] title:@"New version"];
        return;
    }
    LoadVersionProfileMeta([self versionBaseDir], id, _cfg);
    [self reloadVersionProfiles];
    [self syncPathFields];
    [self refreshStatus];
}

- (void)openVersion:(id)sender {
    const auto base = [self versionBaseDir];
    std::filesystem::path dir = base;
    if (!_cfg.active_version.empty()) dir = base / "versions" / _cfg.active_version;
    std::error_code ec;
    std::filesystem::create_directories(dir, ec);
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:ToNSString(dir)]];
}

- (void)deleteVersion:(id)sender {
    const std::string id = _cfg.active_version;
    NSAlert* alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = id.empty() ? @"Delete the default profile?"
                                   : [NSString stringWithFormat:@"Delete “%s”?", id.c_str()];
    alert.informativeText =
        @"This removes that profile's saved games and extracted libraries. Your APK and "
        @"com.ea.games.r3_row data folder are not touched.";
    [alert addButtonWithTitle:@"Delete"];
    [alert addButtonWithTitle:@"Cancel"];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;

    std::string status;
    if (!DeleteVersionProfile([self versionBaseDir], id, _cfg.readonly_files_dir, status)) {
        [self alert:[NSString stringWithUTF8String:status.c_str()] title:@"Delete version"];
        return;
    }
    LoadVersionProfileMeta([self versionBaseDir], "", _cfg);
    [self reloadVersionProfiles];
    [self syncPathFields];
    [self refreshStatus];
    [self alert:[NSString stringWithUTF8String:status.c_str()] title:@"Version deleted"];
}

- (void)clearData:(id)sender {
    NSAlert* alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = @"Delete saves and extracted libraries?";
    alert.informativeText =
        @"Removes userdata (including saved games) and work_bins for the active version. "
        @"Your APK and data folder stay untouched. Export a save first if you want a backup.";
    [alert addButtonWithTitle:@"Delete"];
    [alert addButtonWithTitle:@"Cancel"];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;

    std::string status;
    const bool ok = ClearPortRuntimeFolders(std::filesystem::path(_cfg.userdata_dir),
                                            std::filesystem::path(_cfg.work_bins_dir),
                                            std::filesystem::path(_cfg.readonly_files_dir), status);
    [self alert:[NSString stringWithUTF8String:status.c_str()]
          title:ok ? @"Data cleared" : @"Clear data"];
    [self refreshStatus];
}

- (void)openOriginalPort:(id)sender {
    [[NSWorkspace sharedWorkspace]
        openURL:[NSURL URLWithString:[NSString stringWithUTF8String:kOriginalAuthorUrl]]];
}

- (void)openForkReleases:(id)sender {
    NSString* url = [NSString stringWithFormat:@"https://github.com/%s/releases", kGithubRepoSlug];
    [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:url]];
}

- (void)openDonation:(id)sender {
    [[NSWorkspace sharedWorkspace]
        openURL:[NSURL URLWithString:[NSString stringWithUTF8String:kDonationUrl]]];
}

- (void)checkUpdatesNow:(id)sender {
    ReleaseInfo info = CheckForUpdates(kPortVersion, kGithubRepoSlug);
    if (!info.ok) {
        [self alert:[NSString stringWithFormat:@"Update check failed: %s", info.error.c_str()]
              title:@"Updates"];
        return;
    }
    if (!info.update_available) {
        [self alert:[NSString stringWithFormat:@"You are on the latest version (v%s).", kPortVersion]
              title:@"Updates"];
        return;
    }
    [self presentUpdate:info];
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
    const CGFloat dataBoxH = 168 + BoxChromeHeight();
    const CGFloat displayBoxH = 90 + BoxChromeHeight();
    const CGFloat postBoxH = 122 + BoxChromeHeight();
    const CGFloat controlsBoxH = 196 + BoxChromeHeight();
    const CGFloat extrasBoxH = 118 + BoxChromeHeight();
    const CGFloat aboutBoxH = 96 + BoxChromeHeight();
    const CGFloat footerH = 52.0;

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
    y += displayBoxH + kSectionGap;
    const CGFloat postY = y;
    y += postBoxH + kSectionGap;
    const CGFloat controlsY = y;
    y += controlsBoxH + kSectionGap;
    const CGFloat extrasY = y;
    y += extrasBoxH + kSectionGap;
    const CGFloat aboutY = y;
    y += aboutBoxH + 18;
    const CGFloat contentH = y;

    const CGFloat visibleH = [NSScreen mainScreen].visibleFrame.size.height;
    const CGFloat maxWindowH = std::max<CGFloat>(560.0, visibleH - 40.0);
    const CGFloat windowH = std::min<CGFloat>(contentH + footerH, maxWindowH);

    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, kWindowWidth, windowH)
                                          styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                     NSWindowStyleMaskMiniaturizable)
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    _window.title = @"Real Racing 3 — macOS Launcher";
    _window.delegate = self;
    _window.releasedWhenClosed = NO;
    [_window center];

    NSView* rootView = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, kWindowWidth, windowH)];
    _window.contentView = rootView;

    Rr3TopDownView* content = [[Rr3TopDownView alloc] initWithFrame:NSMakeRect(0, 0, kWindowWidth, contentH)];
    content.paintsBackground = YES;
    _layoutRoots = [NSMutableArray arrayWithObject:content];

    NSScrollView* scroll = [[NSScrollView alloc] initWithFrame:
        NSMakeRect(0, footerH, kWindowWidth, windowH - footerH)];
    scroll.hasVerticalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.drawsBackground = NO;
    scroll.borderType = NSNoBorder;
    scroll.documentView = content;
    [rootView addSubview:scroll];

    Rr3TopDownView* footer = [[Rr3TopDownView alloc] initWithFrame:NSMakeRect(0, 0, kWindowWidth, footerH)];
    footer.paintsBackground = YES;
    [rootView addSubview:footer];
    [_layoutRoots addObject:footer];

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

    const CGFloat labelW = 112.0;
    const CGFloat fieldX = 12 + labelW + 8;
    const CGFloat browseW = 96.0;
    const CGFloat fieldW = kContentWidth - 8 - fieldX - 8 - browseW - 12;
    CGFloat rowY = 4;

    // Game version profile (separate saves + libraries per RR3 build).
    [self addText:@"Game version" font:LabelFont() color:[NSColor labelColor] toView:dataInner
                x:12 y:rowY + 4 width:labelW lines:1];
    _versionPopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(fieldX, rowY, 220, kRowHeight) pullsDown:NO];
    _versionPopup.controlSize = NSControlSizeSmall;
    _versionPopup.target = self;
    _versionPopup.action = @selector(versionChanged:);
    [dataInner addSubview:_versionPopup];

    struct { NSString* title; SEL action; CGFloat width; } version_buttons[] = {
        {@"New…", @selector(newVersion:), 64.0},
        {@"Open", @selector(openVersion:), 64.0},
        {@"Delete", @selector(deleteVersion:), 72.0},
    };
    CGFloat versionButtonX = fieldX + 220 + 8;
    for (const auto& b : version_buttons) {
        NSButton* button = [NSButton buttonWithTitle:b.title target:self action:b.action];
        button.frame = NSMakeRect(versionButtonX, rowY, b.width, kRowHeight);
        button.bezelStyle = NSBezelStyleRounded;
        button.controlSize = NSControlSizeSmall;
        [dataInner addSubview:button];
        versionButtonX += b.width + 6;
    }

    rowY += kRowHeight + 8;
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
        {@"Extract libraries", @selector(extractLibs:), 130.0},
        {@"Import save…", @selector(importSave:), 104.0},
        {@"Export save…", @selector(exportSave:), 104.0},
        {@"Open saves folder", @selector(openSaves:), 140.0},
        {@"Clear data…", @selector(clearData:), 110.0},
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

    _blurPopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(104, 36, 118, kRowHeight) pullsDown:NO];
    [_blurPopup addItemsWithTitles:@[@"Off", @"Low", @"Medium", @"High"]];
    [_blurPopup selectItemAtIndex:static_cast<NSInteger>(_cfg.motion_blur)];
    _blurPopup.controlSize = NSControlSizeSmall;
    _blurPopup.toolTip = @"Motion blur renders through single-sample targets, so MSAA is off while a level other than Off is selected.";
    [displayInner addSubview:_blurPopup];
    [self addText:@"Motion blur" font:LabelFont() color:[NSColor labelColor] toView:displayInner
                x:12 y:40 width:88 lines:1];

    [self addText:@"F10 cycles window mode · F11 toggles fullscreen · Esc pauses · Display changes apply on Play"
             font:[NSFont systemFontOfSize:11.0]
            color:[NSColor secondaryLabelColor]
           toView:displayInner
                x:12 y:66 width:kContentWidth - 24 lines:1];

    // ---- Post-processing (upstream v1.5.0 graphics pipeline) ----
    NSBox* postBox = [self addSection:@"Post-processing" toView:content
                                     x:kMargin y:postY width:kContentWidth height:postBoxH];
    NSView* postInner = [self innerViewOf:postBox];
    [_layoutRoots addObject:postInner];

    _aaPopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(104, 4, 108, kRowHeight) pullsDown:NO];
    [_aaPopup addItemsWithTitles:@[@"Off", @"FXAA", @"SMAA"]];
    [_aaPopup selectItemAtIndex:static_cast<NSInteger>(_cfg.aa_mode)];
    _aaPopup.controlSize = NSControlSizeSmall;
    _aaPopup.toolTip = @"Post-process anti-aliasing. FXAA is cheapest; SMAA keeps 1px UI text sharp at higher cost.";
    [postInner addSubview:_aaPopup];
    [self addText:@"Anti-aliasing" font:LabelFont() color:[NSColor labelColor] toView:postInner
                x:12 y:8 width:88 lines:1];

    _msaaPopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(268, 4, 78, kRowHeight) pullsDown:NO];
    [_msaaPopup addItemsWithTitles:@[@"Off", @"2x", @"4x", @"8x"]];
    const int msaa_values[] = {0, 2, 4, 8};
    NSInteger msaa_idx = 0;
    for (NSInteger i = 0; i < 4; ++i) {
        if (_cfg.msaa_samples == msaa_values[i]) msaa_idx = i;
    }
    [_msaaPopup selectItemAtIndex:msaa_idx];
    _msaaPopup.controlSize = NSControlSizeSmall;
    _msaaPopup.toolTip = @"Hardware MSAA. Disabled while motion blur is on because velocity replay needs a single-sample target.";
    [postInner addSubview:_msaaPopup];
    [self addText:@"MSAA" font:LabelFont() color:[NSColor labelColor] toView:postInner
                x:222 y:8 width:42 lines:1];

    _tonemapPopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(430, 4, 108, kRowHeight) pullsDown:NO];
    [_tonemapPopup addItemsWithTitles:@[@"Off", @"ACES", @"Filmic"]];
    [_tonemapPopup selectItemAtIndex:static_cast<NSInteger>(_cfg.tonemap)];
    _tonemapPopup.controlSize = NSControlSizeSmall;
    _tonemapPopup.toolTip = @"HDR-style output tonemapping applied by the post-process blit.";
    [postInner addSubview:_tonemapPopup];
    [self addText:@"Tonemap" font:LabelFont() color:[NSColor labelColor] toView:postInner
                x:360 y:8 width:66 lines:1];

    _scalingPopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(104, 36, 108, kRowHeight) pullsDown:NO];
    [_scalingPopup addItemsWithTitles:@[@"Bilinear", @"Bicubic", @"Lanczos", @"FSR", @"Nearest"]];
    [_scalingPopup selectItemAtIndex:static_cast<NSInteger>(_cfg.scaling_filter)];
    _scalingPopup.controlSize = NSControlSizeSmall;
    _scalingPopup.toolTip = @"Filter used when the render resolution differs from the window size.";
    [postInner addSubview:_scalingPopup];
    [self addText:@"Upscaler" font:LabelFont() color:[NSColor labelColor] toView:postInner
                x:12 y:40 width:88 lines:1];

    _upscalePopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(330, 36, 138, kRowHeight) pullsDown:NO];
    [_upscalePopup addItemsWithTitles:@[@"Off", @"Sharpen 1x", @"2x Crisp", @"2x Smooth", @"2x xBR"]];
    [_upscalePopup selectItemAtIndex:static_cast<NSInteger>(_cfg.texture_upscale)];
    _upscalePopup.controlSize = NSControlSizeSmall;
    _upscalePopup.toolTip = @"Optional GPU texture upscale for low-resolution packs.";
    [postInner addSubview:_upscalePopup];
    [self addText:@"Texture upscale" font:LabelFont() color:[NSColor labelColor] toView:postInner
                x:222 y:40 width:104 lines:1];

    [self addText:@"FOV" font:LabelFont() color:[NSColor labelColor] toView:postInner
                x:484 y:40 width:30 lines:1];
    _fovSlider = [self sliderAt:520 y:36 width:170 min:70.0 max:150.0
                          value:static_cast<double>(_cfg.camera_fov)];
    _fovSlider.toolTip = @"Race camera field of view (70–150 degrees).";
    [postInner addSubview:_fovSlider];

    [self addText:@"Sharpening" font:LabelFont() color:[NSColor labelColor] toView:postInner
                x:12 y:72 width:88 lines:1];
    _sharpenSlider = [self sliderAt:104 y:68 width:140 min:0.0 max:1.0
                              value:static_cast<double>(_cfg.sharpen)];
    _sharpenSlider.toolTip = @"CAS/RCAS sharpening strength.";
    [postInner addSubview:_sharpenSlider];

    [self addText:@"Gamma" font:LabelFont() color:[NSColor labelColor] toView:postInner
                x:256 y:72 width:50 lines:1];
    _gammaSlider = [self sliderAt:310 y:68 width:120 min:0.50 max:1.80
                            value:static_cast<double>(_cfg.gamma)];
    _gammaSlider.toolTip = @"Output gamma (0.50–1.80; 1.00 is neutral).";
    [postInner addSubview:_gammaSlider];

    [self addText:@"Contrast" font:LabelFont() color:[NSColor labelColor] toView:postInner
                x:444 y:72 width:60 lines:1];
    _contrastSlider = [self sliderAt:508 y:68 width:110 min:0.50 max:1.50
                               value:static_cast<double>(_cfg.contrast)];
    _contrastSlider.toolTip = @"Output contrast (0.50–1.50; 1.00 is neutral).";
    [postInner addSubview:_contrastSlider];

    [self addText:@"Vibrance" font:LabelFont() color:[NSColor labelColor] toView:postInner
                x:630 y:72 width:64 lines:1];
    _vibranceSlider = [self sliderAt:698 y:68 width:110 min:-0.50 max:1.0
                               value:static_cast<double>(_cfg.vibrance)];
    _vibranceSlider.toolTip = @"Boosts muted colours without tinting neutrals (-0.50–1.00).";
    [postInner addSubview:_vibranceSlider];

    // ---- Controls: primary + secondary key per action ----
    NSBox* controlsBox = [self addSection:@"Controls" toView:content
                                        x:kMargin y:controlsY width:kContentWidth height:controlsBoxH];
    NSView* controlsInner = [self innerViewOf:controlsBox];
    [_layoutRoots addObject:controlsInner];
    _keyPriPopups = [NSMutableArray array];
    _keySecPopups = [NSMutableArray array];

    [self addText:@"Action" font:[NSFont systemFontOfSize:11.0 weight:NSFontWeightSemibold]
            color:[NSColor secondaryLabelColor] toView:controlsInner x:12 y:6 width:104 lines:1];
    [self addText:@"Primary" font:[NSFont systemFontOfSize:11.0 weight:NSFontWeightSemibold]
            color:[NSColor secondaryLabelColor] toView:controlsInner x:124 y:6 width:150 lines:1];
    [self addText:@"Secondary" font:[NSFont systemFontOfSize:11.0 weight:NSFontWeightSemibold]
            color:[NSColor secondaryLabelColor] toView:controlsInner x:292 y:6 width:150 lines:1];
    [self addText:@"Press Delete/Backspace while binding in-game to clear a key."
             font:[NSFont systemFontOfSize:11.0]
            color:[NSColor secondaryLabelColor]
           toView:controlsInner x:470 y:6 width:kContentWidth - 470 - 12 lines:1];

    CGFloat keyRowY = 24;
    for (const KeyBindingRow& row : kKeyBindingRows) {
        [self addText:[NSString stringWithUTF8String:row.label] font:LabelFont()
                color:[NSColor labelColor] toView:controlsInner
                    x:12 y:keyRowY + 3 width:104 lines:1];
        NSPopUpButton* pri = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(124, keyRowY, 150, 22) pullsDown:NO];
        [pri addItemsWithTitles:KeyChoices()];
        SelectKey(pri, _cfg.*(row.primary));
        pri.controlSize = NSControlSizeSmall;
        [controlsInner addSubview:pri];
        [_keyPriPopups addObject:pri];

        NSPopUpButton* sec = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(292, keyRowY, 150, 22) pullsDown:NO];
        [sec addItemsWithTitles:KeyChoices()];
        SelectKey(sec, _cfg.*(row.secondary));
        sec.controlSize = NSControlSizeSmall;
        [controlsInner addSubview:sec];
        [_keySecPopups addObject:sec];

        keyRowY += 24;
    }

    // ---- Gamepad & mouse ----
    NSBox* extrasBox = [self addSection:@"Gamepad & mouse" toView:content
                                      x:kMargin y:extrasY width:kContentWidth height:extrasBoxH];
    NSView* extrasInner = [self innerViewOf:extrasBox];
    [_layoutRoots addObject:extrasInner];

    _rumbleCheck = [NSButton checkboxWithTitle:@"Gamepad rumble" target:nil action:nil];
    _rumbleCheck.frame = NSMakeRect(12, 6, 160, kRowHeight);
    _rumbleCheck.state = _cfg.gamepad_rumble ? NSControlStateValueOn : NSControlStateValueOff;
    _rumbleCheck.controlSize = NSControlSizeSmall;
    [extrasInner addSubview:_rumbleCheck];

    [self addText:@"Strength" font:LabelFont() color:[NSColor labelColor] toView:extrasInner
                x:180 y:9 width:56 lines:1];
    _rumbleSlider = [self sliderAt:240 y:6 width:140 min:0.0 max:1.0 value:_cfg.gamepad_rumble_strength];
    [extrasInner addSubview:_rumbleSlider];

    [self addText:@"Dead zone" font:LabelFont() color:[NSColor labelColor] toView:extrasInner
                x:400 y:9 width:64 lines:1];
    _deadzoneSlider = [self sliderAt:468 y:6 width:140 min:0.0 max:0.40 value:_cfg.gamepad_deadzone];
    [extrasInner addSubview:_deadzoneSlider];

    [self addText:@"Pad sensitivity" font:LabelFont() color:[NSColor labelColor] toView:extrasInner
                x:12 y:37 width:100 lines:1];
    _padSensSlider = [self sliderAt:118 y:34 width:150 min:0.5 max:2.5 value:_cfg.gamepad_sensitivity];
    [extrasInner addSubview:_padSensSlider];

    [self addText:@"Mouse sensitivity" font:LabelFont() color:[NSColor labelColor] toView:extrasInner
                x:286 y:37 width:112 lines:1];
    _mouseSensSlider = [self sliderAt:402 y:34 width:150 min:0.2 max:3.0 value:_cfg.mouse_steer_sensitivity];
    [extrasInner addSubview:_mouseSensSlider];

    _mouseSteerCheck = [NSButton checkboxWithTitle:@"Mouse steering" target:nil action:nil];
    _mouseSteerCheck.frame = NSMakeRect(12, 62, 150, kRowHeight);
    _mouseSteerCheck.state = _cfg.mouse_steering ? NSControlStateValueOn : NSControlStateValueOff;
    _mouseSteerCheck.controlSize = NSControlSizeSmall;
    [extrasInner addSubview:_mouseSteerCheck];

    _wheelScrollCheck = [NSButton checkboxWithTitle:@"Mouse wheel scrolls menus" target:nil action:nil];
    _wheelScrollCheck.frame = NSMakeRect(180, 62, 240, kRowHeight);
    _wheelScrollCheck.state = _cfg.mouse_wheel_scroll ? NSControlStateValueOn : NSControlStateValueOff;
    _wheelScrollCheck.controlSize = NSControlSizeSmall;
    [extrasInner addSubview:_wheelScrollCheck];

    [self addText:@"M or middle click toggles mouse steering in-game. Rumble needs a haptic pad."
             font:[NSFont systemFontOfSize:11.0]
            color:[NSColor secondaryLabelColor]
           toView:extrasInner x:12 y:90 width:kContentWidth - 24 lines:1];

    // ---- About & credits ----
    NSBox* aboutBox = [self addSection:@"About & credits" toView:content
                                     x:kMargin y:aboutY width:kContentWidth height:aboutBoxH];
    NSView* aboutInner = [self innerViewOf:aboutBox];
    [_layoutRoots addObject:aboutInner];

    [self addText:@"macOS port by RegorTheDodger · built on PythonnXD's Real Racing 3 PC port · GPL-3.0"
             font:[NSFont systemFontOfSize:11.0]
            color:[NSColor secondaryLabelColor]
           toView:aboutInner x:12 y:6 width:kContentWidth - 24 lines:2];
    _autoUpdateCheck = [NSButton checkboxWithTitle:@"Check for updates at launch"
                                            target:nil action:nil];
    _autoUpdateCheck.frame = NSMakeRect(12, 38, 230, kRowHeight);
    _autoUpdateCheck.state = _cfg.auto_check_updates ? NSControlStateValueOn : NSControlStateValueOff;
    _autoUpdateCheck.controlSize = NSControlSizeSmall;
    [aboutInner addSubview:_autoUpdateCheck];

    struct { NSString* title; SEL action; CGFloat width; } about_buttons[] = {
        {@"Original port (PythonnXD)", @selector(openOriginalPort:), 170.0},
        {@"This port's releases", @selector(openForkReleases:), 150.0},
        {@"Support PythonnXD", @selector(openDonation:), 150.0},
        {@"Check for updates", @selector(checkUpdatesNow:), 150.0},
    };
    CGFloat aboutButtonX = 12;
    for (const auto& b : about_buttons) {
        NSButton* button = [NSButton buttonWithTitle:b.title target:self action:b.action];
        button.frame = NSMakeRect(aboutButtonX, 64, b.width, 26);
        button.bezelStyle = NSBezelStyleRounded;
        button.controlSize = NSControlSizeSmall;
        [aboutInner addSubview:button];
        aboutButtonX += b.width + 6;
    }

    // ---- Footer actions (always visible) ----
    NSButton* quit = [NSButton buttonWithTitle:@"Quit" target:self action:@selector(quitTapped:)];
    quit.frame = NSMakeRect(kMargin + kContentWidth - 90, 10, 90, 32);
    quit.bezelStyle = NSBezelStyleRounded;
    [footer addSubview:quit];

    NSButton* quitGame = [NSButton buttonWithTitle:@"Quit Game" target:self action:@selector(quitGameTapped:)];
    quitGame.frame = NSMakeRect(kMargin + kContentWidth - 90 - 12 - 120 - 12 - 120, 10, 120, 32);
    quitGame.bezelStyle = NSBezelStyleRounded;
    quitGame.hidden = YES;
    [footer addSubview:quitGame];
    _quitGameButton = quitGame;

    NSButton* play = [NSButton buttonWithTitle:@"Play" target:self action:@selector(playTapped:)];
    play.frame = NSMakeRect(kMargin + kContentWidth - 90 - 12 - 120, 10, 120, 32);
    play.bezelStyle = NSBezelStyleRounded;
    play.keyEquivalent = @"\r";
    [footer addSubview:play];
    _playButton = play;

    [self addText:[NSString stringWithFormat:@"v%s", kPortVersion]
             font:[NSFont systemFontOfSize:11.0]
            color:[NSColor secondaryLabelColor]
           toView:footer x:kMargin y:18 width:220 lines:1];

    [self reloadVersionProfiles];
    [self refreshStatus];
}

- (void)refreshStatus {
    if (_gameTask.isRunning) {
        _status.stringValue = @"Game is running. Click Quit Game in the footer to stop it.";
        _status.textColor = [NSColor systemGreenColor];
        return;
    }
    GameDataStatus st = CheckGameDataStatus(_cfg);
    NSMutableString* text = [NSMutableString string];
    if (st.is_arm32) {
        [text appendString:@"ARMv7 (armeabi-v7a) APK — not supported on macOS. Pick an arm64-v8a APK."];
    } else if (st.CanLaunch()) {
        [text appendString:@"Ready to launch."];
    } else {
        [text appendString:@"Not ready — "];
        if (!st.has_libs) {
            [text appendString:@"game libraries missing (choose an APK, then click Extract libraries). "];
        }
        if (!st.has_depot && !st.is_project_resurrection) {
            [text appendString:@"data folder missing (choose com.ea.games.r3_row)."];
        }
    }
    [text appendFormat:@"\nGPU pack: %s · GUI assets: %s · build: %s · profile: %s",
                        DepotGpuFormatToString(st.depot_profile.gpu_format),
                        DepotGuiTierToDirName(st.depot_profile.gui_tier),
                        st.depot_profile.cache_build_id.empty() ? "unknown"
                                                              : st.depot_profile.cache_build_id.c_str(),
                        _cfg.active_version.empty() ? "Default (legacy)"
                                                    : _cfg.active_version.c_str()];
    _status.stringValue = text;
    const bool ready = st.CanLaunch() && !st.is_arm32;
    _status.textColor = ready ? [NSColor systemGreenColor] : [NSColor systemOrangeColor];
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
    if (ok && !_cfg.active_version.empty()) {
        SaveVersionProfileMeta([self versionBaseDir], _cfg.active_version, _cfg);
    }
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
    _cfg.motion_blur = static_cast<MotionBlurMode>(_blurPopup.indexOfSelectedItem);
    _cfg.aa_mode = static_cast<AntiAliasingMode>(_aaPopup.indexOfSelectedItem);
    _cfg.fxaa = (_cfg.aa_mode == AntiAliasingMode::Fxaa);
    const int msaa_values[] = {0, 2, 4, 8};
    const NSInteger msaa_idx = std::clamp<NSInteger>(_msaaPopup.indexOfSelectedItem, 0, 3);
    _cfg.msaa_samples = msaa_values[msaa_idx];
    _cfg.scaling_filter = static_cast<ScalingFilter>(_scalingPopup.indexOfSelectedItem);
    _cfg.texture_upscale = static_cast<TextureUpscaleMode>(_upscalePopup.indexOfSelectedItem);
    _cfg.tonemap = static_cast<TonemapMode>(_tonemapPopup.indexOfSelectedItem);
    _cfg.camera_fov = static_cast<int>(std::lround(_fovSlider.doubleValue));
    _cfg.sharpen = static_cast<float>(_sharpenSlider.doubleValue);
    _cfg.gamma = static_cast<float>(_gammaSlider.doubleValue);
    _cfg.contrast = static_cast<float>(_contrastSlider.doubleValue);
    _cfg.vibrance = static_cast<float>(_vibranceSlider.doubleValue);
    _cfg.vsync = (_vsyncCheck.state == NSControlStateValueOn);
    _cfg.verbose_logs = (_verboseCheck.state == NSControlStateValueOn);
    _cfg.high_quality_preset = (_cfg.quality_preset == QualityPreset::Ultra);
    _cfg.fullscreen = (_cfg.window_mode == WindowMode::Fullscreen);
    _cfg.borderless = (_cfg.window_mode == WindowMode::Borderless);

    // Primary/secondary keys (upstream v1.3.1 layout).
    const NSUInteger key_count = std::min(_keyPriPopups.count, _keySecPopups.count);
    for (NSUInteger i = 0; i < key_count && i < std::size(kKeyBindingRows); ++i) {
        _cfg.*(kKeyBindingRows[i].primary) = PopupKey(_keyPriPopups[i]);
        _cfg.*(kKeyBindingRows[i].secondary) = PopupKey(_keySecPopups[i]);
    }

    _cfg.gamepad_rumble = (_rumbleCheck.state == NSControlStateValueOn);
    _cfg.gamepad_rumble_strength = static_cast<float>(_rumbleSlider.doubleValue);
    _cfg.gamepad_deadzone = static_cast<float>(_deadzoneSlider.doubleValue);
    _cfg.gamepad_sensitivity = static_cast<float>(_padSensSlider.doubleValue);
    _cfg.mouse_steering = (_mouseSteerCheck.state == NSControlStateValueOn);
    _cfg.mouse_steer_sensitivity = static_cast<float>(_mouseSensSlider.doubleValue);
    _cfg.mouse_wheel_scroll = (_wheelScrollCheck.state == NSControlStateValueOn);
    _cfg.auto_check_updates = (_autoUpdateCheck.state == NSControlStateValueOn);

    GameDataStatus st = CheckGameDataStatus(_cfg);
    if (st.is_arm32) {
        [self alert:@"This APK is 32-bit (armeabi-v7a). The macOS port needs an arm64-v8a APK: "
                     "macOS reserves the low 4 GB that 32-bit guest code must be mapped into. "
                     "Use the Windows build for RR3 v3.6.0 / ARMv7."
              title:@"32-bit APK not supported"];
        return;
    }
    if (!st.CanLaunch()) {
        [self alert:@"Set the APK and data folder first (then Extract libraries)." title:@"Not ready"];
        return;
    }

    // Remember this profile's APK and data folder so switching versions restores them.
    if (!_cfg.active_version.empty()) {
        SaveVersionProfileMeta([self versionBaseDir], _cfg.active_version, _cfg);
    }
    SaveConfig(_opts.config_path, _cfg);
    [self startGameProcess];
}

// The game runs as a child process so this window stays alive and responsive.
// That also gives the footer a real Quit Game control instead of closing the
// whole app as soon as the game starts.
- (void)startGameProcess {
    if (_gameTask.isRunning) return;

    NSString* exe = [[NSBundle mainBundle] executablePath];
    if (exe.length == 0) exe = [[[NSProcessInfo processInfo] arguments] firstObject];
    if (exe.length == 0) {
        [self alert:@"Could not find the game executable." title:@"Launch failed"];
        return;
    }

    NSTask* task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:exe];
    task.arguments = @[ @"--play", @"--config", ToNSString(_opts.config_path) ];
    __weak Rr3MacLauncher* weakSelf = self;
    task.terminationHandler = ^(NSTask* finished) {
      dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf gameEnded:finished]; });
    };

    NSError* error = nil;
    if (![task launchAndReturnError:&error]) {
        [self alert:[NSString stringWithFormat:@"Could not start the game: %@", error.localizedDescription]
              title:@"Launch failed"];
        return;
    }

    _gameTask = task;
    _playButton.enabled = NO;
    _quitGameButton.enabled = YES;
    _quitGameButton.hidden = NO;
    [self refreshStatus];
}

- (void)quitGameTapped:(id)sender {
    if (!_gameTask.isRunning) return;
    _quitGameButton.enabled = NO;
    _status.stringValue = @"Stopping the game…";
    NSTask* task = _gameTask;
    [task terminate]; // SIGTERM; SDL turns this into a normal quit when it can
    __weak Rr3MacLauncher* weakSelf = self;
    // A game stuck mid-boot can ignore SIGTERM. Do not leave an unkillable
    // window behind the launcher: force it down after a short grace period.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                     if (task.isRunning) {
                         std::printf("[play] game ignored SIGTERM; sending SIGKILL\n");
                         kill(task.processIdentifier, SIGKILL);
                     }
                     (void)weakSelf;
                   });
}

- (void)gameEnded:(NSTask*)finished {
    (void)finished;
    _gameTask = nil;
    _playButton.enabled = YES;
    _quitGameButton.hidden = YES;
    _quitGameButton.enabled = YES;
    [self refreshStatus];
    [NSApp activateIgnoringOtherApps:YES];
    [_window makeKeyAndOrderFront:nil];
}

- (void)applicationWillTerminate:(NSNotification*)notification {
    (void)notification;
    if (_gameTask.isRunning) [_gameTask terminate];
}

- (void)quitTapped:(id)sender {
    if (_gameTask.isRunning) [_gameTask terminate];
    [NSApp stopModalWithCode:0];
}

// Red X: quit the app outright. Hiding it was what broke the Dock icon — a
// running app with no windows swallowed the click and there was nothing left to
// bring back. Quitting means the app icon simply starts a fresh launcher, which
// re-reads the saved APK, data folder and display settings.
- (BOOL)windowShouldClose:(NSWindow*)sender {
    if (_gameTask.isRunning) [_gameTask terminate];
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

    // Process handoff check: Play must spawn the game without closing the
    // launcher, and Quit Game must stop that child process.
    if (std::getenv("RR3_LAUNCHER_PLAY_CHECK")) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
                         [self playTapped:nil];
                         dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)),
                                        dispatch_get_main_queue(), ^{
                                          const BOOL running = _gameTask.isRunning;
                                          std::printf("[play] running=%d quit-game-visible=%d\n",
                                                      running ? 1 : 0, _quitGameButton.hidden ? 0 : 1);
                                          [self quitGameTapped:nil];
                                          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(9.0 * NSEC_PER_SEC)),
                                                         dispatch_get_main_queue(), ^{
                                                           const BOOL still_running = _gameTask.isRunning;
                                                           std::printf("[play] running-after-quit=%d\n",
                                                                       still_running ? 1 : 0);
                                                           if (still_running) [_gameTask terminate];
                                                           std::fflush(stdout);
                                                           std::exit((running && !still_running) ? 0 : 1);
                                                         });
                                        });
                       });
    }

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

    [NSApp setDelegate:self];
    [NSApp runModalForWindow:_window];
    [_window orderOut:nil];

    // Play launches the game as a child process; closing the launcher ends the
    // app, so the main process never starts a second copy of the game itself.
    (void)outCfg;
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
