// language: C++, file: rd_bridge_transport.h, target: Windows 11, MSVC
#ifndef CROSSDESK_NETWORK_RD_BRIDGE_TRANSPORT_H_
#define CROSSDESK_NETWORK_RD_BRIDGE_TRANSPORT_H_

#include <cstddef>
#include <cstdint>
#include <functional>
#include <mutex>
#include <string>

struct RdBridgeHandle;

namespace crossdesk {

enum class RdTransportStatus {
  Disconnected = 0,
  SignalConnecting = 1,
  SignalConnected = 2,
  PeerConnecting = 3,
  PeerConnectedP2p = 4,
  PeerConnectedRelay = 5,
  Failed = 6,
};

enum class RdTransportChannel {
  Video = 0,
  Audio = 1,
  Data = 2,
  ReliableData = 3,
};

/// Thread-safe C++ wrapper around rustdesk_bridge C ABI (hbbs/hbbr + P2P).
class RdBridgeTransport {
 public:
  using StatusCallback = std::function<void(RdTransportStatus status, const std::string& peer_id,
                                            const std::string& detail)>;
  using PacketCallback = std::function<void(const std::string& peer_id, RdTransportChannel channel,
                                            const uint8_t* data, size_t len)>;

  RdBridgeTransport() = default;
  ~RdBridgeTransport();

  RdBridgeTransport(const RdBridgeTransport&) = delete;
  RdBridgeTransport& operator=(const RdBridgeTransport&) = delete;

  bool Start(const std::string& local_id, const std::string& rendezvous_host,
             const std::string& relay_host, const std::string& key,
             StatusCallback on_status, PacketCallback on_packet);
  void Stop();

  bool Connect(const std::string& target_id, bool force_relay = false);
  bool DisconnectPeer(const std::string& target_id);
  bool SendPacket(const std::string& target_id, RdTransportChannel channel,
                  const uint8_t* data, size_t len);

  bool IsStarted() const;

 private:
  static void OnBridgeStatus(void* user_data, int status, const char* peer_id, const char* detail);
  static void OnBridgePacket(void* user_data, const char* peer_id, int channel,
                             const uint8_t* data, size_t len);

  mutable std::mutex mutex_;
  RdBridgeHandle* handle_ = nullptr;
  StatusCallback on_status_;
  PacketCallback on_packet_;
};

}  // namespace crossdesk

#endif  // CROSSDESK_NETWORK_RD_BRIDGE_TRANSPORT_H_
