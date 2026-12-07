#include "gui/features/license/license_client.h"

#ifdef _WIN32
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <wincrypt.h>
#include <winhttp.h>
#endif

#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/rand.h>
#include <openssl/sha.h>

#include <algorithm>
#include <cctype>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <nlohmann/json.hpp>
#include <sstream>
#include <vector>

namespace crossdesk::license {
namespace {

constexpr uint8_t kXk[16] = {0x6B, 0x91, 0x3C, 0xE2, 0x57, 0x1A, 0x8F, 0x44,
                             0xC3, 0x29, 0x7E, 0xB5, 0x0D, 0x62, 0xA8, 0x1F};
constexpr uint8_t kEncHost[] = {0x1D, 0xF4, 0x49, 0xA7, 0x0A, 0x49, 0xBD, 0x72,
                                0xE8, 0x2F, 0x23, 0xB8, 0xF0, 0x99, 0x45, 0xD0};
constexpr uint8_t kEncPath[] = {0x41, 0xE0, 0x57, 0xAD, 0x49, 0x4A, 0xA1, 0x75,
                                0xFB, 0x2F, 0x7E, 0xAE, 0xAB, 0x9F, 0x59, 0xD1,
                                0xBB, 0x29, 0xD9, 0x44, 0xDE, 0x86, 0x47, 0x27,
                                0xAD, 0x45, 0x34, 0xF4, 0x5A, 0x1B};
constexpr uint8_t kEncHmac[] = {0x2A, 0xD4, 0x7E, 0x8A, 0x27, 0x6B, 0x97, 0x5E,
                                0xD3, 0x00, 0x4E, 0x94, 0xCF, 0xB3, 0x6E, 0xEA,
                                0xEC, 0x61, 0xC5, 0x02, 0xE9, 0xA0, 0x4A, 0x72};
constexpr uint8_t kEncAgent[] = {0x2A, 0xD4, 0x4B, 0xB0, 0x14, 0x47,
                                 0xBE, 0x7F, 0xFB, 0x36, 0x52, 0x88,
                                 0xE8, 0x9F, 0x52, 0xDB, 0xAA, 0x7E};

template <size_t N>
std::string Unxor(const uint8_t (&enc)[N]) {
  std::string out(N, '\0');
  for (size_t i = 0; i < N; ++i) {
    out[i] = static_cast<char>(enc[i] ^ kXk[i % sizeof(kXk)] ^
                               static_cast<uint8_t>((i * 11 + 5) & 0xFF));
  }
  return out;
}

std::string ToLowerHex(const uint8_t* data, size_t len) {
  static constexpr char kHex[] = "0123456789abcdef";
  std::string out;
  out.reserve(len * 2);
  for (size_t i = 0; i < len; ++i) {
    out.push_back(kHex[(data[i] >> 4) & 0x0F]);
    out.push_back(kHex[data[i] & 0x0F]);
  }
  return out;
}

std::string ToUpperHex(const uint8_t* data, size_t len) {
  static constexpr char kHex[] = "0123456789ABCDEF";
  std::string out;
  out.reserve(len * 2);
  for (size_t i = 0; i < len; ++i) {
    out.push_back(kHex[(data[i] >> 4) & 0x0F]);
    out.push_back(kHex[data[i] & 0x0F]);
  }
  return out;
}

std::string TrimUpper(const std::string& s) {
  size_t b = 0;
  while (b < s.size() && std::isspace(static_cast<unsigned char>(s[b]))) ++b;
  size_t e = s.size();
  while (e > b && std::isspace(static_cast<unsigned char>(s[e - 1]))) --e;
  std::string out = s.substr(b, e - b);
  for (char& ch : out) {
    ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch)));
  }
  return out;
}

std::string HmacSha256Hex(const std::string& key, const std::string& data) {
  uint8_t digest[EVP_MAX_MD_SIZE]{};
  unsigned int digest_len = 0;
  HMAC(EVP_sha256(), key.data(), static_cast<int>(key.size()),
       reinterpret_cast<const unsigned char*>(data.data()), data.size(), digest,
       &digest_len);
  return ToLowerHex(digest, digest_len);
}

