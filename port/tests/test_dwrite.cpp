// macOS-only check of the DirectWrite -> CoreText shim: load a font, map
// characters to glyph indices, rasterize a run and print the alpha mask.
//
//   ./build-mac/test_dwrite [font-file]
//
// Uses the port's own font when RR3_TEST_GAME_DIR or the run/ layout is present,
// otherwise Helvetica. Exits non-zero if no glyph or no ink is produced.
#include "dwrite.h"

#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

namespace {

std::wstring Widen(const std::string& s) {
    std::wstring w;
    for (unsigned char c : s) w.push_back(static_cast<wchar_t>(c));
    return w;
}

const char* kFallbackFonts[] = {
    "/System/Library/Fonts/Helvetica.ttc",
    "/System/Library/Fonts/Supplemental/Arial.ttf",
};

} // namespace

int main(int argc, char** argv) {
    std::string font_path;
    if (argc > 1) {
        font_path = argv[1];
    } else {
        const char* candidates[] = {
            "run/com.ea.games.r3_row/files/apk/res/EurostileLTStd-Bold.otf",
            "run/com.ea.games.r3_row/files/apk/res/LCD.ttf",
        };
        for (const char* c : candidates) {
            FILE* f = std::fopen(c, "rb");
            if (f) {
                std::fclose(f);
                font_path = c;
                break;
            }
        }
        if (font_path.empty()) font_path = kFallbackFonts[0];
    }

    std::printf("font: %s\n", font_path.c_str());

    IDWriteFactory* factory = nullptr;
    if (FAILED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
                                   reinterpret_cast<IUnknown**>(&factory))) ||
        !factory) {
        std::printf("FAIL: DWriteCreateFactory\n");
        return 1;
    }

    std::wstring wpath = Widen(font_path);
    IDWriteFontFile* file = nullptr;
    if (FAILED(factory->CreateFontFileReference(wpath.c_str(), nullptr, &file)) || !file) {
        std::printf("FAIL: CreateFontFileReference\n");
        return 1;
    }
    BOOL supported = FALSE;
    DWRITE_FONT_FILE_TYPE file_type = DWRITE_FONT_FILE_TYPE_UNKNOWN;
    DWRITE_FONT_FACE_TYPE face_type = DWRITE_FONT_FACE_TYPE_UNKNOWN;
    UINT32 faces = 0;
    HRESULT hr = file->Analyze(&supported, &file_type, &face_type, &faces);
    std::printf("analyze: hr=0x%08x supported=%d faces=%u type=%d\n", (unsigned)hr, (int)supported,
                (unsigned)faces, (int)file_type);
    if (FAILED(hr) || !supported) return 1;

    IDWriteFontFace* face = nullptr;
    hr = factory->CreateFontFace(face_type, 1, &file, 0, DWRITE_FONT_SIMULATIONS_NONE, &face);
    if (FAILED(hr) || !face) {
        std::printf("FAIL: CreateFontFace hr=0x%08x\n", (unsigned)hr);
        return 1;
    }
    DWRITE_FONT_METRICS metrics{};
    face->GetMetrics(&metrics);
    std::printf("metrics: upem=%u ascent=%u descent=%u lineGap=%d cap=%u x=%u\n",
                (unsigned)metrics.designUnitsPerEm, (unsigned)metrics.ascent,
                (unsigned)metrics.descent, (int)metrics.lineGap, (unsigned)metrics.capHeight,
                (unsigned)metrics.xHeight);

    const UINT32 codepoints[] = {'R', 'R', '3', ' ', 'g', 0x20AC};
    const UINT32 count = sizeof(codepoints) / sizeof(codepoints[0]);
    UINT16 gids[count] = {0};
    hr = face->GetGlyphIndices(codepoints, count, gids);
    std::printf("glyphs:");
    for (UINT32 i = 0; i < count; ++i) std::printf(" U+%04X->%u", (unsigned)codepoints[i], (unsigned)gids[i]);
    std::printf(" (hr=0x%08x)\n", (unsigned)hr);

    bool any_gid = false;
    for (UINT32 i = 0; i < count; ++i) any_gid = any_gid || gids[i] != 0;
    if (!any_gid) {
        std::printf("FAIL: every glyph index is 0 (font did not map characters)\n");
        return 1;
    }

    const float size = 48.0f;
    const float scale = metrics.designUnitsPerEm ? size / static_cast<float>(metrics.designUnitsPerEm) : 1.0f;
    DWRITE_GLYPH_METRICS gm[count]{};
    face->GetDesignGlyphMetrics(gids, count, gm, FALSE);
    std::vector<float> advances(count);
    for (UINT32 i = 0; i < count; ++i) {
        advances[i] = static_cast<float>(gm[i].advanceWidth) * scale;
        std::printf("  glyph %u: advanceDesign=%u -> %.1fpx\n", (unsigned)gids[i],
                    (unsigned)gm[i].advanceWidth, advances[i]);
    }

    DWRITE_GLYPH_RUN run{};
    run.fontFace = face;
    run.fontEmSize = size;
    run.glyphCount = count;
    run.glyphIndices = gids;
    run.glyphAdvances = advances.data();
    DWRITE_MATRIX xform{1.0f, 0.0f, 0.0f, 1.0f, 0.0f, 0.0f};
    IDWriteGlyphRunAnalysis* analysis = nullptr;
    hr = factory->CreateGlyphRunAnalysis(&run, 1.0f, &xform, DWRITE_RENDERING_MODE_NATURAL_SYMMETRIC,
                                         DWRITE_MEASURING_MODE_NATURAL, 0.0f, 0.0f, &analysis);
    if (FAILED(hr) || !analysis) {
        std::printf("FAIL: CreateGlyphRunAnalysis hr=0x%08x\n", (unsigned)hr);
        return 1;
    }

    RECT bounds{0, 0, 0, 0};
    hr = analysis->GetAlphaTextureBounds(DWRITE_TEXTURE_CLEARTYPE_3x1, &bounds);
    std::printf("bounds: hr=0x%08x left=%ld top=%ld right=%ld bottom=%ld (%ldx%ld)\n", (unsigned)hr,
                (long)bounds.left, (long)bounds.top, (long)bounds.right, (long)bounds.bottom,
                (long)(bounds.right - bounds.left), (long)(bounds.bottom - bounds.top));
    if (FAILED(hr)) return 1;

    const int w = bounds.right - bounds.left;
    const int h = bounds.bottom - bounds.top;
    std::vector<uint8_t> rgb(static_cast<size_t>(w) * h * 3, 0);
    hr = analysis->CreateAlphaTexture(DWRITE_TEXTURE_CLEARTYPE_3x1, &bounds, rgb.data(),
                                      static_cast<UINT32>(rgb.size()));
    if (FAILED(hr)) {
        std::printf("FAIL: CreateAlphaTexture hr=0x%08x\n", (unsigned)hr);
        return 1;
    }

    size_t ink = 0;
    int max_alpha = 0;
    std::vector<uint8_t> mask(static_cast<size_t>(w) * h);
    for (size_t i = 0; i < mask.size(); ++i) {
        mask[i] = rgb[i * 3];
        if (mask[i]) ++ink;
        max_alpha = std::max<int>(max_alpha, mask[i]);
    }
    std::printf("ink pixels: %zu of %zu, max alpha %d\n", ink, mask.size(), max_alpha);

    // ASCII preview (每 3rd column/row) so the shape is visible in a terminal.
    std::printf("mask:\n");
    for (int y = 0; y < h; y += 3) {
        for (int x = 0; x < w; x += 2) {
            const int a = mask[static_cast<size_t>(y) * w + x];
            std::putchar(a > 170 ? '#' : a > 85 ? '+' : a > 20 ? '.' : ' ');
        }
        std::putchar('\n');
    }

    face->Release();
    file->Release();
    if (ink == 0) {
        std::printf("FAIL: texture has no ink\n");
        return 1;
    }
    std::printf("PASS\n");
    return 0;
}
