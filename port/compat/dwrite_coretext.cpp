// DirectWrite -> CoreText backend for macOS.
//
// Implements exactly the IDWriteFactory / IDWriteFontFile / IDWriteFontFace /
// IDWriteGlyphRunAnalysis surface the RR3 text stack uses:
//
//   * font files are loaded through CGFont (TrueType/OpenType/TTC)
//   * glyph indices come from the font's own cmap (CTFont glyphs == font GIDs)
//   * design metrics are taken at font size == unitsPerEm so they are in the
//     same design-unit space DWrite reports
//   * a glyph run is rasterized into an 8-bit alpha mask with CoreText, with
//     bounds expressed relative to the baseline origin in y-down pixels, which
//     is the convention DWrite uses and the port relies on.
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <CoreText/CoreText.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

#include "dwrite.h"

namespace {

std::string WideToUtf8(const WCHAR* w) {
    std::string out;
    if (!w) return out;
    for (const wchar_t* p = w; *p; ++p) {
        uint32_t cp = static_cast<uint32_t>(*p);
        if (cp < 0x80) {
            out.push_back(static_cast<char>(cp));
        } else if (cp < 0x800) {
            out.push_back(static_cast<char>(0xC0 | (cp >> 6)));
            out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        } else if (cp < 0x10000) {
            out.push_back(static_cast<char>(0xE0 | (cp >> 12)));
            out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        } else {
            out.push_back(static_cast<char>(0xF0 | (cp >> 18)));
            out.push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        }
    }
    return out;
}

struct FontData {
    std::vector<uint8_t> bytes;
    std::string path;
};

class FontFileImpl;

class FontFaceImpl final : public IDWriteFontFace {
public:
    FontFaceImpl(std::shared_ptr<FontData> data, DWRITE_FONT_SIMULATIONS sims)
        : data_(std::move(data)), sims_(sims) {
        provider_ = CGDataProviderCreateWithData(nullptr, data_->bytes.data(), data_->bytes.size(),
                                                 nullptr);
        if (provider_) cg_font_ = CGFontCreateWithDataProvider(provider_);
        if (!cg_font_) return;

        upem_ = static_cast<uint16_t>(CGFontGetUnitsPerEm(cg_font_));
        if (upem_ == 0) upem_ = 1000;

        // Design-unit font (size == upem) for metric queries.
        design_font_ = CTFontCreateWithGraphicsFont(cg_font_, upem_, nullptr, nullptr);
        if (!design_font_) return;

        metrics_.designUnitsPerEm = upem_;
        metrics_.ascent = static_cast<uint16_t>(std::lround(CTFontGetAscent(design_font_)));
        metrics_.descent = static_cast<uint16_t>(std::lround(CTFontGetDescent(design_font_)));
        metrics_.lineGap = static_cast<int16_t>(std::lround(CTFontGetLeading(design_font_)));
        metrics_.capHeight = static_cast<uint16_t>(std::lround(CTFontGetCapHeight(design_font_)));
        metrics_.xHeight = static_cast<uint16_t>(std::lround(CTFontGetXHeight(design_font_)));
        metrics_.underlinePosition = static_cast<int16_t>(-std::lround(upem_ * 0.1));
        metrics_.underlineThickness = static_cast<int16_t>(std::max<int>(1, upem_ / 20));
        metrics_.strikethroughPosition = static_cast<int16_t>(std::lround(upem_ * 0.25));
        metrics_.strikethroughThickness = static_cast<int16_t>(std::max<int>(1, upem_ / 20));
        valid_ = true;
    }

    ~FontFaceImpl() override {
        if (design_font_) CFRelease(design_font_);
        if (cg_font_) CGFontRelease(cg_font_);
        if (provider_) CGDataProviderRelease(provider_);
    }

    bool valid() const { return valid_; }
    uint16_t upem() const { return upem_; }
    const std::shared_ptr<FontData>& data_for_run() const { return data_; }
    CGFontRef cg_font() const { return cg_font_; }
    DWRITE_FONT_SIMULATIONS sims() const { return sims_; }