std::string RandomNonceHex16() {
  uint8_t buf[8]{};
  RAND_bytes(buf, sizeof(buf));
  return ToLowerHex(buf, sizeof(buf));
}

std::string GetDeviceNameUtf8() {
#ifdef _WIN32
  wchar_t buf[MAX_COMPUTERNAME_LENGTH + 1]{};
  DWORD sz = MAX_COMPUTERNAME_LENGTH + 1;
  if (GetComputerNameW(buf, &sz) && sz > 0) {
    int n = WideCharToMultiByte(CP_UTF8, 0, buf, static_cast<int>(sz), nullptr,
                                0, nullptr, nullptr);
    if (n > 0) {
      std::string out(n, '\0');
      WideCharToMultiByte(CP_UTF8, 0, buf, static_cast<int>(sz), out.data(), n,
                          nullptr, nullptr);
      return out;
    }
  }
#endif
  return "Windows-PC";
}

std::wstring Utf8ToWide(const std::string& s) {
#ifdef _WIN32
  if (s.empty()) return {};
  int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()),
                              nullptr, 0);
  if (n <= 0) return {};
  std::wstring w(n, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()),
                      w.data(), n);
  return w;
#else
  return {};
#endif
}

std::string MapErrorMessage(const std::string& code,
                            const std::string& server_msg) {
  if (code == "DEVICE_LIMIT")
    return "Mã khóa đã đạt giới hạn thiết bị. Liên hệ Admin để reset.";
  if (code == "KEY_NOT_FOUND")
    return "Mã License Key không tồn tại trên hệ thống.";
  if (code == "KEY_BANNED")
    return "Mã License Key này đã bị Quản trị viên khóa.";
  if (code == "KEY_EXPIRED")
    return "Mã License Key này đã hết hạn sử dụng.";
  if (code == "DEVICE_MISMATCH")
    return "Mã máy không khớp với phiên kích hoạt trên hệ thống.";
  if (code == "INVALID_SESSION" || code == "INVALID_TOKEN")
    return "Phiên bản quyền không hợp lệ hoặc đã bị thu hồi từ xa.";
  if (code == "UNAUTHORIZED" || code == "INVALID_API_KEY")
    return "Xác thực với máy chủ bản quyền thất bại.";
  if (code == "RATE_LIMITED" || code == "TOO_MANY_REQUESTS")
    return "Gửi yêu cầu quá nhanh, vui lòng đợi vài giây rồi thử lại.";
  return server_msg.empty() ? ("Lỗi kích hoạt: " + code) : server_msg;
}

