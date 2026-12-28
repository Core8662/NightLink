#pragma once

#include <array>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <deque>
#include <functional>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

namespace nightlink {

inline constexpr uint8_t kMagic[4] = {'N', 'L', 'K', '1'};
inline constexpr uint16_t kProtocolVersion = 6;
inline constexpr uint16_t kDefaultPort = 27077;
inline constexpr uint16_t kDefaultRelayPort = 27078;
inline constexpr uint8_t kMaxPeers = 8; // Peer 0 = Host, Peers 1..7 = Clients
inline constexpr size_t kMaxNameLen = 32;
inline constexpr size_t kMaxRecordIdLen = 96;
inline constexpr size_t kMaxRoomCodeLen = 16;
inline constexpr size_t kMaxNpcBatch = 24;
inline constexpr size_t kMaxEventKindLen = 24;
inline constexpr size_t kMaxEventPayloadLen = 900;
inline constexpr size_t kMaxPacketSize = 1400;
inline constexpr size_t kKeySize = 32;
inline constexpr size_t kNonceSize = 24;
inline constexpr size_t kMacSize = 16;

enum class PacketType : uint8_t {
    Hello = 1,
    Welcome = 2,
    Leave = 3,
    Ping = 4,
    Pong = 5,
    State = 6,
    Event = 7,
    Ack = 8,
    PeerJoin = 9,
    PeerLeave = 10,
    Vehicle = 11,
    NpcBatch = 12,
    RelayReg = 13,
    Voice = 14,
    Encrypted = 15,
};

enum class Role : uint8_t {
    None = 0,
    Host = 1,
    Client = 2,
};

struct StateData {
    float x = 0.0f;
    float y = 0.0f;
    float z = 0.0f;
    float yaw = 0.0f;
    float pitch = 0.0f;
    float vx = 0.0f;
    float vy = 0.0f;
    float vz = 0.0f;
    int32_t flags = 0; // bit 0: crouch, bit 1: inVehicle, bit 2: aiming, bit 3: weaponDrawn, bit 5: downed
    float hp = 100.0f;
};

struct VehicleData {
    std::string recordId;
    float x = 0.0f;
    float y = 0.0f;
    float z = 0.0f;
    float rx = 0.0f;
    float ry = 0.0f;
    float rz = 0.0f;
    float rw = 1.0f;
    float vx = 0.0f;
    float vy = 0.0f;
    float vz = 0.0f;
    int32_t flags = 0; // bit 0: active/inVehicle, bit 1: headlights, bit 2: horn, bit 3: destroyed
};

struct NpcSnapshot {
    uint32_t netId = 0;
    std::string recordId;
    float x = 0.0f;
    float y = 0.0f;
    float z = 0.0f;
    float yaw = 0.0f;
    uint8_t hpPct = 100;
    uint8_t flags = 0; // bit 0: combat, bit 1: dead, bit 2: boss, bit 3: alerted
};

// 64-bit sliding anti-replay window (RFC 6479 style).
// Only advance AFTER AEAD authentication succeeds.
struct ReplayWindow {
    uint64_t maxCounter = 0;
    uint64_t bitmap = 0;

    bool WouldAccept(uint64_t counter) const {
        if (counter == 0) return false;
        if (counter > maxCounter) return true;
        uint64_t diff = maxCounter - counter;
        if (diff >= 64) return false;
        return ((bitmap >> diff) & 1ULL) == 0ULL;
    }

    void Accept(uint64_t counter) {
        if (counter == 0) return;
        if (counter > maxCounter) {
            uint64_t shift = counter - maxCounter;
            if (shift >= 64) bitmap = 1ULL;
            else bitmap = (bitmap << shift) | 1ULL;
            maxCounter = counter;
        } else {
            uint64_t diff = maxCounter - counter;
            if (diff < 64) bitmap |= (1ULL << diff);
        }
    }

    void Reset() {
        maxCounter = 0;
        bitmap = 0;
    }
};

class NetCore {
public:
    NetCore();
    ~NetCore();

    NetCore(const NetCore&) = delete;
    NetCore& operator=(const NetCore&) = delete;

