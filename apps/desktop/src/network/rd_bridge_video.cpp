// language: C++, file: rd_bridge_video.cpp, target: Windows 11, MSVC
#include "rd_bridge_video.h"

#include <libyuv.h>
#include <wels/codec_api.h>

#include <algorithm>
#include <cstring>

namespace crossdesk {

RdVideoEncoder::~RdVideoEncoder() { Reset(); }

void RdVideoEncoder::Reset() {
  if (encoder_) {
    encoder_->Uninitialize();
    WelsDestroySVCEncoder(encoder_);
    encoder_ = nullptr;
  }
  width_ = 0;
  height_ = 0;
}

bool RdVideoEncoder::EnsureInitialized(int width, int height, int bitrate_bps, int fps) {
  if (width <= 0 || height <= 0 || (width % 2) != 0 || (height % 2) != 0) return false;
  if (encoder_ && width_ == width && height_ == height) return true;
  Reset();

  if (WelsCreateSVCEncoder(&encoder_) != 0 || !encoder_) {
    encoder_ = nullptr;
    return false;
  }

  SEncParamBase param{};
  param.iUsageType = SCREEN_CONTENT_REAL_TIME;
  param.iPicWidth = width;
  param.iPicHeight = height;
  param.iTargetBitrate = std::max(500000, bitrate_bps);
  param.iRCMode = RC_BITRATE_MODE;
  param.fMaxFrameRate = static_cast<float>(std::max(15, fps));

  if (encoder_->Initialize(&param) != cmResultSuccess) {
    WelsDestroySVCEncoder(encoder_);
    encoder_ = nullptr;
    return false;
  }

  width_ = width;
  height_ = height;
  return true;
}

bool RdVideoEncoder::EncodeNv12(const uint8_t* nv12, int width, int height, int bitrate_bps,
                                int fps, bool force_keyframe, std::vector<uint8_t>& out_h264) {
  out_h264.clear();
  if (!nv12 || !EnsureInitialized(width, height, bitrate_bps, fps)) return false;

  const size_t y_size = static_cast<size_t>(width) * height;
  const size_t uv_size = y_size / 4;
  i420_.resize(y_size + uv_size * 2);

  uint8_t* dst_y = i420_.data();
  uint8_t* dst_u = dst_y + y_size;
  uint8_t* dst_v = dst_u + uv_size;
  if (libyuv::NV12ToI420(nv12, width, nv12 + y_size, width, dst_y, width, dst_u, width / 2,
                         dst_v, width / 2, width, height) != 0) {
    return false;
  }

  if (force_keyframe) {
    encoder_->ForceIntraFrame(true);
  }

  SSourcePicture pic{};
  pic.iPicWidth = width;
  pic.iPicHeight = height;
  pic.iColorFormat = videoFormatI420;
  pic.iStride[0] = width;
  pic.iStride[1] = width / 2;
  pic.iStride[2] = width / 2;
  pic.pData[0] = dst_y;
  pic.pData[1] = dst_u;
  pic.pData[2] = dst_v;

  SFrameBSInfo info{};
  if (encoder_->EncodeFrame(&pic, &info) != cmResultSuccess ||
      info.eFrameType == videoFrameTypeSkip) {
    return false;
  }

  for (int i = 0; i < info.iLayerNum; ++i) {
    const SLayerBSInfo& layer = info.sLayerInfo[i];
    size_t layer_bytes = 0;
    for (int j = 0; j < layer.iNalCount; ++j) {
      layer_bytes += static_cast<size_t>(layer.pNalLengthInByte[j]);
    }
    if (layer_bytes > 0 && layer.pBsBuf) {
      const size_t prev = out_h264.size();
      out_h264.resize(prev + layer_bytes);
      std::memcpy(out_h264.data() + prev, layer.pBsBuf, layer_bytes);
    }
  }
  return !out_h264.empty();
}

RdVideoDecoder::~RdVideoDecoder() { Reset(); }

void RdVideoDecoder::Reset() {
  if (decoder_) {
    decoder_->Uninitialize();
    WelsDestroyDecoder(decoder_);
    decoder_ = nullptr;
  }
}

bool RdVideoDecoder::EnsureInitialized() {
  if (decoder_) return true;
  if (WelsCreateDecoder(&decoder_) != 0 || !decoder_) {
    decoder_ = nullptr;
    return false;
  }
  SDecodingParam dec_param{};
  dec_param.sVideoProperty.eVideoBsType = VIDEO_BITSTREAM_AVC;
  if (decoder_->Initialize(&dec_param) != cmResultSuccess) {
    WelsDestroyDecoder(decoder_);
    decoder_ = nullptr;
    return false;
  }
  return true;
}

bool RdVideoDecoder::DecodeToNv12(const uint8_t* h264, size_t len, int& out_width,
                                  int& out_height, std::vector<uint8_t>& out_nv12) {
  if (!h264 || len == 0 || !EnsureInitialized()) return false;

  uint8_t* dst_planes[3] = {nullptr, nullptr, nullptr};
  SBufferInfo buf_info{};
  const DECODING_STATE state = decoder_->DecodeFrameNoDelay(
      h264, static_cast<int>(len), dst_planes, &buf_info);
  if (state != dsErrorFree || buf_info.iBufferStatus != 1 || !dst_planes[0] ||
      !dst_planes[1] || !dst_planes[2]) {
    return false;
  }

  const int w = buf_info.UsrData.sSystemBuffer.iWidth;
  const int h = buf_info.UsrData.sSystemBuffer.iHeight;
  const int stride_y = buf_info.UsrData.sSystemBuffer.iStride[0];
  const int stride_uv = buf_info.UsrData.sSystemBuffer.iStride[1];
  if (w <= 0 || h <= 0 || (w % 2) != 0 || (h % 2) != 0) return false;

  const size_t y_size = static_cast<size_t>(w) * h;
  out_nv12.resize(y_size + y_size / 2);
  if (libyuv::I420ToNV12(dst_planes[0], stride_y, dst_planes[1], stride_uv,
                         dst_planes[2], stride_uv, out_nv12.data(), w,
                         out_nv12.data() + y_size, w, w, h) != 0) {
    return false;
  }
  out_width = w;
  out_height = h;
  return true;
}

}  // namespace crossdesk