LicenseResult PostLicenseEndpoint(const std::string& action,
                                  const nlohmann::json& body_json,
                                  const std::string& app_version) {
  LicenseResult res;
#ifdef _WIN32
  const std::string host = Unxor(kEncHost);
  const std::string path = Unxor(kEncPath) + action;
  const std::string hmac_key = Unxor(kEncHmac);
  const std::string body = body_json.dump();

  const auto ts = std::to_string(
      std::chrono::duration_cast<std::chrono::seconds>(
          std::chrono::system_clock::now().time_since_epoch())
          .count());
  const std::string nonce = RandomNonceHex16();
  const std::string sign_data = action + "|" + ts + "|" + nonce + "|" + body;
  const std::string sig = HmacSha256Hex(hmac_key, sign_data);
  const std::string ua =
      Unxor(kEncAgent) + app_version + " (" + GetDeviceNameUtf8() + ")";

  HINTERNET session = WinHttpOpen(
      Utf8ToWide(ua).c_str(), WINHTTP_ACCESS_TYPE_DEFAULT_PROXY,
      WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
  if (!session) {
    res.error_code = "NETWORK_ERROR";
    res.message = "Không thể khởi tạo kết nối HTTPS.";
    return res;
  }

  WinHttpSetTimeouts(session, 8000, 8000, 9000, 9000);

  HINTERNET connect = WinHttpConnect(session, Utf8ToWide(host).c_str(),
                                     INTERNET_DEFAULT_HTTPS_PORT, 0);
  if (!connect) {
    WinHttpCloseHandle(session);
    res.error_code = "NETWORK_ERROR";
    res.message = "Không thể kết nối tới máy chủ bản quyền.";
    return res;
  }

  HINTERNET request = WinHttpOpenRequest(
      connect, L"POST", Utf8ToWide(path).c_str(), nullptr, WINHTTP_NO_REFERER,
      WINHTTP_DEFAULT_ACCEPT_TYPES, WINHTTP_FLAG_SECURE);
  if (!request) {
    WinHttpCloseHandle(connect);
    WinHttpCloseHandle(session);
    res.error_code = "NETWORK_ERROR";
    res.message = "Không thể tạo yêu cầu xác thực bản quyền.";
    return res;
  }

  std::ostringstream hdrs;
  hdrs << "Content-Type: application/json; charset=utf-8\r\n"
       << "Accept: application/json\r\n"
       << "X-Client-Timestamp: " << ts << "\r\n"
       << "X-Client-Nonce: " << nonce << "\r\n"
       << "X-Client-Sig: " << sig << "\r\n"
       << "X-Client-Version: " << app_version << "\r\n";
  const std::wstring whdrs = Utf8ToWide(hdrs.str());

  BOOL sent = WinHttpSendRequest(
      request, whdrs.c_str(), static_cast<DWORD>(whdrs.size()),
      const_cast<char*>(body.data()), static_cast<DWORD>(body.size()),
      static_cast<DWORD>(body.size()), 0);

  if (!sent || !WinHttpReceiveResponse(request, nullptr)) {
    WinHttpCloseHandle(request);
    WinHttpCloseHandle(connect);
    WinHttpCloseHandle(session);
    res.error_code = "NETWORK_ERROR";
    res.message = "Không thể gửi/nhận dữ liệu từ máy chủ bản quyền.";
    return res;
  }

  DWORD status_code = 0;
  DWORD status_sz = sizeof(status_code);
  WinHttpQueryHeaders(request,
                      WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                      WINHTTP_HEADER_NAME_BY_INDEX, &status_code, &status_sz,
                      WINHTTP_NO_HEADER_INDEX);

  std::string raw;
  DWORD avail = 0;
  while (WinHttpQueryDataAvailable(request, &avail) && avail > 0) {
    std::string chunk(avail, '\0');
    DWORD read = 0;
    if (WinHttpReadData(request, chunk.data(), avail, &read) && read > 0) {
      raw.append(chunk.data(), read);
    } else {
      break;
    }
  }

  WinHttpCloseHandle(request);
  WinHttpCloseHandle(connect);
  WinHttpCloseHandle(session);

  try {
    auto j = nlohmann::json::parse(raw);
    const bool ok = j.value("success", false);
    std::string err = j.value("error", std::string{});
    if (err.empty() && status_code == 401) err = "UNAUTHORIZED";
    else if (err.empty() && status_code == 403) err = "FORBIDDEN";
    else if (err.empty() && status_code == 429) err = "RATE_LIMITED";

    const std::string server_msg = j.value("message", std::string{});
    if (ok) {
      res.ok = true;
      res.state.active = true;
      res.state.session_token = j.value("session_token", std::string{});
      res.state.plan = j.value("plan", std::string{});
      res.state.expires_at = j.value("expires_at", std::string{});
      res.message = server_msg.empty() ? "Kích hoạt bản quyền thành công!" : server_msg;
    } else {
      res.ok = false;
      res.error_code = err.empty() ? "UNKNOWN" : err;
      res.message = MapErrorMessage(res.error_code, server_msg);
    }
  } catch (...) {
    res.ok = false;
    res.error_code = "INVALID_RESPONSE";
    res.message = "Phản hồi từ máy chủ bản quyền không hợp lệ.";
  }
#endif
  return res;
}

std::string ComputeStorageSig(const LicenseState& s) {
  const std::string key = Unxor(kEncHmac) + "|STORAGE_V1";
  const std::string msg =
      s.hwid + "|" + s.key + "|" + s.session_token + "|" + s.plan + "|" +
      s.expires_at;
  return HmacSha256Hex(key, msg);
}

std::filesystem::path LicenseFilePath(const std::filesystem::path& cache_dir) {
  return cache_dir / "license.dat";
}

}  // namespace

