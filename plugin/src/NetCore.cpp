#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <bcrypt.h>

#include "NetCore.hpp"
#include "crypto/monocypher.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <sstream>

namespace nightlink {

namespace {

constexpr size_t kHeaderSize = 10; // 4 magic + 1 type + 1 peerId + 4 seq
constexpr size_t kInnerHeaderSize = 6; // 1 innerType + 1 innerPeerId + 4 innerSeq
constexpr size_t kEncOverhead = 8 + kMacSize + kInnerHeaderSize; // counter(8) + mac(16) + innerHdr(6)
constexpr uint8_t kDirHostToClients = 0x00;
constexpr uint8_t kDirClientToHost = 0x01;
constexpr uint32_t kMaxRewindMs = 200u;
constexpr size_t kCongestionPendingThreshold = 16;
constexpr auto kRetryInterval = std::chrono::milliseconds(150);
constexpr uint32_t kMaxRetries = 10;
constexpr auto kPingInterval = std::chrono::seconds(2);
constexpr auto kReconnectThreshold = std::chrono::seconds(5);
constexpr auto kReconnectRetryInterval = std::chrono::milliseconds(1500);
constexpr uint32_t kMaxReconnectAttempts = 3;
constexpr auto kPeerTimeout = std::chrono::seconds(10);
constexpr auto kHelloInterval = std::chrono::milliseconds(400);
constexpr auto kRelayRegInterval = std::chrono::seconds(3);
constexpr auto kDedupRetention = std::chrono::seconds(15);
constexpr size_t kMaxInboundQueue = 512;

void WriteU16(std::vector<uint8_t>& buf, uint16_t v) {
    buf.push_back(static_cast<uint8_t>(v & 0xFF));
    buf.push_back(static_cast<uint8_t>((v >> 8) & 0xFF));
}

void WriteU32(std::vector<uint8_t>& buf, uint32_t v) {
    buf.push_back(static_cast<uint8_t>(v & 0xFF));
    buf.push_back(static_cast<uint8_t>((v >> 8) & 0xFF));
    buf.push_back(static_cast<uint8_t>((v >> 16) & 0xFF));
    buf.push_back(static_cast<uint8_t>((v >> 24) & 0xFF));
}

void WriteU64(std::vector<uint8_t>& buf, uint64_t v) {
    for (int i = 0; i < 8; ++i) {
        buf.push_back(static_cast<uint8_t>((v >> (i * 8)) & 0xFF));
    }
}

void WriteBytes(std::vector<uint8_t>& buf, const void* src, size_t n) {
    const auto* b = static_cast<const uint8_t*>(src);
    buf.insert(buf.end(), b, b + n);
}

uint16_t ReadU16(const uint8_t* p) {
    return static_cast<uint16_t>(p[0]) | (static_cast<uint16_t>(p[1]) << 8);
}

uint32_t ReadU32(const uint8_t* p) {
    return static_cast<uint32_t>(p[0]) |
           (static_cast<uint32_t>(p[1]) << 8) |
           (static_cast<uint32_t>(p[2]) << 16) |
           (static_cast<uint32_t>(p[3]) << 24);
}

uint64_t ReadU64(const uint8_t* p) {
    uint64_t v = 0;
    for (int i = 0; i < 8; ++i) {
        v |= static_cast<uint64_t>(p[i]) << (i * 8);
    }
    return v;
}

uint64_t NowMicros() {
    auto now = std::chrono::steady_clock::now().time_since_epoch();
    return static_cast<uint64_t>(
        std::chrono::duration_cast<std::chrono::microseconds>(now).count());
}

uint64_t NowMillis() {
    return NowMicros() / 1000ULL;
}

std::vector<uint8_t> EncodeState(uint8_t originId, const StateData& st) {
    std::vector<uint8_t> out;
    out.reserve(1 + sizeof(StateData));
    out.push_back(originId);
    WriteBytes(out, &st.x, 4);
    WriteBytes(out, &st.y, 4);
    WriteBytes(out, &st.z, 4);
    WriteBytes(out, &st.yaw, 4);
    WriteBytes(out, &st.pitch, 4);
    WriteBytes(out, &st.vx, 4);
    WriteBytes(out, &st.vy, 4);
    WriteBytes(out, &st.vz, 4);
    WriteU32(out, static_cast<uint32_t>(st.flags));
    WriteBytes(out, &st.hp, 4);
    return out;
}

bool DecodeState(const uint8_t* data, size_t len, uint8_t& originId, StateData& st) {
    if (len < 1 + 10 * 4) return false;
    originId = data[0];
    size_t off = 1;
    std::memcpy(&st.x, data + off, 4); off += 4;
    std::memcpy(&st.y, data + off, 4); off += 4;
    std::memcpy(&st.z, data + off, 4); off += 4;
    std::memcpy(&st.yaw, data + off, 4); off += 4;
    std::memcpy(&st.pitch, data + off, 4); off += 4;
    std::memcpy(&st.vx, data + off, 4); off += 4;
    std::memcpy(&st.vy, data + off, 4); off += 4;
    std::memcpy(&st.vz, data + off, 4); off += 4;
    st.flags = static_cast<int32_t>(ReadU32(data + off)); off += 4;
    std::memcpy(&st.hp, data + off, 4);
    return true;
}

std::vector<uint8_t> EncodeVehicle(uint8_t originId, const VehicleData& vd) {
    std::string rec = vd.recordId.substr(0, std::min(vd.recordId.size(), kMaxRecordIdLen));
    for (char& c : rec) {
        if (c == '\r' || c == '\n' || c == '|') c = '_';
    }
    std::vector<uint8_t> out;
    out.reserve(2 + rec.size() + 11 * 4);
    out.push_back(originId);
    out.push_back(static_cast<uint8_t>(rec.size()));
    WriteBytes(out, rec.data(), rec.size());
    WriteBytes(out, &vd.x, 4);
    WriteBytes(out, &vd.y, 4);
    WriteBytes(out, &vd.z, 4);
    WriteBytes(out, &vd.rx, 4);
    WriteBytes(out, &vd.ry, 4);
    WriteBytes(out, &vd.rz, 4);
    WriteBytes(out, &vd.rw, 4);
    WriteBytes(out, &vd.vx, 4);
    WriteBytes(out, &vd.vy, 4);
    WriteBytes(out, &vd.vz, 4);
    WriteU32(out, static_cast<uint32_t>(vd.flags));
    return out;
}

bool DecodeVehicle(const uint8_t* data, size_t len, uint8_t& originId, VehicleData& vd) {
    if (len < 2) return false;
    originId = data[0];
    size_t rlen = data[1];
    if (rlen > kMaxRecordIdLen || len < 2 + rlen + 11 * 4) return false;
    vd.recordId.assign(reinterpret_cast<const char*>(data + 2), rlen);
    size_t off = 2 + rlen;
    std::memcpy(&vd.x, data + off, 4); off += 4;
    std::memcpy(&vd.y, data + off, 4); off += 4;
    std::memcpy(&vd.z, data + off, 4); off += 4;
    std::memcpy(&vd.rx, data + off, 4); off += 4;
    std::memcpy(&vd.ry, data + off, 4); off += 4;
    std::memcpy(&vd.rz, data + off, 4); off += 4;
    std::memcpy(&vd.rw, data + off, 4); off += 4;
    std::memcpy(&vd.vx, data + off, 4); off += 4;
    std::memcpy(&vd.vy, data + off, 4); off += 4;
    std::memcpy(&vd.vz, data + off, 4); off += 4;
    vd.flags = static_cast<int32_t>(ReadU32(data + off));
    return true;
}

std::vector<NpcSnapshot> ParseCompactNpcBatch(const std::string& batch) {
    std::vector<NpcSnapshot> out;
    size_t start = 0;
    while (start < batch.size() && out.size() < kMaxNpcBatch) {
        size_t semi = batch.find(';', start);
        std::string item = (semi == std::string::npos) ? batch.substr(start) : batch.substr(start, semi - start);
        start = (semi == std::string::npos) ? batch.size() : semi + 1;
        if (item.empty()) continue;

        std::vector<std::string> f;
        size_t p = 0;
        while (p <= item.size()) {
            size_t c = item.find(',', p);
            if (c == std::string::npos) {
                f.push_back(item.substr(p));
                break;
            }
            f.push_back(item.substr(p, c - p));
            p = c + 1;
        }
        if (f.size() < 8) continue;

        NpcSnapshot npc;
        npc.netId = static_cast<uint32_t>(std::strtoul(f[0].c_str(), nullptr, 10));
        npc.recordId = f[1].substr(0, std::min(f[1].size(), kMaxRecordIdLen));
        for (char& ch : npc.recordId) {
            if (ch == '\r' || ch == '\n' || ch == '|' || ch == ';') ch = '_';
        }
        npc.x = std::strtof(f[2].c_str(), nullptr);
        npc.y = std::strtof(f[3].c_str(), nullptr);
        npc.z = std::strtof(f[4].c_str(), nullptr);
        npc.yaw = std::strtof(f[5].c_str(), nullptr);
        int hp = std::atoi(f[6].c_str());
        npc.hpPct = static_cast<uint8_t>(std::max(0, std::min(100, hp)));
        npc.flags = static_cast<uint8_t>(std::atoi(f[7].c_str()) & 0xFF);
        out.push_back(std::move(npc));
    }
    return out;
}

std::vector<uint8_t> EncodeNpcBatch(uint8_t originId, const std::vector<NpcSnapshot>& npcs) {
    std::vector<uint8_t> out;
    out.reserve(2 + npcs.size() * 64);
    out.push_back(originId);
    uint8_t count = static_cast<uint8_t>(std::min(npcs.size(), kMaxNpcBatch));
    out.push_back(count);
    for (uint8_t i = 0; i < count; ++i) {
        const auto& n = npcs[i];
        size_t entrySize = 4 + 1 + n.recordId.size() + 16 + 2;
        if (out.size() + entrySize + kHeaderSize > kMaxPacketSize) {
            out[1] = i;
            break;
        }
        WriteU32(out, n.netId);
        out.push_back(static_cast<uint8_t>(n.recordId.size()));
        WriteBytes(out, n.recordId.data(), n.recordId.size());
        WriteBytes(out, &n.x, 4);
        WriteBytes(out, &n.y, 4);
        WriteBytes(out, &n.z, 4);
        WriteBytes(out, &n.yaw, 4);
        out.push_back(n.hpPct);
        out.push_back(n.flags);
    }
    return out;
}

bool DecodeNpcBatch(const uint8_t* data, size_t len, uint8_t& originId, std::vector<NpcSnapshot>& npcs) {
    if (len < 2) return false;
    originId = data[0];
    uint8_t count = data[1];
    size_t off = 2;
    npcs.clear();
    npcs.reserve(count);
    for (uint8_t i = 0; i < count; ++i) {
        if (off + 5 > len) return false;
        NpcSnapshot n;
        n.netId = ReadU32(data + off); off += 4;
        size_t rlen = data[off++];
        if (rlen > kMaxRecordIdLen || off + rlen + 18 > len) return false;
        n.recordId.assign(reinterpret_cast<const char*>(data + off), rlen);
        off += rlen;
        std::memcpy(&n.x, data + off, 4); off += 4;
        std::memcpy(&n.y, data + off, 4); off += 4;
        std::memcpy(&n.z, data + off, 4); off += 4;
        std::memcpy(&n.yaw, data + off, 4); off += 4;
        n.hpPct = data[off++];
        n.flags = data[off++];
        npcs.push_back(std::move(n));
    }
    return true;
}

std::string SafeRole(Role r) {
    switch (r) {
        case Role::Host: return "host";
        case Role::Client: return "client";
        default: return "idle";
    }
}

} // namespace

std::string NetCore::Endpoint::Key() const {
    return std::to_string(addr) + ":" + std::to_string(port);
}

NetCore::NetCore() = default;

NetCore::~NetCore() {
    Disconnect();
}

bool NetCore::WinsockInit() {
    static std::once_flag once;
    static bool ok = false;
    std::call_once(once, []() {
        WSADATA wsa{};
        ok = (WSAStartup(MAKEWORD(2, 2), &wsa) == 0);
    });
    return ok;
}

bool NetCore::ResolveIPv4(const std::string& ip, uint16_t port, Endpoint& out) {
    addrinfo hints{};
    hints.ai_family = AF_INET;
    hints.ai_socktype = SOCK_DGRAM;
    hints.ai_protocol = IPPROTO_UDP;
    addrinfo* res = nullptr;
    std::string portStr = std::to_string(port);
    if (getaddrinfo(ip.c_str(), portStr.c_str(), &hints, &res) != 0 || !res) {
        return false;
    }
    auto* sin = reinterpret_cast<sockaddr_in*>(res->ai_addr);
    out.addr = sin->sin_addr.s_addr;
    out.port = sin->sin_port;
    freeaddrinfo(res);
    return true;
}

uint32_t NetCore::GenerateToken() {
    uint64_t t = NowMicros() ^ (static_cast<uint64_t>(std::rand()) << 16) ^
                 static_cast<uint64_t>(GetCurrentProcessId());
    uint32_t tok = static_cast<uint32_t>((t ^ (t >> 32)) & 0xFFFFFFFFu);
    return tok == 0 ? 1u : tok;
}

uint64_t NetCore::HashPassword(const std::string& password) {
    if (password.empty()) return 0ULL;
    // Domain-separated BLAKE2b-64 PIN hash (NLK1 v6)
    static constexpr uint8_t kDomain[] = "NLK1_PIN_V6";
    uint8_t digest[8]{};
    crypto_blake2b_ctx ctx;
    crypto_blake2b_init(&ctx, sizeof(digest));
    crypto_blake2b_update(&ctx, kDomain, sizeof(kDomain) - 1);
    crypto_blake2b_update(&ctx, reinterpret_cast<const uint8_t*>(password.data()), password.size());
    crypto_blake2b_final(&ctx, digest);
    uint64_t h = ReadU64(digest);
    return h == 0ULL ? 1ULL : h;
}

void NetCore::RandomBytes(uint8_t* dst, size_t n) {
    if (!dst || n == 0) return;
    NTSTATUS st = BCryptGenRandom(nullptr, dst, static_cast<ULONG>(n), BCRYPT_USE_SYSTEM_PREFERRED_RNG);
    if (st != 0) {
        // Fallback entropy mixer if CNG unavailable
        uint64_t seed = NowMicros() ^ (static_cast<uint64_t>(GetCurrentProcessId()) << 24);
        for (size_t i = 0; i < n; ++i) {
            seed = seed * 6364136223846793005ULL + 1442695040888963407ULL;
            dst[i] = static_cast<uint8_t>(seed >> 33);
        }
    }
}

void NetCore::DeriveSessionKeys(const uint8_t shared[kKeySize], uint32_t token, uint64_t passHash,
                                std::array<uint8_t, kKeySize>& keyC2H,
                                std::array<uint8_t, kKeySize>& keyH2C) {
    auto deriveOne = [&](const char* label, std::array<uint8_t, kKeySize>& out) {
        uint8_t msg[32]{};
        size_t llen = std::strlen(label);
        std::memcpy(msg, label, llen);
        for (int i = 0; i < 4; ++i) msg[llen + i] = static_cast<uint8_t>((token >> (i * 8)) & 0xFF);
        for (int i = 0; i < 8; ++i) msg[llen + 4 + i] = static_cast<uint8_t>((passHash >> (i * 8)) & 0xFF);
        crypto_blake2b_keyed(out.data(), kKeySize, shared, kKeySize, msg, llen + 12);
    };
    deriveOne("NLK1v6-C2H", keyC2H);
    deriveOne("NLK1v6-H2C", keyH2C);
}

void NetCore::MakeNonce(uint8_t nonce[kNonceSize], uint64_t counter,
                        uint8_t senderId, uint8_t dirByte, const uint8_t key[kKeySize]) {
    for (int i = 0; i < 8; ++i) nonce[i] = static_cast<uint8_t>((counter >> (i * 8)) & 0xFF);
    nonce[8] = senderId;
    nonce[9] = dirByte;
    std::memcpy(nonce + 10, key, kNonceSize - 10);
}

std::vector<uint8_t> NetCore::SealPacket(const uint8_t key[kKeySize], uint64_t counter,
                                         uint8_t senderId, uint8_t dirByte,
                                         PacketType innerType, uint8_t innerPeerId, uint32_t innerSeq,
                                         const uint8_t* innerPayload, size_t innerPayloadLen) {
    std::vector<uint8_t> plain;
    plain.reserve(kInnerHeaderSize + innerPayloadLen);
    plain.push_back(static_cast<uint8_t>(innerType));
    plain.push_back(innerPeerId);
    WriteU32(plain, innerSeq);
    if (innerPayload && innerPayloadLen > 0) {
        plain.insert(plain.end(), innerPayload, innerPayload + innerPayloadLen);
    }

    // Outer header (10B) + counter (8B) = AAD (18B)
    std::vector<uint8_t> out;
    out.reserve(kHeaderSize + 8 + kMacSize + plain.size());
    out.insert(out.end(), kMagic, kMagic + 4);
    out.push_back(static_cast<uint8_t>(PacketType::Encrypted));
    out.push_back(senderId);
    WriteU32(out, static_cast<uint32_t>(counter & 0xFFFFFFFFu));
    WriteU64(out, counter);

    uint8_t nonce[kNonceSize]{};
    MakeNonce(nonce, counter, senderId, dirByte, key);

    size_t macOff = out.size();
    out.resize(macOff + kMacSize + plain.size());
    crypto_aead_lock(out.data() + macOff + kMacSize, out.data() + macOff,
                     key, nonce,
                     out.data(), kHeaderSize + 8,
                     plain.data(), plain.size());
    return out;
}

bool NetCore::OpenPacket(const uint8_t key[kKeySize], uint8_t dirByte,
                         const uint8_t* outerData, size_t outerLen,
                         ReplayWindow& replay,
                         PacketType& innerType, uint8_t& innerPeerId, uint32_t& innerSeq,
                         std::vector<uint8_t>& innerPayload) {
    if (outerLen < kHeaderSize + kEncOverhead) return false;
    uint8_t senderId = outerData[5];
    uint64_t counter = ReadU64(outerData + kHeaderSize);

    // Check 64-bit sliding replay window BEFORE decrypting
    if (!replay.WouldAccept(counter)) {
        m_replayDrops.fetch_add(1);
        return false;
    }

    const uint8_t* mac = outerData + kHeaderSize + 8;
    const uint8_t* ct = mac + kMacSize;
    size_t ctLen = outerLen - (kHeaderSize + 8 + kMacSize);

    uint8_t nonce[kNonceSize]{};
    MakeNonce(nonce, counter, senderId, dirByte, key);

    std::vector<uint8_t> plain(ctLen);
    if (crypto_aead_unlock(plain.data(), mac, key, nonce,
                           outerData, kHeaderSize + 8, ct, ctLen) != 0) {
        m_tamperDrops.fetch_add(1);
        return false;
    }

    // Advance replay window ONLY AFTER AEAD authentication succeeds
    replay.Accept(counter);

    if (plain.size() < kInnerHeaderSize) return false;
    innerType = static_cast<PacketType>(plain[0]);
    innerPeerId = plain[1];
    innerSeq = ReadU32(plain.data() + 2);
    innerPayload.assign(plain.begin() + kInnerHeaderSize, plain.end());
    return true;
}

void NetCore::SendEncrypted(const uint8_t key[kKeySize], uint8_t senderId, uint8_t dirByte,
                            PacketType innerType, uint8_t innerPeerId, uint32_t innerSeq,
                            const uint8_t* innerPayload, size_t innerPayloadLen, const Endpoint& to) {
    uint64_t counter = 0;
    {
        std::lock_guard<std::mutex> lock(m_stateMutex);
        counter = m_nextTxCounter++;
    }
    auto pkt = SealPacket(key, counter, senderId, dirByte,
                          innerType, innerPeerId, innerSeq,
                          innerPayload, innerPayloadLen);
    SendRaw(pkt, to);
}

uint64_t NetCore::GetClockMs() const {
    return NowMillis();
}

bool NetCore::EvaluateInterpStateLocked(uint8_t peerId, uint64_t targetMs, StateData& out) const {
    auto it = m_interpBuffers.find(peerId);
    if (it == m_interpBuffers.end() || it->second.empty()) return false;
    const auto& buf = it->second;
    if (buf.size() == 1 || targetMs <= buf.front().recvMs) {
        out = buf.front().st;
        return true;
    }
    if (targetMs >= buf.back().recvMs) {
        const auto& last = buf.back();
        float extrapSec = static_cast<float>(std::min<uint64_t>(targetMs - last.recvMs, 100ULL)) / 1000.0f;
        out = last.st;
        out.x += out.vx * extrapSec;
        out.y += out.vy * extrapSec;
        out.z += out.vz * extrapSec;
        return true;
    }
    for (size_t i = 0; i + 1 < buf.size(); ++i) {
        const auto& a = buf[i];
        const auto& b = buf[i + 1];
        if (targetMs >= a.recvMs && targetMs <= b.recvMs) {
            uint64_t span = b.recvMs - a.recvMs;
            float t = (span > 0) ? static_cast<float>(targetMs - a.recvMs) / static_cast<float>(span) : 1.0f;
            out.x = a.st.x + (b.st.x - a.st.x) * t;
            out.y = a.st.y + (b.st.y - a.st.y) * t;
            out.z = a.st.z + (b.st.z - a.st.z) * t;
            out.yaw = LerpAngleDeg(a.st.yaw, b.st.yaw, t);
            out.pitch = a.st.pitch + (b.st.pitch - a.st.pitch) * t;
            out.vx = a.st.vx + (b.st.vx - a.st.vx) * t;
            out.vy = a.st.vy + (b.st.vy - a.st.vy) * t;
            out.vz = a.st.vz + (b.st.vz - a.st.vz) * t;
            out.flags = (t < 0.5f) ? a.st.flags : b.st.flags;
            out.hp = a.st.hp + (b.st.hp - a.st.hp) * t;
            return true;
        }
    }
    out = buf.back().st;
    return true;
}

bool NetCore::ValidateHitAtLocked(uint8_t targetPeerId, uint64_t targetMs,
                                  float hitX, float hitY, float hitZ, float maxRadius) const {
    StateData st;
    if (!EvaluateInterpStateLocked(targetPeerId, targetMs, st)) return false;
    // Vertical capsule segment from (st.x, st.y, st.z + 0.2) to (st.x, st.y, st.z + 1.85)
    float ay = st.z + 0.2f;
    float by = (st.flags & 1) ? (st.z + 1.35f) : (st.z + 1.85f); // lower capsule height if crouched
    float clampedZ = std::max(ay, std::min(by, hitZ));
    float dx = hitX - st.x;
    float dy = hitY - st.y;
    float dz = hitZ - clampedZ;
    float dist2 = dx * dx + dy * dy + dz * dz;
    float r = std::max(0.05f, maxRadius);
    return dist2 <= (r * r);
}

bool NetCore::ValidateHit(uint8_t targetPeerId, uint32_t rewindMs,
                          float hitX, float hitY, float hitZ, float maxRadius) const {
    uint32_t clamped = std::min<uint32_t>(rewindMs, kMaxRewindMs);
    uint64_t nowMs = NowMillis();
    uint64_t targetMs = (nowMs > clamped) ? (nowMs - clamped) : 0ULL;
    std::lock_guard<std::mutex> lock(m_stateMutex);
    return ValidateHitAtLocked(targetPeerId, targetMs, hitX, hitY, hitZ, maxRadius);
}

bool NetCore::ValidateHitAtForTest(uint8_t targetPeerId, uint64_t targetMs,
                                   float hitX, float hitY, float hitZ, float maxRadius) const {
    std::lock_guard<std::mutex> lock(m_stateMutex);
    return ValidateHitAtLocked(targetPeerId, targetMs, hitX, hitY, hitZ, maxRadius);
}

std::vector<uint8_t> NetCore::GetLastTxPacketForTest() const {
    std::lock_guard<std::mutex> lock(m_stateMutex);
    return m_lastTxPacket;
}

void NetCore::InjectRawPacketForTest(const uint8_t* data, size_t len,
                                     const std::string& fromIp, uint16_t fromPort) {
    if (!data || len == 0) return;
    Endpoint ep{};
    if (!ResolveIPv4(fromIp, fromPort, ep)) return;
    HandlePacket(data, len, ep);
}

void NetCore::SetRoomPassword(const std::string& password) {
    std::lock_guard<std::mutex> lock(m_stateMutex);
    m_roomPassHash = HashPassword(password);
}

std::string NetCore::SanitizeField(const std::string& s, size_t maxLen) {
    std::string out;
    out.reserve(std::min(s.size(), maxLen));
    for (char c : s) {
        if (out.size() >= maxLen) break;
        if (c == '\r' || c == '\n' || c == '|') out.push_back(' ');
        else out.push_back(c);
    }
    return out;
}

std::string NetCore::SanitizeRoomCode(const std::string& s) {
    std::string out;
    out.reserve(std::min(s.size(), kMaxRoomCodeLen));
    for (char c : s) {
        if (out.size() >= kMaxRoomCodeLen) break;
        unsigned char uc = static_cast<unsigned char>(c);
        if (std::isalnum(uc) || c == '-' || c == '_') {
            out.push_back(static_cast<char>(std::toupper(uc)));
        }
    }
    return out;
}

std::vector<uint8_t> NetCore::BuildPacket(PacketType type, uint32_t seq, uint8_t peerId,
                                          const uint8_t* payload, size_t payloadLen) {
    std::vector<uint8_t> pkt;
    pkt.reserve(kHeaderSize + payloadLen);
    pkt.insert(pkt.end(), kMagic, kMagic + 4);
    pkt.push_back(static_cast<uint8_t>(type));
    pkt.push_back(peerId);
    WriteU32(pkt, seq);
    if (payload && payloadLen > 0) {
        pkt.insert(pkt.end(), payload, payload + payloadLen);
    }
    return pkt;
}

bool NetCore::IsSeqNewer(uint32_t s, uint32_t last) {
    return (s != last) && (static_cast<int32_t>(s - last) > 0);
}

std::string NetCore::FormatStateLine(uint8_t peerId, const StateData& st) {
    char buf[256];
    std::snprintf(buf, sizeof(buf),
                  "S|%u|%.3f|%.3f|%.3f|%.3f|%.3f|%.3f|%.3f|%.3f|%d|%.1f",
                  static_cast<unsigned>(peerId),
                  st.x, st.y, st.z, st.yaw, st.pitch,
                  st.vx, st.vy, st.vz, st.flags, st.hp);
    return std::string(buf);
}

std::string NetCore::FormatInterpLine(const StateData& st) {
    char buf[256];
    std::snprintf(buf, sizeof(buf),
                  "%.3f|%.3f|%.3f|%.3f|%.3f|%.3f|%.3f|%.3f|%d|%.1f",
                  st.x, st.y, st.z, st.yaw, st.pitch,
                  st.vx, st.vy, st.vz, st.flags, st.hp);
    return std::string(buf);
}

float NetCore::LerpAngleDeg(float a, float b, float t) {
    float diff = std::fmod(b - a + 540.0f, 360.0f);
    if (diff < 0.0f) diff += 360.0f;
    diff -= 180.0f;
    float res = a + diff * t;
    res = std::fmod(res, 360.0f);
    if (res < 0.0f) res += 360.0f;
    return res;
}

void NetCore::PushStateSampleLocked(uint8_t peerId, uint64_t nowMs, const StateData& st) {
    auto& buf = m_interpBuffers[peerId];
    if (!buf.empty() && nowMs < buf.back().recvMs) {
        nowMs = buf.back().recvMs;
    }
    buf.push_back(TimedState{nowMs, st});
    while (buf.size() > kInterpBufferSize) {
        buf.pop_front();
    }
}

std::string NetCore::EvaluateInterpLocked(uint8_t peerId, uint64_t targetMs) const {
    auto it = m_interpBuffers.find(peerId);
    if (it == m_interpBuffers.end() || it->second.empty()) return {};
    const auto& buf = it->second;
    if (buf.size() == 1 || targetMs <= buf.front().recvMs) {
        return FormatInterpLine(buf.front().st);
    }
    if (targetMs >= buf.back().recvMs) {
        StateData out;
        if (!EvaluateInterpStateLocked(peerId, targetMs, out)) return {};
        return FormatInterpLine(out);
    }
    StateData out;
    if (!EvaluateInterpStateLocked(peerId, targetMs, out)) return {};
    return FormatInterpLine(out);
}

std::string NetCore::GetInterpolatedState(uint8_t peerId, uint32_t delayMs) const {
    uint32_t clamped = std::min<uint32_t>(delayMs, 250u);
    uint64_t nowMs = NowMillis();
    uint64_t targetMs = (nowMs > clamped) ? (nowMs - clamped) : 0ULL;
    std::lock_guard<std::mutex> lock(m_stateMutex);
    return EvaluateInterpLocked(peerId, targetMs);
}

void NetCore::InjectStateSampleForTest(uint8_t peerId, uint64_t timeMs, const StateData& st) {
    std::lock_guard<std::mutex> lock(m_stateMutex);
    PushStateSampleLocked(peerId, timeMs, st);
}

std::string NetCore::InterpolateAtForTest(uint8_t peerId, uint64_t targetMs) const {
    std::lock_guard<std::mutex> lock(m_stateMutex);
    return EvaluateInterpLocked(peerId, targetMs);
}

std::string NetCore::FormatVehicleLine(uint8_t peerId, const VehicleData& vd) {
    std::string rec = SanitizeField(vd.recordId, kMaxRecordIdLen);
    char buf[384];
    std::snprintf(buf, sizeof(buf),
                  "V|%u|%s|%.3f|%.3f|%.3f|%.4f|%.4f|%.4f|%.4f|%.3f|%.3f|%.3f|%d",
                  static_cast<unsigned>(peerId), rec.c_str(),
                  vd.x, vd.y, vd.z, vd.rx, vd.ry, vd.rz, vd.rw,
                  vd.vx, vd.vy, vd.vz, vd.flags);
    return std::string(buf);
}

std::string NetCore::FormatNpcLine(uint8_t ownerId, const NpcSnapshot& npc) {
    std::string rec = SanitizeField(npc.recordId, kMaxRecordIdLen);
    char buf[256];
    std::snprintf(buf, sizeof(buf),
                  "N|%u|%u|%s|%.2f|%.2f|%.2f|%.1f|%u|%u",
                  static_cast<unsigned>(ownerId),
                  static_cast<unsigned>(npc.netId),
                  rec.c_str(), npc.x, npc.y, npc.z, npc.yaw,
                  static_cast<unsigned>(npc.hpPct),
                  static_cast<unsigned>(npc.flags));
    return std::string(buf);
}

std::vector<uint8_t> NetCore::EncodeEventPayload(uint8_t originId, const std::string& kind,
                                                 const std::string& payload) {
    std::string k = SanitizeField(kind, kMaxEventKindLen);
    std::string p;
    p.reserve(std::min(payload.size(), kMaxEventPayloadLen));
    for (char c : payload) {
        if (p.size() >= kMaxEventPayloadLen) break;
        p.push_back((c == '\r' || c == '\n') ? ' ' : c);
    }
    std::vector<uint8_t> out;
    out.reserve(1 + 1 + k.size() + 2 + p.size());
    out.push_back(originId);
    out.push_back(static_cast<uint8_t>(k.size()));
    WriteBytes(out, k.data(), k.size());
    WriteU16(out, static_cast<uint16_t>(p.size()));
    WriteBytes(out, p.data(), p.size());
    return out;
}

bool NetCore::DecodeEventPayload(const uint8_t* data, size_t len, uint8_t& originId,
                                 std::string& kind, std::string& payload) {
    if (len < 4) return false;
    originId = data[0];
    size_t klen = data[1];
    if (len < 2 + klen + 2) return false;
    kind.assign(reinterpret_cast<const char*>(data + 2), klen);
    size_t plen = ReadU16(data + 2 + klen);
    if (len < 2 + klen + 2 + plen) return false;
    payload.assign(reinterpret_cast<const char*>(data + 2 + klen + 2), plen);
    return true;
}

void NetCore::SetError(const std::string& err) {
    std::lock_guard<std::mutex> lock(m_stateMutex);
    m_lastError = err;
}

void NetCore::CloseSocketLocked() {
    SOCKET s = static_cast<SOCKET>(m_socket);
    if (s != INVALID_SOCKET) {
        closesocket(s);
        m_socket = static_cast<uintptr_t>(INVALID_SOCKET);
    }
}

void NetCore::EnqueueInbound(const std::string& line) {
    std::lock_guard<std::mutex> lock(m_inboundMutex);
    if (m_inbound.size() >= kMaxInboundQueue) m_inbound.pop_front();
    m_inbound.push_back(line);
}

void NetCore::SendRaw(const std::vector<uint8_t>& pkt, const Endpoint& to) {
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = to.addr;
    addr.sin_port = to.port;

    int sent = 0;
    {
        std::lock_guard<std::mutex> lock(m_sockMutex);
        SOCKET s = static_cast<SOCKET>(m_socket);
        if (s == INVALID_SOCKET) return;
        sent = sendto(s, reinterpret_cast<const char*>(pkt.data()),
                      static_cast<int>(pkt.size()), 0,
                      reinterpret_cast<const sockaddr*>(&addr), sizeof(addr));
    }
    if (sent > 0) {
        std::lock_guard<std::mutex> lock(m_stateMutex);
        m_txBytesWindow += static_cast<uint64_t>(sent);
        m_txPackets++;
        m_lastTxPacket = pkt;
    }
}

void NetCore::SendAck(uint32_t seq, uint8_t peerId, const Endpoint& to) {
    Role r = m_role.load();
    uint8_t key[kKeySize]{};
    bool enc = false;
    uint8_t senderId = 0;
    uint8_t dirByte = kDirHostToClients;
    {
        std::lock_guard<std::mutex> lock(m_stateMutex);
        if (r == Role::Host) {
            std::memcpy(key, m_roomKey.data(), kKeySize);
            senderId = 0;
            dirByte = kDirHostToClients;
            enc = true;
        } else if (r == Role::Client && m_clientHasKeys) {
            std::memcpy(key, m_clientKeyC2H.data(), kKeySize);
            senderId = m_localId.load();
            dirByte = kDirClientToHost;
            enc = true;
        }
    }
    if (enc) {
        SendEncrypted(key, senderId, dirByte, PacketType::Ack, peerId, seq, nullptr, 0, to);
    } else {
        auto pkt = BuildPacket(PacketType::Ack, seq, peerId, nullptr, 0);
        SendRaw(pkt, to);
    }
}

void NetCore::SendRelayReg(uint8_t roleByte) {
    Endpoint relayEp;
    std::string room;
    uint64_t passHash = 0;
    {
        std::lock_guard<std::mutex> lock(m_stateMutex);
        relayEp = m_relayEp;
        room = m_roomCode;
        passHash = m_roomPassHash;
    }
    if (room.empty()) return;
    std::vector<uint8_t> pl;
    pl.push_back(roleByte);
    pl.push_back(static_cast<uint8_t>(room.size()));
    WriteBytes(pl, room.data(), room.size());
    WriteU64(pl, passHash);
    auto pkt = BuildPacket(PacketType::RelayReg, 0, m_localId.load(), pl.data(), pl.size());
    SendRaw(pkt, relayEp);
}

void NetCore::QueueReliable(const Endpoint& to, uint8_t targetPeerId, PacketType type,
                            uint8_t senderId, const std::vector<uint8_t>& payload) {
    uint32_t seq = 0;
    uint8_t key[kKeySize]{};
    uint8_t outerSender = 0;
    uint8_t dirByte = kDirHostToClients;
    bool useEnc = false;
    Role r = m_role.load();
    {
        std::lock_guard<std::mutex> lock(m_stateMutex);
        seq = m_nextReliableSeq++;
        m_reliableSent++;
        PendingReliable pr;
        pr.seq = seq;
        pr.targetPeerId = targetPeerId;
        pr.target = to;
        pr.innerType = type;
        pr.senderId = senderId;
        pr.innerPayload = payload;
        pr.lastSend = std::chrono::steady_clock::now();
        pr.retries = 0;
        m_pending.push_back(std::move(pr));

        if (r == Role::Host) {
            std::memcpy(key, m_roomKey.data(), kKeySize);
            outerSender = 0;
            dirByte = kDirHostToClients;
            useEnc = true;
        } else if (r == Role::Client && m_clientHasKeys) {
            std::memcpy(key, m_clientKeyC2H.data(), kKeySize);
            outerSender = m_localId.load();
            dirByte = kDirClientToHost;
            useEnc = true;
        }
    }
    if (useEnc) {
        SendEncrypted(key, outerSender, dirByte, type, senderId, seq, payload.data(), payload.size(), to);
    } else {
        auto pkt = BuildPacket(type, seq, senderId, payload.data(), payload.size());
        SendRaw(pkt, to);
    }
}

void NetCore::BroadcastToHostPeers(PacketType type, uint8_t senderId,
                                   const std::vector<uint8_t>& payload,
                                   bool reliable, uint8_t excludeId) {
    bool relay = m_useRelay.load();
    if (relay) {
        Endpoint relayEp;
        bool hasPeers = false;
        uint8_t rkey[kKeySize]{};
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            relayEp = m_relayEp;
            std::memcpy(rkey, m_roomKey.data(), kKeySize);
            for (const auto& [id, info] : m_peers) {
                if (id != excludeId) { hasPeers = true; break; }
            }
        }
        if (!hasPeers) return;
        if (reliable) {
            QueueReliable(relayEp, 0xFF, type, senderId, payload);
        } else {
            uint32_t seq = 0;
            {
                std::lock_guard<std::mutex> lock(m_stateMutex);
                seq = m_nextStateSeq++;
            }
            SendEncrypted(rkey, 0, kDirHostToClients, type, senderId, seq,
                          payload.data(), payload.size(), relayEp);
        }
        return;
    }

