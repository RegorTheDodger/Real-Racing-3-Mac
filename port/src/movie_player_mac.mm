#import <AVFoundation/AVFoundation.h>
#import <CoreVideo/CoreVideo.h>

#include "movie_player.h"

#include <cmath>
#include <cstring>

struct MoviePlayerMac::Impl {
    AVPlayer* player = nil;
    AVPlayerItem* item = nil;
    AVPlayerItemVideoOutput* output = nil;
};

MoviePlayerMac::MoviePlayerMac() : impl_(std::make_unique<Impl>()) {}

MoviePlayerMac::~MoviePlayerMac() {
    Close();
}

bool MoviePlayerMac::Open(const std::filesystem::path& path, bool enable_audio) {
    Close();
    @autoreleasepool {
        NSString* file = [NSString stringWithUTF8String:path.string().c_str()];
        if (file.length == 0) return false;
        if (![[NSFileManager defaultManager] fileExistsAtPath:file]) return false;

        NSURL* url = [NSURL fileURLWithPath:file];
        AVURLAsset* asset = [AVURLAsset URLAssetWithURL:url options:nil];

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        NSArray<AVAssetTrack*>* video_tracks = [asset tracksWithMediaType:AVMediaTypeVideo];
        NSArray<AVAssetTrack*>* audio_tracks = [asset tracksWithMediaType:AVMediaTypeAudio];
#pragma clang diagnostic pop
        if (video_tracks.count == 0) return false;

        AVAssetTrack* video_track = video_tracks.firstObject;
        const CGSize natural = video_track.naturalSize;
        video_w_ = static_cast<int>(std::lround(std::fabs(natural.width)));
        video_h_ = static_cast<int>(std::lround(std::fabs(natural.height)));
        if (video_w_ <= 0 || video_h_ <= 0) return false;

        AVPlayerItem* item = [AVPlayerItem playerItemWithAsset:asset];
        NSDictionary* settings = @{
            (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA),
            (id)kCVPixelBufferIOSurfacePropertiesKey : @{}
        };
        AVPlayerItemVideoOutput* output =
            [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:settings];
        [item addOutput:output];

        AVPlayer* player = [AVPlayer playerWithPlayerItem:item];
        player.actionAtItemEnd = AVPlayerActionAtItemEndPause;
        // The port's main thread is a custom render loop, not NSApplication's run loop.
        // Do not let AVPlayer wait for a stalling heuristic that never gets serviced.
        player.automaticallyWaitsToMinimizeStalling = NO;
        player.muted = enable_audio ? NO : YES;

        impl_->player = player;
        impl_->item = item;
        impl_->output = output;

        has_audio_ = audio_tracks.count > 0;
        audio_rate_ = 48000;
        audio_channels_ = 2;
        frame_bgra_.clear();
        active_ = true;
        paused_ = false;
        [player play];
        return true;
    }
}

void MoviePlayerMac::Close() {
    if (!impl_) return;
    if (impl_->player) [impl_->player pause];
    if (impl_->item && impl_->output) [impl_->item removeOutput:impl_->output];
    if (impl_->player) [impl_->player replaceCurrentItemWithPlayerItem:nil];
    impl_->player = nil;
    impl_->item = nil;
    impl_->output = nil;
    active_ = false;
    paused_ = false;
    frame_bgra_.clear();
    video_w_ = 0;
    video_h_ = 0;
}

void MoviePlayerMac::SetPaused(bool paused) {
    if (!active_) return;
    paused_ = paused;
    if (paused) {
        [impl_->player pause];
    } else {
        [impl_->player play];
    }
}

bool MoviePlayerMac::Update(bool* out_new_frame) {
    if (out_new_frame) *out_new_frame = false;
    if (!active_ || !impl_->player || !impl_->item || !impl_->output) return false;
    if (paused_) return true;

    @autoreleasepool {
        // AVPlayer schedules its playback clock on the calling thread's run loop.
        // The game loop never returns to AppKit's, so service it briefly here while
        // the movie is on screen (gameplay never reaches this path).
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];

        AVPlayer* player = impl_->player;
        AVPlayerItem* item = impl_->item;
        AVPlayerItemVideoOutput* output = impl_->output;

        const CMTime duration = item.duration;
        const CMTime current = [player currentTime];
        const double dur_sec = CMTIME_IS_VALID(duration) ? CMTimeGetSeconds(duration) : 0.0;
        const double cur_sec = CMTIME_IS_VALID(current) ? CMTimeGetSeconds(current) : 0.0;
        if (std::isfinite(dur_sec) && dur_sec > 0.0 && player.rate == 0.0f &&
            cur_sec >= dur_sec - 0.15) {
            active_ = false;
            return false;
        }

        const CMTime item_time = [output itemTimeForHostTime:CACurrentMediaTime()];
        if ([output hasNewPixelBufferForItemTime:item_time]) {
            CVPixelBufferRef buffer = [output copyPixelBufferForItemTime:item_time
                                                       itemTimeForDisplay:nullptr];
            if (buffer) {
                CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
                const int w = static_cast<int>(CVPixelBufferGetWidth(buffer));
                const int h = static_cast<int>(CVPixelBufferGetHeight(buffer));
                const size_t stride = CVPixelBufferGetBytesPerRow(buffer);
                const uint8_t* src = static_cast<const uint8_t*>(CVPixelBufferGetBaseAddress(buffer));
                if (w > 0 && h > 0 && src && stride >= static_cast<size_t>(w) * 4) {
                    frame_bgra_.resize(static_cast<size_t>(w) * h * 4);
                    for (int y = 0; y < h; ++y) {
                        std::memcpy(frame_bgra_.data() + static_cast<size_t>(y) * w * 4,
                                    src + static_cast<size_t>(y) * stride,
                                    static_cast<size_t>(w) * 4);
                    }
                    video_w_ = w;
                    video_h_ = h;
                    if (out_new_frame) *out_new_frame = true;
                }
                CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
                CFRelease(buffer);
            }
        }
        return true;
    }
}

double MoviePlayerMac::ElapsedSeconds() const {
    if (!impl_ || !impl_->player) return 0.0;
    const CMTime t = [impl_->player currentTime];
    if (!CMTIME_IS_VALID(t)) return 0.0;
    const double seconds = CMTimeGetSeconds(t);
    return std::isfinite(seconds) && seconds > 0.0 ? seconds : 0.0;
}

size_t MoviePlayerMac::AudioBytesDecoded() const {
    if (!has_audio_) return 0;
    return static_cast<size_t>(ElapsedSeconds() * audio_rate_ * audio_channels_ * 2);
}
