#include "flutter_window.h"

#include <windows.h>

#include <shobjidl.h>
#include <mmsystem.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <mferror.h>

#include <atomic>
#include <cstring>
#include <fstream>
#include <mutex>
#include <optional>
#include <string>
#include <vector>
#include <cstdint>

#include "flutter/generated_plugin_registrant.h"
#include <flutter/standard_method_codec.h>

namespace {

HANDLE g_instance_mutex = nullptr;

// ---- voice recording / playback (winmm) ----
// Recording uses small 100ms buffers re-queued from the waveIn callback so that
// partial recordings are returned reliably (a single 60s buffer never reports
// dwBytesRecorded until it is full).
const int kWaveSampleRate = 16000;
const int kWaveChannels = 1;
const int kWaveBits = 16;
const size_t kWaveBytesPerSec = 32000;
const DWORD kWaveBlock = 3200;  // 100 ms
const int kWaveBufCount = 8;

bool g_recording = false;
HWAVEIN g_wave_in = nullptr;
std::vector<std::vector<uint8_t>> g_wave_bufs;
std::vector<WAVEHDR> g_wave_hdrs;
std::vector<uint8_t> g_recorded;
std::mutex g_wave_mutex;
std::atomic<bool> g_stopping{false};

void CALLBACK WaveInProc(HWAVEIN hwi, UINT msg, DWORD_PTR /*instance*/,
                         DWORD_PTR param1, DWORD_PTR /*param2*/) {
  if (msg != WIM_DATA) return;
  WAVEHDR* hdr = reinterpret_cast<WAVEHDR*>(param1);
  if (hdr == nullptr) return;
  std::lock_guard<std::mutex> lock(g_wave_mutex);
  if (!g_recording) return;
  DWORD bytes = hdr->dwBytesRecorded;
  if (bytes > 0 && g_recorded.size() < 60u * kWaveBytesPerSec) {
    const uint8_t* p = reinterpret_cast<const uint8_t*>(hdr->lpData);
    g_recorded.insert(g_recorded.end(), p, p + bytes);
  }
  if (!g_stopping.load() && g_wave_in != nullptr) {
    // Only clear WHDR_DONE; keep WHDR_PREPARED or waveInAddBuffer returns
    // WAVERR_UNPREPARED and the recording stops after the first batch.
    hdr->dwBytesRecorded = 0;
    hdr->dwFlags &= ~WHDR_DONE;
    waveInAddBuffer(hwi, hdr, sizeof(WAVEHDR));
  }
}

bool StartVoiceRecord() {
  std::lock_guard<std::mutex> lock(g_wave_mutex);
  if (g_recording) return true;
  WAVEFORMATEX fmt = {};
  fmt.wFormatTag = WAVE_FORMAT_PCM;
  fmt.nChannels = kWaveChannels;
  fmt.nSamplesPerSec = kWaveSampleRate;
  fmt.wBitsPerSample = kWaveBits;
  fmt.nBlockAlign = static_cast<WORD>(kWaveChannels * kWaveBits / 8);
  fmt.nAvgBytesPerSec = kWaveSampleRate * fmt.nBlockAlign;
  fmt.cbSize = 0;
  HWAVEIN wave_in = nullptr;
  if (waveInOpen(&wave_in, WAVE_MAPPER, &fmt,
                 reinterpret_cast<DWORD_PTR>(WaveInProc), 0,
                 CALLBACK_FUNCTION) != MMSYSERR_NOERROR) {
    return false;
  }
  g_wave_in = wave_in;
  g_recorded.clear();
  g_stopping.store(false);
  g_wave_bufs.assign(kWaveBufCount, std::vector<uint8_t>(kWaveBlock, 0));
  g_wave_hdrs.assign(kWaveBufCount, WAVEHDR{});
  for (int i = 0; i < kWaveBufCount; ++i) {
    WAVEHDR& h = g_wave_hdrs[i];
    h.lpData = reinterpret_cast<LPSTR>(g_wave_bufs[i].data());
    h.dwBufferLength = kWaveBlock;
    waveInPrepareHeader(wave_in, &h, sizeof(WAVEHDR));
    waveInAddBuffer(wave_in, &h, sizeof(WAVEHDR));
  }
  g_recording = true;
  waveInStart(wave_in);
  return true;
}

bool StopVoiceRecord(std::wstring* path_out, int* duration_ms) {
  HWAVEIN wave_in = nullptr;
  {
    std::lock_guard<std::mutex> lock(g_wave_mutex);
    if (!g_recording || g_wave_in == nullptr) return false;
    g_stopping.store(true);
    g_recording = false;
    wave_in = g_wave_in;
  }
  waveInStop(wave_in);
  waveInReset(wave_in);
  std::vector<uint8_t> data;
  {
    std::lock_guard<std::mutex> lock(g_wave_mutex);
    for (auto& h : g_wave_hdrs) {
      waveInUnprepareHeader(wave_in, &h, sizeof(WAVEHDR));
    }
    g_wave_hdrs.clear();
    g_wave_bufs.clear();
    waveInClose(wave_in);
    g_wave_in = nullptr;
    data.swap(g_recorded);
  }
  if (data.empty()) return false;
  const size_t max_bytes = 60u * kWaveBytesPerSec;
  if (data.size() > max_bytes) data.resize(max_bytes);
  *duration_ms = static_cast<int>(
      (static_cast<uint64_t>(data.size()) * 1000) / kWaveBytesPerSec);
  if (*duration_ms < 1) *duration_ms = 1;
  wchar_t temp_dir[MAX_PATH];
  DWORD len = GetTempPathW(MAX_PATH, temp_dir);
  if (len == 0) return false;
  wchar_t file_name[64];
  swprintf_s(file_name, L"baozaifan_rec_%lu.wav",
             static_cast<unsigned long>(GetTickCount()));
  std::wstring path = std::wstring(temp_dir) + file_name;
  std::ofstream out(path, std::ios::binary | std::ios::trunc);
  if (!out) return false;
  const uint32_t data_size = static_cast<uint32_t>(data.size());
  const uint32_t riff_size = 36 + data_size;
  auto w32 = [&out](uint32_t v) {
    out.write(reinterpret_cast<const char*>(&v), 4);
  };
  auto w16 = [&out](uint16_t v) {
    out.write(reinterpret_cast<const char*>(&v), 2);
  };
  out.write("RIFF", 4);
  w32(riff_size);
  out.write("WAVE", 4);
  out.write("fmt ", 4);
  w32(16);
  w16(1);
  w16(1);
  w32(kWaveSampleRate);
  w32(static_cast<uint32_t>(kWaveBytesPerSec));
  w16(2);
  w16(16);
  out.write("data", 4);
  w32(data_size);
  out.write(reinterpret_cast<const char*>(data.data()), data_size);
  if (!out) return false;
  *path_out = path;
  return true;
}

// ---- call audio streaming (16kHz mono 16-bit PCM over the call channel) ----
const DWORD kCallInBlock = 640;  // 20 ms
const int kCallInBufCount = 8;
const int kCallOutBufCount = 8;
const size_t kCallOutChunkMax = 1024;  // 32 ms per playback buffer

std::mutex g_call_mutex;
bool g_call_in_running = false;
HWAVEIN g_call_in = nullptr;
std::vector<std::vector<uint8_t>> g_call_in_bufs;
std::vector<WAVEHDR> g_call_in_hdrs;
std::vector<uint8_t> g_call_capture;
HWAVEOUT g_call_out = nullptr;
std::vector<std::vector<uint8_t>> g_call_out_bufs;
std::vector<WAVEHDR> g_call_out_hdrs;
std::vector<uint8_t> g_call_out_pending;

void CALLBACK CallInProc(HWAVEIN hwi, UINT msg, DWORD_PTR /*instance*/,
                         DWORD_PTR param1, DWORD_PTR /*param2*/) {
  if (msg != WIM_DATA) return;
  WAVEHDR* hdr = reinterpret_cast<WAVEHDR*>(param1);
  if (hdr == nullptr) return;
  std::lock_guard<std::mutex> lock(g_call_mutex);
  if (!g_call_in_running) return;
  DWORD bytes = hdr->dwBytesRecorded;
  if (bytes > 0 && g_call_capture.size() < kWaveBytesPerSec * 2) {
    const uint8_t* p = reinterpret_cast<const uint8_t*>(hdr->lpData);
    g_call_capture.insert(g_call_capture.end(), p, p + bytes);
  }
  hdr->dwBytesRecorded = 0;
  // Only clear WHDR_DONE; keep WHDR_PREPARED for reuse.
  hdr->dwFlags &= ~WHDR_DONE;
  waveInAddBuffer(hwi, hdr, sizeof(WAVEHDR));
}

// Feed queued playback data into free waveOut buffers. Caller holds g_call_mutex.
void FeedCallOutLocked() {
  if (g_call_out == nullptr) return;
  for (size_t i = 0; i < g_call_out_hdrs.size() && !g_call_out_pending.empty(); ++i) {
    WAVEHDR& h = g_call_out_hdrs[i];
    if ((h.dwFlags & WHDR_INQUEUE) != 0) continue;
    size_t n = g_call_out_pending.size();
    if (n > g_call_out_bufs[i].size()) n = g_call_out_bufs[i].size();
    memcpy(g_call_out_bufs[i].data(), g_call_out_pending.data(), n);
    g_call_out_pending.erase(g_call_out_pending.begin(),
                             g_call_out_pending.begin() + n);
    h.dwBufferLength = static_cast<DWORD>(n);
    h.dwFlags &= ~WHDR_DONE;
    waveOutWrite(g_call_out, &h, sizeof(WAVEHDR));
  }
}

bool StartCallAudio() {
  std::lock_guard<std::mutex> lock(g_call_mutex);
  if (g_call_in != nullptr || g_call_out != nullptr) return true;
  WAVEFORMATEX fmt = {};
  fmt.wFormatTag = WAVE_FORMAT_PCM;
  fmt.nChannels = 1;
  fmt.nSamplesPerSec = kWaveSampleRate;
  fmt.wBitsPerSample = 16;
  fmt.nBlockAlign = 2;
  fmt.nAvgBytesPerSec = kWaveBytesPerSec;
  HWAVEIN hin = nullptr;
  if (waveInOpen(&hin, WAVE_MAPPER, &fmt,
                 reinterpret_cast<DWORD_PTR>(CallInProc), 0,
                 CALLBACK_FUNCTION) == MMSYSERR_NOERROR) {
    g_call_in = hin;
    g_call_in_running = true;
    g_call_capture.clear();
    g_call_in_bufs.assign(kCallInBufCount, std::vector<uint8_t>(kCallInBlock, 0));
    g_call_in_hdrs.assign(kCallInBufCount, WAVEHDR{});
    for (int i = 0; i < kCallInBufCount; ++i) {
      WAVEHDR& h = g_call_in_hdrs[i];
      h.lpData = reinterpret_cast<LPSTR>(g_call_in_bufs[i].data());
      h.dwBufferLength = kCallInBlock;
      waveInPrepareHeader(hin, &h, sizeof(WAVEHDR));
      waveInAddBuffer(hin, &h, sizeof(WAVEHDR));
    }
    waveInStart(hin);
  }
  HWAVEOUT hout = nullptr;
  if (waveOutOpen(&hout, WAVE_MAPPER, &fmt, 0, 0, CALLBACK_NULL) ==
      MMSYSERR_NOERROR) {
    g_call_out = hout;
    g_call_out_bufs.assign(kCallOutBufCount,
                           std::vector<uint8_t>(kCallOutChunkMax, 0));
    g_call_out_hdrs.assign(kCallOutBufCount, WAVEHDR{});
    for (int i = 0; i < kCallOutBufCount; ++i) {
      WAVEHDR& h = g_call_out_hdrs[i];
      h.lpData = reinterpret_cast<LPSTR>(g_call_out_bufs[i].data());
      h.dwBufferLength = 0;
      waveOutPrepareHeader(hout, &h, sizeof(WAVEHDR));
    }
  }
  g_call_out_pending.clear();
  return g_call_in != nullptr || g_call_out != nullptr;
}

void StopCallAudio() {
  HWAVEIN hin = nullptr;
  HWAVEOUT hout = nullptr;
  {
    std::lock_guard<std::mutex> lock(g_call_mutex);
    g_call_in_running = false;
    hin = g_call_in;
    g_call_in = nullptr;
    hout = g_call_out;
    g_call_out = nullptr;
    g_call_out_pending.clear();
    g_call_capture.clear();
  }
  if (hin != nullptr) {
    waveInStop(hin);
    waveInReset(hin);
    for (auto& h : g_call_in_hdrs) waveInUnprepareHeader(hin, &h, sizeof(WAVEHDR));
    waveInClose(hin);
  }
  if (hout != nullptr) {
    waveOutReset(hout);
    for (auto& h : g_call_out_hdrs) waveOutUnprepareHeader(hout, &h, sizeof(WAVEHDR));
    waveOutClose(hout);
  }
  std::lock_guard<std::mutex> lock(g_call_mutex);
  g_call_in_hdrs.clear();
  g_call_in_bufs.clear();
  g_call_out_hdrs.clear();
  g_call_out_bufs.clear();
}

std::vector<uint8_t> ReadCallAudio() {
  std::lock_guard<std::mutex> lock(g_call_mutex);
  FeedCallOutLocked();
  std::vector<uint8_t> out;
  out.swap(g_call_capture);
  return out;
}

void PlayCallAudio(const std::vector<uint8_t>& data) {
  std::lock_guard<std::mutex> lock(g_call_mutex);
  if (g_call_out == nullptr || data.empty()) return;
  g_call_out_pending.insert(g_call_out_pending.end(), data.begin(), data.end());
  const size_t max_pending = kWaveBytesPerSec;
  if (g_call_out_pending.size() > max_pending) {
    g_call_out_pending.erase(g_call_out_pending.begin(),
                             g_call_out_pending.end() - max_pending);
  }
  FeedCallOutLocked();
}

// ---- call video capture (Media Foundation SourceReader, MJPG frames) ----
std::mutex g_video_mutex;
IMFSourceReader* g_video_reader = nullptr;
IMFMediaSource* g_video_source = nullptr;
bool g_mf_started = false;

bool StartCallVideo() {
  std::lock_guard<std::mutex> lock(g_video_mutex);
  if (g_video_reader != nullptr) return true;
  if (!g_mf_started) {
    if (FAILED(MFStartup(MF_VERSION, MFSTARTUP_LITE))) return false;
    g_mf_started = true;
  }
  IMFAttributes* attrs = nullptr;
  if (FAILED(MFCreateAttributes(&attrs, 1))) return false;
  attrs->SetGUID(MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE,
                 MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_GUID);
  IMFActivate** devices = nullptr;
  UINT32 count = 0;
  bool ok = false;
  if (SUCCEEDED(MFEnumDeviceSources(attrs, &devices, &count)) && count > 0) {
    IMFMediaSource* source = nullptr;
    if (SUCCEEDED(devices[0]->ActivateObject(IID_PPV_ARGS(&source)))) {
      IMFSourceReader* reader = nullptr;
      if (SUCCEEDED(MFCreateSourceReaderFromMediaSource(source, nullptr, &reader))) {
        HRESULT hr = E_FAIL;
        IMFMediaType* mt = nullptr;
        if (SUCCEEDED(MFCreateMediaType(&mt))) {
          mt->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
          mt->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_MJPG);
          mt->SetUINT64(MF_MT_FRAME_SIZE, (static_cast<UINT64>(320) << 32) | 240);
          hr = reader->SetCurrentMediaType(static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM),
                                           nullptr, mt);
          mt->Release();
        }
        if (FAILED(hr)) {
          // Fallback: native MJPG size
          mt = nullptr;
          if (SUCCEEDED(MFCreateMediaType(&mt))) {
            mt->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
            mt->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_MJPG);
            hr = reader->SetCurrentMediaType(static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM),
                                             nullptr, mt);
            mt->Release();
          }
        }
        if (SUCCEEDED(hr)) {
          reader->SetStreamSelection(static_cast<DWORD>(MF_SOURCE_READER_ALL_STREAMS), FALSE);
          reader->SetStreamSelection(static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM), TRUE);
          g_video_reader = reader;
          g_video_source = source;
          ok = true;
        } else {
          reader->Release();
        }
      }
      if (!ok) source->Release();
    }
    for (UINT32 i = 0; i < count; ++i) devices[i]->Release();
    CoTaskMemFree(devices);
  }
  attrs->Release();
  return ok;
}

