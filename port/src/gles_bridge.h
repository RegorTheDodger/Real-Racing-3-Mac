#pragma once

#include "config.h"
#include "dist_tools.h"
#include "elf_loader.h"

#include <array>
#include <cstdint>
#include <filesystem>
#include <map>
#include <tuple>
#include <mutex>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#ifdef __APPLE__
// Compat layer: HWND/HDC are opaque void* (the native handle is a Cocoa NSView).
#include <windows.h>
#else
struct HWND__;
typedef HWND__* HWND;
struct HDC__;
typedef HDC__* HDC;
#endif

class GlesBridge {
public:
    GlesBridge(CpuRuntime& cpu);
    ~GlesBridge();

    // Initializes ANGLE EGL (D3D11) + GLES 2.0 context bound to the calling thread.
    // When fixed_render_h > 0, keeps internal UI/render height locked to fixed_render_h * render_scale
    // while dynamically adjusting render_w to match the window's exact aspect ratio (zero black bars,
    // fixed UI scale, HUD/menus reflow to window edges).
    bool Init(HWND hwnd, int width, int height, const PcConfig& cfg, int fixed_render_h = 0);
    void Shutdown();

    // Updates tracked window dimensions; returns true if logical render dimensions changed.
    bool Resize(int window_w, int window_h);
    void SetVsync(bool enabled);

    // Blits scale FBO (if active) to window backbuffer and calls eglSwapBuffers.
    void SwapBuffers();

    // Presents a top-down BGRA8 video frame (aspect-fitted with black letterbox) to the window backbuffer.
    void PresentBgraFrame(const uint8_t* bgra, int width, int height);

    // Computes aspect-preserving presentation rect inside the current window backbuffer.
    void GetPresentRect(int& out_x, int& out_y, int& out_w, int& out_h) const;
    bool IsFixedHeightDynamicAspect() const { return fixed_render_h_ > 0; }
    bool HasScaleFbo() const { return scale_fbo_ != 0; }
    int AppliedMsaaSamples() const { return applied_msaa_samples_; }

    // Reads back the current rendered frame as top-down RGBA8 pixels (for --dump-frame / screenshots).
    bool ReadPixelsRgba(std::vector<uint8_t>& out_rgba, int& out_w, int& out_h,
                        bool from_backbuffer = false, bool include_overlay = false);

    // Sets text shown in the top-left HUD overlay pill (empty string hides it).
    void SetOverlayText(const std::string& text);
    const std::string& OverlayText() const { return overlay_text_; }

    // Controls the bottom-center steering/throttle/brake telemetry pill (F4).
    void SetInputTelemetry(bool visible, float steer, float throttle, float brake);

    // Registers all 142 static GLES2 + 3 EGL symbols into ElfLoader.
    void RegisterSymbols(ElfLoader& loader);

    // Helper for Platform.loadTextureFromMemory & Font/GlyphVector texture creation.
    uint32_t UploadRgbaTexture(const void* pixels, int img_w, int img_h, int tex_w, int tex_h, bool flip_y);

    // Current logical render dimensions (window * render_scale).
    int RenderWidth() const { return render_w_; }
    bool HasPresentTarget() const { return scale_fbo_ != 0; }
    // True only when the last build attempt actually failed: the title shows "(failed)"
    // then, never during the first-frame pending window or a resize rebuild.
    bool BlurFailed() const { return mb_build_failed_; }
    bool PresentBlitFailed() const { return blit_link_failed_; }
    int RenderHeight() const { return render_h_; }
    int WindowWidth() const { return window_w_; }
    int WindowHeight() const { return window_h_; }

    std::string GlVendor() const { return gl_vendor_; }
    std::string GlRenderer() const { return gl_renderer_; }
    std::string GlVersion() const { return gl_version_; }
    std::string GlExtensions() const { return gl_extensions_; }
    std::string GuestExtensions() const { return guest_extensions_; }
    bool SupportsAnisotropy() const { return max_anisotropy_ > 1.0f; }
    float AppliedAnisotropy() const { return applied_anisotropy_; }

