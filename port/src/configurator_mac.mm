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
#include <cmath>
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

// A translucent section card with a compact caption and a top-down content
// area. Drawing the chrome ourselves keeps the launcher readable over the
// background artwork and avoids NSBox's changing title insets.
static NSColor* Rr3AccentColor() {
    return [NSColor colorWithSRGBRed:18.0 / 255.0
                               green:118.0 / 255.0
                                blue:216.0 / 255.0
                               alpha:1.0];
}

static NSColor* Rr3DangerColor() {
    return [NSColor colorWithSRGBRed:229.0 / 255.0
                               green:57.0 / 255.0
                                blue:53.0 / 255.0
                               alpha:1.0];
}

static NSColor* Rr3FieldColor() {
    return [NSColor colorWithSRGBRed:0.125 green:0.145 blue:0.175 alpha:0.95];
}

static NSColor* Rr3FieldBorderColor() {
    return [NSColor colorWithWhite:1.0 alpha:0.14];
}

@interface Rr3CardView : NSView
@property(nonatomic, copy, readonly) NSString* title;
@property(nonatomic, strong, readonly) Rr3TopDownView* content;
- (instancetype)initWithFrame:(NSRect)frame title:(NSString*)title;
@end

@implementation Rr3CardView {
    NSString* _title;
    Rr3TopDownView* _content;
}

- (BOOL)isFlipped { return YES; }

- (instancetype)initWithFrame:(NSRect)frame title:(NSString*)title {
    if ((self = [super initWithFrame:frame])) {
        _title = [title copy];
        _content = [[Rr3TopDownView alloc]
            initWithFrame:NSMakeRect(0, 28, frame.size.width, frame.size.height - 28)];
        _content.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [self addSubview:_content];
    }
    return self;
}

- (NSString*)title { return _title; }
- (Rr3TopDownView*)content { return _content; }

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect r = NSInsetRect(self.bounds, 0.5, 0.5);
    NSBezierPath* path = [NSBezierPath bezierPathWithRoundedRect:r xRadius:11 yRadius:11];
    [[NSColor colorWithSRGBRed:0.170 green:0.195 blue:0.235 alpha:1.0] setFill];
    [path fill];
    [[NSColor colorWithWhite:1.0 alpha:0.10] setStroke];
    path.lineWidth = 1.0;
    [path stroke];

    [Rr3AccentColor() setFill];
    NSRectFill(NSMakeRect(16, 10, 3, 13));

    NSDictionary* attrs = @{
        NSFontAttributeName : [NSFont systemFontOfSize:11.0 weight:NSFontWeightSemibold],
        NSForegroundColorAttributeName : [NSColor colorWithWhite:1.0 alpha:0.82],
        NSKernAttributeName : @0.9
    };
    [_title drawAtPoint:NSMakePoint(27, 9) withAttributes:attrs];
}

@end

@interface Rr3PathFieldCell : NSTextFieldCell
@end

@implementation Rr3PathFieldCell
// Borderless NSTextField cells draw their text at the top of the frame. Inset it
// left/right like a field and center it vertically so paths sit on the same
// baseline as the popup values beside them.
- (NSRect)drawingRectForBounds:(NSRect)rect {
    NSRect r = [super drawingRectForBounds:rect];
    r.origin.x = rect.origin.x + 8.0;
    r.size.width = MAX(0.0, rect.size.width - 16.0);
    // NSTextFieldCell returns the full field height here and draws text at the
    // top of it. Shrink the cell rect to one line and center that line in the
    // field: this is what actually centers the value vertically.
    r.size.height = std::min(rect.size.height, [self pathLineHeight]);
    r.origin.y = [self pathVerticalInsetForHeight:rect.size.height] + 0.5;
    return r;
}

- (CGFloat)pathLineHeight {
    return std::ceil(self.font.ascender - self.font.descender + self.font.leading);
}

- (CGFloat)pathVerticalInsetForHeight:(CGFloat)height {
    return MAX(0.0, (height - [self pathLineHeight]) / 2.0);
}

// The static cell draws a centered short line, but the field editor must keep
// the control's full height so the caret and selection are not clipped. Center
// its text container instead.
- (void)centerFieldEditor:(NSText*)textObj {
    if (![textObj isKindOfClass:[NSTextView class]]) return;
    NSTextView* editor = (NSTextView*)textObj;
    editor.textContainerInset =
        NSMakeSize(0.0, [self pathVerticalInsetForHeight:editor.frame.size.height]);
    editor.needsDisplay = YES;
}

- (void)editWithFrame:(NSRect)rect
               inView:(NSView*)controlView
               editor:(NSText*)textObj
             delegate:(id)anObject
                event:(NSEvent*)event {
    NSRect editRect = rect;
    editRect.origin.x += 8.0;
    editRect.size.width = MAX(0.0, editRect.size.width - 16.0);
    [super editWithFrame:editRect
                  inView:controlView
                  editor:textObj
                delegate:anObject
                   event:event];
    [self centerFieldEditor:textObj];
}

- (void)selectWithFrame:(NSRect)rect
                 inView:(NSView*)controlView
                 editor:(NSText*)textObj
               delegate:(id)anObject
                  start:(NSInteger)selStart
                 length:(NSInteger)selLength {
    NSRect editRect = rect;
    editRect.origin.x += 8.0;
    editRect.size.width = MAX(0.0, editRect.size.width - 16.0);
    [super selectWithFrame:editRect
                    inView:controlView
                    editor:textObj
                  delegate:anObject
                     start:selStart
                    length:selLength];
    [self centerFieldEditor:textObj];
}
@end

// Flat popup used throughout the settings cards: a dark rounded field with a
// thin border, left-aligned value and a custom chevron. NSPopUpButton still
// owns the menu/tracking; drawing it ourselves keeps every field visually
// consistent instead of using the system bezel. The controls table uses the
// flat variant, which is just the text inside its cell.
@interface Rr3PopupButton : NSPopUpButton
@property(nonatomic, assign) BOOL flat;
@end

@implementation Rr3PopupButton
- (instancetype)initWithFrame:(NSRect)frameRect pullsDown:(BOOL)flag {
    if ((self = [super initWithFrame:frameRect pullsDown:flag])) {
        self.bordered = NO;
        self.focusRingType = NSFocusRingTypeNone;
    }
    return self;
}

- (void)selectItemAtIndex:(NSInteger)index {
    [super selectItemAtIndex:index];
    [self setNeedsDisplay:YES];
}

- (void)setTitle:(NSString*)title {
    [super setTitle:title];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    const BOOL flat = self.flat;
    if (!flat) {
        NSRect border = NSInsetRect(self.bounds, 0.5, 0.5);
        NSBezierPath* fieldPath = [NSBezierPath bezierPathWithRoundedRect:border
                                                                  xRadius:6.0
                                                                  yRadius:6.0];
        [Rr3FieldColor() setFill];
        [fieldPath fill];
        [Rr3FieldBorderColor() setStroke];
        fieldPath.lineWidth = 1.0;
        [fieldPath stroke];
    }

    NSString* title = self.titleOfSelectedItem ?: @"";
    // Narrow fields (the table cells at the minimum window width) get a slightly
    // smaller value so long choices such as "Bilinear" still fit.
    const CGFloat valueFontSize = self.bounds.size.width < 76.0 ? 10.5 : 11.5;
    NSDictionary* attributes = @{
        NSFontAttributeName : [NSFont systemFontOfSize:valueFontSize],
        NSForegroundColorAttributeName : [NSColor colorWithWhite:1.0 alpha:0.90]
    };
    NSSize titleSize = [title sizeWithAttributes:attributes];
    const CGFloat textX = flat ? 8.0 : 10.0;
    const CGFloat textW = std::max<CGFloat>(0.0, self.bounds.size.width - textX - (flat ? 20.0 : 24.0));
    NSRect textRect = NSMakeRect(textX, (self.bounds.size.height - titleSize.height) / 2.0,
                                 textW, titleSize.height);
    [title drawInRect:textRect withAttributes:attributes];

    const CGFloat cx = self.bounds.size.width - (flat ? 12.0 : 15.0);
    const CGFloat cy = NSMidY(self.bounds);
    NSBezierPath* chevron = [NSBezierPath bezierPath];
    [chevron moveToPoint:NSMakePoint(cx - 4.0, cy - 2.0)];
    [chevron lineToPoint:NSMakePoint(cx, cy + 2.0)];
    [chevron lineToPoint:NSMakePoint(cx + 4.0, cy - 2.0)];
    chevron.lineWidth = 1.4;
    chevron.lineCapStyle = NSLineCapStyleRound;
    [[NSColor colorWithWhite:1.0 alpha:(flat ? 0.34 : 0.55)] setStroke];
    [chevron stroke];

    if (self.window.firstResponder == self) {
        NSBezierPath* focus = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 1.5, 1.5)
                                                             xRadius:6.5
                                                             yRadius:6.5];
        [[Rr3AccentColor() colorWithAlphaComponent:0.9] setStroke];
        focus.lineWidth = 2.0;
        [focus stroke];
    }
}
@end

// Table chrome behind the key bindings: a rounded header, alternating rows and
// column separators, matching the settings mockup's grid. It is an image rather
// than a custom view so the offscreen layout snapshot captures it as reliably as
// the live window does.
static const NSInteger kKeyTableTag = 7001;
constexpr CGFloat kKeyTableHeight = 218.0;
constexpr CGFloat kKeyTableHeaderHeight = 22.0;
constexpr CGFloat kKeyTableRowHeight = 28.0;
constexpr CGFloat kKeyTableActionWidth = 100.0;

struct Rr3KeyTableGeometry {
    CGFloat width;
    CGFloat primaryX;
    CGFloat primaryWidth;
    CGFloat secondaryX;
    CGFloat secondaryWidth;
};

static Rr3KeyTableGeometry Rr3KeyTableGeometryForWidth(CGFloat width) {
    Rr3KeyTableGeometry g;
    g.width = width;
    g.primaryX = kKeyTableActionWidth;
    g.primaryWidth = std::max<CGFloat>(118.0, (width - kKeyTableActionWidth) * 0.40);
    g.secondaryX = g.primaryX + g.primaryWidth;
    g.secondaryWidth = width - g.secondaryX;
    return g;
}

