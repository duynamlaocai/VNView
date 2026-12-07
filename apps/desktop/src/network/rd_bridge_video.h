// language: C++, file: rd_bridge_video.h, target: Windows 11, MSVC
#ifndef CROSSDESK_NETWORK_RD_BRIDGE_VIDEO_H_
#define CROSSDESK_NETWORK_RD_BRIDGE_VIDEO_H_

#include <cstdint>
#include <vector>

class ISVCEncoder;
class ISVCDecoder;

namespace crossdesk {

/// H.264 Annex-B encoder using OpenH264 for NV12 frames.
class RdVideoEncoder {
 public:
  RdVideoEncoder() = default;
  ~RdVideoEncoder();

  RdVideoEncoder(const RdVideoEncoder&) = delete;
  RdVideoEncoder& operator=(const RdVideoEncoder&) = delete;

  bool EncodeNv12(const uint8_t* nv12, int width, int height, int bitrate_bps,
                  int fps, bool force_keyframe, std::vector<uint8_t>& out_h264);
  void Reset();

 private:
  bool EnsureInitialized(int width, int height, int bitrate_bps, int fps);

  ISVCEncoder* encoder_ = nullptr;
  int width_ = 0;
  int height_ = 0;
  std::vector<uint8_t> i420_;
};

/// H.264 Annex-B decoder using OpenH264 producing packed NV12 frames.
class RdVideoDecoder {
 public:
  RdVideoDecoder() = default;
  ~RdVideoDecoder();

  RdVideoDecoder(const RdVideoDecoder&) = delete;
  RdVideoDecoder& operator=(const RdVideoDecoder&) = delete;

  bool DecodeToNv12(const uint8_t* h264, size_t len, int& out_width,
                    int& out_height, std::vector<uint8_t>& out_nv12);
  void Reset();

 private:
  bool EnsureInitialized();

  ISVCDecoder* decoder_ = nullptr;
};

}  // namespace crossdesk

#endif  // CROSSDESK_NETWORK_RD_BRIDGE_VIDEO_H_