    // Selects which GPU compressed texture extension RR3 should target (must be set before Init).
    void SetTargetGpuFormat(DepotGpuFormat fmt) { target_gpu_format_ = fmt; }
    DepotGpuFormat TargetGpuFormat() const { return target_gpu_format_; }

    // Configures persistent ANGLE EGL_ANDROID_blob_cache disk storage (must be set before Init).
    void SetShaderCachePath(const std::filesystem::path& path) { shader_cache_path_ = path; }
    void FlushShaderCache();

    // Pure CPU compressed texture decoder (ATC, ETC1, DXT1/3/5, PVRTC1 4bpp/2bpp RGB/RGBA).
    static bool DecodeCompressedTextureToRgba(uint32_t gl_format, int width, int height,
                                              const uint8_t* src, int image_size,
                                              std::vector<uint8_t>& out_rgba);

    // Heuristic detector for tangent-space normal maps (skipped by color sharpening/upscaling).
    static bool LooksLikeNormalMapRgba(const uint8_t* rgba, int width, int height);

    // Optional override for glGetString(GL_RENDERER) if needed for preset matching.
    void SetRendererOverride(const std::string& override_str) { renderer_override_ = override_str; }

    // Diagnostics counters.
    uint64_t DrawCallCount() const { return draw_calls_; }
    uint64_t SwapCount() const { return swap_count_; }
    uint64_t EnhancedTextureCount() const { return tex_enhanced_count_; }
    void ResetFrameCounters() { draw_calls_ = 0; }

private:
    uint64_t WrapDynamicProc(const char* name);
    AntiAliasingMode EffectiveAaMode() const;
    uint32_t ActiveDefaultFbo() const { return msaa_fbo_ ? msaa_fbo_ : scale_fbo_; }
    bool NeedsScaleFbo() const;
    void RebuildScaleFbo();
    void DestroyScaleFbo();
    void ResolveMsaaFbo();
    void BlitScaleFboToBackbuffer();
    bool MotionBlurEnabled() const { return cfg_.motion_blur != MotionBlurMode::Off; }

    // ---- Velocity-buffer motion blur (per-object reprojection) ----
    struct MbProgInfo { int mvp_loc = -1; int pos_attr = -1; bool is_2d = false; };
    struct MbDrawRec {
        std::array<float, 16> mvp{};
        int ordinal = 0;
        uint32_t program = 0;
        uint32_t mode = 0;
        int count = 0;
        uint32_t type = 0;
        uint64_t offset = 0;
        uint32_t pos_buffer = 0, pos_type = 0, elem_buffer = 0;
        int pos_size = 0, pos_stride = 0;
        uint64_t pos_offset = 0;
        bool indexed = false, has_mvp = false, pos_normalized = false, drawable = false;
    };
    struct MbAttribState {
        uint32_t buffer = 0;
        int size = 0;
        uint32_t type = 0;
        bool normalized = false;
        int stride = 0;
        uint64_t offset = 0;
        bool enabled = false;
    };
    struct MbMatchedDraw {
        const MbDrawRec* draw = nullptr;
        const std::array<float, 16>* prev = nullptr;
        bool moved = false;
    };
    void MbReplayDraw(bool indexed, uint32_t mode, int count, uint32_t type, uint64_t indices);
    int MbMatchPreviousFrame();
    void MbPurgeBuffer(uint32_t id);
    void MbRenderVelocityPass();
    void MbResetState();
    void MbRecordProgram(uint32_t prog);
    void MbApplyBlur();
    void MbDrawFullscreenQuad();
    void MbPrepareTargets();
    void MbDestroyTargets();
    void MbBuildPrograms();