static NSImage* Rr3KeyTableImage(NSInteger rowCount, CGFloat width) {
    const CGFloat height = kKeyTableHeight;
    const CGFloat headerH = kKeyTableHeaderHeight;
    const CGFloat rowH = kKeyTableRowHeight;
    const Rr3KeyTableGeometry geometry = Rr3KeyTableGeometryForWidth(width);
    NSImage* image = [[NSImage alloc] initWithSize:NSMakeSize(width, height)];
    [image lockFocus];
    NSAffineTransform* flip = [NSAffineTransform transform];
    [flip translateXBy:0.0 yBy:height];
    [flip scaleXBy:1.0 yBy:-1.0];
    [flip concat];
    const NSRect outer = NSInsetRect(NSMakeRect(0, 0, width, height), 0.5, 0.5);
    NSBezierPath* border = [NSBezierPath bezierPathWithRoundedRect:outer
                                                            xRadius:6.0
                                                            yRadius:6.0];
    [NSGraphicsContext saveGraphicsState];
    [border addClip];
    [[NSColor colorWithSRGBRed:0.145 green:0.165 blue:0.195 alpha:1.0] setFill];
    NSRectFill(outer);
    [[NSColor colorWithWhite:1.0 alpha:0.025] setFill];
    NSRectFill(outer);
    [[NSColor colorWithWhite:1.0 alpha:0.045] setFill];
    NSRectFill(NSMakeRect(0, 0, width, headerH));
    for (NSInteger i = 0; i < rowCount; ++i) {
        if (i % 2 == 0) {
            [[NSColor colorWithWhite:1.0 alpha:0.018] setFill];
            NSRectFill(NSMakeRect(0, headerH + i * rowH, width, rowH));
        }
        [[NSColor colorWithWhite:1.0 alpha:0.065] setFill];
        NSRectFill(NSMakeRect(0, headerH + (i + 1) * rowH - 1.0, width, 1.0));
    }
    [[NSColor colorWithWhite:1.0 alpha:0.065] setFill];
    NSRectFill(NSMakeRect(0, headerH - 1.0, width, 1.0));
    for (CGFloat x : {geometry.primaryX, geometry.secondaryX}) {
        [[NSColor colorWithWhite:1.0 alpha:0.055] setFill];
        NSRectFill(NSMakeRect(x, 0, 1.0, headerH + rowCount * rowH));
    }
    // The key cells read as fields, like the mockup, rather than bare text
    // on alternating rows. The popups stay flat and draw their values on top.
    for (NSInteger i = 0; i < rowCount; ++i) {
        const CGFloat cellY = headerH + i * rowH + 2.0;
        for (const NSRect& cell : {
                 NSMakeRect(geometry.primaryX + 2.0, cellY,
                            geometry.primaryWidth - 4.0, rowH - 4.0),
                 NSMakeRect(geometry.secondaryX + 2.0, cellY,
                            geometry.secondaryWidth - 4.0, rowH - 4.0)}) {
            NSBezierPath* cellPath = [NSBezierPath bezierPathWithRoundedRect:cell
                                                                     xRadius:5.0
                                                                     yRadius:5.0];
            [[NSColor colorWithWhite:1.0 alpha:0.035] setFill];
            [cellPath fill];
            [[NSColor colorWithWhite:1.0 alpha:0.10] setStroke];
            cellPath.lineWidth = 1.0;
            [cellPath stroke];
        }
    }
    [NSGraphicsContext restoreGraphicsState];
    [[NSColor colorWithWhite:1.0 alpha:0.09] setStroke];
    border.lineWidth = 1.0;
    [border stroke];
    [image unlockFocus];
    return image;
}

// Full-window shell: blurred key art, a dark grade for contrast, and a
// transparent title bar so the brand can sit in the artwork.
@interface Rr3RootView : NSView
@end

@implementation Rr3RootView
- (BOOL)mouseDownCanMoveWindow { return YES; }

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    [[NSColor colorWithSRGBRed:0.015 green:0.018 blue:0.025 alpha:1.0] setFill];
    NSRectFill(self.bounds);
}
@end

// A real subview for the backdrop: NSWindow's content view drawRect is not
// captured by cacheDisplay in the offscreen layout check, and a subview also
// keeps the artwork behind the scroll view during live resizes. The blurred
// asset is pre-graded dark so the cards and header text stay readable.
NSImage* Rr3LauncherBackdrop(void);

@interface Rr3BackdropView : NSView
@end

@implementation Rr3BackdropView {
    NSImageView* _art;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _art = [[NSImageView alloc] initWithFrame:self.bounds];
        _art.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        _art.imageScaling = NSImageScaleAxesIndependently;
        _art.image = Rr3LauncherBackdrop();
        [self addSubview:_art];
    }
    return self;
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    [[NSColor blackColor] setFill];
    NSRectFill(self.bounds);
}
@end

// Footer bar sits above the artwork instead of using the system window colour.
@interface Rr3FooterView : Rr3TopDownView
@end

@implementation Rr3FooterView
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    [[NSColor colorWithSRGBRed:0.025 green:0.030 blue:0.040 alpha:0.91] setFill];
    NSRectFill(self.bounds);
    [[NSColor colorWithWhite:1.0 alpha:0.10] setFill];
    NSRectFill(NSMakeRect(0, 0, self.bounds.size.width, 1));
}
@end

namespace {

// The frame layout is authored against this window, then stretched to the usable
// screen width. A screen shorter than the design document is scaled down instead
// of being made scrollable.
constexpr CGFloat kDesignWindowWidth = 1200.0;
constexpr CGFloat kDesignDocumentHeight = 794.0;
constexpr CGFloat kMargin = 30.0;
constexpr CGFloat kColumnGap = 18.0;
constexpr CGFloat kMinRightColumnWidth = 430.0;
constexpr CGFloat kMaxRightColumnWidth = 510.0;
constexpr CGFloat kMaxLeftColumnWidth = 1050.0;
constexpr CGFloat kFooterHeight = 52.0;
constexpr CGFloat kRowHeight = 28.0;
constexpr CGFloat kFieldLabelCenter = 6.5;
constexpr CGFloat kSectionGap = 12.0;

NSFont* LabelFont() { return [NSFont systemFontOfSize:12.0]; }
NSFont* FieldFont() { return [NSFont userFixedPitchFontOfSize:11.0]; }

void StyleFilledButton(NSButton* button, NSColor* color) {
    button.bordered = NO;
    button.focusRingType = NSFocusRingTypeExterior;
    button.wantsLayer = YES;
    button.layer.backgroundColor = color.CGColor;
    button.layer.cornerRadius = 8.0;
    NSMutableParagraphStyle* centered = [[NSMutableParagraphStyle alloc] init];
    centered.alignment = NSTextAlignmentCenter;
    button.attributedTitle = [[NSAttributedString alloc]
        initWithString:button.title
            attributes:@{
                NSFontAttributeName : [NSFont systemFontOfSize:13.0 weight:NSFontWeightSemibold],
                NSForegroundColorAttributeName : [NSColor whiteColor],
                NSParagraphStyleAttributeName : centered
            }];
}

void StyleButton(NSButton* button, BOOL primary) {
    button.bordered = NO;
    button.focusRingType = NSFocusRingTypeExterior;
    button.controlSize = NSControlSizeSmall;
    button.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium];
    button.wantsLayer = YES;
    button.layer.cornerRadius = 6.0;
    if (primary) {
        StyleFilledButton(button, Rr3AccentColor());
        return;
    }
    button.layer.backgroundColor = [NSColor colorWithWhite:1.0 alpha:0.115].CGColor;
    button.layer.borderWidth = 1.0;
    button.layer.borderColor = [NSColor colorWithWhite:1.0 alpha:0.16].CGColor;
    NSMutableParagraphStyle* centered = [[NSMutableParagraphStyle alloc] init];
    centered.alignment = NSTextAlignmentCenter;
    button.attributedTitle = [[NSAttributedString alloc]
        initWithString:button.title
            attributes:@{
                NSFontAttributeName : [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium],
                NSForegroundColorAttributeName : [NSColor colorWithWhite:1.0 alpha:0.90],
                NSParagraphStyleAttributeName : centered
            }];
}

void StyleButtonSymbol(NSButton* button, NSString* symbol) {
    NSImage* image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
    image.size = NSMakeSize(11.0, 11.0);
    button.image = image;
    button.imagePosition = NSImageLeading;
    button.imageHugsTitle = YES;
    button.contentTintColor = [NSColor whiteColor];
}

Rr3PopupButton* MakePopup(NSRect frame) {
    return [[Rr3PopupButton alloc] initWithFrame:frame pullsDown:NO];
}

void StyleDangerButton(NSButton* button) {
    StyleFilledButton(button, Rr3DangerColor());
}

void StylePopup(NSPopUpButton* popup) {
    popup.controlSize = NSControlSizeSmall;
    popup.font = [NSFont systemFontOfSize:11.5];
}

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

static std::filesystem::path ExecutableDir() {
    uint32_t size = 0;
    _NSGetExecutablePath(nullptr, &size);
    std::vector<char> buffer(size + 1, '\0');
    if (_NSGetExecutablePath(buffer.data(), &size) != 0) return {};
    return std::filesystem::path(buffer.data()).parent_path();
}

static NSString* LauncherResourcePath(NSString* name, NSString* ext) {
    NSFileManager* fm = [NSFileManager defaultManager];
    NSString* file = [name stringByAppendingPathExtension:ext];
    NSString* path = [[NSBundle mainBundle] pathForResource:name ofType:ext];
    if (path.length > 0) return path;

    NSString* exe = [[NSBundle mainBundle] executablePath];
    if (exe.length > 0) {
        NSString* dir = [exe stringByDeletingLastPathComponent];
        path = [dir stringByAppendingPathComponent:file];
        if ([fm fileExistsAtPath:path]) return path;
        path = [[dir stringByDeletingLastPathComponent]
            stringByAppendingPathComponent:[@"assets" stringByAppendingPathComponent:file]];
        if ([fm fileExistsAtPath:path]) return path;
    }
    path = [[fm currentDirectoryPath] stringByAppendingPathComponent:file];
    return [fm fileExistsAtPath:path] ? path : nil;
}

static NSString* LauncherArtPath() {
    return LauncherResourcePath(@"launcher_bg", @"jpg");
}