    std::vector<std::pair<uint8_t, Endpoint>> targets;
    uint8_t rkey[kKeySize]{};
    {
        std::lock_guard<std::mutex> lock(m_stateMutex);
        std::memcpy(rkey, m_roomKey.data(), kKeySize);
        for (const auto& [id, info] : m_peers) {
            if (id != excludeId) targets.emplace_back(id, info.ep);
        }
    }
    for (const auto& [id, ep] : targets) {
        if (reliable) {
            QueueReliable(ep, id, type, senderId, payload);
        } else {
            uint32_t seq = 0;
            {
                std::lock_guard<std::mutex> lock(m_stateMutex);
                seq = m_nextStateSeq++;
            }
            SendEncrypted(rkey, 0, kDirHostToClients, type, senderId, seq,
                          payload.data(), payload.size(), ep);
        }
    }
}

std::string NetCore::StartHostInternal(uint16_t port, bool useRelay, const std::string& relayIp,
                                       uint16_t relayPort, const std::string& roomCode,
                                       const std::string& playerName) {
    Disconnect();
    if (!WinsockInit()) {
        SetError("WSAStartup failed");
        return "error: WSAStartup failed";
    }

    Endpoint relayEp{};
    std::string cleanRoom;
    if (useRelay) {
        cleanRoom = SanitizeRoomCode(roomCode);
        if (cleanRoom.empty()) return "error: invalid room code";
        if (!ResolveIPv4(relayIp, relayPort, relayEp)) {
            std::string err = "error: invalid relay host '" + relayIp + "'";
            SetError(err);
            return err;
        }
    }

    SOCKET s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (s == INVALID_SOCKET) {
        std::string err = "error: socket failed (" + std::to_string(WSAGetLastError()) + ")";
        SetError(err);
        return err;
    }

    u_long nonBlock = 1;
    ioctlsocket(s, FIONBIO, &nonBlock);
    BOOL reuse = TRUE;
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, reinterpret_cast<const char*>(&reuse), sizeof(reuse));

    sockaddr_in bindAddr{};
    bindAddr.sin_family = AF_INET;
    bindAddr.sin_addr.s_addr = htonl(INADDR_ANY);
    bindAddr.sin_port = htons(useRelay ? 0 : port);

    if (bind(s, reinterpret_cast<const sockaddr*>(&bindAddr), sizeof(bindAddr)) == SOCKET_ERROR) {
        int code = WSAGetLastError();
        closesocket(s);
        std::string err = "error: bind failed (" + std::to_string(code) + ")";
        SetError(err);
        return err;
    }

    {
        std::lock_guard<std::mutex> lock(m_sockMutex);
        m_socket = static_cast<uintptr_t>(s);
    }
    {
        std::lock_guard<std::mutex> lock(m_stateMutex);
        m_localName = SanitizeField(playerName.empty() ? "Host" : playerName, kMaxNameLen);
        m_roomCode = cleanRoom;
        m_relayEp = relayEp;
        m_lastError.clear();
        m_nextStateSeq = 1;
        m_nextReliableSeq = 1;
        m_nextPeerId = 1;
        // Generate ephemeral X25519 keypair + random room key for NLK1 v6
        RandomBytes(m_localPrivKey.data(), kKeySize);
        crypto_x25519_public_key(m_localPubKey.data(), m_localPrivKey.data());
        RandomBytes(m_roomKey.data(), kKeySize);
        m_clientKeyC2H.fill(0);
        m_clientKeyH2C.fill(0);
        m_clientHasKeys = false;
        m_clientRoomReplay.Reset();
        m_nextTxCounter = 1;
        m_statePaceSkip = 0;
        m_lastTxPacket.clear();
        m_tamperDrops.store(0);
        m_replayDrops.store(0);
        m_authRejected = false;
        m_reconnecting = false;
        m_reconnectAttempts = 0;
        m_lastReconnectSent = std::chrono::steady_clock::time_point{};
        m_lastRelayRegSent = std::chrono::steady_clock::time_point{};
        m_statsWindowStart = std::chrono::steady_clock::now();
        m_txBytesWindow = 0;
        m_rxBytesWindow = 0;
        m_txKbps = 0.0f;
        m_rxKbps = 0.0f;
        m_txPackets = 0;
        m_rxPackets = 0;
        m_reliableSent = 0;
        m_reliableRetried = 0;
        m_lastRttMs = 0;
        m_jitterMs = 0.0f;
        m_peers.clear();
        m_epToPeer.clear();
        m_tokenToPeer.clear();
        m_pending.clear();
        m_clientSeenReliable.clear();
        m_clientPeerStateSeq.clear();
        m_clientPeerVehicleSeq.clear();
        m_clientPeerNpcSeq.clear();
        m_interpBuffers.clear();
    }
    {
        std::lock_guard<std::mutex> lock(m_inboundMutex);
        m_inbound.clear();
    }

    m_useRelay.store(useRelay);
    m_role.store(Role::Host);
    m_localId.store(0);
    m_connected.store(true);
    m_peerCount.store(0);
    m_pingMs.store(0);
    m_running.store(true);
    if (useRelay) SendRelayReg(1);
    m_worker = std::thread(&NetCore::WorkerLoop, this);
    return "ok";
}