std::vector<uint8_t> ReadCallVideoFrame() {
  std::lock_guard<std::mutex> lock(g_video_mutex);
  if (g_video_reader == nullptr) return {};
  DWORD stream_flags = 0;
  LONGLONG timestamp = 0;
  IMFSample* sample = nullptr;
  HRESULT hr = g_video_reader->ReadSample(static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM),
                                          0, nullptr, &stream_flags,
                                          &timestamp, &sample);
  if (FAILED(hr) || sample == nullptr) return {};
  std::vector<uint8_t> out;
  IMFMediaBuffer* buffer = nullptr;
  if (SUCCEEDED(sample->ConvertToContiguousBuffer(&buffer)) && buffer != nullptr) {
    BYTE* ptr = nullptr;
    DWORD len = 0;
    if (SUCCEEDED(buffer->Lock(&ptr, nullptr, &len)) && ptr != nullptr && len > 0) {
      out.assign(ptr, ptr + len);
      buffer->Unlock();
    }
    buffer->Release();
  }
  sample->Release();
  return out;
}

void StopCallVideo() {
  std::lock_guard<std::mutex> lock(g_video_mutex);
  if (g_video_reader != nullptr) {
    g_video_reader->Release();
    g_video_reader = nullptr;
  }
  if (g_video_source != nullptr) {
    g_video_source->Shutdown();
    g_video_source->Release();
    g_video_source = nullptr;
  }
}