static NSString* LauncherHeroPath() {
    return LauncherResourcePath(@"launcher_hero", @"jpg");
}

static NSString* LauncherBackdropPath() {
    NSString* path = LauncherResourcePath(@"launcher_bg_blur", @"jpg");
    return path.length > 0 ? path : LauncherArtPath();
}

NSImage* Rr3LauncherBackdrop(void) {
    static NSImage* image = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString* path = LauncherBackdropPath();
        if (!path) return;
        image = [[NSImage alloc] initWithContentsOfFile:path];
    });
    return image;
}

static NSImage* LauncherArtImage() {
    static NSImage* image = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString* path = LauncherHeroPath();
        if (path.length == 0) path = LauncherArtPath();
        if (path) image = [[NSImage alloc] initWithContentsOfFile:path];
    });
    return image;
}

static NSImage* LauncherIconImage() {
    static NSImage* image = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString* path = LauncherResourcePath(@"launcher_icon", @"png");
        if (path.length == 0) path = LauncherResourcePath(@"rr3_icon_mac", @"png");
        if (path) image = [[NSImage alloc] initWithContentsOfFile:path];
    });
    return image;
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
    NSScrollView* _scroll;
    NSTextField* _status;
    NSTextField* _dataField;
    NSTextField* _apkField;
    NSPopUpButton* _modePopup;
    NSPopUpButton* _sizePopup;
    NSPopUpButton* _renderScalePopup;
    NSPopUpButton* _fpsCapPopup;
    NSPopUpButton* _anisoPopup;
    NSButton* _onlineCheck;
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
    NSMutableDictionary<NSString*, NSTextField*>* _sliderValueLabels;
    NSMutableArray<NSView*>* _layoutRoots;
    CGFloat _layoutScale;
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
    Rr3PathFieldCell* cell = [[Rr3PathFieldCell alloc] initTextCell:@""];
    cell.font = FieldFont();
    cell.editable = YES;
    cell.selectable = YES;
    cell.bordered = NO;
    cell.drawsBackground = NO;
    cell.scrollable = YES;
    cell.wraps = NO;
    cell.usesSingleLineMode = YES;
    cell.lineBreakMode = NSLineBreakByTruncatingMiddle;
    f.cell = cell;
    f.stringValue = [NSString stringWithUTF8String:value.c_str()] ?: @"";
    f.placeholderString = placeholder;
    f.lineBreakMode = NSLineBreakByTruncatingMiddle;
    f.font = FieldFont();
    f.controlSize = NSControlSizeSmall;
    f.bezeled = NO;
    f.drawsBackground = NO;
    f.textColor = [NSColor colorWithWhite:1.0 alpha:0.90];
    f.focusRingType = NSFocusRingTypeExterior;
    f.wantsLayer = YES;
    f.layer.backgroundColor = Rr3FieldColor().CGColor;
    f.layer.cornerRadius = 5.0;
    f.layer.borderWidth = 1.0;
    f.layer.borderColor = Rr3FieldBorderColor().CGColor;
    [f setEditable:YES];
    [f setSelectable:YES];
    return f;
}