std::string NetCore::StartClientInternal(const std::string& ip, uint16_t port, bool useRelay,
                                         const std::string& roomCode, const std::string& playerName) {
    Disconnect();
    if (!WinsockInit()) {
        SetError("WSAStartup failed");
        return "error: WSAStartup failed";
    }

    Endpoint targetEp{};
    if (!ResolveIPv4(ip, port, targetEp)) {
        std::string err = "error: invalid host/ip '" + ip + "'";
        SetError(err);
        return err;
    }

    std::string cleanRoom;
    if (useRelay) {
        cleanRoom = SanitizeRoomCode(roomCode);
        if (cleanRoom.empty()) return "error: invalid room code";
    }

    SOCKET s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (s == INVALID_SOCKET) {
        std::string err = "error: socket failed (" + std::to_string(WSAGetLastError()) + ")";
        SetError(err);
        return err;
    }

    u_long nonBlock = 1;
    ioctlsocket(s, FIONBIO, &nonBlock);

    sockaddr_in bindAddr{};
    bindAddr.sin_family = AF_INET;
    bindAddr.sin_addr.s_addr = htonl(INADDR_ANY);
    bindAddr.sin_port = 0;
    if (bind(s, reinterpret_cast<const sockaddr*>(&bindAddr), sizeof(bindAddr)) == SOCKET_ERROR) {
        int code = WSAGetLastError();
        closesocket(s);
        std::string err = "error: local bind failed (" + std::to_string(code) + ")";
        SetError(err);
        return err;
    }

    {
        std::lock_guard<std::mutex> lock(m_sockMutex);
        m_socket = static_cast<uintptr_t>(s);
    }
    {
        std::lock_guard<std::mutex> lock(m_stateMutex);
        m_localName = SanitizeField(playerName.empty() ? "Choom" : playerName, kMaxNameLen);
        m_roomCode = cleanRoom;
        m_hostEp = targetEp;
        m_relayEp = targetEp;
        m_clientToken = GenerateToken();
        // Generate ephemeral X25519 keypair for NLK1 v6 handshake
        RandomBytes(m_localPrivKey.data(), kKeySize);
        crypto_x25519_public_key(m_localPubKey.data(), m_localPrivKey.data());
        m_roomKey.fill(0);
        m_clientKeyC2H.fill(0);
        m_clientKeyH2C.fill(0);
        m_clientHasKeys = false;
        m_clientRoomReplay.Reset();
        m_nextTxCounter = 1;
        m_statePaceSkip = 0;
        m_lastTxPacket.clear();
        m_tamperDrops.store(0);
        m_replayDrops.store(0);
        m_lastError.clear();
        m_nextStateSeq = 1;
        m_nextReliableSeq = 1;
        m_authRejected = false;
        m_reconnecting = false;
        m_reconnectAttempts = 0;
        m_lastReconnectSent = std::chrono::steady_clock::time_point{};
        m_lastHelloSent = std::chrono::steady_clock::time_point{};
        m_lastRelayRegSent = std::chrono::steady_clock::time_point{};
        m_lastHostRecv = std::chrono::steady_clock::now();
        m_lastPingSent = std::chrono::steady_clock::now();
        m_statsWindowStart = std::chrono::steady_clock::now();
        m_txBytesWindow = 0;
        m_rxBytesWindow = 0;
        m_txKbps = 0.0f;
        m_rxKbps = 0.0f;
        m_txPackets = 0;
        m_rxPackets = 0;
        m_reliableSent = 0;
        m_reliableRetried = 0;
        m_lastRttMs = 0;
        m_jitterMs = 0.0f;
        m_peers.clear();
        m_epToPeer.clear();
        m_tokenToPeer.clear();
        m_pending.clear();
        m_clientSeenReliable.clear();
        m_clientPeerStateSeq.clear();
        m_clientPeerVehicleSeq.clear();
        m_clientPeerNpcSeq.clear();
        m_interpBuffers.clear();
    }
    {
        std::lock_guard<std::mutex> lock(m_inboundMutex);
        m_inbound.clear();
    }

    m_useRelay.store(useRelay);
    m_role.store(Role::Client);
    m_localId.store(0);
    m_connected.store(false);
    m_peerCount.store(0);
    m_pingMs.store(0);
    m_running.store(true);
    if (useRelay) SendRelayReg(2);
    m_worker = std::thread(&NetCore::WorkerLoop, this);
    return "ok";
}