std::string WideToUtf8(const std::wstring& s) {
  if (s.empty()) return {};
  int size = WideCharToMultiByte(CP_UTF8, 0, s.c_str(), -1, nullptr, 0,
                                 nullptr, nullptr);
  if (size <= 1) return {};
  std::string out(static_cast<size_t>(size - 1), '\0');
  WideCharToMultiByte(CP_UTF8, 0, s.c_str(), -1, out.data(), size, nullptr,
                      nullptr);
  return out;
}

std::wstring Utf8ToWide(const std::string& s) {
  if (s.empty()) return {};
  int size = MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, nullptr, 0);
  if (size <= 1) return {};
  std::wstring out(static_cast<size_t>(size - 1), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, out.data(), size);
  return out;
}

bool ReadFileBytes(const std::wstring& path, size_t max_bytes,
                   std::vector<uint8_t>* out) {
  std::ifstream file(path, std::ios::binary | std::ios::ate);
  if (!file) return false;
  std::streamsize size = file.tellg();
  if (size < 0 || static_cast<size_t>(size) > max_bytes) return false;
  file.seekg(0, std::ios::beg);
  out->resize(static_cast<size_t>(size));
  if (size == 0) return true;
  return static_cast<bool>(
      file.read(reinterpret_cast<char*>(out->data()), size));
}

