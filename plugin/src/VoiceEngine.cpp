#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <mmsystem.h>

#include "VoiceEngine.hpp"

#include <opus/opus.h>

#include <algorithm>
#include <cstring>

namespace nightlink {

namespace {
constexpr size_t kNumInBuffers = 4;
constexpr size_t kNumOutBuffers = 8;
constexpr float kMinSpatialDist = 3.0f;
constexpr float kMaxSpatialDist = 45.0f;
constexpr opus_int32 kOpusBitrateBps = 20000; // 20 kbps wideband VoIP
constexpr int kOpusExpectedLossPct = 5;
} // namespace

uint8_t VoiceEngine::MuLawEncode(int16_t pcm) {
    constexpr int16_t kBias = 0x84;
    constexpr int16_t kClip = 32635;

    int sign = (pcm >> 8) & 0x80;
    if (sign != 0) pcm = static_cast<int16_t>(-pcm);
    if (pcm > kClip) pcm = kClip;
    pcm = static_cast<int16_t>(pcm + kBias);

    int exponent = 7;
    for (int mask = 0x4000; (pcm & mask) == 0 && exponent > 0; --exponent, mask >>= 1) {}
    int mantissa = (pcm >> (exponent + 3)) & 0x0F;
    return static_cast<uint8_t>(~(sign | (exponent << 4) | mantissa));
}

int16_t VoiceEngine::MuLawDecode(uint8_t u) {
    u = static_cast<uint8_t>(~u);
    int sign = u & 0x80;
    int exponent = (u >> 4) & 0x07;
    int mantissa = u & 0x0F;
    int sample = ((mantissa << 3) + 0x84) << exponent;
    sample -= 0x84;
    return static_cast<int16_t>(sign != 0 ? -sample : sample);
}

float VoiceEngine::SpatialGain(float distanceMeters) {
    if (distanceMeters <= kMinSpatialDist) return 1.0f;
    if (distanceMeters >= kMaxSpatialDist) return 0.0f;
    return 1.0f - (distanceMeters - kMinSpatialDist) / (kMaxSpatialDist - kMinSpatialDist);
}

VoiceEngine::VoiceEngine() = default;

VoiceEngine::~VoiceEngine() {
    SetEnabled(false);
    std::lock_guard<std::mutex> lock(m_codecMutex);
    DestroyCodecsLocked();
}

bool VoiceEngine::EnsureEncoderLocked() {
    if (m_encoder) return true;
    int err = OPUS_OK;
    auto* enc = opus_encoder_create(static_cast<opus_int32>(kVoiceSampleRate), 1,
                                    OPUS_APPLICATION_VOIP, &err);
    if (err != OPUS_OK || !enc) return false;
    opus_encoder_ctl(enc, OPUS_SET_BITRATE(kOpusBitrateBps));
    opus_encoder_ctl(enc, OPUS_SET_SIGNAL(OPUS_SIGNAL_VOICE));
    opus_encoder_ctl(enc, OPUS_SET_COMPLEXITY(5));
    opus_encoder_ctl(enc, OPUS_SET_INBAND_FEC(1));
    opus_encoder_ctl(enc, OPUS_SET_PACKET_LOSS_PERC(kOpusExpectedLossPct));
    m_encoder = enc;
    m_txSeq = 0;
    return true;
}

void* VoiceEngine::EnsureDecoderLocked(uint8_t peerId, PeerDecoder*& outState) {
    auto& st = m_decoders[peerId];
    if (!st.dec) {
        int err = OPUS_OK;
        auto* dec = opus_decoder_create(static_cast<opus_int32>(kVoiceSampleRate), 1, &err);
        if (err != OPUS_OK || !dec) {
            outState = nullptr;
            return nullptr;
        }
        st.dec = dec;
        st.hasSeq = false;
        st.lastSeq = 0;
    }
    outState = &st;
    return st.dec;
}

void VoiceEngine::DestroyCodecsLocked() {
    if (m_encoder) {
        opus_encoder_destroy(static_cast<OpusEncoder*>(m_encoder));
        m_encoder = nullptr;
    }
    for (auto& [pid, st] : m_decoders) {
        if (st.dec) {
            opus_decoder_destroy(static_cast<OpusDecoder*>(st.dec));
            st.dec = nullptr;
        }
    }
    m_decoders.clear();
}

void VoiceEngine::SetCaptureCallback(CaptureCallback cb) {
    std::lock_guard<std::mutex> lock(m_cbMutex);
    m_onCapture = std::move(cb);
}

void VoiceEngine::SetPTT(bool active) {
    m_pttActive.store(active);
}

void VoiceEngine::SetVolume(float volume) {
    m_volume.store(std::max(0.0f, std::min(2.0f, volume)));
}

void VoiceEngine::SetPeerDistance(uint8_t peerId, float meters) {
    std::lock_guard<std::mutex> lock(m_distMutex);
    m_peerDist[peerId] = meters;
}

void VoiceEngine::ClearPeerDistances() {
    std::lock_guard<std::mutex> lock(m_distMutex);
    m_peerDist.clear();
}

bool VoiceEngine::SetEnabled(bool enabled) {
    if (enabled == m_enabled.load()) return true;
    if (!enabled) {
        m_enabled.store(false);
        m_pttActive.store(false);
        CloseDevices();
        std::lock_guard<std::mutex> lock(m_codecMutex);
        DestroyCodecsLocked();
        return true;
    }
    {
        std::lock_guard<std::mutex> lock(m_codecMutex);
        if (!EnsureEncoderLocked()) {
            m_enabled.store(false);
            return false;
        }
    }
    if (!OpenDevices()) {
        m_enabled.store(false);
        return false;
    }
    m_enabled.store(true);
    return true;
}

bool VoiceEngine::OpenDevices() {
    std::lock_guard<std::mutex> lock(m_audioMutex);
    WAVEFORMATEX fmt{};
    fmt.wFormatTag = WAVE_FORMAT_PCM;
    fmt.nChannels = 1;
    fmt.nSamplesPerSec = kVoiceSampleRate;
    fmt.wBitsPerSample = 16;
    fmt.nBlockAlign = fmt.nChannels * (fmt.wBitsPerSample / 8);
    fmt.nAvgBytesPerSec = fmt.nSamplesPerSec * fmt.nBlockAlign;

    HWAVEOUT hOut = nullptr;
    if (waveOutOpen(&hOut, WAVE_MAPPER, &fmt, 0, 0, CALLBACK_NULL) == MMSYSERR_NOERROR) {
        m_waveOut = hOut;
        m_outBuffers.assign(kNumOutBuffers, std::vector<int16_t>(kVoiceFrameSamples, 0));
        m_outHdrs.assign(kNumOutBuffers, std::vector<uint8_t>(sizeof(WAVEHDR), 0));
        m_outCursor = 0;
    }

    HWAVEIN hIn = nullptr;
    if (waveInOpen(&hIn, WAVE_MAPPER, &fmt,
                   reinterpret_cast<DWORD_PTR>(&VoiceEngine::WaveInCallback),
                   reinterpret_cast<DWORD_PTR>(this), CALLBACK_FUNCTION) == MMSYSERR_NOERROR) {
        m_waveIn = hIn;
        m_inBuffers.assign(kNumInBuffers, std::vector<int16_t>(kVoiceFrameSamples, 0));
        m_inHdrs.assign(kNumInBuffers, std::vector<uint8_t>(sizeof(WAVEHDR), 0));
        for (size_t i = 0; i < kNumInBuffers; ++i) {
            auto* hdr = reinterpret_cast<WAVEHDR*>(m_inHdrs[i].data());
            hdr->lpData = reinterpret_cast<LPSTR>(m_inBuffers[i].data());
            hdr->dwBufferLength = static_cast<DWORD>(kVoiceFrameSamples * sizeof(int16_t));
            waveInPrepareHeader(hIn, hdr, sizeof(WAVEHDR));
            waveInAddBuffer(hIn, hdr, sizeof(WAVEHDR));
        }
        waveInStart(hIn);
    }

    return (m_waveIn != nullptr || m_waveOut != nullptr);
}

void VoiceEngine::CloseDevices() {
    std::lock_guard<std::mutex> lock(m_audioMutex);
    if (m_waveIn) {
        auto hIn = static_cast<HWAVEIN>(m_waveIn);
        m_waveIn = nullptr;
        waveInStop(hIn);
        waveInReset(hIn);
        for (auto& raw : m_inHdrs) {
            auto* hdr = reinterpret_cast<WAVEHDR*>(raw.data());
            if (hdr->dwFlags & WHDR_PREPARED) {
                waveInUnprepareHeader(hIn, hdr, sizeof(WAVEHDR));
            }
        }
        waveInClose(hIn);
    }
    if (m_waveOut) {
        auto hOut = static_cast<HWAVEOUT>(m_waveOut);
        m_waveOut = nullptr;
        waveOutReset(hOut);
        for (auto& raw : m_outHdrs) {
            auto* hdr = reinterpret_cast<WAVEHDR*>(raw.data());
            if (hdr->dwFlags & WHDR_PREPARED) {
                waveOutUnprepareHeader(hOut, hdr, sizeof(WAVEHDR));
            }
        }
        waveOutClose(hOut);
    }
    m_inBuffers.clear();
    m_inHdrs.clear();
    m_outBuffers.clear();
    m_outHdrs.clear();
}

void __stdcall VoiceEngine::WaveInCallback(void*, uint32_t uMsg, uintptr_t dwInstance,
                                           uintptr_t dwParam1, uintptr_t) {
    if (uMsg == WIM_DATA && dwInstance != 0 && dwParam1 != 0) {
        auto* self = reinterpret_cast<VoiceEngine*>(dwInstance);
        self->OnWaveInBlock(reinterpret_cast<void*>(dwParam1));
    }
}

bool VoiceEngine::EncodePcmForTest(const int16_t* pcm320, std::vector<uint8_t>& outPacket) {
    if (!pcm320) return false;
    std::lock_guard<std::mutex> lock(m_codecMutex);
    if (!EnsureEncoderLocked()) return false;
    uint8_t pkt[kVoiceMaxPacketBytes]{};
    uint16_t seq = m_txSeq++;
    pkt[0] = static_cast<uint8_t>(seq & 0xFF);
    pkt[1] = static_cast<uint8_t>((seq >> 8) & 0xFF);
    int n = opus_encode(static_cast<OpusEncoder*>(m_encoder),
                        pcm320, static_cast<int>(kVoiceFrameSamples),
                        pkt + 2, static_cast<opus_int32>(kVoiceMaxPacketBytes - 2));
    if (n <= 0) return false;
    outPacket.assign(pkt, pkt + 2 + n);
    return true;
}

bool VoiceEngine::DecodePacketForTest(uint8_t peerId, const uint8_t* pkt, size_t len,
                                      std::vector<int16_t>& outPcm320, bool& usedPlc) {
    usedPlc = false;
    if (!pkt || len <= 2) return false;
    uint16_t seq = static_cast<uint16_t>(pkt[0]) | (static_cast<uint16_t>(pkt[1]) << 8);
    std::lock_guard<std::mutex> lock(m_codecMutex);
    PeerDecoder* st = nullptr;
    auto* dec = static_cast<OpusDecoder*>(EnsureDecoderLocked(peerId, st));
    if (!dec || !st) return false;

    outPcm320.assign(kVoiceFrameSamples, 0);
    if (st->hasSeq) {
        uint16_t gap = static_cast<uint16_t>(seq - st->lastSeq);
        if (gap > 1 && gap <= 4) {
            // Try in-band FEC recovery for the immediately preceding lost frame
            int fecSamples = opus_decode(dec, pkt + 2, static_cast<opus_int32>(len - 2),
                                         outPcm320.data(), static_cast<int>(kVoiceFrameSamples), 1);
            if (fecSamples > 0) usedPlc = true;
        }
    }
    int decoded = opus_decode(dec, pkt + 2, static_cast<opus_int32>(len - 2),
                              outPcm320.data(), static_cast<int>(kVoiceFrameSamples), 0);
    st->hasSeq = true;
    st->lastSeq = seq;
    if (decoded <= 0) return false;
    outPcm320.resize(static_cast<size_t>(decoded));
    return true;
}

bool VoiceEngine::DecodePlcForTest(uint8_t peerId, std::vector<int16_t>& outPcm320) {
    std::lock_guard<std::mutex> lock(m_codecMutex);
    PeerDecoder* st = nullptr;
    auto* dec = static_cast<OpusDecoder*>(EnsureDecoderLocked(peerId, st));
    if (!dec) return false;
    outPcm320.assign(kVoiceFrameSamples, 0);
    int decoded = opus_decode(dec, nullptr, 0,
                              outPcm320.data(), static_cast<int>(kVoiceFrameSamples), 0);
    if (decoded <= 0) return false;
    outPcm320.resize(static_cast<size_t>(decoded));
    return true;
}

void VoiceEngine::OnWaveInBlock(void* hdrPtr) {
    if (!m_enabled.load()) return;
    auto* hdr = static_cast<WAVEHDR*>(hdrPtr);
    if (m_pttActive.load() && hdr->dwBytesRecorded >= 2) {
        int16_t pcm[kVoiceFrameSamples]{};
        size_t samples = std::min<size_t>(hdr->dwBytesRecorded / 2, kVoiceFrameSamples);
        std::memcpy(pcm, hdr->lpData, samples * sizeof(int16_t));

        std::vector<uint8_t> pkt;
        if (EncodePcmForTest(pcm, pkt)) {
            CaptureCallback cb;
            {
                std::lock_guard<std::mutex> lock(m_cbMutex);
                cb = m_onCapture;
            }
            if (cb) cb(pkt.data(), pkt.size());
        }
    }

    std::lock_guard<std::mutex> lock(m_audioMutex);
    if (m_waveIn && m_enabled.load()) {
        waveInAddBuffer(static_cast<HWAVEIN>(m_waveIn), hdr, sizeof(WAVEHDR));
    }
}

void VoiceEngine::PushRemoteAudio(uint8_t peerId, const uint8_t* opusPacket, size_t len) {
    if (!m_enabled.load() || !opusPacket || len <= 2) return;
    float dist = 0.0f;
    {
        std::lock_guard<std::mutex> lock(m_distMutex);
        auto it = m_peerDist.find(peerId);
        if (it != m_peerDist.end()) dist = it->second;
    }
    float gain = SpatialGain(dist) * m_volume.load();
    if (gain <= 0.005f) return;

    std::vector<int16_t> pcm;
    std::vector<int16_t> fecPcm;
    uint16_t seq = static_cast<uint16_t>(opusPacket[0]) | (static_cast<uint16_t>(opusPacket[1]) << 8);
    {
        std::lock_guard<std::mutex> lock(m_codecMutex);
        PeerDecoder* st = nullptr;
        auto* dec = static_cast<OpusDecoder*>(EnsureDecoderLocked(peerId, st));
        if (!dec || !st) return;

        if (st->hasSeq) {
            uint16_t gap = static_cast<uint16_t>(seq - st->lastSeq);
            if (gap == 2) {
                fecPcm.assign(kVoiceFrameSamples, 0);
                int n = opus_decode(dec, opusPacket + 2, static_cast<opus_int32>(len - 2),
                                    fecPcm.data(), static_cast<int>(kVoiceFrameSamples), 1);
                if (n <= 0) fecPcm.clear();
                else fecPcm.resize(static_cast<size_t>(n));
            } else if (gap > 2 && gap <= 4) {
                fecPcm.assign(kVoiceFrameSamples, 0);
                int n = opus_decode(dec, nullptr, 0,
                                    fecPcm.data(), static_cast<int>(kVoiceFrameSamples), 0);
                if (n <= 0) fecPcm.clear();
                else fecPcm.resize(static_cast<size_t>(n));
            }
        }

        pcm.assign(kVoiceFrameSamples, 0);
        int decoded = opus_decode(dec, opusPacket + 2, static_cast<opus_int32>(len - 2),
                                  pcm.data(), static_cast<int>(kVoiceFrameSamples), 0);
        st->hasSeq = true;
        st->lastSeq = seq;
        if (decoded <= 0) return;
        pcm.resize(static_cast<size_t>(decoded));
    }

    if (!fecPcm.empty()) {
        PlayPcmFrame(fecPcm.data(), fecPcm.size(), gain);
    }
    PlayPcmFrame(pcm.data(), pcm.size(), gain);
}

void VoiceEngine::PlayPcmFrame(const int16_t* pcm, size_t len, float gain) {
    std::lock_guard<std::mutex> lock(m_audioMutex);
    if (!m_waveOut || m_outBuffers.empty() || !pcm || len == 0) return;

    auto hOut = static_cast<HWAVEOUT>(m_waveOut);
    size_t idx = m_outCursor;
    m_outCursor = (m_outCursor + 1) % m_outBuffers.size();

    auto* hdr = reinterpret_cast<WAVEHDR*>(m_outHdrs[idx].data());
    if (hdr->dwFlags & WHDR_INQUEUE) return; // drop rather than stall
    if (hdr->dwFlags & WHDR_PREPARED) {
        waveOutUnprepareHeader(hOut, hdr, sizeof(WAVEHDR));
    }

    auto& buf = m_outBuffers[idx];
    size_t count = std::min(len, buf.size());
    for (size_t i = 0; i < count; ++i) {
        int32_t s = static_cast<int32_t>(static_cast<float>(pcm[i]) * gain);
        if (s > 32767) s = 32767;
        if (s < -32768) s = -32768;
        buf[i] = static_cast<int16_t>(s);
    }

    std::memset(hdr, 0, sizeof(WAVEHDR));
    hdr->lpData = reinterpret_cast<LPSTR>(buf.data());
    hdr->dwBufferLength = static_cast<DWORD>(count * sizeof(int16_t));
    waveOutPrepareHeader(hOut, hdr, sizeof(WAVEHDR));
    waveOutWrite(hOut, hdr, sizeof(WAVEHDR));
}

} // namespace nightlink