std::string NetCore::Host(uint16_t port, const std::string& playerName) {
    return StartHostInternal(port, false, "", 0, "", playerName);
}

std::string NetCore::Join(const std::string& ip, uint16_t port, const std::string& playerName) {
    return StartClientInternal(ip, port, false, "", playerName);
}

std::string NetCore::HostViaRelay(const std::string& relayIp, uint16_t relayPort,
                                  const std::string& roomCode, const std::string& playerName) {
    return StartHostInternal(0, true, relayIp, relayPort, roomCode, playerName);
}

std::string NetCore::JoinViaRelay(const std::string& relayIp, uint16_t relayPort,
                                  const std::string& roomCode, const std::string& playerName) {
    return StartClientInternal(relayIp, relayPort, true, roomCode, playerName);
}

void NetCore::Disconnect() {
    if (m_running.load()) {
        Role r = m_role.load();
        uint8_t myId = m_localId.load();
        if (r == Role::Client && m_connected.load()) {
            Endpoint hostEp;
            uint8_t key[kKeySize]{};
            bool hasKeys = false;
            {
                std::lock_guard<std::mutex> lock(m_stateMutex);
                hostEp = m_hostEp;
                hasKeys = m_clientHasKeys;
                std::memcpy(key, m_clientKeyC2H.data(), kKeySize);
            }
            if (hasKeys) {
                SendEncrypted(key, myId, kDirClientToHost, PacketType::Leave, myId, 0, nullptr, 0, hostEp);
            } else {
                auto pkt = BuildPacket(PacketType::Leave, 0, myId, nullptr, 0);
                SendRaw(pkt, hostEp);
            }
        } else if (r == Role::Host) {
            if (m_useRelay.load()) {
                Endpoint relayEp;
                uint8_t rkey[kKeySize]{};
                {
                    std::lock_guard<std::mutex> lock(m_stateMutex);
                    relayEp = m_relayEp;
                    std::memcpy(rkey, m_roomKey.data(), kKeySize);
                }
                SendEncrypted(rkey, 0, kDirHostToClients, PacketType::Leave, 0, 0, nullptr, 0, relayEp);
            } else {
                std::vector<Endpoint> targets;
                uint8_t rkey[kKeySize]{};
                {
                    std::lock_guard<std::mutex> lock(m_stateMutex);
                    std::memcpy(rkey, m_roomKey.data(), kKeySize);
                    for (const auto& [id, info] : m_peers) targets.push_back(info.ep);
                }
                for (const auto& ep : targets) {
                    SendEncrypted(rkey, 0, kDirHostToClients, PacketType::Leave, 0, 0, nullptr, 0, ep);
                }
            }
        }
    }

    m_running.store(false);
    if (m_worker.joinable()) m_worker.join();

    {
        std::lock_guard<std::mutex> lock(m_sockMutex);
        CloseSocketLocked();
    }
    {
        std::lock_guard<std::mutex> lock(m_stateMutex);
        m_peers.clear();
        m_epToPeer.clear();
        m_tokenToPeer.clear();
        m_pending.clear();
        m_clientSeenReliable.clear();
        m_clientPeerStateSeq.clear();
        m_clientPeerVehicleSeq.clear();
        m_clientPeerNpcSeq.clear();
        m_interpBuffers.clear();
        m_roomCode.clear();
    }
    m_useRelay.store(false);
    m_role.store(Role::None);
    m_connected.store(false);
    m_localId.store(0);
    m_peerCount.store(0);
    m_pingMs.store(0);
}

