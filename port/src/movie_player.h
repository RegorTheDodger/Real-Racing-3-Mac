#pragma once

#include <cstdint>
#include <filesystem>
#include <memory>
#include <vector>

// Lightweight in-window MP4 (H.264 + AAC) player backed by AVFoundation.
// Decoded frames are exposed as top-down BGRA8 so GlesBridge can present them
// through the same letterboxed path the Windows Media Foundation player uses.
class MoviePlayerMac {
public:
    MoviePlayerMac();
    ~MoviePlayerMac();

    MoviePlayerMac(const MoviePlayerMac&) = delete;
    MoviePlayerMac& operator=(const MoviePlayerMac&) = delete;

    // Opens a local video file (e.g. SpeedRush_TV_commercial.mp4) and starts playback.
    bool Open(const std::filesystem::path& path, bool enable_audio = true);
    void Close();

    bool IsPlaying() const { return active_; }
    bool IsPaused() const { return paused_; }
    void SetPaused(bool paused);

    // Pulls the newest decoded frame according to the playback clock.
    // Returns false once playback has reached EOF.
    bool Update(bool* out_new_frame = nullptr);

    // Elapsed playback seconds (AVPlayer's clock stops while paused).
    double ElapsedSeconds() const;

    const uint8_t* FrameBgra() const { return frame_bgra_.empty() ? nullptr : frame_bgra_.data(); }
    int Width() const { return video_w_; }
    int Height() const { return video_h_; }
    bool HasAudio() const { return has_audio_; }
    int AudioSampleRate() const { return audio_rate_; }
    int AudioChannels() const { return audio_channels_; }
    size_t AudioBytesDecoded() const;

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;

    bool active_ = false;
    bool paused_ = false;
    bool has_audio_ = false;
    int video_w_ = 0;
    int video_h_ = 0;
    int audio_rate_ = 48000;
    int audio_channels_ = 2;
    std::vector<uint8_t> frame_bgra_;
};