    ULONG Release() override {
        delete this;
        return 0;
    }

    HRESULT GetMetrics(DWRITE_FONT_METRICS* out) override {
        if (!valid_ || !out) return E_FAIL;
        *out = metrics_;
        return S_OK;
    }

    HRESULT GetGlyphIndices(const UINT32* codePoints, UINT32 count, UINT16* glyphIndices) override {
        if (!valid_ || !codePoints || !glyphIndices) return E_FAIL;
        for (UINT32 i = 0; i < count; ++i) {
            uint32_t cp = codePoints[i];
            UniChar units[2];
            CFIndex n = 1;
            if (cp >= 0x10000u) {
                cp -= 0x10000u;
                units[0] = static_cast<UniChar>(0xD800 + (cp >> 10));
                units[1] = static_cast<UniChar>(0xDC00 + (cp & 0x3FF));
                n = 2;
            } else {
                units[0] = static_cast<UniChar>(cp);
            }
            CGGlyph glyphs[2] = {0, 0};
            if (CTFontGetGlyphsForCharacters(design_font_, units, glyphs, n)) {
                glyphIndices[i] = glyphs[0];
            } else {
                glyphIndices[i] = 0;
            }
        }
        return S_OK;
    }

    HRESULT GetDesignGlyphMetrics(const UINT16* glyphIndices, UINT32 glyphCount,
                                  DWRITE_GLYPH_METRICS* glyphMetrics, BOOL) override {
        if (!valid_ || !glyphIndices || !glyphMetrics) return E_FAIL;

        std::vector<CGSize> advances(glyphCount);
        CTFontGetAdvancesForGlyphs(design_font_, kCTFontOrientationHorizontal, glyphIndices,
                                   advances.data(), static_cast<CFIndex>(glyphCount));
        std::vector<CGRect> boxes(glyphCount);
        CTFontGetBoundingRectsForGlyphs(design_font_, kCTFontOrientationHorizontal, glyphIndices,
                                        boxes.data(), static_cast<CFIndex>(glyphCount));

        const int32_t vertical_origin = metrics_.ascent;
        const uint32_t advance_height = upem_;

        for (UINT32 i = 0; i < glyphCount; ++i) {
            DWRITE_GLYPH_METRICS& m = glyphMetrics[i];
            std::memset(&m, 0, sizeof(m));

            m.advanceWidth = static_cast<UINT32>(std::max<long>(0, std::lround(advances[i].width)));
            m.advanceHeight = advance_height;
            m.verticalOriginY = vertical_origin;

            if (boxes[i].size.width <= 0.0 || boxes[i].size.height <= 0.0) {
                // Blank glyph (space, tab...): no ink, so make the ink box empty.
                m.leftSideBearing = 0;
                m.rightSideBearing = static_cast<INT32>(m.advanceWidth);
                m.topSideBearing = vertical_origin;
                m.bottomSideBearing = static_cast<INT32>(advance_height) - vertical_origin;
                continue;
            }

            const int32_t left = static_cast<int32_t>(std::lround(boxes[i].origin.x));
            const int32_t right = static_cast<int32_t>(std::lround(boxes[i].origin.x + boxes[i].size.width));
            const int32_t top = static_cast<int32_t>(std::lround(boxes[i].origin.y + boxes[i].size.height));
            const int32_t bottom = static_cast<int32_t>(std::lround(boxes[i].origin.y));

            m.leftSideBearing = left;
            m.rightSideBearing = static_cast<INT32>(m.advanceWidth) - right;
            m.topSideBearing = vertical_origin - top;
            m.bottomSideBearing = bottom - vertical_origin + static_cast<INT32>(advance_height);
        }
        return S_OK;
    }

private:
    std::shared_ptr<FontData> data_;
    DWRITE_FONT_SIMULATIONS sims_ = DWRITE_FONT_SIMULATIONS_NONE;
    CGDataProviderRef provider_ = nullptr;
    CGFontRef cg_font_ = nullptr;
    CTFontRef design_font_ = nullptr;
    DWRITE_FONT_METRICS metrics_{};
    uint16_t upem_ = 1000;
    bool valid_ = false;
};

class FontFileImpl final : public IDWriteFontFile {
public:
    explicit FontFileImpl(std::shared_ptr<FontData> data) : data_(std::move(data)) {}
    const std::shared_ptr<FontData>& data() const { return data_; }
    ULONG Release() override {
        delete this;
        return 0;
    }