bool NetCore::SendState(const StateData& state) {
    if (!m_running.load() || !m_connected.load()) return false;
    Role r = m_role.load();
    uint8_t myId = m_localId.load();
    auto payload = EncodeState(myId, state);

    if (r == Role::Host) {
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            // Congestion pacing: skip every other state snapshot if reliable queue is backed up
            if (m_pending.size() > kCongestionPendingThreshold) {
                if ((m_statePaceSkip++ & 1u) != 0u) return true;
            }
        }
        BroadcastToHostPeers(PacketType::State, 0, payload, false, 0);
        return true;
    } else if (r == Role::Client) {
        Endpoint hostEp;
        uint32_t seq = 0;
        uint8_t key[kKeySize]{};
        bool hasKeys = false;
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            if (m_pending.size() > kCongestionPendingThreshold) {
                if ((m_statePaceSkip++ & 1u) != 0u) return true;
            }
            hostEp = m_hostEp;
            seq = m_nextStateSeq++;
            hasKeys = m_clientHasKeys;
            std::memcpy(key, m_clientKeyC2H.data(), kKeySize);
        }
        if (!hasKeys) return false;
        SendEncrypted(key, myId, kDirClientToHost, PacketType::State, myId, seq,
                      payload.data(), payload.size(), hostEp);
        return true;
    }
    return false;
}

bool NetCore::SendVehicle(const VehicleData& veh) {
    if (!m_running.load() || !m_connected.load()) return false;
    Role r = m_role.load();
    uint8_t myId = m_localId.load();
    auto payload = EncodeVehicle(myId, veh);

    if (r == Role::Host) {
        BroadcastToHostPeers(PacketType::Vehicle, 0, payload, false, 0);
        return true;
    } else if (r == Role::Client) {
        Endpoint hostEp;
        uint32_t seq = 0;
        uint8_t key[kKeySize]{};
        bool hasKeys = false;
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            hostEp = m_hostEp;
            seq = m_nextStateSeq++;
            hasKeys = m_clientHasKeys;
            std::memcpy(key, m_clientKeyC2H.data(), kKeySize);
        }
        if (!hasKeys) return false;
        SendEncrypted(key, myId, kDirClientToHost, PacketType::Vehicle, myId, seq,
                      payload.data(), payload.size(), hostEp);
        return true;
    }
    return false;
}

bool NetCore::SendNpcBatch(const std::string& compactBatch) {
    if (!m_running.load() || !m_connected.load() || compactBatch.empty()) return false;
    auto npcs = ParseCompactNpcBatch(compactBatch);
    if (npcs.empty()) return false;
    Role r = m_role.load();
    uint8_t myId = m_localId.load();
    auto payload = EncodeNpcBatch(myId, npcs);

    if (r == Role::Host) {
        BroadcastToHostPeers(PacketType::NpcBatch, 0, payload, false, 0);
        return true;
    } else if (r == Role::Client) {
        Endpoint hostEp;
        uint32_t seq = 0;
        uint8_t key[kKeySize]{};
        bool hasKeys = false;
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            hostEp = m_hostEp;
            seq = m_nextStateSeq++;
            hasKeys = m_clientHasKeys;
            std::memcpy(key, m_clientKeyC2H.data(), kKeySize);
        }
        if (!hasKeys) return false;
        SendEncrypted(key, myId, kDirClientToHost, PacketType::NpcBatch, myId, seq,
                      payload.data(), payload.size(), hostEp);
        return true;
    }
    return false;
}

void NetCore::SetVoiceCallback(std::function<void(uint8_t peerId, const uint8_t* opusPacket, size_t len)> cb) {
    std::lock_guard<std::mutex> lock(m_voiceCbMutex);
    m_voiceCb = std::move(cb);
}

bool NetCore::SendVoice(const uint8_t* opusPacket, size_t len) {
    if (!m_running.load() || !m_connected.load() || !opusPacket || len == 0) return false;
    size_t n = std::min<size_t>(len, 512);
    Role r = m_role.load();
    uint8_t myId = m_localId.load();
    std::vector<uint8_t> payload;
    payload.reserve(1 + n);
    payload.push_back(myId);
    payload.insert(payload.end(), opusPacket, opusPacket + n);

    if (r == Role::Host) {
        BroadcastToHostPeers(PacketType::Voice, 0, payload, false, 0);
        return true;
    } else if (r == Role::Client) {
        Endpoint hostEp;
        uint32_t seq = 0;
        uint8_t key[kKeySize]{};
        bool hasKeys = false;
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            hostEp = m_hostEp;
            seq = m_nextStateSeq++;
            hasKeys = m_clientHasKeys;
            std::memcpy(key, m_clientKeyC2H.data(), kKeySize);
        }
        if (!hasKeys) return false;
        SendEncrypted(key, myId, kDirClientToHost, PacketType::Voice, myId, seq,
                      payload.data(), payload.size(), hostEp);
        return true;
    }
    return false;
}

bool NetCore::SendEvent(const std::string& kind, const std::string& payload) {
    if (!m_running.load() || !m_connected.load()) return false;
    Role r = m_role.load();
    uint8_t myId = m_localId.load();
    auto encoded = EncodeEventPayload(myId, kind, payload);

    if (r == Role::Host) {
        BroadcastToHostPeers(PacketType::Event, 0, encoded, true, 0);
        return true;
    } else if (r == Role::Client) {
        Endpoint hostEp;
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            hostEp = m_hostEp;
        }
        QueueReliable(hostEp, 0, PacketType::Event, myId, encoded);
        return true;
    }
    return false;
}

std::string NetCore::Poll(size_t maxMessages) {
    std::string out;
    std::lock_guard<std::mutex> lock(m_inboundMutex);
    size_t n = std::min(maxMessages, m_inbound.size());
    for (size_t i = 0; i < n; ++i) {
        if (i > 0) out.push_back('\n');
        out += m_inbound.front();
        m_inbound.pop_front();
    }
    return out;
}

std::string NetCore::GetStatus() const {
    std::string err;
    {
        std::lock_guard<std::mutex> lock(m_stateMutex);
        err = SanitizeField(m_lastError, 128);
    }
    std::ostringstream oss;
    oss << SafeRole(m_role.load()) << "|"
        << (m_connected.load() ? "1" : "0") << "|"
        << static_cast<unsigned>(m_localId.load()) << "|"
        << m_peerCount.load() << "|"
        << m_pingMs.load() << "|"
        << err;
    return oss.str();
}

std::string NetCore::GetNetStats() const {
    float lossPct = 0.0f;
    float txKbps = 0.0f;
    float rxKbps = 0.0f;
    float jitterMs = 0.0f;
    uint64_t txPkts = 0;
    uint64_t rxPkts = 0;
    {
        std::lock_guard<std::mutex> lock(m_stateMutex);
        uint64_t totalRel = m_reliableSent + m_reliableRetried;
        if (totalRel > 0) {
            lossPct = std::min(100.0f, 100.0f * static_cast<float>(m_reliableRetried) / static_cast<float>(totalRel));
        }
        txKbps = m_txKbps;
        rxKbps = m_rxKbps;
        jitterMs = m_jitterMs;
        txPkts = m_txPackets;
        rxPkts = m_rxPackets;
    }
    char buf[160];
    std::snprintf(buf, sizeof(buf), "%.1f|%.1f|%.1f|%.1f|%llu|%llu|%llu|%llu",
                  lossPct, txKbps, rxKbps, jitterMs,
                  static_cast<unsigned long long>(txPkts),
                  static_cast<unsigned long long>(rxPkts),
                  static_cast<unsigned long long>(m_tamperDrops.load()),
                  static_cast<unsigned long long>(m_replayDrops.load()));
    return std::string(buf);
}

void NetCore::WorkerLoop() {
    while (m_running.load()) {
        ProcessIncoming();
        MaintainReliableAndPings();
        std::this_thread::sleep_for(std::chrono::milliseconds(4));
    }
}

void NetCore::ProcessIncoming() {
    uint8_t buf[kMaxPacketSize];
    for (int i = 0; i < 64; ++i) {
        sockaddr_in fromAddr{};
        int fromLen = sizeof(fromAddr);
        int received = 0;
        {
            std::lock_guard<std::mutex> lock(m_sockMutex);
            SOCKET s = static_cast<SOCKET>(m_socket);
            if (s == INVALID_SOCKET) return;
            received = recvfrom(s, reinterpret_cast<char*>(buf), sizeof(buf), 0,
                                reinterpret_cast<sockaddr*>(&fromAddr), &fromLen);
        }
        if (received <= 0) break;
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            m_rxBytesWindow += static_cast<uint64_t>(received);
            m_rxPackets++;
        }
        Endpoint ep{fromAddr.sin_addr.s_addr, fromAddr.sin_port};
        HandlePacket(buf, static_cast<size_t>(received), ep);
    }
}