    bool mb_targets_ready_ = false;
    bool mb_build_failed_ = false;    // last target build attempt failed
    bool mb_vel_valid_ = false;   // velocity target holds a usable transform pair
    bool mb_vel_reused_ = false;  // this frame re-applied the previous velocity
    int mb_vel_age_ = 0;          // presented frames since the last velocity refresh
    uint32_t mb_vel_fbo_ = 0, mb_vel_tex_ = 0, mb_vel_depth_ = 0;
    uint32_t mb_blur_fbo_ = 0, mb_blur_tex_ = 0;
    int mb_vel_w_ = 0, mb_vel_h_ = 0;
    uint32_t mb_gather_prog_ = 0, mb_composite_prog_ = 0, mb_vel_prog_ = 0;
    int mb_vel_u_mvp_ = -1, mb_vel_u_mvp_prev_ = -1;
    int mb_g_color_ = -1, mb_g_vel_ = -1, mb_g_maxvel_ = -1, mb_g_shutter_ = -1;
    int mb_c_blur_ = -1;
    std::unordered_map<uint32_t, MbProgInfo> mb_prog_info_;
    std::unordered_map<uint32_t, std::array<float, 16>> mb_mvp_now_;
    std::vector<MbDrawRec> mb_draws_;
    std::vector<MbDrawRec> mb_prev_draws_;
    // Previous frame's MVPs per (program, position buffer, offset, count, mode), in draw
    // order. Occurrence-indexed vectors keep repeated meshes (opponent cars sharing a
    // VBO) from stealing each other's previous transform.
    std::map<std::tuple<uint32_t, uint32_t, uint64_t, int, uint32_t>,
             std::vector<std::array<float, 16>>> mb_prev_by_key_;
    std::vector<MbMatchedDraw> mb_matched_;
    int mb_scene_3d_ = 0;
    int mb_prev_scene_3d_ = 0;
    bool mb_blur_done_ = false;
    uint64_t mb_blur_passes_ = 0;
    uint64_t mb_replay_draws_ = 0;
    uint32_t mb_cur_fbo_ = 0, mb_cur_vao_ = 0, mb_array_buf_ = 0;
    std::unordered_map<uint32_t, uint32_t> mb_elem_buf_;
    std::unordered_map<uint32_t, std::unordered_map<int, MbAttribState>> mb_attribs_;
    bool mb_blend_ = false;

    void DestroyOverlay();
    void DrawOverlayToBackbuffer();
    void DestroyVideoResources();
    bool EnsureTexUpscaleResources();
    void DestroyTexUpscaleResources();
    bool EnhanceTexture2DOnGpu(uint32_t dst_tex, int src_w, int src_h, int out_w, int out_h,
                               int mode, const uint8_t* src_rgba, bool gen_mips);

    CpuRuntime& cpu_;
    HWND hwnd_ = nullptr;
    HDC hdc_ = nullptr;
    void* display_ = nullptr; // EGLDisplay
    void* surface_ = nullptr; // EGLSurface
    void* context_ = nullptr; // EGLContext

    PcConfig cfg_{};
    int window_w_ = 0;
    int window_h_ = 0;
    int render_w_ = 0;
    int render_h_ = 0;

    // Optional supersampling / fixed-height dynamic-aspect presentation FBO
    int fixed_render_h_ = 0;
    int applied_msaa_samples_ = 0;
    uint32_t msaa_fbo_ = 0;
    uint32_t msaa_color_rb_ = 0;
    uint32_t msaa_depth_rb_ = 0;
    uint32_t scale_fbo_ = 0;
    uint32_t scale_color_tex_ = 0;
    uint32_t scale_depth_rb_ = 0;
    uint32_t pp_fbo_ = 0;
    uint32_t pp_color_tex_ = 0;
    uint32_t smaa_edges_fbo_ = 0;
    uint32_t smaa_edges_tex_ = 0;
    uint32_t smaa_weights_fbo_ = 0;
    uint32_t smaa_weights_tex_ = 0;
    uint32_t fxaa_prog_ = 0;
    int fxaa_u_tex_ = -1;
    int fxaa_u_texel_ = -1;
    uint32_t smaa_edge_prog_ = 0;
    int smaa_edge_u_tex_ = -1;
    int smaa_edge_u_texel_ = -1;
    uint32_t smaa_weight_prog_ = 0;
    int smaa_weight_u_edges_ = -1;
    int smaa_weight_u_texel_ = -1;
    uint32_t smaa_blend_prog_ = 0;
    int smaa_blend_u_tex_ = -1;
    int smaa_blend_u_weights_ = -1;
    int smaa_blend_u_texel_ = -1;
    uint32_t blit_prog_ = 0;
    uint32_t blit_vbo_ = 0;
    bool blit_link_failed_ = false;
    int blit_loc_tex_ = -1;

