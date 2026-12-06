#include "flutter_window.h"

#include <commdlg.h>
#include <shlobj.h>

#include <chrono>
#include <filesystem>
#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"

namespace {

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) return "";
  int size = WideCharToMultiByte(CP_UTF8, 0, wide.c_str(),
                                 static_cast<int>(wide.size()), nullptr, 0,
                                 nullptr, nullptr);
  std::string utf8(size, '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide.c_str(), static_cast<int>(wide.size()),
                      utf8.data(), size, nullptr, nullptr);
  return utf8;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetupWindowChannel();
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::SetupWindowChannel() {
  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "anitube/window",
          &flutter::StandardMethodCodec::GetInstance());

  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const auto& method = call.method_name();
        const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments());

        if (method == "setFullscreen") {
          bool fullscreen = false;
          if (args) {
            auto it = args->find(flutter::EncodableValue("fullscreen"));
            if (it != args->end() && std::holds_alternative<bool>(it->second)) {
              fullscreen = std::get<bool>(it->second);
            }
          }
          SetFullscreen(fullscreen);
          result->Success();
          return;
        }

        if (method == "setPreventSleep") {
          bool prevent = false;
          if (args) {
            auto it = args->find(flutter::EncodableValue("prevent"));
            if (it != args->end() && std::holds_alternative<bool>(it->second)) {
              prevent = std::get<bool>(it->second);
            }
          }
          SetPreventSleep(prevent);
          result->Success();
          return;
        }

        if (method == "pickImageFile") {
          std::string path = PickAndCopyAvatarImage();
          if (path.empty()) {
            result->Success(flutter::EncodableValue());
          } else {
            result->Success(flutter::EncodableValue(path));
          }
          return;
        }

        if (method == "pickBookmarkFile") {
          std::string path = PickBookmarkFile();
          if (path.empty()) {
            result->Success(flutter::EncodableValue());
          } else {
            result->Success(flutter::EncodableValue(path));
          }
          return;
        }

        result->NotImplemented();
      });
}

void FlutterWindow::SetFullscreen(bool fullscreen) {
  HWND hwnd = GetHandle();
  if (!hwnd || is_fullscreen_ == fullscreen) return;

  if (fullscreen) {
    saved_style_ = GetWindowLongPtr(hwnd, GWL_STYLE);
    saved_ex_style_ = GetWindowLongPtr(hwnd, GWL_EXSTYLE);
    saved_placement_.length = sizeof(WINDOWPLACEMENT);
    GetWindowPlacement(hwnd, &saved_placement_);

    MONITORINFO mi{sizeof(MONITORINFO)};
    if (GetMonitorInfo(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &mi)) {
      LONG_PTR borderless_style =
          saved_style_ & ~(WS_CAPTION | WS_THICKFRAME | WS_MINIMIZEBOX |
                           WS_MAXIMIZEBOX | WS_SYSMENU);
      SetWindowLongPtr(hwnd, GWL_STYLE, borderless_style | WS_POPUP);
      SetWindowPos(
          hwnd, HWND_TOP, mi.rcMonitor.left, mi.rcMonitor.top,
          mi.rcMonitor.right - mi.rcMonitor.left,
          mi.rcMonitor.bottom - mi.rcMonitor.top,
          SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
      is_fullscreen_ = true;
    }
  } else {
    SetWindowLongPtr(hwnd, GWL_STYLE, saved_style_);
    SetWindowLongPtr(hwnd, GWL_EXSTYLE, saved_ex_style_);
    SetWindowPlacement(hwnd, &saved_placement_);
    SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER |
                     SWP_FRAMECHANGED);
    is_fullscreen_ = false;
  }
}

void FlutterWindow::SetPreventSleep(bool prevent) {
  if (prevent) {
    SetThreadExecutionState(ES_CONTINUOUS | ES_DISPLAY_REQUIRED |
                            ES_SYSTEM_REQUIRED);
  } else {
    SetThreadExecutionState(ES_CONTINUOUS);
  }
}

std::string FlutterWindow::PickAndCopyAvatarImage() {
  wchar_t file_buf[MAX_PATH] = {0};
  OPENFILENAMEW ofn{};
  ofn.lStructSize = sizeof(OPENFILENAMEW);
  ofn.hwndOwner = GetHandle();
  ofn.lpstrFilter =
      L"Image Files (*.png;*.jpg;*.jpeg;*.webp;*.bmp)\0*.png;*.jpg;*.jpeg;*.webp;*.bmp\0All Files\0*.*\0";
  ofn.lpstrFile = file_buf;
  ofn.nMaxFile = MAX_PATH;
  ofn.Flags = OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR;

  if (!GetOpenFileNameW(&ofn)) {
    return "";
  }

  try {
    std::filesystem::path src(file_buf);
    PWSTR local_appdata = nullptr;
    std::filesystem::path base_dir;
    if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr,
                                       &local_appdata)) &&
        local_appdata != nullptr) {
      base_dir = std::filesystem::path(local_appdata) / L"AniTube" / L"avatars";
      CoTaskMemFree(local_appdata);
    } else {
      base_dir = std::filesystem::temp_directory_path() / L"AniTube" / L"avatars";
    }
    std::filesystem::create_directories(base_dir);

    auto ts = std::chrono::duration_cast<std::chrono::milliseconds>(
                  std::chrono::system_clock::now().time_since_epoch())
                  .count();
    std::wstring ext = src.has_extension() ? src.extension().wstring() : L".png";
    std::filesystem::path dest =
        base_dir / (L"avatar_" + std::to_wstring(ts) + ext);

    std::filesystem::copy_file(
        src, dest, std::filesystem::copy_options::overwrite_existing);
    return WideToUtf8(dest.wstring());
  } catch (...) {
    return "";
  }
}

std::string FlutterWindow::PickBookmarkFile() {
  wchar_t file_buf[MAX_PATH] = {0};
  OPENFILENAMEW ofn{};
  ofn.lStructSize = sizeof(OPENFILENAMEW);
  ofn.hwndOwner = GetHandle();
  ofn.lpstrFilter =
      L"Bookmark Files (*.html;*.htm;*.xml;*.json;*.txt)\0*.html;*.htm;*.xml;*.json;*.txt\0All Files\0*.*\0";
  ofn.lpstrFile = file_buf;
  ofn.nMaxFile = MAX_PATH;
  ofn.Flags = OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR;

  if (!GetOpenFileNameW(&ofn)) {
    return "";
  }
  return WideToUtf8(std::wstring(file_buf));
}

void FlutterWindow::OnDestroy() {
  SetPreventSleep(false);
  if (is_fullscreen_) {
    SetFullscreen(false);
  }
  window_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
