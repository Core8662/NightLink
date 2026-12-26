#pragma once

#include <atomic>
#include <cstdint>
#include <functional>
#include <mutex>
#include <unordered_map>
#include <vector>

namespace nightlink {

inline constexpr uint32_t kVoiceSampleRate = 8000;
inline constexpr size_t kVoiceFrameSamples = 160; // 20 ms at 8 kHz
inline constexpr size_t kVoiceFrameBytes = 160;   // G.711 mu-law (1 byte/sample = 8 KB/s)

// Pure Windows winmm spatial voice engine (zero external audio DLLs, zero Steam/Epic).
class VoiceEngine {
public:
    using CaptureCallback = std::function<void(const uint8_t* mulaw, size_t len)>;

    VoiceEngine();
    ~VoiceEngine();

    VoiceEngine(const VoiceEngine&) = delete;
    VoiceEngine& operator=(const VoiceEngine&) = delete;

    void SetCaptureCallback(CaptureCallback cb);
    bool SetEnabled(bool enabled);
    bool IsEnabled() const { return m_enabled.load(); }

    void SetPTT(bool active);
    void SetVolume(float volume); // 0.0 .. 2.0
    void SetPeerDistance(uint8_t peerId, float meters);
    void ClearPeerDistances();

    // Decodes incoming mu-law frame with spatial attenuation and queues playback.
    void PushRemoteAudio(uint8_t peerId, const uint8_t* mulaw, size_t len);

    // ITU-T G.711 mu-law helpers (also used by unit tests).
    static uint8_t MuLawEncode(int16_t pcm);
    static int16_t MuLawDecode(uint8_t u);
    static float SpatialGain(float distanceMeters);

private:
    bool OpenDevices();
    void CloseDevices();
    void OnWaveInBlock(void* hdrPtr);
    void PlayMixedFrame(const uint8_t* mulaw, size_t len, float gain);

    std::atomic<bool> m_enabled{false};
    std::atomic<bool> m_pttActive{false};
    std::atomic<float> m_volume{1.0f};

    std::mutex m_cbMutex;
    CaptureCallback m_onCapture;

    std::mutex m_distMutex;
    std::unordered_map<uint8_t, float> m_peerDist;

    std::mutex m_audioMutex;
    void* m_waveIn = nullptr;
    void* m_waveOut = nullptr;
    std::vector<std::vector<int16_t>> m_inBuffers;
    std::vector<std::vector<uint8_t>> m_inHdrs;
    std::vector<std::vector<int16_t>> m_outBuffers;
    std::vector<std::vector<uint8_t>> m_outHdrs;
    size_t m_outCursor = 0;

    static void __stdcall WaveInCallback(void* hwi, uint32_t uMsg, uintptr_t dwInstance,
                                         uintptr_t dwParam1, uintptr_t dwParam2);
};

} // namespace nightlink