std::string GetMachineHwid() {
  std::string raw_parts;
#ifdef _WIN32
  HKEY hkey = nullptr;
  if (RegOpenKeyExW(HKEY_LOCAL_MACHINE,
                    L"SOFTWARE\\Microsoft\\Cryptography", 0,
                    KEY_READ | KEY_WOW64_64KEY, &hkey) == ERROR_SUCCESS) {
    wchar_t buf[128]{};
    DWORD sz = sizeof(buf);
    if (RegQueryValueExW(hkey, L"MachineGuid", nullptr, nullptr,
                         reinterpret_cast<LPBYTE>(buf), &sz) == ERROR_SUCCESS) {
      std::wstring ws(buf);
      for (wchar_t ch : ws) raw_parts.push_back(static_cast<char>(ch & 0x7F));
    }
    RegCloseKey(hkey);
  }
  DWORD serial = 0;
  if (GetVolumeInformationW(L"C:\\", nullptr, 0, &serial, nullptr, nullptr,
                            nullptr, 0)) {
    raw_parts += "|" + std::to_string(serial);
  }
#endif
  if (raw_parts.empty()) raw_parts = "FALLBACK_MACHINE";
  raw_parts += "|DN_DULTRAVIEW_HWID";
  uint8_t hash[SHA256_DIGEST_LENGTH]{};
  SHA256(reinterpret_cast<const unsigned char*>(raw_parts.data()),
         raw_parts.size(), hash);
  return "DN-" + ToUpperHex(hash, 8);
}

LicenseState LoadStoredLicense(const std::filesystem::path& cache_dir) {
  LicenseState empty;
  empty.hwid = GetMachineHwid();
#ifdef _WIN32
  const auto path = LicenseFilePath(cache_dir);
  std::ifstream ifs(path, std::ios::binary);
  if (!ifs) return empty;
  std::vector<uint8_t> enc((std::istreambuf_iterator<char>(ifs)),
                           std::istreambuf_iterator<char>());
  if (enc.empty()) return empty;

  DATA_BLOB in_blob{};
  in_blob.pbData = enc.data();
  in_blob.cbData = static_cast<DWORD>(enc.size());
  std::string entropy_str = empty.hwid + "|" + Unxor(kEncHmac);
  DATA_BLOB entropy_blob{};
  entropy_blob.pbData = reinterpret_cast<BYTE*>(entropy_str.data());
  entropy_blob.cbData = static_cast<DWORD>(entropy_str.size());
  DATA_BLOB out_blob{};
  if (!CryptUnprotectData(&in_blob, nullptr, &entropy_blob, nullptr, nullptr, 0,
                          &out_blob)) {
    return empty;
  }
  std::string plain(reinterpret_cast<const char*>(out_blob.pbData),
                    out_blob.cbData);
  LocalFree(out_blob.pbData);

  try {
    auto j = nlohmann::json::parse(plain);
    LicenseState s;
    s.hwid = j.value("hwid", std::string{});
    s.key = j.value("key", std::string{});
    s.session_token = j.value("session_token", std::string{});
    s.plan = j.value("plan", std::string{});
    s.expires_at = j.value("expires_at", std::string{});
    const std::string sig = j.value("sig", std::string{});
    if (s.hwid == empty.hwid && !s.key.empty() && sig == ComputeStorageSig(s)) {
      s.active = true;
      return s;
    }
  } catch (...) {
  }
#endif
  return empty;
}

