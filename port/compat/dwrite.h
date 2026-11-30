// Minimal DirectWrite subset backed by CoreText (see dwrite_coretext.cpp).
//
// The port's text stack only needs font-file loading, glyph mapping, design-unit
// metrics and alpha-mask rasterization of a glyph run. CoreText provides all of
// that natively, so the launcher/game text code stays unchanged.
#pragma once

#ifndef RR3_COMPAT_DWRITE_H
#define RR3_COMPAT_DWRITE_H

#include "windows.h"

using HRESULT = long;
using FLOAT = float;
using DWORD_PTR = uintptr_t;
using UINT64 = uint64_t;
using INT32 = int32_t;
using INT16 = int16_t;

#define S_OK 0L
#define S_FALSE 1L
#define E_FAIL (static_cast<HRESULT>(0x80004005L))
#define SUCCEEDED(hr) (static_cast<HRESULT>(hr) >= 0)
#define FAILED(hr) (static_cast<HRESULT>(hr) < 0)
#define __uuidof(x) 0

enum DWRITE_FACTORY_TYPE {
    DWRITE_FACTORY_TYPE_SHARED = 0,
    DWRITE_FACTORY_TYPE_ISOLATED = 1,
};

enum DWRITE_FONT_FILE_TYPE {
    DWRITE_FONT_FILE_TYPE_UNKNOWN = 0,
    DWRITE_FONT_FILE_TYPE_CFF = 1,
    DWRITE_FONT_FILE_TYPE_TRUETYPE = 2,
    DWRITE_FONT_FILE_TYPE_TRUETYPE_COLLECTION = 3,
    DWRITE_FONT_FILE_TYPE_TYPE1_PFM = 4,
    DWRITE_FONT_FILE_TYPE_TYPE1_PFB = 5,
    DWRITE_FONT_FILE_TYPE_VECTOR = 6,
    DWRITE_FONT_FILE_TYPE_BITMAP = 7,
};

enum DWRITE_FONT_FACE_TYPE {
    DWRITE_FONT_FACE_TYPE_UNKNOWN = 0,
    DWRITE_FONT_FACE_TYPE_CFF = 1,
    DWRITE_FONT_FACE_TYPE_TRUETYPE = 2,
    DWRITE_FONT_FACE_TYPE_TRUETYPE_COLLECTION = 3,
    DWRITE_FONT_FACE_TYPE_TYPE1 = 4,
    DWRITE_FONT_FACE_TYPE_VECTOR = 5,
    DWRITE_FONT_FACE_TYPE_BITMAP = 6,
};

enum DWRITE_FONT_SIMULATIONS {
    DWRITE_FONT_SIMULATIONS_NONE = 0x0000,
    DWRITE_FONT_SIMULATIONS_BOLD = 0x0001,
    DWRITE_FONT_SIMULATIONS_OBLIQUE = 0x0002,
};

enum DWRITE_RENDERING_MODE {
    DWRITE_RENDERING_MODE_DEFAULT = 0,
    DWRITE_RENDERING_MODE_ALIASED = 1,
    DWRITE_RENDERING_MODE_GDI_CLASSIC = 2,
    DWRITE_RENDERING_MODE_GDI_NATURAL = 3,
    DWRITE_RENDERING_MODE_NATURAL = 4,
    DWRITE_RENDERING_MODE_NATURAL_SYMMETRIC = 5,
    DWRITE_RENDERING_MODE_OUTLINE = 6,
};

enum DWRITE_MEASURING_MODE {
    DWRITE_MEASURING_MODE_NATURAL = 0,
    DWRITE_MEASURING_MODE_GDI_CLASSIC = 1,
    DWRITE_MEASURING_MODE_GDI_NATURAL = 2,
};

enum DWRITE_TEXTURE_TYPE {
    DWRITE_TEXTURE_ALIASED_1x1 = 0,
    DWRITE_TEXTURE_CLEARTYPE_3x1 = 1,
};