    HRESULT Analyze(BOOL* isSupportedFontType, DWRITE_FONT_FILE_TYPE* fontFileType,
                    DWRITE_FONT_FACE_TYPE* fontFaceType, UINT32* numberOfFaces) override {
        if (!data_ || data_->bytes.size() < 12) return E_FAIL;
        const uint8_t* b = data_->bytes.data();
        bool is_ttc = (b[0] == 't' && b[1] == 't' && b[2] == 'c' && b[3] == 'f');
        bool is_otf = (b[0] == 'O' && b[1] == 'T' && b[2] == 'T' && b[3] == 'O');
        bool is_ttf = (b[0] == 0x00 && b[1] == 0x01 && b[2] == 0x00 && b[3] == 0x00);
        bool is_true = (b[0] == 't' && b[1] == 'r' && b[2] == 'u' && b[3] == 'e');
        if (isSupportedFontType) *isSupportedFontType = (is_ttc || is_otf || is_ttf || is_true) ? TRUE : FALSE;
        if (fontFileType) {
            *fontFileType = is_ttc ? DWRITE_FONT_FILE_TYPE_TRUETYPE_COLLECTION
                                   : (is_otf ? DWRITE_FONT_FILE_TYPE_CFF : DWRITE_FONT_FILE_TYPE_TRUETYPE);
        }
        if (fontFaceType) {
            *fontFaceType = is_ttc ? DWRITE_FONT_FACE_TYPE_TRUETYPE_COLLECTION
                                   : (is_otf ? DWRITE_FONT_FACE_TYPE_CFF : DWRITE_FONT_FACE_TYPE_TRUETYPE);
        }
        if (numberOfFaces) *numberOfFaces = 1;
        return S_OK;
    }

private:
    std::shared_ptr<FontData> data_;
};

// Rasterized run state: the run is resolved into absolute glyph positions once,
// then reused for bounds queries and texture creation.
struct RunGlyph {
    CGGlyph gid;
    float x;
};

class GlyphRunAnalysisImpl final : public IDWriteGlyphRunAnalysis {
public:
    GlyphRunAnalysisImpl(std::shared_ptr<FontData> data, const DWRITE_GLYPH_RUN& run, float em_size,
                         float width_scale, DWRITE_FONT_SIMULATIONS sims)
        : data_(std::move(data)), em_size_(em_size), width_scale_(width_scale), sims_(sims) {
        std::vector<CGGlyph> gids;
        std::vector<float> xs;
        float pen = 0.0f;
        for (UINT32 i = 0; i < run.glyphCount; ++i) {
            float adv = run.glyphAdvances ? run.glyphAdvances[i] : 0.0f;
            float offset = run.glyphOffsets ? run.glyphOffsets[i].advanceOffset : 0.0f;
            gids.push_back(static_cast<CGGlyph>(run.glyphIndices[i]));
            xs.push_back(pen + offset);
            pen += adv;
        }
        glyphs_.reserve(gids.size());
        for (size_t i = 0; i < gids.size(); ++i) glyphs_.push_back({gids[i], xs[i]});

        CGAffineTransform matrix = CGAffineTransformMake(width_scale_ > 0.0f ? width_scale_ : 1.0f, 0, 0, 1, 0, 0);
        provider_ = CGDataProviderCreateWithData(nullptr, data_->bytes.data(), data_->bytes.size(), nullptr);
        if (provider_) cg_font_ = CGFontCreateWithDataProvider(provider_);
        if (cg_font_) font_ = CTFontCreateWithGraphicsFont(cg_font_, em_size_, &matrix, nullptr);

        ComputeInkBounds();
    }