    void SetRoomPassword(const std::string& password);
    std::string Host(uint16_t port, const std::string& playerName);
    std::string Join(const std::string& ip, uint16_t port, const std::string& playerName);
    std::string HostViaRelay(const std::string& relayIp, uint16_t relayPort,
                             const std::string& roomCode, const std::string& playerName);
    std::string JoinViaRelay(const std::string& relayIp, uint16_t relayPort,
                             const std::string& roomCode, const std::string& playerName);
    void Disconnect();

    bool SendState(const StateData& state);
    bool SendVehicle(const VehicleData& veh);
    bool SendNpcBatch(const std::string& compactBatch);
    bool SendVoice(const uint8_t* opusPacket, size_t len);
    bool SendEvent(const std::string& kind, const std::string& payload);

    // Returns smoothly interpolated state from per-peer snapshot ring buffer:
    //   "x|y|z|yaw|pitch|vx|vy|vz|flags|hp" (or "" if no samples)
    std::string GetInterpolatedState(uint8_t peerId, uint32_t delayMs = 60) const;
    void InjectStateSampleForTest(uint8_t peerId, uint64_t timeMs, const StateData& st);
    std::string InterpolateAtForTest(uint8_t peerId, uint64_t targetMs) const;

    // Monotonic clock & 200 ms capsule lag-compensation rewind validation
    uint64_t GetClockMs() const;
    bool ValidateHit(uint8_t targetPeerId, uint32_t rewindMs,
                     float hitX, float hitY, float hitZ, float maxRadius) const;
    bool ValidateHitAtForTest(uint8_t targetPeerId, uint64_t targetMs,
                              float hitX, float hitY, float hitZ, float maxRadius) const;

    // Security & crypto test helpers
    uint64_t GetTamperDrops() const { return m_tamperDrops.load(); }
    uint64_t GetReplayDrops() const { return m_replayDrops.load(); }
    std::vector<uint8_t> GetLastTxPacketForTest() const;
    void InjectRawPacketForTest(const uint8_t* data, size_t len,
                                const std::string& fromIp, uint16_t fromPort);

    void SetVoiceCallback(std::function<void(uint8_t peerId, const uint8_t* opusPacket, size_t len)> cb);
    uint64_t GetVoicePacketsReceived() const { return m_voiceRxCount.load(); }

    // Drains up to maxMessages queued messages as newline-delimited pipe-separated lines:
    //   J|peerId|name
    //   L|peerId|reason
    //   S|peerId|x|y|z|yaw|pitch|vx|vy|vz|flags|hp
    //   V|peerId|recordId|x|y|z|rx|ry|rz|rw|vx|vy|vz|flags
    //   N|ownerId|netId|recordId|x|y|z|yaw|hpPct|flags
    //   E|peerId|kind|payload
    std::string Poll(size_t maxMessages = 64);

    // "role|connected|localId|peerCount|pingMs|lastError"
    std::string GetStatus() const;

    // "lossPct|txKbps|rxKbps|jitterMs|txPkts|rxPkts|tamperDrops|replayDrops"
    std::string GetNetStats() const;

    bool IsRunning() const { return m_running.load(); }

private:
    struct Endpoint {
        uint32_t addr = 0;
        uint16_t port = 0;
        std::string Key() const;
    };

    struct PendingReliable {
        uint32_t seq = 0;
        uint8_t targetPeerId = 0;
        Endpoint target;
        PacketType innerType = PacketType::Event;
        uint8_t senderId = 0;
        std::vector<uint8_t> innerPayload;
        std::chrono::steady_clock::time_point lastSend;
        uint32_t retries = 0;
    };

    struct PeerInfo {
        uint8_t id = 0;
        uint32_t token = 0;
        std::string name;
        Endpoint ep;
        std::chrono::steady_clock::time_point lastRecv;
        std::chrono::steady_clock::time_point lastPingSent;
        uint32_t pingMs = 0;
        uint32_t lastStateSeq = 0;
        uint32_t lastVehicleSeq = 0;
        uint32_t lastNpcSeq = 0;
        std::array<uint8_t, kKeySize> keyC2H{};
        std::array<uint8_t, kKeySize> keyH2C{};
        bool hasKeys = false;
        ReplayWindow replay;
        std::unordered_map<uint32_t, std::chrono::steady_clock::time_point> seenReliable;
    };

    struct TimedState {
        uint64_t recvMs = 0;
        StateData st;
    };