struct DWRITE_FONT_METRICS {
    UINT16 designUnitsPerEm;
    UINT16 ascent;
    UINT16 descent;
    INT16 lineGap;
    UINT16 capHeight;
    UINT16 xHeight;
    INT16 underlinePosition;
    INT16 underlineThickness;
    INT16 strikethroughPosition;
    INT16 strikethroughThickness;
};

struct DWRITE_GLYPH_METRICS {
    INT32 leftSideBearing;
    UINT32 advanceWidth;
    INT32 rightSideBearing;
    INT32 topSideBearing;
    UINT32 advanceHeight;
    INT32 bottomSideBearing;
    INT32 verticalOriginY;
};

struct DWRITE_GLYPH_OFFSET {
    FLOAT advanceOffset;
    FLOAT ascenderOffset;
};

struct DWRITE_MATRIX {
    FLOAT m11;
    FLOAT m12;
    FLOAT m21;
    FLOAT m22;
    FLOAT dx;
    FLOAT dy;
};

struct IDWriteFontFace;

struct DWRITE_GLYPH_RUN {
    IDWriteFontFace* fontFace;
    FLOAT fontEmSize;
    UINT32 glyphCount;
    const UINT16* glyphIndices;
    const FLOAT* glyphAdvances;
    const DWRITE_GLYPH_OFFSET* glyphOffsets;
    BOOL isSideways;
    UINT32 bidiLevel;
};

struct IUnknown {
    virtual ULONG Release() = 0;

protected:
    virtual ~IUnknown() = default;
};

struct IDWriteFontFile : IUnknown {
    virtual HRESULT Analyze(BOOL* isSupportedFontType, DWRITE_FONT_FILE_TYPE* fontFileType,
                            DWRITE_FONT_FACE_TYPE* fontFaceType, UINT32* numberOfFaces) = 0;
};

struct IDWriteFontFace : IUnknown {
    virtual HRESULT GetMetrics(DWRITE_FONT_METRICS* fontFaceMetrics) = 0;
    virtual HRESULT GetGlyphIndices(const UINT32* codePoints, UINT32 codePointCount,
                                    UINT16* glyphIndices) = 0;
    virtual HRESULT GetDesignGlyphMetrics(const UINT16* glyphIndices, UINT32 glyphCount,
                                          DWRITE_GLYPH_METRICS* glyphMetrics,
                                          BOOL isSideways = FALSE) = 0;
};

struct IDWriteGlyphRunAnalysis : IUnknown {
    virtual HRESULT GetAlphaTextureBounds(DWRITE_TEXTURE_TYPE textureType, RECT* textureBounds) = 0;
    virtual HRESULT CreateAlphaTexture(DWRITE_TEXTURE_TYPE textureType, const RECT* textureBounds,
                                       BYTE* alphaValues, UINT32 bufferSize) = 0;
};

struct IDWriteFactory : IUnknown {
    virtual HRESULT CreateFontFileReference(const WCHAR* filePath, const FILETIME* lastWriteTime,
                                            IDWriteFontFile** fontFile) = 0;
    virtual HRESULT CreateFontFace(DWRITE_FONT_FACE_TYPE fontFaceType, UINT32 numberOfFiles,
                                   IDWriteFontFile* const* fontFiles, UINT32 faceIndex,
                                   DWRITE_FONT_SIMULATIONS fontFaceSimulationFlags,
                                   IDWriteFontFace** fontFace) = 0;
    virtual HRESULT CreateGlyphRunAnalysis(const DWRITE_GLYPH_RUN* glyphRun,
                                           FLOAT pixelsPerDip,
                                           const DWRITE_MATRIX* transform,
                                           DWRITE_RENDERING_MODE renderingMode,
                                           DWRITE_MEASURING_MODE measuringMode,
                                           FLOAT baselineOriginX, FLOAT baselineOriginY,
                                           IDWriteGlyphRunAnalysis** glyphRunAnalysis) = 0;
};

HRESULT DWriteCreateFactory(DWRITE_FACTORY_TYPE factoryType, int iid, IUnknown** factory);

#endif // RR3_COMPAT_DWRITE_H