    ~GlyphRunAnalysisImpl() override {
        if (font_) CFRelease(font_);
        if (cg_font_) CGFontRelease(cg_font_);
        if (provider_) CGDataProviderRelease(provider_);
    }

    ULONG Release() override {
        delete this;
        return 0;
    }

    HRESULT GetAlphaTextureBounds(DWRITE_TEXTURE_TYPE, RECT* out) override {
        if (!out || !has_ink_) return E_FAIL;
        *out = bounds_;
        return S_OK;
    }

    HRESULT CreateAlphaTexture(DWRITE_TEXTURE_TYPE textureType, const RECT* bounds, BYTE* alphaValues,
                               UINT32 bufferSize) override {
        if (!font_ || !bounds || !alphaValues) return E_FAIL;
        const int w = bounds->right - bounds->left;
        const int h = bounds->bottom - bounds->top;
        if (w <= 0 || h <= 0) return E_FAIL;
        const size_t pixels = static_cast<size_t>(w) * static_cast<size_t>(h);
        const size_t needed = (textureType == DWRITE_TEXTURE_CLEARTYPE_3x1) ? pixels * 3 : pixels;
        if (bufferSize < needed) return E_FAIL;

        std::vector<uint8_t> mask(pixels, 0);
        CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray();
        CGContextRef ctx = CGBitmapContextCreate(mask.data(), static_cast<size_t>(w), static_cast<size_t>(h),
                                                 8, static_cast<size_t>(w), gray, kCGImageAlphaOnly);
        if (!ctx) {
            CGColorSpaceRelease(gray);
            return E_FAIL;
        }
        CGContextSetShouldAntialias(ctx, true);
        CGContextSetAllowsAntialiasing(ctx, true);
        CGContextSetAllowsFontSmoothing(ctx, false);
        CGContextSetShouldSmoothFonts(ctx, false);
        CGContextSetGrayFillColor(ctx, 1.0, 1.0);

        // Map y-up glyph space to the y-down bitmap rect: row = y_down - top,
        // and the bitmap origin is its lower-left corner in CG space.
        CGContextTranslateCTM(ctx, -static_cast<CGFloat>(bounds->left),
                              static_cast<CGFloat>(h + bounds->top));

        std::vector<CGPoint> positions;
        std::vector<CGGlyph> gids;
        positions.reserve(glyphs_.size());
        gids.reserve(glyphs_.size());
        for (const auto& g : glyphs_) {
            if (g.gid == 0) continue;
            gids.push_back(g.gid);
            positions.push_back(CGPointMake(g.x, 0.0));
        }
        if (!gids.empty()) {
            CTFontDrawGlyphs(font_, gids.data(), positions.data(), gids.size(), ctx);
        }

        CGContextRelease(ctx);
        CGColorSpaceRelease(gray);

        if (textureType == DWRITE_TEXTURE_CLEARTYPE_3x1) {
            for (size_t i = 0; i < pixels; ++i) {
                alphaValues[i * 3 + 0] = mask[i];
                alphaValues[i * 3 + 1] = mask[i];
                alphaValues[i * 3 + 2] = mask[i];
            }
        } else {
            std::memcpy(alphaValues, mask.data(), pixels);
        }
        return S_OK;
    }

private:
    void ComputeInkBounds() {
        has_ink_ = false;
        if (!font_ || glyphs_.empty()) return;

        CGFloat min_x = 1e9f, max_x = -1e9f, min_y = 1e9f, max_y = -1e9f;
        bool any = false;
        for (const auto& g : glyphs_) {
            if (g.gid == 0) continue;
            CGRect box = CTFontGetBoundingRectsForGlyphs(font_, kCTFontOrientationHorizontal, &g.gid,
                                                         nullptr, 1);
            if (box.size.width <= 0.0 || box.size.height <= 0.0) continue;
            any = true;
            min_x = std::min(min_x, box.origin.x + g.x);
            max_x = std::max(max_x, box.origin.x + box.size.width + g.x);
            min_y = std::min(min_y, box.origin.y);
            max_y = std::max(max_y, box.origin.y + box.size.height);
        }
        if (!any) return;

        // 1px padding absorbs antialiasing overhang, matching DWrite's rounded,
        // padded alpha textures.
        bounds_.left = static_cast<LONG>(std::floor(min_x)) - 1;
        bounds_.right = static_cast<LONG>(std::ceil(max_x)) + 1;
        bounds_.top = static_cast<LONG>(std::floor(-max_y)) - 1; // y-down, relative to baseline
        bounds_.bottom = static_cast<LONG>(std::ceil(-min_y)) + 1;
        has_ink_ = (bounds_.right > bounds_.left && bounds_.bottom > bounds_.top);
    }