void NetCore::HandlePacket(const uint8_t* data, size_t len, const Endpoint& from) {
    if (len < kHeaderSize || std::memcmp(data, kMagic, 4) != 0) return;

    auto type = static_cast<PacketType>(data[4]);
    uint8_t peerId = data[5];
    uint32_t seq = ReadU32(data + 6);
    const uint8_t* payload = data + kHeaderSize;
    size_t payloadLen = len - kHeaderSize;

    Role r = m_role.load();
    bool relay = m_useRelay.load();

    // Unwrap NLK1 v6 AEAD envelope
    std::vector<uint8_t> decryptedPayload;
    if (type == PacketType::Encrypted) {
        if (r == Role::Host) {
            if (peerId == 0 || peerId >= kMaxPeers) {
                m_tamperDrops.fetch_add(1);
                return;
            }
            uint8_t key[kKeySize]{};
            ReplayWindow win;
            {
                std::lock_guard<std::mutex> lock(m_stateMutex);
                auto it = m_peers.find(peerId);
                if (it == m_peers.end() || !it->second.hasKeys) {
                    m_tamperDrops.fetch_add(1);
                    return;
                }
                if (relay) {
                    if (from.addr != m_relayEp.addr || from.port != m_relayEp.port) return;
                } else {
                    if (from.addr != it->second.ep.addr || from.port != it->second.ep.port) return;
                }
                std::memcpy(key, it->second.keyC2H.data(), kKeySize);
                win = it->second.replay;
            }
            PacketType innerType = PacketType::Hello;
            uint8_t innerPeer = 0;
            uint32_t innerSeq = 0;
            if (!OpenPacket(key, kDirClientToHost, data, len, win, innerType, innerPeer, innerSeq, decryptedPayload)) {
                return;
            }
            {
                std::lock_guard<std::mutex> lock(m_stateMutex);
                auto it = m_peers.find(peerId);
                if (it != m_peers.end()) it->second.replay = win;
            }
            type = innerType;
            seq = innerSeq;
            // Use authenticated outer peerId on host so clients cannot spoof another peer
            payload = decryptedPayload.data();
            payloadLen = decryptedPayload.size();
        } else if (r == Role::Client) {
            if (peerId != 0) {
                m_tamperDrops.fetch_add(1);
                return;
            }
            uint8_t key[kKeySize]{};
            ReplayWindow win;
            {
                std::lock_guard<std::mutex> lock(m_stateMutex);
                if (!m_clientHasKeys) {
                    m_tamperDrops.fetch_add(1);
                    return;
                }
                if (from.addr != m_hostEp.addr || from.port != m_hostEp.port) return;
                std::memcpy(key, m_roomKey.data(), kKeySize);
                win = m_clientRoomReplay;
            }
            PacketType innerType = PacketType::Hello;
            uint8_t innerPeer = 0;
            uint32_t innerSeq = 0;
            if (!OpenPacket(key, kDirHostToClients, data, len, win, innerType, innerPeer, innerSeq, decryptedPayload)) {
                return;
            }
            {
                std::lock_guard<std::mutex> lock(m_stateMutex);
                m_clientRoomReplay = win;
            }
            type = innerType;
            peerId = innerPeer;
            seq = innerSeq;
            payload = decryptedPayload.data();
            payloadLen = decryptedPayload.size();
        } else {
            return;
        }
    } else {
        // Strict NLK1 v6: only pre-session handshake & relay ack packets may be plaintext
        bool allowedPlain = (type == PacketType::Hello || type == PacketType::Welcome ||
                             type == PacketType::Ack ||
                             (type == PacketType::Leave && payloadLen >= 12 &&
                              std::memcmp(payload, "bad_password", 12) == 0));
        if (!allowedPlain) {
            m_tamperDrops.fetch_add(1);
            return;
        }
    }

    if (type == PacketType::Ack) {
        uint8_t myId = m_localId.load();
        std::lock_guard<std::mutex> lock(m_stateMutex);
        m_pending.erase(
            std::remove_if(m_pending.begin(), m_pending.end(),
                           [&](const PendingReliable& p) {
                               if (p.seq != seq) return false;
                               if (p.target.addr != from.addr || p.target.port != from.port) return false;
                               if (r == Role::Client && relay && peerId != myId) return false;
                               if (r == Role::Host && relay && p.targetPeerId != 0xFF && p.targetPeerId != peerId) return false;
                               return true;
                           }),
            m_pending.end());
        return;
    }

    if (r == Role::Host) {
        HandleHostPacket(type, seq, peerId, payload, payloadLen, from);
    } else if (r == Role::Client) {
        HandleClientPacket(type, seq, peerId, payload, payloadLen, from);
    }
}

void NetCore::HandleHostPacket(PacketType type, uint32_t seq, uint8_t headerPeerId,
                               const uint8_t* payload, size_t payloadLen, const Endpoint& from) {
    auto now = std::chrono::steady_clock::now();
    bool relay = m_useRelay.load();

    if (type == PacketType::Hello) {
        if (payloadLen < 7) return;
        uint16_t ver = ReadU16(payload);
        if (ver != kProtocolVersion) return;
        uint32_t token = ReadU32(payload + 2);
        size_t nlen = payload[6];
        if (payloadLen < 7 + nlen + 8 + kKeySize) return;
        std::string name = SanitizeField(
            std::string(reinterpret_cast<const char*>(payload + 7), nlen), kMaxNameLen);
        if (name.empty()) name = "Choom";
        uint64_t clientPassHash = ReadU64(payload + 7 + nlen);
        const uint8_t* clientPub = payload + 7 + nlen + 8;

        uint8_t assignedId = 0;
        bool isNew = false;
        bool badPass = false;
        std::string hostName;
        std::array<uint8_t, kKeySize> hostPriv{};
        std::array<uint8_t, kKeySize> hostPub{};
        std::array<uint8_t, kKeySize> roomKey{};
        std::array<uint8_t, kKeySize> keyC2H{};
        std::array<uint8_t, kKeySize> keyH2C{};
        std::vector<std::pair<uint8_t, std::string>> existing;
        std::vector<std::pair<uint8_t, Endpoint>> otherEps;

        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            hostName = m_localName;
            hostPriv = m_localPrivKey;
            hostPub = m_localPubKey;
            roomKey = m_roomKey;
            if (m_roomPassHash != 0ULL && clientPassHash != m_roomPassHash) {
                badPass = true;
            } else {
                uint8_t shared[kKeySize]{};
                crypto_x25519(shared, hostPriv.data(), clientPub);
                DeriveSessionKeys(shared, token, clientPassHash, keyC2H, keyH2C);

                auto itTok = m_tokenToPeer.find(token);
                auto itEp = m_epToPeer.find(from.Key());
                if (itTok != m_tokenToPeer.end()) {
                    assignedId = itTok->second;
                    m_peers[assignedId].lastRecv = now;
                    m_peers[assignedId].keyC2H = keyC2H;
                    m_peers[assignedId].keyH2C = keyH2C;
                    m_peers[assignedId].hasKeys = true;
                } else if (!relay && itEp != m_epToPeer.end()) {
                    assignedId = itEp->second;
                    m_peers[assignedId].lastRecv = now;
                    m_peers[assignedId].keyC2H = keyC2H;
                    m_peers[assignedId].keyH2C = keyH2C;
                    m_peers[assignedId].hasKeys = true;
                } else {
                    if (m_peers.size() >= kMaxPeers - 1) return;
                    for (uint8_t cand = 1; cand < kMaxPeers; ++cand) {
                        if (m_peers.find(cand) == m_peers.end()) {
                            assignedId = cand;
                            break;
                        }
                    }
                    if (assignedId == 0) return;

                    PeerInfo info;
                    info.id = assignedId;
                    info.token = token;
                    info.name = name;
                    info.ep = from;
                    info.lastRecv = now;
                    info.lastPingSent = now;
                    info.keyC2H = keyC2H;
                    info.keyH2C = keyH2C;
                    info.hasKeys = true;
                    info.replay.Reset();
                    m_peers[assignedId] = info;
                    m_tokenToPeer[token] = assignedId;
                    if (!relay) m_epToPeer[from.Key()] = assignedId;
                    m_peerCount.store(static_cast<uint32_t>(m_peers.size()));
                    isNew = true;
                }

                for (const auto& [id, pinfo] : m_peers) {
                    if (id != assignedId) {
                        existing.emplace_back(id, pinfo.name);
                        otherEps.emplace_back(id, pinfo.ep);
                    }
                }
            }
        }

        if (badPass) {
            const char* reason = "bad_password";
            auto rej = BuildPacket(PacketType::Leave, 0, 0,
                                   reinterpret_cast<const uint8_t*>(reason),
                                   std::strlen(reason));
            SendRaw(rej, from);
            return;
        }

        // Encrypt roomKey under per-peer keyH2C (AEAD)
        uint8_t roomNonce[kNonceSize]{};
        RandomBytes(roomNonce, kNonceSize);
        uint8_t roomMac[kMacSize]{};
        uint8_t encRoomKey[kKeySize]{};
        crypto_aead_lock(encRoomKey, roomMac, keyH2C.data(), roomNonce,
                         hostPub.data(), kKeySize,
                         roomKey.data(), kKeySize);

        // Welcome: ver(2) | token(4) | assignedId(1) | hlen(1) | hostName | hostPub(32) | nonce(24) | mac(16) | encRoomKey(32)
        std::vector<uint8_t> welcome;
        WriteU16(welcome, kProtocolVersion);
        WriteU32(welcome, token);
        welcome.push_back(assignedId);
        welcome.push_back(static_cast<uint8_t>(hostName.size()));
        WriteBytes(welcome, hostName.data(), hostName.size());
        WriteBytes(welcome, hostPub.data(), kKeySize);
        WriteBytes(welcome, roomNonce, kNonceSize);
        WriteBytes(welcome, roomMac, kMacSize);
        WriteBytes(welcome, encRoomKey, kKeySize);
        auto wpkt = BuildPacket(PacketType::Welcome, 0, 0, welcome.data(), welcome.size());
        SendRaw(wpkt, from);

        if (isNew) {
            EnqueueInbound("J|" + std::to_string(assignedId) + "|" + name);

            for (const auto& [eid, ename] : existing) {
                std::vector<uint8_t> pj;
                pj.push_back(eid);
                pj.push_back(static_cast<uint8_t>(ename.size()));
                WriteBytes(pj, ename.data(), ename.size());
                QueueReliable(from, relay ? 0xFF : assignedId, PacketType::PeerJoin, 0, pj);
            }

            std::vector<uint8_t> nj;
            nj.push_back(assignedId);
            nj.push_back(static_cast<uint8_t>(name.size()));
            WriteBytes(nj, name.data(), name.size());
            if (relay) {
                if (!otherEps.empty()) QueueReliable(from, 0xFF, PacketType::PeerJoin, 0, nj);
            } else {
                for (const auto& [oid, ep] : otherEps) {
                    QueueReliable(ep, oid, PacketType::PeerJoin, 0, nj);
                }
            }
        }
        return;
    }

    uint8_t senderId = 0;
    {
        std::lock_guard<std::mutex> lock(m_stateMutex);
        if (relay) {
            if (from.addr != m_relayEp.addr || from.port != m_relayEp.port) return;
            auto it = m_peers.find(headerPeerId);
            if (it == m_peers.end()) return;
            senderId = headerPeerId;
            it->second.lastRecv = now;
        } else {
            auto it = m_epToPeer.find(from.Key());
            if (it == m_epToPeer.end()) return;
            senderId = it->second;
            m_peers[senderId].lastRecv = now;
        }
    }

    if (type == PacketType::Leave) {
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            auto it = m_peers.find(senderId);
            if (it != m_peers.end()) {
                m_tokenToPeer.erase(it->second.token);
                if (!relay) m_epToPeer.erase(from.Key());
                m_peers.erase(it);
            }
            m_peerCount.store(static_cast<uint32_t>(m_peers.size()));
        }
        EnqueueInbound("L|" + std::to_string(senderId) + "|left");
        std::vector<uint8_t> pl{senderId};
        BroadcastToHostPeers(PacketType::PeerLeave, 0, pl, true, senderId);
        return;
    }

    if (type == PacketType::Ping && payloadLen >= 8) {
        uint8_t rkey[kKeySize]{};
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            std::memcpy(rkey, m_roomKey.data(), kKeySize);
        }
        SendEncrypted(rkey, 0, kDirHostToClients, PacketType::Pong, 0, seq, payload, 8, from);
        return;
    }

    if (type == PacketType::Pong && payloadLen >= 8) {
        uint64_t sentUs = ReadU64(payload);
        uint64_t nowUs = NowMicros();
        if (nowUs >= sentUs) {
            uint32_t rttMs = static_cast<uint32_t>((nowUs - sentUs) / 1000);
            std::lock_guard<std::mutex> lock(m_stateMutex);
            auto it = m_peers.find(senderId);
            if (it != m_peers.end()) it->second.pingMs = rttMs;
            if (m_lastRttMs > 0) {
                float diff = std::fabs(static_cast<float>(rttMs) - static_cast<float>(m_lastRttMs));
                m_jitterMs += (diff - m_jitterMs) * 0.125f;
            }
            m_lastRttMs = rttMs;
        }
        return;
    }

    if (type == PacketType::State) {
        uint8_t origin = 0;
        StateData st;
        if (!DecodeState(payload, payloadLen, origin, st)) return;
        bool accept = false;
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            auto it = m_peers.find(senderId);
            if (it != m_peers.end() && IsSeqNewer(seq, it->second.lastStateSeq)) {
                it->second.lastStateSeq = seq;
                PushStateSampleLocked(senderId, NowMillis(), st);
                accept = true;
            }
        }
        if (!accept) return;
        EnqueueInbound(FormatStateLine(senderId, st));
        BroadcastToHostPeers(PacketType::State, senderId, EncodeState(senderId, st), false, senderId);
        return;
    }

    if (type == PacketType::Vehicle) {
        uint8_t origin = 0;
        VehicleData vd;
        if (!DecodeVehicle(payload, payloadLen, origin, vd)) return;
        bool accept = false;
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            auto it = m_peers.find(senderId);
            if (it != m_peers.end() && IsSeqNewer(seq, it->second.lastVehicleSeq)) {
                it->second.lastVehicleSeq = seq;
                accept = true;
            }
        }
        if (!accept) return;
        EnqueueInbound(FormatVehicleLine(senderId, vd));
        BroadcastToHostPeers(PacketType::Vehicle, senderId, EncodeVehicle(senderId, vd), false, senderId);
        return;
    }

    if (type == PacketType::NpcBatch) {
        uint8_t origin = 0;
        std::vector<NpcSnapshot> npcs;
        if (!DecodeNpcBatch(payload, payloadLen, origin, npcs)) return;
        bool accept = false;
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            auto it = m_peers.find(senderId);
            if (it != m_peers.end() && IsSeqNewer(seq, it->second.lastNpcSeq)) {
                it->second.lastNpcSeq = seq;
                accept = true;
            }
        }
        if (!accept) return;
        for (const auto& npc : npcs) EnqueueInbound(FormatNpcLine(senderId, npc));
        BroadcastToHostPeers(PacketType::NpcBatch, senderId, EncodeNpcBatch(senderId, npcs), false, senderId);
        return;
    }

    if (type == PacketType::Voice) {
        if (payloadLen < 2) return;
        m_voiceRxCount.fetch_add(1);
        std::function<void(uint8_t, const uint8_t*, size_t)> cb;
        {
            std::lock_guard<std::mutex> lock(m_voiceCbMutex);
            cb = m_voiceCb;
        }
        if (cb) cb(senderId, payload + 1, payloadLen - 1);

        std::vector<uint8_t> relayPayload;
        relayPayload.reserve(payloadLen);
        relayPayload.push_back(senderId);
        relayPayload.insert(relayPayload.end(), payload + 1, payload + payloadLen);
        BroadcastToHostPeers(PacketType::Voice, senderId, relayPayload, false, senderId);
        return;
    }

    if (type == PacketType::Event) {
        SendAck(seq, senderId, from);
        bool duplicate = false;
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            auto it = m_peers.find(senderId);
            if (it == m_peers.end()) return;
            if (it->second.seenReliable.count(seq) > 0) duplicate = true;
            else it->second.seenReliable[seq] = now;
        }
        if (duplicate) return;

        uint8_t origin = 0;
        std::string kind, body;
        if (!DecodeEventPayload(payload, payloadLen, origin, kind, body)) return;
        EnqueueInbound("E|" + std::to_string(senderId) + "|" + kind + "|" + body);
        BroadcastToHostPeers(PacketType::Event, senderId, EncodeEventPayload(senderId, kind, body), true, senderId);
        return;
    }
}

