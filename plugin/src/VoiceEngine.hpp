#pragma once

#include <atomic>
#include <cstdint>
#include <functional>
#include <mutex>
#include <unordered_map>
#include <vector>

namespace nightlink {

// Wideband 16 kHz Opus VoIP (20 ms frames = 320 samples, 16-24 kbps with in-band FEC & PLC).
inline constexpr uint32_t kVoiceSampleRate = 16000;
inline constexpr size_t kVoiceFrameSamples = 320; // 20 ms at 16 kHz
inline constexpr size_t kVoiceMaxPacketBytes = 256; // 2B seq + <=254B Opus payload

// Pure Windows winmm spatial voice engine with statically linked libopus (zero external DLLs).
class VoiceEngine {
public:
    using CaptureCallback = std::function<void(const uint8_t* opusPacket, size_t len)>;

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

    // Decodes incoming seq-prefixed Opus frame with FEC/PLC & spatial attenuation.
    void PushRemoteAudio(uint8_t peerId, const uint8_t* opusPacket, size_t len);

    // Test & diagnostic helpers (no audio device required).
    bool EncodePcmForTest(const int16_t* pcm320, std::vector<uint8_t>& outPacket);
    bool DecodePacketForTest(uint8_t peerId, const uint8_t* pkt, size_t len,
                             std::vector<int16_t>& outPcm320, bool& usedPlc);
    bool DecodePlcForTest(uint8_t peerId, std::vector<int16_t>& outPcm320);

    // Legacy ITU-T G.711 mu-law helpers (kept for backward unit-test coverage).
    static uint8_t MuLawEncode(int16_t pcm);
    static int16_t MuLawDecode(uint8_t u);
    static float SpatialGain(float distanceMeters);

private:
    struct PeerDecoder {
        void* dec = nullptr; // OpusDecoder*
        bool hasSeq = false;
        uint16_t lastSeq = 0;
    };

    bool EnsureEncoderLocked();
    void* EnsureDecoderLocked(uint8_t peerId, PeerDecoder*& outState);
    void DestroyCodecsLocked();

    bool OpenDevices();
    void CloseDevices();
    void OnWaveInBlock(void* hdrPtr);
    void PlayPcmFrame(const int16_t* pcm, size_t len, float gain);

    std::atomic<bool> m_enabled{false};
    std::atomic<bool> m_pttActive{false};
    std::atomic<float> m_volume{1.0f};

    std::mutex m_cbMutex;
    CaptureCallback m_onCapture;

    std::mutex m_distMutex;
    std::unordered_map<uint8_t, float> m_peerDist;

    std::mutex m_codecMutex;
    void* m_encoder = nullptr; // OpusEncoder*
    uint16_t m_txSeq = 0;
    std::unordered_map<uint8_t, PeerDecoder> m_decoders;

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