    uint32_t mb_current_program_ = 0;

    int blit_u_tex_ = -1;
    int blit_u_texel_ = -1;
    int blit_u_src_size_ = -1;
    int blit_u_scale_filter_ = -1;
    int blit_u_sharpen_ = -1;
    int blit_u_gamma_ = -1;
    int blit_u_contrast_ = -1;
    int blit_u_vibrance_ = -1;
    int blit_u_tonemap_ = -1;

    // Top-left FPS / status overlay resources
    uint32_t overlay_prog_ = 0;
    uint32_t overlay_vbo_ = 0;
    uint32_t overlay_tex_ = 0;
    int overlay_tex_w_ = 0;
    int overlay_tex_h_ = 0;
    int overlay_last_scale_ = 0;
    std::string overlay_text_;
    bool overlay_dirty_ = false;
    uint32_t telemetry_tex_ = 0;
    int telemetry_tex_w_ = 0;
    int telemetry_tex_h_ = 0;
    int telemetry_last_scale_ = 0;
    bool telemetry_visible_ = false;
    bool telemetry_dirty_ = false;
    float telemetry_steer_ = 0.0f;
    float telemetry_throttle_ = 0.0f;
    float telemetry_brake_ = 0.0f;

    std::string gl_vendor_;
    std::string gl_renderer_;
    std::string gl_version_;
    std::string gl_extensions_;
    std::string guest_extensions_;
    std::string renderer_override_;
    std::filesystem::path shader_cache_path_;
    bool shader_cache_attached_ = false;
    DepotGpuFormat target_gpu_format_ = DepotGpuFormat::Atc;
    bool host_supports_s3tc_ = false;
    std::unordered_set<uint32_t> cpu_decoded_dxt_tex_;
    std::unordered_set<uint32_t> enhanced_mip_tex_;
    std::unordered_set<uint32_t> upscaled_2x_tex_;
    std::vector<uint8_t> decode_scratch_;
    int guest_unpack_align_ = 4;
    uint32_t tex_up_fbo_ = 0;
    uint32_t tex_up_src_ = 0;
    uint32_t tex_up_vbo_ = 0;
    uint32_t tex_up_prog_ = 0;
    uint32_t video_tex_ = 0;
    uint32_t video_prog_ = 0;
    uint32_t video_vbo_ = 0;
    int video_u_tex_ = -1;
    int video_tex_w_ = 0;
    int video_tex_h_ = 0;
    int tex_up_u_tex_ = -1;
    int tex_up_u_src_size_ = -1;
    int tex_up_u_inv_src_size_ = -1;
    int tex_up_u_mode_ = -1;
    bool tex_up_init_failed_ = false;
    uint64_t tex_enhanced_count_ = 0;
    float max_anisotropy_ = 1.0f;
    float applied_anisotropy_ = 1.0f;

    uint64_t draw_calls_ = 0;
    uint64_t swap_count_ = 0;

    std::mutex proc_mtx_;
    std::unordered_map<std::string, uint64_t> static_stubs_;
    std::unordered_map<std::string, uint64_t> dynamic_stubs_;
};