bool SaveStoredLicense(const std::filesystem::path& cache_dir,
                       const LicenseState& state) {
#ifdef _WIN32
  std::error_code ec;
  std::filesystem::create_directories(cache_dir, ec);
  nlohmann::json j = {{"hwid", state.hwid},
                      {"key", state.key},
                      {"session_token", state.session_token},
                      {"plan", state.plan},
                      {"expires_at", state.expires_at},
                      {"sig", ComputeStorageSig(state)}};
  const std::string plain = j.dump();

  DATA_BLOB in_blob{};
  in_blob.pbData = reinterpret_cast<BYTE*>(const_cast<char*>(plain.data()));
  in_blob.cbData = static_cast<DWORD>(plain.size());
  std::string entropy_str = state.hwid + "|" + Unxor(kEncHmac);
  DATA_BLOB entropy_blob{};
  entropy_blob.pbData = reinterpret_cast<BYTE*>(entropy_str.data());
  entropy_blob.cbData = static_cast<DWORD>(entropy_str.size());
  DATA_BLOB out_blob{};
  if (!CryptProtectData(&in_blob, L"VNViewLicense", &entropy_blob, nullptr,
                        nullptr, CRYPTPROTECT_UI_FORBIDDEN, &out_blob)) {
    return false;
  }
  const auto path = LicenseFilePath(cache_dir);
  std::ofstream ofs(path, std::ios::binary | std::ios::trunc);
  bool ok = false;
  if (ofs) {
    ofs.write(reinterpret_cast<const char*>(out_blob.pbData), out_blob.cbData);
    ok = ofs.good();
  }
  LocalFree(out_blob.pbData);
  return ok;
#else
  return false;
#endif
}

void ClearStoredLicense(const std::filesystem::path& cache_dir) {
  std::error_code ec;
  std::filesystem::remove(LicenseFilePath(cache_dir), ec);
}

LicenseResult ActivateOnline(const std::string& key,
                             const std::string& app_version) {
  const std::string k = TrimUpper(key);
  if (k.empty()) {
    return {false, "EMPTY_KEY", "Vui lòng nhập License Key.", {}};
  }
  const std::string hwid = GetMachineHwid();
  nlohmann::json body = {{"key", k},
                         {"device_id", hwid},
                         {"device_name", GetDeviceNameUtf8()},
                         {"app_version", app_version}};
  LicenseResult res = PostLicenseEndpoint("activate", body, app_version);
  if (res.ok) {
    res.state.key = k;
    res.state.hwid = hwid;
  }
  return res;
}

LicenseResult ValidateOnline(const LicenseState& current,
                             const std::string& app_version) {
  if (current.key.empty()) {
    return {false, "EMPTY_KEY", "Chưa có License Key.", {}};
  }
  const std::string hwid = GetMachineHwid();
  nlohmann::json body = {{"key", TrimUpper(current.key)},
                         {"device_id", hwid},
                         {"session_token", current.session_token},
                         {"app_version", app_version}};
  LicenseResult res = PostLicenseEndpoint("validate", body, app_version);
  if (res.ok) {
    res.state.key = TrimUpper(current.key);
    res.state.hwid = hwid;
    if (res.state.session_token.empty())
      res.state.session_token = current.session_token;
  }
  return res;
}

LicenseResult DeactivateOnline(const LicenseState& current,
                               const std::string& app_version) {
  if (current.key.empty()) {
    return {true, "", "Đã xóa bản quyền.", {}};
  }
  const std::string hwid = GetMachineHwid();
  nlohmann::json body = {{"key", TrimUpper(current.key)},
                         {"device_id", hwid},
                         {"session_token", current.session_token}};
  return PostLicenseEndpoint("deactivate", body, app_version);
}

bool ShouldRevokeOnError(const std::string& error_code) {
  return error_code == "KEY_NOT_FOUND" || error_code == "KEY_BANNED" ||
         error_code == "KEY_EXPIRED" || error_code == "DEVICE_MISMATCH" ||
         error_code == "INVALID_SESSION" || error_code == "INVALID_TOKEN";
}

}  // namespace crossdesk::license
