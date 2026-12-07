// language: C++, file: rd_bridge_session.cpp, target: Windows 11, MSVC
#include "rd_bridge_session.h"

#include <cstring>

#include "runtime/peer_event_handler.h"

namespace crossdesk {
namespace {

void AppendU16Le(std::vector<uint8_t>& out, uint16_t v) {
  out.push_back(static_cast<uint8_t>(v & 0xFF));
  out.push_back(static_cast<uint8_t>((v >> 8) & 0xFF));
}

void AppendU64Le(std::vector<uint8_t>& out, uint64_t v) {
  for (int i = 0; i < 8; ++i) {
    out.push_back(static_cast<uint8_t>((v >> (8 * i)) & 0xFF));
  }
}

uint16_t ReadU16Le(const uint8_t* p) {
  return static_cast<uint16_t>(p[0]) | (static_cast<uint16_t>(p[1]) << 8);
}

uint64_t ReadU64Le(const uint8_t* p) {
  uint64_t v = 0;
  for (int i = 0; i < 8; ++i) {
    v |= (static_cast<uint64_t>(p[i]) << (8 * i));
  }
  return v;
}

}  // namespace

RdBridgeSession::~RdBridgeSession() { Stop(); }

bool RdBridgeSession::Start(const std::string& local_id, const std::string& hbbs_host,
                            const std::string& hbbr_host, const std::string& key,
                            MiniRtcPeerPtr* host_peer, PeerEventHandler* signal_handler) {
  Stop();
  {
    std::lock_guard<std::mutex> lock(mutex_);
    local_id_ = local_id;
    host_peer_ = host_peer;
    signal_handler_ = signal_handler;
  }
  return transport_.Start(
      local_id, hbbs_host, hbbr_host, key,
      [this](RdTransportStatus st, const std::string& pid, const std::string& detail) {
        HandleStatus(st, pid, detail);
      },
      [this](const std::string& pid, RdTransportChannel ch, const uint8_t* data, size_t len) {
        HandlePacket(pid, ch, data, len);
      });
}

void RdBridgeSession::Stop() {
  transport_.Stop();
  std::lock_guard<std::mutex> lock(mutex_);
  by_peer_.clear();
  by_id_.clear();
  host_peer_ = nullptr;
  signal_handler_ = nullptr;
}

void RdBridgeSession::RegisterPeer(MiniRtcPeerPtr* peer, const std::string& remote_id,
                                   PeerEventHandler* handler) {
  if (!peer || remote_id.empty()) return;
  std::lock_guard<std::mutex> lock(mutex_);
  auto route = std::make_shared<PeerRoute>();
  route->remote_id = remote_id;
  route->handler = handler;
  route->encoder = std::make_unique<RdVideoEncoder>();
  route->decoder = std::make_unique<RdVideoDecoder>();
  by_peer_[peer] = route;
  by_id_[remote_id] = route;
}

void RdBridgeSession::UnregisterPeer(MiniRtcPeerPtr* peer) {
  std::lock_guard<std::mutex> lock(mutex_);
  auto it = by_peer_.find(peer);
  if (it != by_peer_.end()) {
    by_id_.erase(it->second->remote_id);
    by_peer_.erase(it);
  }
}

bool RdBridgeSession::HasPeer(MiniRtcPeerPtr* peer) const {
  std::lock_guard<std::mutex> lock(mutex_);
  return (host_peer_ && peer == host_peer_) || by_peer_.find(peer) != by_peer_.end();
}

bool RdBridgeSession::Connect(const std::string& remote_id, bool force_relay) {
  return transport_.Connect(remote_id, force_relay);
}

bool RdBridgeSession::Disconnect(const std::string& remote_id) {
  return transport_.DisconnectPeer(remote_id);
}

int RdBridgeSession::SendData(MiniRtcPeerPtr* peer, const char* data, size_t size,
                              const char* stream, const char* id, size_t id_size, bool reliable) {
  std::string target_id;
  {
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = by_peer_.find(peer);
    if (it != by_peer_.end()) {
      target_id = it->second->remote_id;
    } else if (id && id_size > 0) {
      target_id.assign(id, id_size);
    }
  }
  if (target_id.empty() || !data || size == 0) return -1;

  const std::string sname = stream ? stream : "";
  std::vector<uint8_t> pkt;
  pkt.reserve(2 + sname.size() + size);
  AppendU16Le(pkt, static_cast<uint16_t>(sname.size()));
  pkt.insert(pkt.end(), sname.begin(), sname.end());
  pkt.insert(pkt.end(), reinterpret_cast<const uint8_t*>(data),
             reinterpret_cast<const uint8_t*>(data) + size);

  return transport_.SendPacket(
             target_id,
             reliable ? RdTransportChannel::ReliableData : RdTransportChannel::Data,
             pkt.data(), pkt.size())
             ? 0
             : -1;
}

int RdBridgeSession::SendAudio(MiniRtcPeerPtr* peer, const MiniRtcAudioFrame* frame,
                               const char* stream, const char* id, size_t id_size) {
  if (!frame || !frame->data || frame->size == 0) return -1;
  std::string target_id;
  {
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = by_peer_.find(peer);
    if (it != by_peer_.end()) {
      target_id = it->second->remote_id;
    } else if (id && id_size > 0) {
      target_id.assign(id, id_size);
    }
  }
  if (target_id.empty()) return -1;

  const std::string sname = stream ? stream : "";
  std::vector<uint8_t> pkt;
  pkt.reserve(2 + sname.size() + frame->size);
  AppendU16Le(pkt, static_cast<uint16_t>(sname.size()));
  pkt.insert(pkt.end(), sname.begin(), sname.end());
  pkt.insert(pkt.end(), reinterpret_cast<const uint8_t*>(frame->data),
             reinterpret_cast<const uint8_t*>(frame->data) + frame->size);

  return transport_.SendPacket(target_id, RdTransportChannel::Audio, pkt.data(), pkt.size())
             ? 0
             : -1;
}

int RdBridgeSession::SendVideo(MiniRtcPeerPtr* peer, const MiniRtcVideoFrame* frame,
                               const char* stream, const char* id, size_t id_size) {
  if (!frame) return -1;
  std::shared_ptr<PeerRoute> route;
  std::string target_id;
  {
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = by_peer_.find(peer);
    if (it != by_peer_.end()) {
      route = it->second;
      target_id = route->remote_id;
    } else if (id && id_size > 0) {
      target_id.assign(id, id_size);
      auto it2 = by_id_.find(target_id);
      if (it2 != by_id_.end()) route = it2->second;
    }
  }
  if (!route || target_id.empty() || !route->encoder) return -1;

  const auto* native = frame->native_frame;
  const int width = native ? native->width : static_cast<int>(frame->width);
  const int height = native ? native->height : static_cast<int>(frame->height);
  if (width <= 0 || height <= 0 || (width % 2) != 0 || (height % 2) != 0) return -1;

  const size_t nv12_bytes = static_cast<size_t>(width) * height * 3 / 2;
  const uint8_t* nv12_ptr = reinterpret_cast<const uint8_t*>(frame->data);
  if (native && native->owner && native->copy_to_nv12) {
    route->nv12_scratch.resize(nv12_bytes);
    if (native->copy_to_nv12(native->owner, route->nv12_scratch.data(), nv12_bytes) != 0) {
      return -1;
    }
    nv12_ptr = route->nv12_scratch.data();
  } else if (!nv12_ptr || frame->size < nv12_bytes) {
    return -1;
  }

  const bool force_idr = (route->frame_counter % 120) == 0;
  ++route->frame_counter;
  if (!route->encoder->EncodeNv12(nv12_ptr, width, height, 4000000, 60, force_idr,
                                  route->h264_scratch)) {
    return 0;
  }

  const std::string sname = stream ? stream : "";
  std::vector<uint8_t> pkt;
  pkt.reserve(2 + sname.size() + 12 + route->h264_scratch.size());
  AppendU16Le(pkt, static_cast<uint16_t>(sname.size()));
  pkt.insert(pkt.end(), sname.begin(), sname.end());
  AppendU16Le(pkt, static_cast<uint16_t>(width));
  AppendU16Le(pkt, static_cast<uint16_t>(height));
  AppendU64Le(pkt, static_cast<uint64_t>(frame->captured_timestamp));
  pkt.insert(pkt.end(), route->h264_scratch.begin(), route->h264_scratch.end());

  return transport_.SendPacket(target_id, RdTransportChannel::Video, pkt.data(), pkt.size())
             ? 0
             : -1;
}

void RdBridgeSession::HandleStatus(RdTransportStatus status, const std::string& peer_id,
                                   const std::string&) {
  PeerEventHandler* sig_handler = nullptr;
  std::shared_ptr<PeerRoute> route;
  std::string local_id_copy;
  {
    std::lock_guard<std::mutex> lock(mutex_);
    sig_handler = signal_handler_;
    local_id_copy = local_id_;
    auto it = by_id_.find(peer_id);
    if (it != by_id_.end()) {
      route = it->second;
    } else if ((status == RdTransportStatus::PeerConnectedP2p ||
                status == RdTransportStatus::PeerConnectedRelay) &&
               signal_handler_ && !peer_id.empty()) {
      route = std::make_shared<PeerRoute>();
      route->remote_id = peer_id;
      route->handler = signal_handler_;
      route->encoder = std::make_unique<RdVideoEncoder>();
      route->decoder = std::make_unique<RdVideoDecoder>();
      by_id_[peer_id] = route;
    }
  }

  switch (status) {
    case RdTransportStatus::SignalConnecting:
      if (sig_handler) {
        PeerEventHandler::OnSignalStatus(MiniRtcSignalConnecting, local_id_copy.data(),
                                         local_id_copy.size(), sig_handler);
      }
      break;
    case RdTransportStatus::SignalConnected:
      if (sig_handler) {
        PeerEventHandler::OnSignalStatus(MiniRtcSignalConnected, local_id_copy.data(),
                                         local_id_copy.size(), sig_handler);
      }
      break;
    case RdTransportStatus::PeerConnecting:
      if (route && route->handler) {
        PeerEventHandler::OnConnectionStatus(MiniRtcConnectionConnecting, peer_id.data(),
                                             peer_id.size(), route->handler);
      }
      break;
    case RdTransportStatus::PeerConnectedP2p:
    case RdTransportStatus::PeerConnectedRelay:
      if (route && route->handler) {
        PeerEventHandler::OnConnectionStatus(MiniRtcConnectionConnected, peer_id.data(),
                                             peer_id.size(), route->handler);
      }
      break;
    case RdTransportStatus::Disconnected:
      if (route && route->handler) {
        PeerEventHandler::OnConnectionStatus(MiniRtcConnectionDisconnected, peer_id.data(),
                                             peer_id.size(), route->handler);
      }
      break;
    case RdTransportStatus::Failed:
      if (route && route->handler) {
        PeerEventHandler::OnConnectionStatus(MiniRtcConnectionFailed, peer_id.data(),
                                             peer_id.size(), route->handler);
      } else if (sig_handler) {
        PeerEventHandler::OnSignalStatus(MiniRtcSignalFailed, local_id_copy.data(),
                                         local_id_copy.size(), sig_handler);
      }
      break;
  }
}

void RdBridgeSession::HandlePacket(const std::string& peer_id, RdTransportChannel channel,
                                   const uint8_t* data, size_t len) {
  if (!data || len < 2) return;
  std::shared_ptr<PeerRoute> route;
  {
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = by_id_.find(peer_id);
    if (it != by_id_.end()) route = it->second;
  }
  if (!route || !route->handler) return;

  const uint16_t slen = ReadU16Le(data);
  if (len < static_cast<size_t>(2 + slen)) return;
  const std::string sname(reinterpret_cast<const char*>(data + 2), slen);
  const uint8_t* payload = data + 2 + slen;
  const size_t payload_len = len - 2 - slen;

  if (channel == RdTransportChannel::Data || channel == RdTransportChannel::ReliableData) {
    PeerEventHandler::OnReceiveDataBuffer(
        reinterpret_cast<const char*>(payload), payload_len,
        peer_id.data(), peer_id.size(), sname.data(), sname.size(), route->handler);
  } else if (channel == RdTransportChannel::Audio) {
    PeerEventHandler::OnReceiveAudioBuffer(
        reinterpret_cast<const char*>(payload), payload_len,
        peer_id.data(), peer_id.size(), sname.data(), sname.size(), route->handler);
  } else if (channel == RdTransportChannel::Video && payload_len > 12 && route->decoder) {
    const uint64_t ts = ReadU64Le(payload + 4);
    int w = 0;
    int h = 0;
    if (route->decoder->DecodeToNv12(payload + 12, payload_len - 12, w, h,
                                     route->dec_nv12_scratch)) {
      MiniRtcVideoFrame vf{};
      vf.data = reinterpret_cast<const char*>(route->dec_nv12_scratch.data());
      vf.size = route->dec_nv12_scratch.size();
      vf.width = static_cast<uint32_t>(w);
      vf.height = static_cast<uint32_t>(h);
      vf.captured_timestamp = ts;
      PeerEventHandler::OnReceiveVideoBuffer(
          &vf, peer_id.data(), peer_id.size(), sname.data(), sname.size(), route->handler);
    }
  }
}

}  // namespace crossdesk