void NetCore::HandleClientPacket(PacketType type, uint32_t seq, uint8_t /*peerId*/,
                                 const uint8_t* payload, size_t payloadLen, const Endpoint& from) {
    auto now = std::chrono::steady_clock::now();
    {
        std::lock_guard<std::mutex> lock(m_stateMutex);
        if (from.addr != m_hostEp.addr || from.port != m_hostEp.port) return;
        m_lastHostRecv = now;
        if (type != PacketType::Leave && m_reconnecting) {
            m_reconnecting = false;
            m_reconnectAttempts = 0;
            m_lastError.clear();
        }
    }

    if (type == PacketType::Welcome) {
        if (payloadLen < 8) return;
        uint16_t ver = ReadU16(payload);
        if (ver != kProtocolVersion) return;
        uint32_t token = ReadU32(payload + 2);
        uint8_t assignedId = payload[6];
        size_t hlen = payload[7];
        size_t cryptoOff = 8 + hlen;
        if (payloadLen < cryptoOff + kKeySize + kNonceSize + kMacSize + kKeySize) return;
        std::string hostName = SanitizeField(
            std::string(reinterpret_cast<const char*>(payload + 8), hlen), kMaxNameLen);
        if (hostName.empty()) hostName = "Host";
        const uint8_t* hostPub = payload + cryptoOff;
        const uint8_t* roomNonce = hostPub + kKeySize;
        const uint8_t* roomMac = roomNonce + kNonceSize;
        const uint8_t* encRoomKey = roomMac + kMacSize;

        bool newlyConnected = false;
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            if (token != m_clientToken) return;
            uint8_t shared[kKeySize]{};
            crypto_x25519(shared, m_localPrivKey.data(), hostPub);
            std::array<uint8_t, kKeySize> keyC2H{};
            std::array<uint8_t, kKeySize> keyH2C{};
            DeriveSessionKeys(shared, token, m_roomPassHash, keyC2H, keyH2C);

            uint8_t decRoomKey[kKeySize]{};
            if (crypto_aead_unlock(decRoomKey, roomMac, keyH2C.data(), roomNonce,
                                   hostPub, kKeySize, encRoomKey, kKeySize) != 0) {
                m_tamperDrops.fetch_add(1);
                return;
            }

            if (!m_connected.load()) {
                m_clientKeyC2H = keyC2H;
                m_clientKeyH2C = keyH2C;
                std::memcpy(m_roomKey.data(), decRoomKey, kKeySize);
                m_clientHasKeys = true;
                m_clientRoomReplay.Reset();
                m_localId.store(assignedId);
                m_connected.store(true);
                m_peers[0] = PeerInfo{0, 0, hostName, from, now, now, 0, 0, 0, 0, {}, {}, false, {}, {}};
                m_peerCount.store(1);
                newlyConnected = true;
            }
        }
        if (newlyConnected) {
            EnqueueInbound("J|0|" + hostName);
        }
        return;
    }

    if (type == PacketType::Leave) {
        std::string reason;
        if (payloadLen > 0) {
            reason.assign(reinterpret_cast<const char*>(payload), std::min<size_t>(payloadLen, 32));
        }
        if (reason == "bad_password") {
            {
                std::lock_guard<std::mutex> lock(m_stateMutex);
                m_authRejected = true;
                m_reconnecting = false;
                m_lastError = "wrong room password";
            }
            m_connected.store(false);
            m_peerCount.store(0);
            EnqueueInbound("L|0|bad_password");
            return;
        }
        EnqueueInbound("L|0|host_closed");
        m_connected.store(false);
        m_peerCount.store(0);
        SetError("host disconnected");
        return;
    }

    if (type == PacketType::Ping && payloadLen >= 8) {
        uint8_t key[kKeySize]{};
        bool hasKeys = false;
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            hasKeys = m_clientHasKeys;
            std::memcpy(key, m_clientKeyC2H.data(), kKeySize);
        }
        if (hasKeys) {
            uint8_t myId = m_localId.load();
            SendEncrypted(key, myId, kDirClientToHost, PacketType::Pong, myId, seq, payload, 8, from);
        }
        return;
    }

    if (type == PacketType::Pong && payloadLen >= 8) {
        uint64_t sentUs = ReadU64(payload);
        uint64_t nowUs = NowMicros();
        if (nowUs >= sentUs) {
            uint32_t rttMs = static_cast<uint32_t>((nowUs - sentUs) / 1000);
            m_pingMs.store(rttMs);
            std::lock_guard<std::mutex> lock(m_stateMutex);
            if (m_lastRttMs > 0) {
                float diff = std::fabs(static_cast<float>(rttMs) - static_cast<float>(m_lastRttMs));
                m_jitterMs += (diff - m_jitterMs) * 0.125f;
            }
            m_lastRttMs = rttMs;
        }
        return;
    }

    if (type == PacketType::PeerJoin) {
        SendAck(seq, m_localId.load(), from);
        if (payloadLen < 2) return;
        uint8_t pid = payload[0];
        size_t nlen = payload[1];
        if (payloadLen < 2 + nlen) return;
        std::string name = SanitizeField(
            std::string(reinterpret_cast<const char*>(payload + 2), nlen), kMaxNameLen);
        bool isNew = false;
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            if (m_clientSeenReliable.count(seq) > 0) return;
            m_clientSeenReliable[seq] = now;
            if (pid != m_localId.load() && m_peers.find(pid) == m_peers.end()) {
                m_peers[pid] = PeerInfo{pid, 0, name, Endpoint{}, now, now, 0, 0, 0, 0, {}, {}, false, {}, {}};
                m_peerCount.store(static_cast<uint32_t>(m_peers.size()));
                isNew = true;
            }
        }
        if (isNew) EnqueueInbound("J|" + std::to_string(pid) + "|" + name);
        return;
    }

    if (type == PacketType::PeerLeave) {
        SendAck(seq, m_localId.load(), from);
        if (payloadLen < 1) return;
        uint8_t pid = payload[0];
        if (pid == m_localId.load()) return;
        bool had = false;
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            if (m_clientSeenReliable.count(seq) > 0) return;
            m_clientSeenReliable[seq] = now;
            had = (m_peers.erase(pid) > 0);
            m_clientPeerStateSeq.erase(pid);
            m_clientPeerVehicleSeq.erase(pid);
            m_clientPeerNpcSeq.erase(pid);
            m_peerCount.store(static_cast<uint32_t>(m_peers.size()));
        }
        if (had) EnqueueInbound("L|" + std::to_string(pid) + "|left");
        return;
    }

    if (type == PacketType::State) {
        uint8_t origin = 0;
        StateData st;
        if (!DecodeState(payload, payloadLen, origin, st)) return;
        if (origin == m_localId.load()) return;
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            if (!IsSeqNewer(seq, m_clientPeerStateSeq[origin])) return;
            m_clientPeerStateSeq[origin] = seq;
            PushStateSampleLocked(origin, NowMillis(), st);
        }
        EnqueueInbound(FormatStateLine(origin, st));
        return;
    }

    if (type == PacketType::Vehicle) {
        uint8_t origin = 0;
        VehicleData vd;
        if (!DecodeVehicle(payload, payloadLen, origin, vd)) return;
        if (origin == m_localId.load()) return;
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            if (!IsSeqNewer(seq, m_clientPeerVehicleSeq[origin])) return;
            m_clientPeerVehicleSeq[origin] = seq;
        }
        EnqueueInbound(FormatVehicleLine(origin, vd));
        return;
    }

    if (type == PacketType::NpcBatch) {
        uint8_t origin = 0;
        std::vector<NpcSnapshot> npcs;
        if (!DecodeNpcBatch(payload, payloadLen, origin, npcs)) return;
        if (origin == m_localId.load()) return;
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            if (!IsSeqNewer(seq, m_clientPeerNpcSeq[origin])) return;
            m_clientPeerNpcSeq[origin] = seq;
        }
        for (const auto& npc : npcs) EnqueueInbound(FormatNpcLine(origin, npc));
        return;
    }

    if (type == PacketType::Voice) {
        if (payloadLen < 2) return;
        uint8_t origin = payload[0];
        if (origin == m_localId.load()) return;
        m_voiceRxCount.fetch_add(1);
        std::function<void(uint8_t, const uint8_t*, size_t)> cb;
        {
            std::lock_guard<std::mutex> lock(m_voiceCbMutex);
            cb = m_voiceCb;
        }
        if (cb) cb(origin, payload + 1, payloadLen - 1);
        return;
    }

    if (type == PacketType::Event) {
        SendAck(seq, m_localId.load(), from);
        uint8_t origin = 0;
        std::string kind, body;
        if (!DecodeEventPayload(payload, payloadLen, origin, kind, body)) return;
        if (origin == m_localId.load()) return;
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            if (m_clientSeenReliable.count(seq) > 0) return;
            m_clientSeenReliable[seq] = now;
        }
        EnqueueInbound("E|" + std::to_string(origin) + "|" + kind + "|" + body);
        return;
    }
}

