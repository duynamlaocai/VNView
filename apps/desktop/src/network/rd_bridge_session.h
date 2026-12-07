// language: C++, file: rd_bridge_session.h, target: Windows 11, MSVC
#ifndef CROSSDESK_NETWORK_RD_BRIDGE_SESSION_H_
#define CROSSDESK_NETWORK_RD_BRIDGE_SESSION_H_

#include <minirtc.h>

#include <cstddef>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

#include "rd_bridge_transport.h"
#include "rd_bridge_video.h"

namespace crossdesk {

class PeerEventHandler;

/// Bridges CrossDesk's PeerTransport/PeerEventHandler with RustDesk hbbs/hbbr transport.
class RdBridgeSession {
 public:
  RdBridgeSession() = default;
  ~RdBridgeSession();

  RdBridgeSession(const RdBridgeSession&) = delete;
  RdBridgeSession& operator=(const RdBridgeSession&) = delete;

  bool Start(const std::string& local_id, const std::string& hbbs_host,
             const std::string& hbbr_host, const std::string& key,
             MiniRtcPeerPtr* host_peer, PeerEventHandler* signal_handler);
  void Stop();

  void RegisterPeer(MiniRtcPeerPtr* peer, const std::string& remote_id, PeerEventHandler* handler);
  void UnregisterPeer(MiniRtcPeerPtr* peer);
  bool HasPeer(MiniRtcPeerPtr* peer) const;

  bool Connect(const std::string& remote_id, bool force_relay = false);
  bool Disconnect(const std::string& remote_id);

  int SendData(MiniRtcPeerPtr* peer, const char* data, size_t size, const char* stream,
               const char* id, size_t id_size, bool reliable);
  int SendAudio(MiniRtcPeerPtr* peer, const MiniRtcAudioFrame* frame, const char* stream,
                const char* id, size_t id_size);
  int SendVideo(MiniRtcPeerPtr* peer, const MiniRtcVideoFrame* frame, const char* stream,
                const char* id, size_t id_size);

 private:
  struct PeerRoute {
    std::string remote_id;
    PeerEventHandler* handler = nullptr;
    std::unique_ptr<RdVideoEncoder> encoder;
    std::unique_ptr<RdVideoDecoder> decoder;
    std::vector<uint8_t> nv12_scratch;
    std::vector<uint8_t> h264_scratch;
    std::vector<uint8_t> dec_nv12_scratch;
    uint64_t frame_counter = 0;
  };

  void HandleStatus(RdTransportStatus status, const std::string& peer_id,
                    const std::string& detail);
  void HandlePacket(const std::string& peer_id, RdTransportChannel channel,
                    const uint8_t* data, size_t len);

  mutable std::mutex mutex_;
  RdBridgeTransport transport_;
  MiniRtcPeerPtr* host_peer_ = nullptr;
  PeerEventHandler* signal_handler_ = nullptr;
  std::string local_id_;
  std::unordered_map<MiniRtcPeerPtr*, std::shared_ptr<PeerRoute>> by_peer_;
  std::unordered_map<std::string, std::shared_ptr<PeerRoute>> by_id_;
};

}  // namespace crossdesk

#endif  // CROSSDESK_NETWORK_RD_BRIDGE_SESSION_H_