    std::shared_ptr<FontData> data_;
    float em_size_ = 16.0f;
    float width_scale_ = 1.0f;
    DWRITE_FONT_SIMULATIONS sims_ = DWRITE_FONT_SIMULATIONS_NONE;
    CGDataProviderRef provider_ = nullptr;
    CGFontRef cg_font_ = nullptr;
    CTFontRef font_ = nullptr;
    std::vector<RunGlyph> glyphs_;
    RECT bounds_{0, 0, 0, 0};
    bool has_ink_ = false;
};

class FactoryImpl final : public IDWriteFactory {
public:
    HRESULT CreateFontFileReference(const WCHAR* filePath, const FILETIME*,
                                    IDWriteFontFile** fontFile) override {
        if (!filePath || !fontFile) return E_FAIL;
        auto data = std::make_shared<FontData>();
        data->path = WideToUtf8(filePath);

        FILE* f = fopen(data->path.c_str(), "rb");
        if (!f) return E_FAIL;
        fseek(f, 0, SEEK_END);
        long size = ftell(f);
        fseek(f, 0, SEEK_SET);
        if (size <= 0) {
            fclose(f);
            return E_FAIL;
        }
        data->bytes.resize(static_cast<size_t>(size));
        size_t read = fread(data->bytes.data(), 1, data->bytes.size(), f);
        fclose(f);
        if (read != data->bytes.size()) return E_FAIL;

        auto* file = new FontFileImpl(std::move(data));
        *fontFile = file;
        return S_OK;
    }

    HRESULT CreateFontFace(DWRITE_FONT_FACE_TYPE, UINT32 numberOfFiles, IDWriteFontFile* const* files,
                           UINT32, DWRITE_FONT_SIMULATIONS sims, IDWriteFontFace** fontFace) override {
        if (numberOfFiles < 1 || !files || !files[0] || !fontFace) return E_FAIL;
        auto* file = static_cast<FontFileImpl*>(files[0]);
        auto* face = new FontFaceImpl(file->data(), sims);
        if (!face->valid()) {
            face->Release();
            return E_FAIL;
        }
        *fontFace = face;
        return S_OK;
    }

    HRESULT CreateGlyphRunAnalysis(const DWRITE_GLYPH_RUN* glyphRun, FLOAT, const DWRITE_MATRIX* transform,
                                   DWRITE_RENDERING_MODE, DWRITE_MEASURING_MODE, FLOAT, FLOAT,
                                   IDWriteGlyphRunAnalysis** analysis) override {
        if (!glyphRun || !glyphRun->fontFace || !analysis) return E_FAIL;
        auto* face = static_cast<FontFaceImpl*>(glyphRun->fontFace);
        float width_scale = transform && transform->m11 > 0.0f ? transform->m11 : 1.0f;
        *analysis = new GlyphRunAnalysisImpl(face->data_for_run(), *glyphRun, glyphRun->fontEmSize,
                                             width_scale, face->sims());
        return S_OK;
    }

    ULONG Release() override { return 0; } // singleton, intentionally never destroyed

    static FactoryImpl& Instance() {
        static FactoryImpl factory;
        return factory;
    }
};

} // namespace

HRESULT DWriteCreateFactory(DWRITE_FACTORY_TYPE, int, IUnknown** factory) {
    if (!factory) return E_FAIL;
    *factory = static_cast<IUnknown*>(&FactoryImpl::Instance());
    return S_OK;
}