    static constexpr size_t kInterpBufferSize = 32; // >500 ms at 60 Hz for interpolation & 200 ms rewind
    void PushStateSampleLocked(uint8_t peerId, uint64_t nowMs, const StateData& st);
    bool EvaluateInterpStateLocked(uint8_t peerId, uint64_t targetMs, StateData& out) const;
    std::string EvaluateInterpLocked(uint8_t peerId, uint64_t targetMs) const;
    bool ValidateHitAtLocked(uint8_t targetPeerId, uint64_t targetMs,
                             float hitX, float hitY, float hitZ, float maxRadius) const;
    static float LerpAngleDeg(float a, float b, float t);
    static std::string FormatInterpLine(const StateData& st);

    std::string StartHostInternal(uint16_t port, bool useRelay, const std::string& relayIp,
                                  uint16_t relayPort, const std::string& roomCode,
                                  const std::string& playerName);
    std::string StartClientInternal(const std::string& ip, uint16_t port, bool useRelay,
                                    const std::string& roomCode, const std::string& playerName);

    void WorkerLoop();
    void ProcessIncoming();
    void HandlePacket(const uint8_t* data, size_t len, const Endpoint& from);
    void HandleHostPacket(PacketType type, uint32_t seq, uint8_t peerId,
                          const uint8_t* payload, size_t payloadLen, const Endpoint& from);
    void HandleClientPacket(PacketType type, uint32_t seq, uint8_t peerId,
                            const uint8_t* payload, size_t payloadLen, const Endpoint& from);
    void MaintainReliableAndPings();
    void SendRelayReg(uint8_t roleByte);

    // NLK1 v6 crypto helpers (Monocypher X25519 + BLAKE2b + XChaCha20-Poly1305)
    static void RandomBytes(uint8_t* dst, size_t n);
    static void DeriveSessionKeys(const uint8_t shared[kKeySize], uint32_t token, uint64_t passHash,
                                  std::array<uint8_t, kKeySize>& keyC2H,
                                  std::array<uint8_t, kKeySize>& keyH2C);
    static void MakeNonce(uint8_t nonce[kNonceSize], uint64_t counter,
                          uint8_t senderId, uint8_t dirByte, const uint8_t key[kKeySize]);
    std::vector<uint8_t> SealPacket(const uint8_t key[kKeySize], uint64_t counter,
                                    uint8_t senderId, uint8_t dirByte,
                                    PacketType innerType, uint8_t innerPeerId, uint32_t innerSeq,
                                    const uint8_t* innerPayload, size_t innerPayloadLen);
    bool OpenPacket(const uint8_t key[kKeySize], uint8_t dirByte,
                    const uint8_t* outerData, size_t outerLen,
                    ReplayWindow& replay,
                    PacketType& innerType, uint8_t& innerPeerId, uint32_t& innerSeq,
                    std::vector<uint8_t>& innerPayload);
    void SendEncrypted(const uint8_t key[kKeySize], uint8_t senderId, uint8_t dirByte,
                       PacketType innerType, uint8_t innerPeerId, uint32_t innerSeq,
                       const uint8_t* innerPayload, size_t innerPayloadLen, const Endpoint& to);

    void SendRaw(const std::vector<uint8_t>& pkt, const Endpoint& to);
    void SendAck(uint32_t seq, uint8_t peerId, const Endpoint& to);
    void QueueReliable(const Endpoint& to, uint8_t targetPeerId, PacketType type,
                       uint8_t senderId, const std::vector<uint8_t>& payload);
    void EnqueueInbound(const std::string& line);
    void BroadcastToHostPeers(PacketType type, uint8_t senderId,
                              const std::vector<uint8_t>& payload,
                              bool reliable, uint8_t excludeId);
    void SetError(const std::string& err);
    void CloseSocketLocked();
    static bool WinsockInit();
    static bool ResolveIPv4(const std::string& ip, uint16_t port, Endpoint& out);
    static uint32_t GenerateToken();
    static uint64_t HashPassword(const std::string& password);
    static std::string SanitizeField(const std::string& s, size_t maxLen);
    static std::string SanitizeRoomCode(const std::string& s);
    static std::vector<uint8_t> BuildPacket(PacketType type, uint32_t seq, uint8_t peerId,
                                            const uint8_t* payload, size_t payloadLen);
    static bool IsSeqNewer(uint32_t s, uint32_t last);
    static std::string FormatStateLine(uint8_t peerId, const StateData& st);
    static std::string FormatVehicleLine(uint8_t peerId, const VehicleData& vd);
    static std::string FormatNpcLine(uint8_t ownerId, const NpcSnapshot& npc);
    static std::vector<uint8_t> EncodeEventPayload(uint8_t originId, const std::string& kind,
                                                   const std::string& payload);
    static bool DecodeEventPayload(const uint8_t* data, size_t len, uint8_t& originId,
                                   std::string& kind, std::string& payload);