void NetCore::MaintainReliableAndPings() {
    auto now = std::chrono::steady_clock::now();
    Role r = m_role.load();
    bool relay = m_useRelay.load();

    // Roll 1-second bandwidth telemetry window
    {
        std::lock_guard<std::mutex> lock(m_stateMutex);
        auto elapsedMs = std::chrono::duration_cast<std::chrono::milliseconds>(now - m_statsWindowStart).count();
        if (elapsedMs >= 1000) {
            float sec = static_cast<float>(elapsedMs) / 1000.0f;
            m_txKbps = (static_cast<float>(m_txBytesWindow) * 8.0f) / (sec * 1000.0f);
            m_rxKbps = (static_cast<float>(m_rxBytesWindow) * 8.0f) / (sec * 1000.0f);
            m_txBytesWindow = 0;
            m_rxBytesWindow = 0;
            m_statsWindowStart = now;
        }
    }

    // Relay keepalive registration
    if (relay) {
        bool sendReg = false;
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            if (!m_authRejected && now - m_lastRelayRegSent >= kRelayRegInterval) {
                m_lastRelayRegSent = now;
                sendReg = true;
            }
        }
        if (sendReg) SendRelayReg(r == Role::Host ? 1 : 2);
    }

    // Resend unacked reliable packets with congestion-aware RTT backoff (fresh outer counter!)
    struct ResendJob {
        Endpoint target;
        PacketType innerType;
        uint8_t senderId;
        uint32_t seq;
        std::vector<uint8_t> innerPayload;
    };
    std::vector<ResendJob> toResend;
    uint8_t txKey[kKeySize]{};
    uint8_t txOuterSender = 0;
    uint8_t txDir = kDirHostToClients;
    bool txEnc = false;
    {
        std::lock_guard<std::mutex> lock(m_stateMutex);
        uint32_t baseRtt = std::max<uint32_t>(80u, m_lastRttMs > 0 ? m_lastRttMs : m_pingMs.load());
        if (r == Role::Host) {
            std::memcpy(txKey, m_roomKey.data(), kKeySize);
            txOuterSender = 0;
            txDir = kDirHostToClients;
            txEnc = true;
        } else if (r == Role::Client && m_clientHasKeys) {
            std::memcpy(txKey, m_clientKeyC2H.data(), kKeySize);
            txOuterSender = m_localId.load();
            txDir = kDirClientToHost;
            txEnc = true;
        }
        for (auto it = m_pending.begin(); it != m_pending.end();) {
            uint32_t shift = std::min<uint32_t>(it->retries, 3u);
            int64_t backoffMs = static_cast<int64_t>((baseRtt * 3u) / 2u) << shift;
            backoffMs = std::max<int64_t>(120, std::min<int64_t>(1200, backoffMs));
            if (std::chrono::duration_cast<std::chrono::milliseconds>(now - it->lastSend).count() >= backoffMs) {
                if (it->retries >= kMaxRetries) {
                    it = m_pending.erase(it);
                    continue;
                }
                it->lastSend = now;
                it->retries++;
                m_reliableRetried++;
                toResend.push_back(ResendJob{it->target, it->innerType, it->senderId, it->seq, it->innerPayload});
            }
            ++it;
        }
    }
    for (const auto& job : toResend) {
        if (txEnc) {
            SendEncrypted(txKey, txOuterSender, txDir, job.innerType, job.senderId, job.seq,
                          job.innerPayload.data(), job.innerPayload.size(), job.target);
        } else {
            auto pkt = BuildPacket(job.innerType, job.seq, job.senderId,
                                   job.innerPayload.data(), job.innerPayload.size());
            SendRaw(pkt, job.target);
        }
    }

    if (r == Role::Client) {
        if (!m_connected.load()) {
            bool sendHello = false;
            Endpoint hostEp;
            std::string name;
            uint32_t token = 0;
            uint64_t passHash = 0;
            std::array<uint8_t, kKeySize> pub{};
            {
                std::lock_guard<std::mutex> lock(m_stateMutex);
                if (!m_authRejected && now - m_lastHelloSent >= kHelloInterval) {
                    m_lastHelloSent = now;
                    hostEp = m_hostEp;
                    name = m_localName;
                    token = m_clientToken;
                    passHash = m_roomPassHash;
                    pub = m_localPubKey;
                    sendHello = true;
                }
            }
            if (sendHello) {
                std::vector<uint8_t> pl;
                WriteU16(pl, kProtocolVersion);
                WriteU32(pl, token);
                pl.push_back(static_cast<uint8_t>(name.size()));
                WriteBytes(pl, name.data(), name.size());
                WriteU64(pl, passHash);
                WriteBytes(pl, pub.data(), kKeySize);
                auto pkt = BuildPacket(PacketType::Hello, 0, 0, pl.data(), pl.size());
                SendRaw(pkt, hostEp);
            }
        } else {
            bool sendPing = false;
            bool sendReconnect = false;
            bool timedOut = false;
            Endpoint hostEp;
            std::string name;
            uint32_t token = 0;
            uint64_t passHash = 0;
            std::array<uint8_t, kKeySize> pub{};
            uint8_t cKey[kKeySize]{};
            bool hasKeys = false;
            {
                std::lock_guard<std::mutex> lock(m_stateMutex);
                pub = m_localPubKey;
                hasKeys = m_clientHasKeys;
                std::memcpy(cKey, m_clientKeyC2H.data(), kKeySize);
                auto sinceRecv = now - m_lastHostRecv;
                if (sinceRecv >= kPeerTimeout && m_reconnectAttempts >= kMaxReconnectAttempts) {
                    timedOut = true;
                    m_reconnecting = false;
                } else if (sinceRecv >= kReconnectThreshold) {
                    if (!m_reconnecting) {
                        m_reconnecting = true;
                        m_reconnectAttempts = 0;
                        m_lastReconnectSent = std::chrono::steady_clock::time_point{};
                    }
                    if (m_reconnectAttempts < kMaxReconnectAttempts &&
                        now - m_lastReconnectSent >= kReconnectRetryInterval) {
                        m_reconnectAttempts++;
                        m_lastReconnectSent = now;
                        m_lastError = "reconnecting (" + std::to_string(m_reconnectAttempts) + "/" +
                                      std::to_string(kMaxReconnectAttempts) + ")...";
                        hostEp = m_hostEp;
                        name = m_localName;
                        token = m_clientToken;
                        passHash = m_roomPassHash;
                        sendReconnect = true;
                    }
                } else if (now - m_lastPingSent >= kPingInterval) {
                    m_lastPingSent = now;
                    hostEp = m_hostEp;
                    sendPing = true;
                }
                for (auto it = m_clientSeenReliable.begin(); it != m_clientSeenReliable.end();) {
                    if (now - it->second > kDedupRetention) it = m_clientSeenReliable.erase(it);
                    else ++it;
                }
            }
            if (timedOut) {
                m_connected.store(false);
                m_peerCount.store(0);
                SetError("connection timed out");
                EnqueueInbound("L|0|timeout");
            } else if (sendReconnect) {
                if (relay) SendRelayReg(2);
                std::vector<uint8_t> pl;
                WriteU16(pl, kProtocolVersion);
                WriteU32(pl, token);
                pl.push_back(static_cast<uint8_t>(name.size()));
                WriteBytes(pl, name.data(), name.size());
                WriteU64(pl, passHash);
                WriteBytes(pl, pub.data(), kKeySize);
                auto pkt = BuildPacket(PacketType::Hello, 0, 0, pl.data(), pl.size());
                SendRaw(pkt, hostEp);
            } else if (sendPing && hasKeys) {
                std::vector<uint8_t> pl;
                WriteU64(pl, NowMicros());
                uint8_t myId = m_localId.load();
                SendEncrypted(cKey, myId, kDirClientToHost, PacketType::Ping, myId, 0,
                              pl.data(), pl.size(), hostEp);
            }
        }
    } else if (r == Role::Host) {
        std::vector<uint8_t> timedOutIds;
        std::vector<Endpoint> pingEps;
        uint8_t rkey[kKeySize]{};
        {
            std::lock_guard<std::mutex> lock(m_stateMutex);
            std::memcpy(rkey, m_roomKey.data(), kKeySize);
            uint32_t maxPing = 0;
            for (auto it = m_peers.begin(); it != m_peers.end();) {
                if (now - it->second.lastRecv >= kPeerTimeout) {
                    timedOutIds.push_back(it->first);
                    m_tokenToPeer.erase(it->second.token);
                    if (!relay) m_epToPeer.erase(it->second.ep.Key());
                    it = m_peers.erase(it);
                    continue;
                }
                if (now - it->second.lastPingSent >= kPingInterval) {
                    it->second.lastPingSent = now;
                    pingEps.push_back(it->second.ep);
                }
                maxPing = std::max(maxPing, it->second.pingMs);
                for (auto sit = it->second.seenReliable.begin(); sit != it->second.seenReliable.end();) {
                    if (now - sit->second > kDedupRetention) sit = it->second.seenReliable.erase(sit);
                    else ++sit;
                }
                ++it;
            }
            m_peerCount.store(static_cast<uint32_t>(m_peers.size()));
            m_pingMs.store(maxPing);
        }
        for (uint8_t tid : timedOutIds) {
            EnqueueInbound("L|" + std::to_string(tid) + "|timeout");
            std::vector<uint8_t> pl{tid};
            BroadcastToHostPeers(PacketType::PeerLeave, 0, pl, true, tid);
        }
        if (!pingEps.empty()) {
            std::vector<uint8_t> pl;
            WriteU64(pl, NowMicros());
            if (relay) {
                SendEncrypted(rkey, 0, kDirHostToClients, PacketType::Ping, 0, 0,
                              pl.data(), pl.size(), pingEps.front());
            } else {
                for (const auto& ep : pingEps) {
                    SendEncrypted(rkey, 0, kDirHostToClients, PacketType::Ping, 0, 0,
                                  pl.data(), pl.size(), ep);
                }
            }
        }
    }
}

} // namespace nightlink