// Shows the modern system file open dialog (IFileOpenDialog, Vista+).
bool PickFile(HWND hwnd, bool images_only, std::wstring* path_out) {
  HRESULT hr = CoInitializeEx(
      nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
  bool need_uninit = SUCCEEDED(hr);
  IFileOpenDialog* dialog = nullptr;
  hr = CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER,
                        IID_PPV_ARGS(&dialog));
  if (SUCCEEDED(hr) && dialog != nullptr) {
    DWORD options = 0;
    dialog->GetOptions(&options);
    dialog->SetOptions(options | FOS_FORCEFILESYSTEM | FOS_FILEMUSTEXIST |
                       FOS_PATHMUSTEXIST);
    if (images_only) {
      const wchar_t kImages[] =
          L"\u56fe\u7247\u6587\u4ef6 (png, jpg, gif, webp)";
      const wchar_t kAll[] = L"\u6240\u6709\u6587\u4ef6";
      COMDLG_FILTERSPEC specs[] = {
          {kImages, L"*.png;*.jpg;*.jpeg;*.gif;*.webp"},
          {kAll, L"*.*"},
      };
      dialog->SetFileTypes(2, specs);
      dialog->SetFileTypeIndex(1);
      dialog->SetDefaultExtension(L"png");
    }
    hr = dialog->Show(hwnd);
    if (SUCCEEDED(hr)) {
      IShellItem* item = nullptr;
      if (SUCCEEDED(dialog->GetResult(&item)) && item != nullptr) {
        PWSTR file_path = nullptr;
        if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &file_path)) &&
            file_path != nullptr) {
          *path_out = file_path;
          CoTaskMemFree(file_path);
        }
        item->Release();
      }
    }
    dialog->Release();
  }
  if (need_uninit) CoUninitialize();
  return !path_out->empty();
}