    std::atomic<bool> m_running{false};
    std::atomic<bool> m_connected{false};
    std::atomic<bool> m_useRelay{false};
    std::atomic<Role> m_role{Role::None};
    std::atomic<uint8_t> m_localId{0};
    std::atomic<uint32_t> m_peerCount{0};
    std::atomic<uint32_t> m_pingMs{0};
    std::atomic<uint64_t> m_voiceRxCount{0};
    std::atomic<uint64_t> m_tamperDrops{0};
    std::atomic<uint64_t> m_replayDrops{0};

    std::mutex m_voiceCbMutex;
    std::function<void(uint8_t peerId, const uint8_t* opusPacket, size_t len)> m_voiceCb;

    uintptr_t m_socket = ~uintptr_t(0);
    std::mutex m_sockMutex;

    std::thread m_worker;

    mutable std::mutex m_stateMutex;
    std::string m_localName;
    std::string m_roomCode;
    uint64_t m_roomPassHash = 0;
    Endpoint m_hostEp;
    Endpoint m_relayEp;
    uint32_t m_clientToken = 0;
    // NLK1 v6 session crypto state
    std::array<uint8_t, kKeySize> m_localPrivKey{};
    std::array<uint8_t, kKeySize> m_localPubKey{};
    std::array<uint8_t, kKeySize> m_roomKey{};
    std::array<uint8_t, kKeySize> m_clientKeyC2H{};
    std::array<uint8_t, kKeySize> m_clientKeyH2C{};
    bool m_clientHasKeys = false;
    ReplayWindow m_clientRoomReplay;
    uint64_t m_nextTxCounter = 1;
    uint32_t m_statePaceSkip = 0;
    std::vector<uint8_t> m_lastTxPacket;
    std::string m_lastError;
    uint32_t m_nextStateSeq = 1;
    uint32_t m_nextReliableSeq = 1;
    uint8_t m_nextPeerId = 1;
    bool m_authRejected = false;
    bool m_reconnecting = false;
    uint32_t m_reconnectAttempts = 0;
    std::chrono::steady_clock::time_point m_lastReconnectSent{};
    std::chrono::steady_clock::time_point m_lastHelloSent{};
    std::chrono::steady_clock::time_point m_lastRelayRegSent{};
    std::chrono::steady_clock::time_point m_lastHostRecv{};
    std::chrono::steady_clock::time_point m_lastPingSent{};
    // Rolling network telemetry
    std::chrono::steady_clock::time_point m_statsWindowStart{};
    uint64_t m_txBytesWindow = 0;
    uint64_t m_rxBytesWindow = 0;
    float m_txKbps = 0.0f;
    float m_rxKbps = 0.0f;
    uint64_t m_txPackets = 0;
    uint64_t m_rxPackets = 0;
    uint64_t m_reliableSent = 0;
    uint64_t m_reliableRetried = 0;
    uint32_t m_lastRttMs = 0;
    float m_jitterMs = 0.0f;
    std::unordered_map<uint8_t, PeerInfo> m_peers;
    std::unordered_map<std::string, uint8_t> m_epToPeer;
    std::unordered_map<uint32_t, uint8_t> m_tokenToPeer;
    std::vector<PendingReliable> m_pending;
    std::unordered_map<uint32_t, std::chrono::steady_clock::time_point> m_clientSeenReliable;
    std::unordered_map<uint8_t, uint32_t> m_clientPeerStateSeq;
    std::unordered_map<uint8_t, uint32_t> m_clientPeerVehicleSeq;
    std::unordered_map<uint8_t, uint32_t> m_clientPeerNpcSeq;
    std::unordered_map<uint8_t, std::deque<TimedState>> m_interpBuffers;

    std::mutex m_inboundMutex;
    std::deque<std::string> m_inbound;
};

} // namespace nightlink
