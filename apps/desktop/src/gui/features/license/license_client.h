#pragma once

#include <filesystem>
#include <string>

namespace crossdesk::license {

struct LicenseState {
  bool active = false;
  std::string key;
  std::string hwid;
  std::string session_token;
  std::string plan;
  std::string expires_at;
};

struct LicenseResult {
  bool ok = false;
  std::string error_code;
  std::string message;
  LicenseState state;
};

std::string GetMachineHwid();

LicenseState LoadStoredLicense(const std::filesystem::path& cache_dir);
bool SaveStoredLicense(const std::filesystem::path& cache_dir,
                       const LicenseState& state);
void ClearStoredLicense(const std::filesystem::path& cache_dir);

LicenseResult ActivateOnline(const std::string& key,
                             const std::string& app_version);
LicenseResult ValidateOnline(const LicenseState& current,
                             const std::string& app_version);
LicenseResult DeactivateOnline(const LicenseState& current,
                               const std::string& app_version);

bool ShouldRevokeOnError(const std::string& error_code);

}  // namespace crossdesk::license
