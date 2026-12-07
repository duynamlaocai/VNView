// language: C++, file: rd_bridge_transport.cpp, target: Windows 11, MSVC
#include "rd_bridge_transport.h"

#include "rustdesk_bridge.h"

namespace crossdesk {

RdBridgeTransport::~RdBridgeTransport() { Stop(); }

bool RdBridgeTransport::Start(const std::string& local_id, const std::string& rendezvous_host,
                              const std::string& relay_host, const std::string& key,
                              StatusCallback on_status, PacketCallback on_packet) {
  Stop();
  std::lock_guard<std::mutex> lock(mutex_);
  on_status_ = std::move(on_status);
  on_packet_ = std::move(on_packet);

  RdBridgeConfig cfg{};
  cfg.local_id = local_id.c_str();
  cfg.rendezvous_host = rendezvous_host.c_str();
  cfg.relay_host = relay_host.empty() ? nullptr : relay_host.c_str();
  cfg.key = key.empty() ? nullptr : key.c_str();
  cfg.on_status = &RdBridgeTransport::OnBridgeStatus;
  cfg.on_packet = &RdBridgeTransport::OnBridgePacket;
  cfg.user_data = this;

  handle_ = rd_bridge_create(&cfg);
  if (!handle_) return false;
  if (rd_bridge_start(handle_) != 0) {
    rd_bridge_destroy(handle_);
    handle_ = nullptr;
    return false;
  }
  return true;
}

void RdBridgeTransport::Stop() {
  RdBridgeHandle* to_destroy = nullptr;
  {
    std::lock_guard<std::mutex> lock(mutex_);
    to_destroy = handle_;
    handle_ = nullptr;
    on_status_ = nullptr;
    on_packet_ = nullptr;
  }
  if (to_destroy) {
    rd_bridge_destroy(to_destroy);
  }
}

bool RdBridgeTransport::Connect(const std::string& target_id, bool force_relay) {
  std::lock_guard<std::mutex> lock(mutex_);
  if (!handle_ || target_id.empty()) return false;
  return rd_bridge_connect(handle_, target_id.c_str(), force_relay ? 1 : 0) == 0;
}

bool RdBridgeTransport::DisconnectPeer(const std::string& target_id) {
  std::lock_guard<std::mutex> lock(mutex_);
  if (!handle_ || target_id.empty()) return false;
  return rd_bridge_disconnect_peer(handle_, target_id.c_str()) == 0;
}

bool RdBridgeTransport::SendPacket(const std::string& target_id, RdTransportChannel channel,
                                   const uint8_t* data, size_t len) {
  std::lock_guard<std::mutex> lock(mutex_);
  if (!handle_ || target_id.empty()) return false;
  return rd_bridge_send_packet(handle_, target_id.c_str(), static_cast<int>(channel), data, len) == 0;
}

bool RdBridgeTransport::IsStarted() const {
  std::lock_guard<std::mutex> lock(mutex_);
  return handle_ != nullptr;
}

void RdBridgeTransport::OnBridgeStatus(void* user_data, int status, const char* peer_id,
                                       const char* detail) {
  auto* self = static_cast<RdBridgeTransport*>(user_data);
  if (!self) return;
  StatusCallback cb;
  {
    std::lock_guard<std::mutex> lock(self->mutex_);
    cb = self->on_status_;
  }
  if (cb) {
    cb(static_cast<RdTransportStatus>(status), peer_id ? peer_id : "", detail ? detail : "");
  }
}

void RdBridgeTransport::OnBridgePacket(void* user_data, const char* peer_id, int channel,
                                       const uint8_t* data, size_t len) {
  auto* self = static_cast<RdBridgeTransport*>(user_data);
  if (!self) return;
  PacketCallback cb;
  {
    std::lock_guard<std::mutex> lock(self->mutex_);
    cb = self->on_packet_;
  }
  if (cb) {
    cb(peer_id ? peer_id : "", static_cast<RdTransportChannel>(channel), data, len);
  }
}

}  // namespace crossdesk