bool SaveFile(HWND hwnd, const std::wstring& default_name,
              const std::vector<uint8_t>& bytes, std::wstring* path_out) {
  HRESULT hr = CoInitializeEx(
      nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
  bool need_uninit = SUCCEEDED(hr);
  IFileSaveDialog* dialog = nullptr;
  hr = CoCreateInstance(CLSID_FileSaveDialog, nullptr, CLSCTX_INPROC_SERVER,
                        IID_PPV_ARGS(&dialog));
  if (SUCCEEDED(hr) && dialog != nullptr) {
    DWORD options = 0;
    dialog->GetOptions(&options);
    dialog->SetOptions(options | FOS_FORCEFILESYSTEM | FOS_OVERWRITEPROMPT |
                       FOS_PATHMUSTEXIST);
    dialog->SetFileName(default_name.empty() ? L"file" : default_name.c_str());
    hr = dialog->Show(hwnd);
    if (SUCCEEDED(hr)) {
      IShellItem* item = nullptr;
      if (SUCCEEDED(dialog->GetResult(&item)) && item != nullptr) {
        PWSTR file_path = nullptr;
        if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &file_path)) &&
            file_path != nullptr) {
          *path_out = file_path;
          CoTaskMemFree(file_path);
        }
        item->Release();
      }
    }
    dialog->Release();
  }
  if (need_uninit) CoUninitialize();
  if (path_out->empty()) return false;
  std::ofstream out(*path_out, std::ios::binary | std::ios::trunc);
  if (!out) return false;
  if (!bytes.empty()) {
    out.write(reinterpret_cast<const char*>(bytes.data()),
              static_cast<std::streamsize>(bytes.size()));
  }
  return static_cast<bool>(out);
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

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // File / image picker: open the native system dialog on the platform
  // thread. Using a platform channel here avoids Dart FFI issues on Windows.
  // Voice: record / play via winmm on the platform thread.
  {
    auto voice_channel =
        std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
            flutter_controller_->engine()->messenger(), "baozaifan/voice",
            &flutter::StandardMethodCodec::GetInstance());
    voice_channel->SetMethodCallHandler(
        [](const flutter::MethodCall<flutter::EncodableValue>& call,
           std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
               result) {
          const std::string& method = call.method_name();
          if (method == "startRecord") {
            if (StartVoiceRecord()) {
              result->Success(flutter::EncodableValue());
            } else {
              result->Error("record", "Cannot start recording");
            }
          } else if (method == "stopRecord") {
            std::wstring path;
            int duration_ms = 0;
            if (!StopVoiceRecord(&path, &duration_ms)) {
              result->Error("record", "Recording failed");
              return;
            }
            flutter::EncodableMap map;
            map[flutter::EncodableValue("path")] =
                flutter::EncodableValue(WideToUtf8(path));
            map[flutter::EncodableValue("durationMs")] =
                flutter::EncodableValue(duration_ms);
            result->Success(flutter::EncodableValue(map));
          } else if (method == "playVoice") {
            const auto* args =
                std::get_if<flutter::EncodableMap>(call.arguments());
            std::string path;
            if (args != nullptr) {
              auto it = args->find(flutter::EncodableValue("path"));
              if (it != args->end()) {
                if (const auto* s = std::get_if<std::string>(&it->second))
                  path = *s;
              }
            }
            if (path.empty()) {
              result->Error("bad_args", "Missing path");
              return;
            }
            PlaySoundW(Utf8ToWide(path).c_str(), nullptr,
                       SND_FILENAME | SND_ASYNC | SND_NODEFAULT);
            result->Success(flutter::EncodableValue());
          } else if (method == "stopVoice") {
            PlaySoundW(nullptr, nullptr, 0);
            result->Success(flutter::EncodableValue());
          } else if (method == "startCallAudio") {
            if (StartCallAudio()) {
              result->Success(flutter::EncodableValue());
            } else {
              result->Error("call_audio", "No audio device available");
            }
          } else if (method == "stopCallAudio") {
            StopCallAudio();
            result->Success(flutter::EncodableValue());
          } else if (method == "readCallAudio") {
            std::vector<uint8_t> data = ReadCallAudio();
            if (data.empty()) {
              result->Success(flutter::EncodableValue());
            } else {
              result->Success(flutter::EncodableValue(data));
            }
          } else if (method == "playCallAudio") {
            const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
            if (args != nullptr) {
              auto it = args->find(flutter::EncodableValue("bytes"));
              if (it != args->end()) {
                if (const auto* v = std::get_if<std::vector<uint8_t>>(&it->second)) {
                  PlayCallAudio(*v);
                }
              }
            }
            result->Success(flutter::EncodableValue());
          } else if (method == "startCallVideo") {
            if (StartCallVideo()) {
              result->Success(flutter::EncodableValue());
            } else {
              result->Error("camera", "Cannot open camera");
            }
          } else if (method == "stopCallVideo") {
            StopCallVideo();
            result->Success(flutter::EncodableValue());
          } else if (method == "readCallVideoFrame") {
            std::vector<uint8_t> frame = ReadCallVideoFrame();
            if (frame.empty()) {
              result->Success(flutter::EncodableValue());
            } else {
              result->Success(flutter::EncodableValue(frame));
            }
          } else {
            result->NotImplemented();
          }
        });
    static std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
        s_voice_channel;
    s_voice_channel = std::move(voice_channel);
  }

  // Multi-instance support: each running copy acquires its own named mutex
  // and gets a slot number (1..16) so sessions are stored separately.
  {
    auto instance_channel =
        std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
            flutter_controller_->engine()->messenger(), "baozaifan/instance",
            &flutter::StandardMethodCodec::GetInstance());
    instance_channel->SetMethodCallHandler(
        [](const flutter::MethodCall<flutter::EncodableValue>& call,
           std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
               result) {
          if (call.method_name() != "acquireSlot") {
            result->NotImplemented();
            return;
          }
          int slot = 1;
          for (int n = 1; n <= 16; ++n) {
            std::wstring name =
                L"Local\\BaozaifanInstanceLock_" + std::to_wstring(n);
            HANDLE h = CreateMutexW(nullptr, FALSE, name.c_str());
            if (h == nullptr) continue;
            if (GetLastError() != ERROR_ALREADY_EXISTS) {
              g_instance_mutex = h;
              slot = n;
              break;
            }
            CloseHandle(h);
          }
          result->Success(flutter::EncodableValue(slot));
        });
    // Keep the channel alive for the lifetime of the engine.
    static std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
        s_instance_channel;
    s_instance_channel = std::move(instance_channel);
  }

  picker_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "baozaifan/image_picker",
          &flutter::StandardMethodCodec::GetInstance());
  picker_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const std::string& method = call.method_name();
        if (method == "takePhoto") {
          std::vector<uint8_t> frame;
          if (StartCallVideo()) {
            for (int i = 0; i < 30 && frame.empty(); ++i) {
              frame = ReadCallVideoFrame();
            }
            StopCallVideo();
          }
          if (frame.empty()) {
            result->Error("camera", "Cannot capture photo");
          } else {
            result->Success(flutter::EncodableValue(frame));
          }
          return;
        }
        if (method == "saveFile") {
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          if (args == nullptr) {
            result->Error("bad_args", "Missing arguments");
            return;
          }
          std::string name = "file";
          auto it_name = args->find(flutter::EncodableValue("name"));
          if (it_name != args->end()) {
            if (const auto* s = std::get_if<std::string>(&it_name->second))
              name = *s;
          }
          std::vector<uint8_t> data;
          auto it_bytes = args->find(flutter::EncodableValue("bytes"));
          if (it_bytes != args->end()) {
            if (const auto* v =
                    std::get_if<std::vector<uint8_t>>(&it_bytes->second))
              data = *v;
          }
          std::wstring saved;
          if (!SaveFile(GetHandle(), Utf8ToWide(name), data, &saved)) {
            result->Success(flutter::EncodableValue());
            return;
          }
          result->Success(flutter::EncodableValue(WideToUtf8(saved)));
          return;
        }
        if (method != "pickImage" && method != "pickFile") {
          result->NotImplemented();
          return;
        }
        const bool images_only = method == "pickImage";
        std::wstring path;
        if (!PickFile(GetHandle(), images_only, &path)) {
          result->Success(flutter::EncodableValue());
          return;
        }
        const size_t max_bytes =
            images_only ? 10u * 1024 * 1024 : 20u * 1024 * 1024;
        std::vector<uint8_t> bytes;
        if (!ReadFileBytes(path, max_bytes, &bytes)) {
          result->Error("too_large",
                        "File too large (image <= 10MB, file <= 20MB) or "
                        "unreadable");
          return;
        }
        if (images_only) {
          result->Success(flutter::EncodableValue(bytes));
        } else {
          size_t pos = path.find_last_of(L"\\/");
          std::wstring name =
              (pos == std::wstring::npos) ? path : path.substr(pos + 1);
          flutter::EncodableMap map;
          map[flutter::EncodableValue("name")] =
              flutter::EncodableValue(WideToUtf8(name));
          map[flutter::EncodableValue("bytes")] =
              flutter::EncodableValue(bytes);
          result->Success(flutter::EncodableValue(map));
        }
      });

  // Location: open a map URL in the system browser.
  {
    auto location_channel =
        std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
            flutter_controller_->engine()->messenger(), "baozaifan/location",
            &flutter::StandardMethodCodec::GetInstance());
    location_channel->SetMethodCallHandler(
        [](const flutter::MethodCall<flutter::EncodableValue>& call,
           std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
               result) {
          if (call.method_name() != "openUrl") {
            result->NotImplemented();
            return;
          }
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          std::string url;
          if (args != nullptr) {
            auto it = args->find(flutter::EncodableValue("url"));
            if (it != args->end()) {
              if (const auto* s = std::get_if<std::string>(&it->second))
                url = *s;
            }
          }
          if (url.empty() ||
              (url.rfind("http://", 0) != 0 && url.rfind("https://", 0) != 0)) {
            result->Error("bad_args", "Invalid url");
            return;
          }
          HINSTANCE h = ShellExecuteW(nullptr, L"open", Utf8ToWide(url).c_str(),
                                      nullptr, nullptr, SW_SHOWNORMAL);
          if (reinterpret_cast<INT_PTR>(h) > 32) {
            result->Success(flutter::EncodableValue());
          } else {
            result->Error("open", "Cannot open url");
          }
        });
    static std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
        s_location_channel;
    s_location_channel = std::move(location_channel);
  }

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  StopCallAudio();
  StopCallVideo();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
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