- (Rr3CardView*)addCard:(NSString*)title
                 toView:(NSView*)parent
                      x:(CGFloat)x
                      y:(CGFloat)y
                  width:(CGFloat)width
                 height:(CGFloat)height {
    Rr3CardView* card = [[Rr3CardView alloc] initWithFrame:NSMakeRect(x, y, width, height)
                                                    title:title];
    [parent addSubview:card];
    [_layoutRoots addObject:card.content];
    return card;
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

- (void)refreshSliderValue:(NSSlider*)slider {
    if (!_sliderValueLabels) return;
    NSTextField* label = _sliderValueLabels[slider.identifier];
    if (!label) return;
    const double v = slider.doubleValue;
    const NSString* key = slider.identifier;
    if ([key isEqualToString:@"fov"]) {
        label.stringValue = [NSString stringWithFormat:@"%.0f°", v];
    } else if ([key isEqualToString:@"sharpen"]) {
        label.stringValue = [NSString stringWithFormat:@"%.0f%%", v * 100.0];
    } else if ([key isEqualToString:@"gamma"] || [key isEqualToString:@"contrast"] ||
               [key isEqualToString:@"vibrance"]) {
        label.stringValue = [NSString stringWithFormat:@"%.1f", v];
    } else if ([key isEqualToString:@"deadzone"]) {
        label.stringValue = [NSString stringWithFormat:@"%.0f%%", v * 100.0];
    } else {
        label.stringValue = [NSString stringWithFormat:@"%.0f%%", v * 100.0];
    }
}

- (void)sliderChanged:(NSSlider*)sender {
    [self refreshSliderValue:sender];
}

- (NSSlider*)sliderIn:(NSView*)parent
                    x:(CGFloat)x y:(CGFloat)y width:(CGFloat)w
                  min:(double)minValue max:(double)maxValue value:(double)value
                  key:(NSString*)key valueX:(CGFloat)valueX valueWidth:(CGFloat)valueWidth {
    NSSlider* slider = [[NSSlider alloc] initWithFrame:NSMakeRect(x, y, w, 20)];
    slider.minValue = minValue;
    slider.maxValue = maxValue;
    slider.doubleValue = value;
    slider.continuous = YES;
    slider.controlSize = NSControlSizeSmall;
    slider.identifier = key;
    slider.target = self;
    slider.action = @selector(sliderChanged:);
    if ([slider respondsToSelector:@selector(setTrackFillColor:)]) {
        slider.trackFillColor = Rr3AccentColor();
    }
    [parent addSubview:slider];

    if (!_sliderValueLabels) _sliderValueLabels = [NSMutableDictionary dictionary];
    NSTextField* label = [NSTextField labelWithString:@""];
    label.font = [NSFont monospacedDigitSystemFontOfSize:10.5 weight:NSFontWeightMedium];
    label.textColor = [NSColor colorWithWhite:1.0 alpha:0.62];
    label.alignment = NSTextAlignmentRight;
    label.frame = NSMakeRect(valueX, y + 2, valueWidth, 16);
    [parent addSubview:label];
    _sliderValueLabels[key] = label;
    [self refreshSliderValue:slider];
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
    _versionPopup.toolTip = _versionPopup.titleOfSelectedItem;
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
    _versionPopup.toolTip = _versionPopup.titleOfSelectedItem;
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
    // Always open maximised inside the usable screen area: menu bar and Dock stay
    // visible, and this is a normal window rather than a fullscreen space. The
    // environment override lets the layout check exercise laptop-sized screens on
    // a larger desktop without touching the real display.
    NSRect usable = [NSScreen mainScreen].visibleFrame;
    CGFloat windowW = usable.size.width;
    CGFloat windowH = usable.size.height;
    if (windowW < 1000.0 || windowH < 620.0) {
        windowW = kDesignWindowWidth;
        windowH = kDesignDocumentHeight + kFooterHeight;
    }
    if (const char* requested = std::getenv("RR3_LAUNCHER_WINDOW_SIZE")) {
        double requestedW = 0.0;
        double requestedH = 0.0;
        if (std::sscanf(requested, "%lfx%lf", &requestedW, &requestedH) == 2 &&
            requestedW >= 800.0 && requestedH >= 600.0) {
            windowW = static_cast<CGFloat>(requestedW);
            windowH = static_cast<CGFloat>(requestedH);
        }
    }
    if (windowW != usable.size.width || windowH != usable.size.height) {
        usable = NSMakeRect(NSMidX(usable) - windowW / 2.0,
                            NSMaxY(usable) - windowH, windowW, windowH);
    }

    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, windowW, windowH)
                                          styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                     NSWindowStyleMaskMiniaturizable |
                                                     NSWindowStyleMaskFullSizeContentView)
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    _window.title = @"Real Racing 3 — macOS Launcher";
    _window.titleVisibility = NSWindowTitleHidden;
    _window.titlebarAppearsTransparent = YES;
    _window.backgroundColor = [NSColor blackColor];
    _window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    _window.delegate = self;
    _window.releasedWhenClosed = NO;
    // No green-button fullscreen: the window is already sized to the usable screen.
    _window.collectionBehavior = NSWindowCollectionBehaviorFullScreenNone;
    [_window setFrame:usable display:NO];

    Rr3RootView* rootView = [[Rr3RootView alloc] initWithFrame:NSMakeRect(0, 0, windowW, windowH)];
    _window.contentView = rootView;

    // Fit the design document into the viewport. Normally the maximised window is
    // taller than 794 pt and the layout runs at 1.0; on short displays it scales
    // down uniformly, so no control is ever clipped or hidden behind a scrollbar.
    const CGFloat viewportH = windowH - kFooterHeight;
    // Scale to fit both dimensions: a short display must not squeeze the fixed-width
    // control rows into their cards. Width only limits very small windows.
    const CGFloat layoutScale = std::min<CGFloat>(
        1.0, std::min<CGFloat>(viewportH / kDesignDocumentHeight,
                               windowW / kDesignWindowWidth));
    const CGFloat layoutW = windowW / layoutScale;
    const CGFloat documentH =
        std::max<CGFloat>(kDesignDocumentHeight, viewportH / layoutScale);
    _layoutScale = layoutScale;

    const CGFloat rightW = std::min<CGFloat>(
        kMaxRightColumnWidth,
        std::max<CGFloat>(kMinRightColumnWidth, layoutW * 0.32));
    CGFloat leftW = std::min<CGFloat>(
        kMaxLeftColumnWidth, layoutW - 2 * kMargin - kColumnGap - rightW);
    // 692 pt is the width the four-control display rows need; the scale above keeps
    // layoutW at 1200+, so this is a guard rather than a normal sizing step.
    leftW = std::max<CGFloat>(leftW, 692.0);
    const CGFloat contentW = leftW + kColumnGap + rightW;
    const CGFloat contentX = std::max<CGFloat>(kMargin, (layoutW - contentW) / 2.0);
    const CGFloat headerTextW = contentW - 104 - 304;

    Rr3TopDownView* content = [[Rr3TopDownView alloc] initWithFrame:
        NSMakeRect(0, 0, layoutW, documentH)];
    content.paintsBackground = NO;
    _layoutRoots = [NSMutableArray arrayWithObject:content];

    Rr3BackdropView* documentBackdrop = [[Rr3BackdropView alloc]
        initWithFrame:NSMakeRect(0, 0, layoutW, documentH)];
    documentBackdrop.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [content addSubview:documentBackdrop];

    NSScrollView* scroll = [[NSScrollView alloc] initWithFrame:
        NSMakeRect(0, kFooterHeight, windowW, viewportH)];
    scroll.hasVerticalScroller = NO;
    scroll.hasHorizontalScroller = NO;
    scroll.autohidesScrollers = YES;
    scroll.allowsMagnification = YES;
    scroll.minMagnification = layoutScale;
    scroll.maxMagnification = layoutScale;
    scroll.verticalScrollElasticity = NSScrollElasticityNone;
    scroll.horizontalScrollElasticity = NSScrollElasticityNone;
    // The window uses a full-size content view, so the blurred artwork must run
    // under the transparent titlebar. NSScrollView otherwise insets its content by
    // the titlebar height, which showed as a black strip above the header.
    scroll.automaticallyAdjustsContentInsets = NO;
    scroll.contentInsets = NSEdgeInsetsMake(0, 0, 0, 0);
    scroll.drawsBackground = NO;
    scroll.backgroundColor = [NSColor clearColor];
    scroll.contentView.drawsBackground = NO;
    scroll.contentView.backgroundColor = [NSColor clearColor];
    scroll.contentView.wantsLayer = YES;
    scroll.contentView.layer.backgroundColor = [NSColor clearColor].CGColor;
    scroll.borderType = NSNoBorder;
    scroll.documentView = content;
    scroll.magnification = layoutScale;
    [rootView addSubview:scroll];
    _scroll = scroll;

    Rr3FooterView* footer = [[Rr3FooterView alloc] initWithFrame:
        NSMakeRect(0, 0, windowW, kFooterHeight)];
    [rootView addSubview:footer];
    [_layoutRoots addObject:footer];

    // ---- Brand header -----------------------------------------------------
    // Header starts below the traffic lights; on a 1200-1280 pt window the brand icon
    // would otherwise sit under the green titlebar button.
    NSView* brand = [[NSView alloc] initWithFrame:NSMakeRect(contentX + kMargin, 32, 64, 64)];
    brand.wantsLayer = YES;
    brand.layer.backgroundColor = [NSColor colorWithSRGBRed:0.02 green:0.03 blue:0.05
                                                       alpha:1.0].CGColor;
    brand.layer.cornerRadius = 16.0;
    brand.layer.borderWidth = 1.5;
    brand.layer.borderColor = [Rr3AccentColor() colorWithAlphaComponent:0.65].CGColor;
    [content addSubview:brand];

    // Fallback for a missing icon; the artwork covers it when present.
    NSTextField* brandNumber = [NSTextField labelWithString:@"3"];
    brandNumber.font = [NSFont systemFontOfSize:29.0 weight:NSFontWeightHeavy];
    brandNumber.textColor = Rr3AccentColor();
    brandNumber.alignment = NSTextAlignmentCenter;
    brandNumber.frame = NSMakeRect(0, 15, 64, 34);
    [brand addSubview:brandNumber];

    NSImageView* brandIcon = [[NSImageView alloc] initWithFrame:NSMakeRect(1, 1, 62, 62)];
    brandIcon.image = LauncherIconImage();
    brandIcon.imageScaling = NSImageScaleProportionallyUpOrDown;
    brandIcon.wantsLayer = YES;
    brandIcon.layer.cornerRadius = 15.0;
    brandIcon.layer.masksToBounds = YES;
    [brand addSubview:brandIcon];

    NSFont* titleFont = [NSFont systemFontOfSize:30.0 weight:NSFontWeightHeavy];
    NSMutableAttributedString* titleText = [[NSMutableAttributedString alloc]
        initWithString:@"REAL RACING "
            attributes:@{
                NSFontAttributeName : titleFont,
                NSForegroundColorAttributeName : [NSColor whiteColor],
                NSKernAttributeName : @1.2
            }];
    [titleText appendAttributedString:[[NSAttributedString alloc]
        initWithString:@"3"
            attributes:@{
                NSFontAttributeName : titleFont,
                NSForegroundColorAttributeName : Rr3AccentColor(),
                NSKernAttributeName : @1.2
            }]];
    NSTextField* titleLabel = [NSTextField labelWithString:@""];
    titleLabel.attributedStringValue = titleText;
    titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    titleLabel.maximumNumberOfLines = 1;
    titleLabel.frame = NSMakeRect(contentX + 104, 42, headerTextW, 38);
    [content addSubview:titleLabel];

    [self addText:@"macOS Launcher  ·  Apple Silicon  ·  Dynarmic + ANGLE (Metal)"
             font:[NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium]
            color:[NSColor colorWithWhite:1.0 alpha:0.64]
           toView:content x:contentX + 104 y:82 width:headerTextW lines:1];

    NSTextField* status = [NSTextField labelWithString:@"Checking game data…"];
    status.font = [NSFont systemFontOfSize:12.0];
    status.lineBreakMode = NSLineBreakByWordWrapping;
    // At the 1200 pt design width the "Not ready" sentence wraps to two lines, and
    // refreshStatus adds the GPU/build/profile line underneath it: three lines total.
    status.maximumNumberOfLines = 3;
    status.cell.wraps = YES;
    status.frame = NSMakeRect(contentX + 104, 104, headerTextW, 46);
    [content addSubview:status];
    _status = status;

    // The 1280×720 key art is sharp enough to show at native-ish scale, while
    // the blurred copy behind the cards keeps the controls readable.
    NSView* artFrame = [[NSView alloc] initWithFrame:
        NSMakeRect(contentX + contentW - 280, 36, 280, 158)];
    artFrame.wantsLayer = YES;
    artFrame.layer.backgroundColor = [NSColor colorWithSRGBRed:0.04 green:0.05 blue:0.07
                                                          alpha:1.0].CGColor;
    artFrame.layer.cornerRadius = 12.0;
    artFrame.layer.shadowColor = [NSColor blackColor].CGColor;
    artFrame.layer.shadowOpacity = 0.65;
    artFrame.layer.shadowRadius = 18.0;
    artFrame.layer.shadowOffset = CGSizeMake(0, -5);
    [content addSubview:artFrame];

    NSImageView* art = [[NSImageView alloc] initWithFrame:NSMakeRect(1, 1, 278, 156)];
    art.image = LauncherArtImage();
    art.imageScaling = NSImageScaleProportionallyUpOrDown;
    art.wantsLayer = YES;
    art.layer.cornerRadius = 11.0;
    art.layer.masksToBounds = YES;
    art.layer.borderWidth = 1.0;
    art.layer.borderColor = [Rr3AccentColor() colorWithAlphaComponent:0.40].CGColor;
    [artFrame addSubview:art];

    // ---- Columns ----------------------------------------------------------
    const CGFloat leftX = contentX;
    const CGFloat rightX = leftX + leftW + kColumnGap;
    const CGFloat topY = 202.0;

    // ===== Game data ======================================================
    const CGFloat dataH = 200.0;
    Rr3CardView* dataCard = [self addCard:@"GAME DATA" toView:content
                                       x:leftX y:topY width:leftW height:dataH];
    NSView* dataInner = dataCard.content;

    const CGFloat labelW = 112.0;
    const CGFloat fieldX = 136.0;
    const CGFloat browseW = 86.0;
    const CGFloat getFilesW = 150.0;
    const CGFloat getFilesX = leftW - 16.0 - getFilesW;
    struct VersionAction {
        NSString* title;
        SEL action;
        CGFloat width;
        NSString* symbol;
        NSInteger tone;
    };
    const VersionAction version_buttons[] = {
        {@"New…", @selector(newVersion:), 70.0, @"plus", 0},
        {@"Open", @selector(openVersion:), 70.0, @"folder", 1},
        {@"Delete", @selector(deleteVersion:), 78.0, @"trash", 2},
    };
    const CGFloat versionActionGap = 6.0;
    CGFloat versionButtonsW = 0.0;
    for (const auto& b : version_buttons) versionButtonsW += b.width;
    versionButtonsW += versionActionGap *
        static_cast<CGFloat>(sizeof(version_buttons) / sizeof(version_buttons[0]) - 1);
    // The version popup gives up width first so the download action can sit on
    // the same row at every supported width.
    const CGFloat versionPopupW = std::min<CGFloat>(
        210.0, getFilesX - 10.0 - versionButtonsW - 8.0 - fieldX);
    const CGFloat fieldW = leftW - 16.0 - fieldX - 8.0 - browseW - 16.0;

    [self addText:@"Game version" font:LabelFont() color:[NSColor labelColor] toView:dataInner
                x:16 y:6 + kFieldLabelCenter width:labelW lines:1];
    _versionPopup = MakePopup(NSMakeRect(fieldX, 6, versionPopupW, kRowHeight));
    StylePopup(_versionPopup);
    _versionPopup.target = self;
    _versionPopup.action = @selector(versionChanged:);
    [dataInner addSubview:_versionPopup];

    CGFloat versionButtonX = fieldX + versionPopupW + 8;
    for (const auto& b : version_buttons) {
        NSButton* button = [NSButton buttonWithTitle:b.title target:self action:b.action];
        button.frame = NSMakeRect(versionButtonX, 6, b.width, kRowHeight);
        StyleButton(button, NO);
        if (b.tone == 0) {
            button.layer.backgroundColor = [Rr3AccentColor() colorWithAlphaComponent:0.16].CGColor;
            button.layer.borderColor = [Rr3AccentColor() colorWithAlphaComponent:0.75].CGColor;
        } else if (b.tone == 1) {
            button.layer.backgroundColor = Rr3AccentColor().CGColor;
            button.layer.borderColor = Rr3AccentColor().CGColor;
        } else {
            button.layer.backgroundColor = Rr3DangerColor().CGColor;
            button.layer.borderColor = Rr3DangerColor().CGColor;
        }
        StyleButtonSymbol(button, b.symbol);
        [dataInner addSubview:button];
        versionButtonX += b.width + versionActionGap;
    }

    const CGFloat row2 = 40.0;
    [self addText:@"Data folder" font:LabelFont() color:[NSColor labelColor] toView:dataInner
                x:16 y:row2 + kFieldLabelCenter width:labelW lines:1];
    _dataField = [self pathField:_cfg.readonly_files_dir
                    placeholder:@"…/com.ea.games.r3_row" x:fieldX y:row2 width:fieldW];
    [dataInner addSubview:_dataField];
    NSButton* dataBrowse = [NSButton buttonWithTitle:@"Browse…" target:self action:@selector(browseData:)];
    dataBrowse.frame = NSMakeRect(fieldX + fieldW + 8, row2, browseW, kRowHeight);
    StyleButton(dataBrowse, NO);
    [dataInner addSubview:dataBrowse];

    const CGFloat row3 = 74.0;
    [self addText:@"APK (arm64-v8a)" font:LabelFont() color:[NSColor labelColor] toView:dataInner
                x:16 y:row3 + kFieldLabelCenter width:labelW lines:1];
    _apkField = [self pathField:_cfg.apk_path
                   placeholder:@"…/Real Racing 3.apk" x:fieldX y:row3 width:fieldW];
    [dataInner addSubview:_apkField];
    NSButton* apkBrowse = [NSButton buttonWithTitle:@"Browse…" target:self action:@selector(browseApk:)];
    apkBrowse.frame = NSMakeRect(fieldX + fieldW + 8, row3, browseW, kRowHeight);
    StyleButton(apkBrowse, NO);
    [dataInner addSubview:apkBrowse];

    NSString* const getFilesHelp =
        @"Opens the APK + data pack download pages in your browser.";
    NSButton* getFiles = [NSButton buttonWithTitle:@"Get game files…"
                                            target:self
                                            action:@selector(showGameFileLinks:)];
    getFiles.frame = NSMakeRect(getFilesX, 6, getFilesW, kRowHeight);
    getFiles.toolTip = getFilesHelp;
    StyleButton(getFiles, YES);
    StyleButtonSymbol(getFiles, @"arrow.down.circle");
    [dataInner addSubview:getFiles];
    [self addText:getFilesHelp
             font:[NSFont systemFontOfSize:10.5]
            color:[NSColor colorWithWhite:1.0 alpha:0.50]
           toView:dataInner x:16 y:143 width:leftW - 32 lines:1];

    const CGFloat actionsY = 110.0;
    struct { NSString* title; SEL action; CGFloat width; } buttons[] = {
        {@"Extract libraries", @selector(extractLibs:), 124.0},
        {@"Import save…", @selector(importSave:), 88.0},
        {@"Export save…", @selector(exportSave:), 88.0},
        {@"Backups…", @selector(backupsTapped:), 84.0},
        {@"Open saves folder", @selector(openSaves:), 124.0},
        {@"Clear data…", @selector(clearData:), 100.0},
    };
    CGFloat actionBaseWidth = 0.0;
    for (const auto& b : buttons) actionBaseWidth += b.width;
    const CGFloat actionGap = 6.0;
    const CGFloat actionExtra = std::max<CGFloat>(
        0.0, leftW - 32.0 - (actionBaseWidth + actionGap * 5.0));
    const CGFloat actionGrow = actionExtra / 6.0;
    CGFloat buttonX = 16.0;
    for (const auto& b : buttons) {
        NSButton* button = [NSButton buttonWithTitle:b.title target:self action:b.action];
        button.frame = NSMakeRect(buttonX, actionsY, b.width + actionGrow, 28);
        StyleButton(button, NO);
        [dataInner addSubview:button];
        buttonX += b.width + actionGrow + actionGap;
    }


    // ===== Display & graphics =============================================
    const CGFloat displayY = topY + dataH + kSectionGap;
    const CGFloat displayH = 178.0;
    Rr3CardView* displayCard = [self addCard:@"DISPLAY & GRAPHICS" toView:content
                                          x:leftX y:displayY width:leftW height:displayH];
    NSView* displayInner = displayCard.content;

    // Three equal, centered columns keep every row on the same grid instead of
    // scattering groups toward the card edges on wide windows.
    const CGFloat displayColGap = 12.0;
    const CGFloat displayColW = (leftW - 32.0 - 2.0 * displayColGap) / 3.0;
    const CGFloat displayCol2 = 16.0 + displayColW + displayColGap;
    const CGFloat displayCol3 = displayCol2 + displayColW + displayColGap;
    const CGFloat disp1 = 6.0;
    const CGFloat disp2 = 38.0;
    // Row three starts below the online-mode hint, so the hint belongs to its
    // checkbox instead of floating beside Motion blur.
    const CGFloat disp3 = 70.0;
    [self addText:@"Window mode" font:LabelFont() color:[NSColor labelColor] toView:displayInner
                x:16 y:disp1 + kFieldLabelCenter width:88 lines:1];
    _modePopup = MakePopup(NSMakeRect(108, disp1, 104, kRowHeight));
    [_modePopup addItemsWithTitles:@[ @"Windowed", @"Borderless", @"Fullscreen" ]];
    [_modePopup selectItemAtIndex:static_cast<NSInteger>(_cfg.window_mode)];
    StylePopup(_modePopup);
    [displayInner addSubview:_modePopup];

    [self addText:@"Quality" font:LabelFont() color:[NSColor labelColor] toView:displayInner
                x:displayCol2 y:disp1 + kFieldLabelCenter width:46 lines:1];
    _qualityPopup = MakePopup(NSMakeRect(displayCol2 + 50.0, disp1, 90, kRowHeight));
    [_qualityPopup addItemsWithTitles:@[ @"Low", @"Medium", @"High", @"Ultra" ]];
    [_qualityPopup selectItemAtIndex:static_cast<NSInteger>(_cfg.quality_preset)];
    StylePopup(_qualityPopup);
    [displayInner addSubview:_qualityPopup];

    _vsyncCheck = [NSButton checkboxWithTitle:@"V-Sync" target:nil action:nil];
    _vsyncCheck.frame = NSMakeRect(displayCol3, disp1, 80, kRowHeight);
    _vsyncCheck.state = _cfg.vsync ? NSControlStateValueOn : NSControlStateValueOff;
    _vsyncCheck.controlSize = NSControlSizeSmall;
    [displayInner addSubview:_vsyncCheck];

    _verboseCheck = [NSButton checkboxWithTitle:@"Verbose logs" target:nil action:nil];
    _verboseCheck.frame = NSMakeRect(displayCol3 + 88.0, disp1, 120, kRowHeight);
    _verboseCheck.state = _cfg.verbose_logs ? NSControlStateValueOn : NSControlStateValueOff;
    _verboseCheck.controlSize = NSControlSizeSmall;
    [displayInner addSubview:_verboseCheck];

    // Window size, render scale, FPS cap and anisotropy already exist in PcConfig;
    // the launcher previously made users edit rr3_pc.ini to reach them.
    [self addText:@"Window size" font:LabelFont() color:[NSColor labelColor] toView:displayInner
                x:16 y:disp2 + kFieldLabelCenter width:84 lines:1];
    _sizePopup = MakePopup(NSMakeRect(104, disp2, 120, kRowHeight));
    struct SizeChoice { NSString* title; int w; int h; };
    static const SizeChoice kSizeChoices[] = {
        {@"Auto", 0, 0},
        {@"1280 × 720", 1280, 720},
        {@"1600 × 900", 1600, 900},
        {@"1920 × 1080", 1920, 1080},
        {@"2560 × 1440", 2560, 1440},
        {@"3840 × 2160", 3840, 2160},
    };
    NSInteger sizeIndex = 0;
    bool sizeMatched = false;
    for (const SizeChoice& choice : kSizeChoices) {
        [_sizePopup addItemWithTitle:choice.title];
        _sizePopup.lastItem.representedObject = @[ @(choice.w), @(choice.h) ];
        if (_cfg.width == choice.w && _cfg.height == choice.h) {
            sizeIndex = _sizePopup.numberOfItems - 1;
            sizeMatched = true;
        }
    }
    if (_cfg.width > 0 && _cfg.height > 0 && !sizeMatched) {
        NSString* custom = [NSString stringWithFormat:@"%d × %d", _cfg.width, _cfg.height];
        [_sizePopup addItemWithTitle:custom];
        _sizePopup.lastItem.representedObject = @[ @(_cfg.width), @(_cfg.height) ];
        sizeIndex = _sizePopup.numberOfItems - 1;
    }
    [_sizePopup selectItemAtIndex:sizeIndex];
    StylePopup(_sizePopup);
    _sizePopup.toolTip = @"Windowed size. Auto picks the largest 16:9 window that fits your display.";
    [displayInner addSubview:_sizePopup];

    [self addText:@"Scale" font:LabelFont() color:[NSColor labelColor] toView:displayInner
                x:16 y:disp3 + kFieldLabelCenter width:40 lines:1];
    _renderScalePopup = MakePopup(NSMakeRect(60, disp3, 70, kRowHeight));
    static const int kScalePercents[] = {50, 75, 100, 125, 150, 200};
    NSInteger scaleIndex = 2;
    for (int pct : kScalePercents) {
        [_renderScalePopup addItemWithTitle:[NSString stringWithFormat:@"%d%%", pct]];
        _renderScalePopup.lastItem.representedObject = @(pct / 100.0);
        if (std::fabs(_cfg.render_scale - pct / 100.0f) < 0.005f) scaleIndex = _renderScalePopup.numberOfItems - 1;
    }
    if (std::fabs(_cfg.render_scale * 100.0f - 50.0f) > 0.5f &&
        std::fabs(_cfg.render_scale * 100.0f - 75.0f) > 0.5f &&
        std::fabs(_cfg.render_scale * 100.0f - 100.0f) > 0.5f &&
        std::fabs(_cfg.render_scale * 100.0f - 125.0f) > 0.5f &&
        std::fabs(_cfg.render_scale * 100.0f - 150.0f) > 0.5f &&
        std::fabs(_cfg.render_scale * 100.0f - 200.0f) > 0.5f) {
        [_renderScalePopup addItemWithTitle:[NSString stringWithFormat:@"%.0f%%", _cfg.render_scale * 100.0f]];
        _renderScalePopup.lastItem.representedObject = @(_cfg.render_scale);
        scaleIndex = _renderScalePopup.numberOfItems - 1;
    }
    [_renderScalePopup selectItemAtIndex:scaleIndex];
    StylePopup(_renderScalePopup);
    _renderScalePopup.toolTip = @"3D render resolution as a percentage of the window. Lower is faster; the HUD scales with it.";
    [displayInner addSubview:_renderScalePopup];

    [self addText:@"FPS cap" font:LabelFont() color:[NSColor labelColor] toView:displayInner
                x:displayCol2 y:disp2 + kFieldLabelCenter width:54 lines:1];
    _fpsCapPopup = MakePopup(NSMakeRect(displayCol2 + 58.0, disp2, 86, kRowHeight));
    static const int kFpsCaps[] = {0, 30, 60, 90, 120, 144, 240};
    NSInteger fpsIndex = 0;
    for (int cap : kFpsCaps) {
        NSString* title = cap == 0 ? @"Unlimited" : [NSString stringWithFormat:@"%d", cap];
        [_fpsCapPopup addItemWithTitle:title];
        _fpsCapPopup.lastItem.representedObject = @(cap);
        if (_cfg.fps_cap == cap) fpsIndex = _fpsCapPopup.numberOfItems - 1;
    }
    [_fpsCapPopup selectItemAtIndex:fpsIndex];
    StylePopup(_fpsCapPopup);
    _fpsCapPopup.toolTip = @"Frame cap. Unlimited follows the display refresh rate (and V-Sync).";
    [displayInner addSubview:_fpsCapPopup];

    [self addText:@"Aniso" font:LabelFont() color:[NSColor labelColor] toView:displayInner
                x:displayCol2 y:disp3 + kFieldLabelCenter width:40 lines:1];
    _anisoPopup = MakePopup(NSMakeRect(displayCol2 + 44.0, disp3, 64, kRowHeight));
    static const int kAnisoLevels[] = {1, 2, 4, 8, 16};
    NSInteger anisoIndex = 4;
    for (int level : kAnisoLevels) {
        [_anisoPopup addItemWithTitle:[NSString stringWithFormat:@"%d×", level]];
        _anisoPopup.lastItem.representedObject = @(level);
        if (_cfg.anisotropy == level) anisoIndex = _anisoPopup.numberOfItems - 1;
    }
    [_anisoPopup selectItemAtIndex:anisoIndex];
    StylePopup(_anisoPopup);
    _anisoPopup.toolTip = @"Texture anisotropic filtering. 16× is sharpest on long road surfaces.";
    [displayInner addSubview:_anisoPopup];

    _onlineCheck = [NSButton checkboxWithTitle:@"Online mode (Cloudcell)" target:nil action:nil];
    _onlineCheck.frame = NSMakeRect(displayCol3, disp3, 200, kRowHeight);
    _onlineCheck.state = _cfg.online_mode ? NSControlStateValueOn : NSControlStateValueOff;
    _onlineCheck.controlSize = NSControlSizeSmall;
    _onlineCheck.toolTip = @"Enables cloud HTTP/sockets. Only needed for Project Resurrection online play.";
    [displayInner addSubview:_onlineCheck];
    [self addText:@"Unchecked keeps the port fully offline."
             font:[NSFont systemFontOfSize:10.5]
            color:[NSColor colorWithWhite:1.0 alpha:0.50]
           toView:displayInner x:displayCol3 y:disp3 + 32 width:206 lines:1];

    [self addText:@"Motion blur" font:LabelFont() color:[NSColor labelColor] toView:displayInner
                x:displayCol3 y:disp2 + kFieldLabelCenter width:72 lines:1];
    _blurPopup = MakePopup(NSMakeRect(displayCol3 + 76.0, disp2, 106, kRowHeight));
    [_blurPopup addItemsWithTitles:@[ @"Off", @"Low", @"Medium", @"High" ]];
    [_blurPopup selectItemAtIndex:static_cast<NSInteger>(_cfg.motion_blur)];
    StylePopup(_blurPopup);
    _blurPopup.toolTip = @"Motion blur renders through single-sample targets, so MSAA is off while a level other than Off is selected.";
    [displayInner addSubview:_blurPopup];
    [self addText:@"F10 cycles window mode  ·  F11 fullscreen  ·  Esc pauses  ·  changes apply on Play"
             font:[NSFont systemFontOfSize:10.5]
            color:[NSColor colorWithWhite:1.0 alpha:0.44]
           toView:displayInner x:16 y:126 width:leftW - 32 lines:1];

    // ===== Post-processing ================================================
    const CGFloat postY = displayY + displayH + kSectionGap;
    const CGFloat postH = 170.0;
    Rr3CardView* postCard = [self addCard:@"POST-PROCESSING" toView:content
                                       x:leftX y:postY width:leftW height:postH];
    NSView* postInner = postCard.content;

    // The five post-processing fields share one row. At the minimum window
    // width the labels keep their full text and the popups absorb the rest;
    // a wide window grows every field so the row fills the card like the
    // reference layout instead of leaving a gap at the right edge.
    const CGFloat post1 = 4.0;
    const CGFloat postLabelWidths[] = {78.0, 40.0, 58.0, 57.0, 94.0};
    const CGFloat postPopupMinimums[] = {52.0, 50.0, 54.0, 72.0, 92.0};
    const CGFloat postLabelPopupGap = 4.0;
    const CGFloat postGroupGap = 2.0;
    CGFloat postRequiredWidth = 16.0 + 16.0 + 4.0 * postGroupGap;
    for (int i = 0; i < 5; ++i) {
        postRequiredWidth += postLabelWidths[i] + postLabelPopupGap + postPopupMinimums[i];
    }
    const CGFloat postPopupGrow = std::max<CGFloat>(0.0, leftW - postRequiredWidth) / 5.0;
    CGFloat postLabelX[5];
    CGFloat postPopupX[5];
    CGFloat postPopupWidth[5];
    CGFloat postCursor = 16.0;
    for (int i = 0; i < 5; ++i) {
        postLabelX[i] = postCursor;
        postCursor += postLabelWidths[i] + postLabelPopupGap;
        postPopupX[i] = postCursor;
        postPopupWidth[i] = postPopupMinimums[i] + postPopupGrow;
        postCursor += postPopupWidth[i] + postGroupGap;
    }

    [self addText:@"Anti-aliasing" font:LabelFont() color:[NSColor labelColor] toView:postInner
                x:postLabelX[0] y:post1 + 4 width:postLabelWidths[0] lines:1];
    _aaPopup = MakePopup(NSMakeRect(postPopupX[0], post1, postPopupWidth[0], kRowHeight));
    [_aaPopup addItemsWithTitles:@[ @"Off", @"FXAA", @"SMAA" ]];
    [_aaPopup selectItemAtIndex:static_cast<NSInteger>(_cfg.aa_mode)];
    StylePopup(_aaPopup);
    _aaPopup.toolTip = @"Post-process anti-aliasing. FXAA is cheapest; SMAA keeps 1px UI text sharp at higher cost.";
    [postInner addSubview:_aaPopup];

    [self addText:@"MSAA" font:LabelFont() color:[NSColor labelColor] toView:postInner
                x:postLabelX[1] y:post1 + 4 width:postLabelWidths[1] lines:1];
    _msaaPopup = MakePopup(NSMakeRect(postPopupX[1], post1, postPopupWidth[1], kRowHeight));
    [_msaaPopup addItemsWithTitles:@[ @"Off", @"2x", @"4x", @"8x" ]];
    const int msaa_values[] = {0, 2, 4, 8};
    NSInteger msaa_idx = 0;
    for (NSInteger i = 0; i < 4; ++i) {
        if (_cfg.msaa_samples == msaa_values[i]) msaa_idx = i;
    }
    [_msaaPopup selectItemAtIndex:msaa_idx];
    StylePopup(_msaaPopup);
    _msaaPopup.toolTip = @"Hardware MSAA. Disabled while motion blur is on because velocity replay needs a single-sample target.";
    [postInner addSubview:_msaaPopup];

    [self addText:@"Tonemap" font:LabelFont() color:[NSColor labelColor] toView:postInner
                x:postLabelX[2] y:post1 + 4 width:postLabelWidths[2] lines:1];
    _tonemapPopup = MakePopup(NSMakeRect(postPopupX[2], post1, postPopupWidth[2], kRowHeight));
    [_tonemapPopup addItemsWithTitles:@[ @"Off", @"ACES", @"Filmic" ]];
    [_tonemapPopup selectItemAtIndex:static_cast<NSInteger>(_cfg.tonemap)];
    StylePopup(_tonemapPopup);
    _tonemapPopup.toolTip = @"HDR-style output tonemapping applied by the post-process blit.";
    [postInner addSubview:_tonemapPopup];

    [self addText:@"Upscaler" font:LabelFont() color:[NSColor labelColor] toView:postInner
                x:postLabelX[3] y:post1 + 4 width:postLabelWidths[3] lines:1];
    _scalingPopup = MakePopup(NSMakeRect(postPopupX[3], post1, postPopupWidth[3], kRowHeight));
    [_scalingPopup addItemsWithTitles:@[ @"Bilinear", @"Bicubic", @"Lanczos", @"FSR", @"Nearest" ]];
    [_scalingPopup selectItemAtIndex:static_cast<NSInteger>(_cfg.scaling_filter)];
    StylePopup(_scalingPopup);
    _scalingPopup.toolTip = @"Filter used when the render resolution differs from the window size.";
    [postInner addSubview:_scalingPopup];

    [self addText:@"Texture upscale" font:LabelFont() color:[NSColor labelColor] toView:postInner
                x:postLabelX[4] y:post1 + 4 width:postLabelWidths[4] lines:1];
    _upscalePopup = MakePopup(NSMakeRect(postPopupX[4], post1, postPopupWidth[4], kRowHeight));
    [_upscalePopup addItemsWithTitles:@[ @"Off", @"Sharpen 1x", @"2x Crisp", @"2x Smooth", @"2x xBR" ]];
    [_upscalePopup selectItemAtIndex:static_cast<NSInteger>(_cfg.texture_upscale)];
    StylePopup(_upscalePopup);
    _upscalePopup.toolTip = @"Optional GPU texture upscale for low-resolution packs.";
    [postInner addSubview:_upscalePopup];

    const CGFloat post2 = 38.0;
    [self addText:@"FOV" font:LabelFont() color:[NSColor labelColor] toView:postInner
                x:16 y:post2 + 4 width:28 lines:1];
    _fovSlider = [self sliderIn:postInner x:48 y:post2 width:100
                            min:70.0 max:150.0 value:static_cast<double>(_cfg.camera_fov)
                            key:@"fov" valueX:152 valueWidth:44];
    _fovSlider.toolTip = @"Race camera field of view (70–150 degrees).";

    [self addText:@"Sharpening" font:LabelFont() color:[NSColor labelColor] toView:postInner
                x:206 y:post2 + 4 width:72 lines:1];
    _sharpenSlider = [self sliderIn:postInner x:282 y:post2 width:106
                                min:0.0 max:1.0 value:static_cast<double>(_cfg.sharpen)
                                key:@"sharpen" valueX:392 valueWidth:44];
    _sharpenSlider.toolTip = @"CAS/RCAS sharpening strength.";

    const CGFloat post3 = 72.0;
    [self addText:@"Gamma" font:LabelFont() color:[NSColor labelColor] toView:postInner
                x:16 y:post3 + 4 width:48 lines:1];
    _gammaSlider = [self sliderIn:postInner x:68 y:post3 width:90
                              min:0.50 max:1.80 value:static_cast<double>(_cfg.gamma)
                              key:@"gamma" valueX:162 valueWidth:40];
    _gammaSlider.toolTip = @"Output gamma (0.50–1.80; 1.00 is neutral).";

    [self addText:@"Contrast" font:LabelFont() color:[NSColor labelColor] toView:postInner
                x:210 y:post3 + 4 width:56 lines:1];
    _contrastSlider = [self sliderIn:postInner x:270 y:post3 width:96
                                 min:0.50 max:1.50 value:static_cast<double>(_cfg.contrast)
                                 key:@"contrast" valueX:370 valueWidth:40];
    _contrastSlider.toolTip = @"Output contrast (0.50–1.50; 1.00 is neutral).";

    [self addText:@"Vibrance" font:LabelFont() color:[NSColor labelColor] toView:postInner
                x:420 y:post3 + 4 width:56 lines:1];
    _vibranceSlider = [self sliderIn:postInner x:480 y:post3 width:96
                                 min:-0.50 max:1.0 value:static_cast<double>(_cfg.vibrance)
                                 key:@"vibrance" valueX:580 valueWidth:48];
    _vibranceSlider.toolTip = @"Boosts muted colours without tinting neutrals (-0.50–1.00).";

    [self addText:@"MSAA is disabled while motion blur is on  ·  adjustments apply when you press Play."
             font:[NSFont systemFontOfSize:10.5]
            color:[NSColor colorWithWhite:1.0 alpha:0.44]
           toView:postInner x:16 y:106 width:leftW - 32 lines:1];

    // ===== Controls =======================================================
    const CGFloat controlsH = 268.0;
    Rr3CardView* controlsCard = [self addCard:@"CONTROLS" toView:content
                                          x:rightX y:topY width:rightW height:controlsH];
    NSView* controlsInner = controlsCard.content;
    _keyPriPopups = [NSMutableArray array];
    _keySecPopups = [NSMutableArray array];

    const NSInteger keyRowCount = static_cast<NSInteger>(sizeof(kKeyBindingRows) / sizeof(kKeyBindingRows[0]));
    const CGFloat keyTableWidth = rightW - 32.0;
    const CGFloat keyTableX = 16.0;
    const Rr3KeyTableGeometry keyGeometry = Rr3KeyTableGeometryForWidth(keyTableWidth);
    NSImageView* keyTable = [[NSImageView alloc] initWithFrame:
        NSMakeRect(keyTableX, 0, keyTableWidth, kKeyTableHeight)];
    keyTable.tag = kKeyTableTag;
    keyTable.image = Rr3KeyTableImage(keyRowCount, keyTableWidth);
    keyTable.imageScaling = NSImageScaleAxesIndependently;
    [controlsInner addSubview:keyTable];

    [self addText:@"Action" font:[NSFont systemFontOfSize:10.5 weight:NSFontWeightSemibold]
            color:[NSColor colorWithWhite:1.0 alpha:0.50] toView:controlsInner
                x:keyTableX + 16.0 y:5 width:82 lines:1];
    [self addText:@"Primary" font:[NSFont systemFontOfSize:10.5 weight:NSFontWeightSemibold]
            color:[NSColor colorWithWhite:1.0 alpha:0.50] toView:controlsInner
                x:keyTableX + keyGeometry.primaryX + 12.0 y:5 width:keyGeometry.primaryWidth - 12.0 lines:1];
    [self addText:@"Secondary" font:[NSFont systemFontOfSize:10.5 weight:NSFontWeightSemibold]
            color:[NSColor colorWithWhite:1.0 alpha:0.50] toView:controlsInner
                x:keyTableX + keyGeometry.secondaryX + 12.0 y:5 width:keyGeometry.secondaryWidth - 12.0 lines:1];

    CGFloat keyRowY = kKeyTableHeaderHeight;
    for (const KeyBindingRow& row : kKeyBindingRows) {
        [self addText:[NSString stringWithUTF8String:row.label] font:LabelFont()
                color:[NSColor labelColor] toView:controlsInner
                    x:keyTableX + 16.0 y:keyRowY + 6 width:80 lines:1];
        Rr3PopupButton* pri = MakePopup(NSMakeRect(keyTableX + keyGeometry.primaryX + 4.0,
                                                   keyRowY + 2.0,
                                                   keyGeometry.primaryWidth - 8.0, 24));
        pri.flat = YES;
        [pri addItemsWithTitles:KeyChoices()];
        SelectKey(pri, _cfg.*(row.primary));
        StylePopup(pri);
        [controlsInner addSubview:pri];
        [_keyPriPopups addObject:pri];

        Rr3PopupButton* sec = MakePopup(NSMakeRect(keyTableX + keyGeometry.secondaryX + 4.0,
                                                   keyRowY + 2.0,
                                                   keyGeometry.secondaryWidth - 8.0, 24));
        sec.flat = YES;
        [sec addItemsWithTitles:KeyChoices()];
        SelectKey(sec, _cfg.*(row.secondary));
        StylePopup(sec);
        [controlsInner addSubview:sec];
        [_keySecPopups addObject:sec];

        keyRowY += kKeyTableRowHeight;
    }

    [self addText:@"Delete/Backspace clears a binding in-game. Changes are saved on Play."
             font:[NSFont systemFontOfSize:10.5]
            color:[NSColor colorWithWhite:1.0 alpha:0.44]
           toView:controlsInner x:16 y:224 width:keyTableWidth lines:1];

    // ===== Gamepad & mouse =================================================
    const CGFloat extrasY = topY + controlsH + kSectionGap;
    const CGFloat extrasH = 174.0;
    Rr3CardView* extrasCard = [self addCard:@"GAMEPAD & MOUSE" toView:content
                                        x:rightX y:extrasY width:rightW height:extrasH];
    NSView* extrasInner = extrasCard.content;

    const CGFloat extrasContentW = rightW - 32.0;
    const CGFloat mouseX = extrasContentW * 0.56;
    const CGFloat mouseValueX = extrasContentW - 60.0;
    const CGFloat mouseSliderW = mouseValueX - mouseX - 8.0;
    const CGFloat mouseRightW = extrasContentW - mouseX - 4.0;
    [self addText:@"Gamepad" font:[NSFont systemFontOfSize:11.5 weight:NSFontWeightSemibold]
            color:[NSColor colorWithWhite:1.0 alpha:0.78] toView:extrasInner
                x:16 y:2 width:170 lines:1];
    [self addText:@"Mouse" font:[NSFont systemFontOfSize:11.5 weight:NSFontWeightSemibold]
            color:[NSColor colorWithWhite:1.0 alpha:0.78] toView:extrasInner
                x:mouseX y:2 width:mouseRightW lines:1];

    NSView* splitDivider = [[NSView alloc] initWithFrame:
        NSMakeRect(mouseX - 10.0, 2, 1, 120)];
    splitDivider.wantsLayer = YES;
    splitDivider.layer.backgroundColor = [NSColor colorWithWhite:1.0 alpha:0.10].CGColor;
    [extrasInner addSubview:splitDivider];

    _rumbleCheck = [NSButton checkboxWithTitle:@"Gamepad rumble" target:nil action:nil];
    _rumbleCheck.frame = NSMakeRect(16, 22, 170, 24);
    _rumbleCheck.state = _cfg.gamepad_rumble ? NSControlStateValueOn : NSControlStateValueOff;
    _rumbleCheck.controlSize = NSControlSizeSmall;
    [extrasInner addSubview:_rumbleCheck];

    [self addText:@"Strength" font:LabelFont() color:[NSColor labelColor] toView:extrasInner
                x:16 y:50 width:54 lines:1];
    _rumbleSlider = [self sliderIn:extrasInner x:74 y:46 width:86
                               min:0.0 max:1.0 value:_cfg.gamepad_rumble_strength
                               key:@"rumble" valueX:166 valueWidth:32];

    [self addText:@"Dead zone" font:LabelFont() color:[NSColor labelColor] toView:extrasInner
                x:16 y:76 width:66 lines:1];
    _deadzoneSlider = [self sliderIn:extrasInner x:88 y:72 width:72
                                 min:0.0 max:0.40 value:_cfg.gamepad_deadzone
                                 key:@"deadzone" valueX:166 valueWidth:32];

    [self addText:@"Pad sensitivity" font:LabelFont() color:[NSColor labelColor] toView:extrasInner
                x:16 y:102 width:90 lines:1];
    _padSensSlider = [self sliderIn:extrasInner x:112 y:98 width:48
                                min:0.5 max:2.5 value:_cfg.gamepad_sensitivity
                                key:@"pad" valueX:166 valueWidth:32];

    [self addText:@"Mouse sensitivity" font:LabelFont() color:[NSColor labelColor] toView:extrasInner
                x:mouseX y:26 width:mouseRightW lines:1];
    _mouseSensSlider = [self sliderIn:extrasInner x:mouseX y:48 width:mouseSliderW
                                  min:0.2 max:3.0 value:_cfg.mouse_steer_sensitivity
                                  key:@"mouse" valueX:mouseValueX valueWidth:44];

    _mouseSteerCheck = [NSButton checkboxWithTitle:@"Mouse steering" target:nil action:nil];
    _mouseSteerCheck.frame = NSMakeRect(mouseX, 72, mouseRightW, 24);
    _mouseSteerCheck.state = _cfg.mouse_steering ? NSControlStateValueOn : NSControlStateValueOff;
    _mouseSteerCheck.controlSize = NSControlSizeSmall;
    [extrasInner addSubview:_mouseSteerCheck];

    _wheelScrollCheck = [NSButton checkboxWithTitle:@"Mouse wheel scrolls menus" target:nil action:nil];
    _wheelScrollCheck.frame = NSMakeRect(mouseX, 98, mouseRightW, 24);
    _wheelScrollCheck.state = _cfg.mouse_wheel_scroll ? NSControlStateValueOn : NSControlStateValueOff;
    _wheelScrollCheck.controlSize = NSControlSizeSmall;
    [extrasInner addSubview:_wheelScrollCheck];

    [self addText:@"M or middle click toggles mouse steering in-game. Rumble needs a haptic pad."
             font:[NSFont systemFontOfSize:10.5]
            color:[NSColor colorWithWhite:1.0 alpha:0.44]
           toView:extrasInner x:16 y:126 width:extrasContentW lines:1];

    // ===== About & credits ================================================
    const CGFloat aboutY = extrasY + extrasH + kSectionGap;
    const CGFloat aboutH = 110.0;
    Rr3CardView* aboutCard = [self addCard:@"ABOUT & CREDITS" toView:content
                                        x:rightX y:aboutY width:rightW height:aboutH];
    NSView* aboutInner = aboutCard.content;

    [self addText:@"macOS port by RegorTheDodger · built on PythonnXD's PC port · GPL-3.0"
             font:[NSFont systemFontOfSize:10.5]
            color:[NSColor colorWithWhite:1.0 alpha:0.50]
           toView:aboutInner x:16 y:0 width:rightW - 32.0 lines:1];
    [self addText:@"Key art © EA / Firemonkeys, via Wikipedia."
             font:[NSFont systemFontOfSize:9.5]
            color:[NSColor colorWithWhite:1.0 alpha:0.36]
           toView:aboutInner x:16 y:14 width:rightW - 32.0 lines:1];

    _autoUpdateCheck = [NSButton checkboxWithTitle:@"Check for updates at launch"
                                            target:nil action:nil];
    _autoUpdateCheck.frame = NSMakeRect(16, 30, 230, 22);
    _autoUpdateCheck.state = _cfg.auto_check_updates ? NSControlStateValueOn : NSControlStateValueOff;
    _autoUpdateCheck.controlSize = NSControlSizeSmall;
    [aboutInner addSubview:_autoUpdateCheck];

    struct { NSString* title; SEL action; CGFloat width; } about_buttons[] = {
        {@"PythonnXD", @selector(openOriginalPort:), 82.0},
        {@"Releases", @selector(openForkReleases:), 72.0},
        {@"Donate", @selector(openDonation:), 60.0},
        {@"Updates", @selector(checkUpdatesNow:), 78.0},
    };
    CGFloat aboutButtonX = 16.0;
    for (const auto& b : about_buttons) {
        NSButton* button = [NSButton buttonWithTitle:b.title target:self action:b.action];
        button.frame = NSMakeRect(aboutButtonX, 54, b.width, 24);
        StyleButton(button, NO);
        [aboutInner addSubview:button];
        aboutButtonX += b.width + 6;
    }

    // ---- Footer -----------------------------------------------------------
    [self addText:[NSString stringWithFormat:@"v%s  ·  macOS port by RegorTheDodger", kPortVersion]
             font:[NSFont systemFontOfSize:10.5]
            color:[NSColor colorWithWhite:1.0 alpha:0.54]
           toView:footer x:kMargin y:19 width:300 lines:1];

    // Footer actions follow the right edge of the maximised window instead of
    // staying at their 1200 pt positions.
    const CGFloat quitX = windowW - kMargin - 140;
    const CGFloat playX = quitX - 150;
    const CGFloat quitGameX = playX - 120;
    NSButton* quit = [NSButton buttonWithTitle:@"Quit" target:self action:@selector(quitTapped:)];
    quit.frame = NSMakeRect(quitX, 11, 140, 30);
    StyleDangerButton(quit);
    [footer addSubview:quit];

    NSButton* quitGame = [NSButton buttonWithTitle:@"Quit Game" target:self action:@selector(quitGameTapped:)];
    quitGame.frame = NSMakeRect(quitGameX, 11, 110, 30);
    StyleButton(quitGame, NO);
    quitGame.hidden = YES;
    [footer addSubview:quitGame];
    _quitGameButton = quitGame;

    NSButton* play = [NSButton buttonWithTitle:@"Play" target:self action:@selector(playTapped:)];
    play.frame = NSMakeRect(playX, 11, 140, 30);
    StyleButton(play, YES);
    play.keyEquivalent = @"\r";
    [footer addSubview:play];
    _playButton = play;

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
    const NSRect windowBounds = _window.contentView.bounds;
    const CGFloat viewportH = windowBounds.size.height - kFooterHeight;
    if (_status) {
        const CGFloat needed = TextHeight(_status.stringValue, _status.font,
                                         _status.frame.size.width, 0);
        if (needed > _status.frame.size.height + 0.5) {
            std::printf("[layout] TEXT CLIPPED: status needs %.0f pt, frame is %.0f pt\n",
                        needed, _status.frame.size.height);
            problems++;
        }
    }
    std::printf("[layout] window %.0fx%.0f  viewport %.0fx%.0f  scale %.3f\n",
                windowBounds.size.width, windowBounds.size.height, windowBounds.size.width,
                viewportH, _layoutScale);
    // The titlebar is transparent and the artwork must reach the window's top edge;
    // an NSScrollView content inset here showed up as a black strip above the header
    // that the per-control geometry check could not see.
    if (_scroll) {
        if (_scroll.automaticallyAdjustsContentInsets) {
            std::printf("[layout] SCROLL INSETS: automatic titlebar adjustment is on\n");
            problems++;
        }
        if (_scroll.contentInsets.top > 0.5) {
            std::printf("[layout] SCROLL INSETS: top inset %.1f pt leaves a titlebar strip\n",
                        _scroll.contentInsets.top);
            problems++;
        }
        if (NSMaxY(_scroll.frame) < windowBounds.size.height - 0.5) {
            std::printf("[layout] SCROLL FRAME: top edge %.0f pt is below window top %.0f pt\n",
                        NSMaxY(_scroll.frame), windowBounds.size.height);
            problems++;
        }
    } else {
        std::printf("[layout] NO SCROLL VIEW\n");
        problems++;
    }
    if (!_layoutRoots.firstObject) {
        std::printf("[layout] NO LAYOUT ROOT\n");
        problems++;
    } else {
        const NSRect document = [(NSView*)_layoutRoots.firstObject bounds];
        if (document.size.width * _layoutScale > windowBounds.size.width + 0.5 ||
            document.size.height * _layoutScale > viewportH + 0.5) {
            std::printf("[layout] SCROLL NEEDED: document %.0fx%.0f scaled x%.3f exceeds viewport\n",
                        document.size.width, document.size.height, _layoutScale);
            problems++;
        }
    }
    for (NSView* root in _layoutRoots) {
        const NSRect bounds = root.bounds;
        std::printf("[layout] container %.0fx%.0f (%lu controls)\n", bounds.size.width,
                    bounds.size.height, (unsigned long)root.subviews.count);
        NSArray<NSView*>* siblings = root.subviews;
        for (NSUInteger i = 0; i < siblings.count; ++i) {
            NSView* a = siblings[i];
            if ([a isKindOfClass:[Rr3BackdropView class]] ||
                (a.tag == kKeyTableTag)) continue;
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
                if ([b isKindOfClass:[Rr3BackdropView class]] ||
                    (b.tag == kKeyTableTag)) continue;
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

- (void)backupsTapped:(id)sender {
    if (_gameTask.isRunning) {
        [self alert:@"Quit the game before restoring a save backup." title:@"Restore backup"];
        return;
    }
    const auto backups = ListSaveBackups(_cfg.userdata_dir);
    if (backups.empty()) {
        [self alert:@"No backups yet. The port creates one automatically when the save changes, "
                     "and Import save… also backs up the current save before overwriting it."
              title:@"Restore backup"];
        return;
    }

    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = @"Restore a save backup";
    alert.informativeText =
        @"Choose a snapshot to put back into userdata/doc. The current save is copied to "
        @"a pre_restore_* backup first, so this is reversible.";
    [alert addButtonWithTitle:@"Restore"];
    [alert addButtonWithTitle:@"Cancel"];

    NSPopUpButton* picker = MakePopup(NSMakeRect(0, 0, 420, 26)
                                                       );
    for (const SaveBackupInfo& backup : backups) {
        std::string label = backup.display_label.empty()
            ? backup.path.filename().string() : backup.display_label;
        const double mb = static_cast<double>(backup.total_bytes) / (1024.0 * 1024.0);
        NSString* title = [NSString stringWithFormat:@"%s · %zu files · %.1f MB",
                                                     label.c_str(), backup.file_count, mb];
        [picker addItemWithTitle:title];
        picker.lastItem.representedObject = ToNSString(backup.path);
    }
    alert.accessoryView = picker;
    if ([alert runModal] != NSAlertFirstButtonReturn) return;

    NSString* selected = picker.selectedItem.representedObject;
    if (selected.length == 0) return;
    std::string status;
    const bool ok = RestoreSaveBackup(FromNSString(selected), _cfg.userdata_dir, status);
    [self alert:[NSString stringWithUTF8String:status.c_str()]
          title:ok ? @"Save restored" : @"Restore failed"];
    [self refreshStatus];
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
    NSArray* sizeChoice = _sizePopup.selectedItem.representedObject;
    if ([sizeChoice isKindOfClass:[NSArray class]] && sizeChoice.count == 2) {
        _cfg.width = [sizeChoice[0] intValue];
        _cfg.height = [sizeChoice[1] intValue];
    } else {
        _cfg.width = 0;
        _cfg.height = 0;
    }
    _cfg.render_scale = [_renderScalePopup.selectedItem.representedObject floatValue];
    _cfg.fps_cap = [_fpsCapPopup.selectedItem.representedObject intValue];
    _cfg.anisotropy = [_anisoPopup.selectedItem.representedObject intValue];
    _cfg.online_mode = (_onlineCheck.state == NSControlStateValueOn);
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
