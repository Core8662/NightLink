#include "../src/NetCore.hpp"
#include "../src/VoiceEngine.hpp"

#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <thread>
#include <vector>

namespace {

std::vector<std::string> SplitLines(const std::string& s) {
    std::vector<std::string> out;
    size_t start = 0;
    while (start < s.size()) {
        size_t nl = s.find('\n', start);
        if (nl == std::string::npos) {
            out.push_back(s.substr(start));
            break;
        }
        out.push_back(s.substr(start, nl - start));
        start = nl + 1;
    }
    return out;
}

void DrainInto(nightlink::NetCore& node, std::vector<std::string>& out) {
    std::string batch = node.Poll();
    if (!batch.empty()) {
        for (auto& l : SplitLines(batch)) out.push_back(std::move(l));
    }
}

bool WaitFor3(int timeoutMs, const auto& pred,
              nightlink::NetCore& h, nightlink::NetCore& a, nightlink::NetCore& b,
              std::vector<std::string>& hm, std::vector<std::string>& am, std::vector<std::string>& bm) {
    auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeoutMs);
    while (std::chrono::steady_clock::now() < deadline) {
        DrainInto(h, hm);
        DrainInto(a, am);
        DrainInto(b, bm);
        if (pred()) return true;
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }
    return false;
}

bool HasPrefix(const std::vector<std::string>& msgs, const std::string& prefix) {
    for (const auto& m : msgs) {
        if (m.rfind(prefix, 0) == 0) return true;
    }
    return false;
}

bool HasExact(const std::vector<std::string>& msgs, const std::string& target) {
    for (const auto& m : msgs) {
        if (m == target) return true;
    }
    return false;
}

} // namespace

int main(int argc, char** argv) {
    bool useRelay = false;
    uint16_t port = 27199;
    for (int i = 1; i < argc; ++i) {
        if (std::strcmp(argv[i], "--relay") == 0 && i + 1 < argc) {
            useRelay = true;
            port = static_cast<uint16_t>(std::atoi(argv[++i]));
        }
    }

    const char* mode = useRelay ? "RELAY (room NC77)" : "DIRECT IP";
    std::printf("=== NightLink v1.1.0 Test Suite [%s, port %u] ===\n", mode, port);

    nightlink::NetCore host, guestA, guestB;
    std::vector<std::string> hMsgs, aMsgs, bMsgs;

    // 1. Handshake & PeerJoin relay
    std::string hr = useRelay
        ? host.HostViaRelay("127.0.0.1", port, "NC77", "HostV")
        : host.Host(port, "HostV");
    if (hr != "ok") {
        std::fprintf(stderr, "FAIL: Host failed: %s\n", hr.c_str());
        return 1;
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(useRelay ? 120 : 20));

    std::string ar = useRelay
        ? guestA.JoinViaRelay("127.0.0.1", port, "NC77", "GuestA")
        : guestA.Join("127.0.0.1", port, "GuestA");
    if (ar != "ok") {
        std::fprintf(stderr, "FAIL: GuestA Join failed: %s\n", ar.c_str());
        return 1;
    }
    if (!WaitFor3(4000, [&]() {
        return HasExact(hMsgs, "J|1|GuestA") && HasExact(aMsgs, "J|0|HostV");
    }, host, guestA, guestB, hMsgs, aMsgs, bMsgs)) {
        std::fprintf(stderr, "FAIL: GuestA handshake timed out (host=%s, guestA=%s)\n",
                     host.GetStatus().c_str(), guestA.GetStatus().c_str());
        return 1;
    }

    std::string br = useRelay
        ? guestB.JoinViaRelay("127.0.0.1", port, "NC77", "GuestB")
        : guestB.Join("127.0.0.1", port, "GuestB");
    if (br != "ok") {
        std::fprintf(stderr, "FAIL: GuestB Join failed: %s\n", br.c_str());
        return 1;
    }
    if (!WaitFor3(4000, [&]() {
        return HasExact(hMsgs, "J|2|GuestB") &&
               HasExact(aMsgs, "J|2|GuestB") &&
               HasExact(bMsgs, "J|0|HostV") &&
               HasExact(bMsgs, "J|1|GuestA");
    }, host, guestA, guestB, hMsgs, aMsgs, bMsgs)) {
        std::fprintf(stderr, "FAIL: Multi-client PeerJoin relay timed out (h=%s a=%s b=%s)\n",
                     host.GetStatus().c_str(), guestA.GetStatus().c_str(), guestB.GetStatus().c_str());
        return 1;
    }
    std::printf("PASS 1/10: Handshake & PeerJoin relay (HostV, GuestA, GuestB)\n");

    // 2. Player State Sync relay
    nightlink::StateData stA{-150.0f, 240.0f, 18.5f, -45.0f, 0.0f, 0.0f, -3.5f, 0.0f, 9, 88.0f};
    guestA.SendState(stA);
    if (!WaitFor3(2500, [&]() {
        return HasPrefix(hMsgs, "S|1|-150.000|240.000|18.500|-45.000|0.000|0.000|-3.500|0.000|9|88.0") &&
               HasPrefix(bMsgs, "S|1|-150.000|240.000|18.500|-45.000|0.000|0.000|-3.500|0.000|9|88.0");
    }, host, guestA, guestB, hMsgs, aMsgs, bMsgs)) {
        std::fprintf(stderr, "FAIL: State relay failed\n");
        return 1;
    }
    std::printf("PASS 2/10: Player state sync relay (GuestA -> Host & GuestB)\n");

    // 3. Vehicle State Sync (PKT_VEHICLE)
    nightlink::VehicleData vh{"Vehicle.v_sport2_quadra_type66_player", 10.0f, 20.0f, 30.0f, 0.0f, 0.0f, 0.7071f, 0.7071f, 12.5f, 0.0f, 0.0f, 3};
    nightlink::VehicleData va{"Vehicle.v_sportbike2_arch_player", -5.0f, 15.0f, 25.0f, 0.0f, 0.0f, 0.0f, 1.0f, 0.0f, 8.0f, 0.0f, 1};
    host.SendVehicle(vh);
    guestA.SendVehicle(va);
    if (!WaitFor3(2500, [&]() {
        return HasPrefix(aMsgs, "V|0|Vehicle.v_sport2_quadra_type66_player|10.000|20.000|30.000|") &&
               HasPrefix(bMsgs, "V|0|Vehicle.v_sport2_quadra_type66_player|10.000|20.000|30.000|") &&
               HasPrefix(hMsgs, "V|1|Vehicle.v_sportbike2_arch_player|-5.000|15.000|25.000|") &&
               HasPrefix(bMsgs, "V|1|Vehicle.v_sportbike2_arch_player|-5.000|15.000|25.000|");
    }, host, guestA, guestB, hMsgs, aMsgs, bMsgs)) {
        std::fprintf(stderr, "FAIL: Vehicle sync relay failed\n");
        return 1;
    }
    std::printf("PASS 3/10: Vehicle state sync (Host -> A/B, GuestA -> Host/B)\n");

    // 4. Batched NPC & Boss Health Sync (PKT_NPC_BATCH)
    std::string batch = "101,Character.main_boss_adam_smasher,12.5,24.0,18.0,90.0,64,5;"
                        "102,Character.maxtac_av_mantis_wa,18.0,22.0,18.0,-90.0,85,1";
    host.SendNpcBatch(batch);
    if (!WaitFor3(2500, [&]() {
        return HasPrefix(aMsgs, "N|0|101|Character.main_boss_adam_smasher|12.50|24.00|18.00|90.0|64|5") &&
               HasPrefix(aMsgs, "N|0|102|Character.maxtac_av_mantis_wa|18.00|22.00|18.00|-90.0|85|1") &&
               HasPrefix(bMsgs, "N|0|101|Character.main_boss_adam_smasher|12.50|24.00|18.00|90.0|64|5") &&
               HasPrefix(bMsgs, "N|0|102|Character.maxtac_av_mantis_wa|18.00|22.00|18.00|-90.0|85|1");
    }, host, guestA, guestB, hMsgs, aMsgs, bMsgs)) {
        std::fprintf(stderr, "FAIL: NPC batch sync failed\n");
        return 1;
    }
    std::printf("PASS 4/10: Batched NPC & Boss HP sync (PKT_NPC_BATCH)\n");

    // 5. Reliable M2/M3 Events (look, shot, qfact, vote_start, vote_cast, downed, revive, chat)
    guestA.SendEvent("look", "F|Items.Jacket_06_old_01,Items.FormalPants_02_basic_01");
    host.SendEvent("shot", "Items.Preset_Nue_Pimp|1|12.5");
    host.SendEvent("qfact", "q003_maelstrom_done|1");
    host.SendEvent("vote_start", "Side with Militech?|Yes;No");
    guestB.SendEvent("vote_cast", "1");
    guestA.SendEvent("downed", "1");
    guestB.SendEvent("revive", "1");
    host.SendEvent("chat", "sync check ok");

    if (!WaitFor3(3000, [&]() {
        return HasExact(hMsgs, "E|1|look|F|Items.Jacket_06_old_01,Items.FormalPants_02_basic_01") &&
               HasExact(bMsgs, "E|1|look|F|Items.Jacket_06_old_01,Items.FormalPants_02_basic_01") &&
               HasExact(aMsgs, "E|0|shot|Items.Preset_Nue_Pimp|1|12.5") &&
               HasExact(bMsgs, "E|0|shot|Items.Preset_Nue_Pimp|1|12.5") &&
               HasExact(aMsgs, "E|0|qfact|q003_maelstrom_done|1") &&
               HasExact(bMsgs, "E|0|vote_start|Side with Militech?|Yes;No") &&
               HasExact(hMsgs, "E|2|vote_cast|1") &&
               HasExact(bMsgs, "E|1|downed|1") &&
               HasExact(aMsgs, "E|2|revive|1") &&
               HasExact(aMsgs, "E|0|chat|sync check ok");
    }, host, guestA, guestB, hMsgs, aMsgs, bMsgs)) {
        std::fprintf(stderr, "FAIL: Reliable M2/M3 event relay failed\n");
        return 1;
    }
    std::printf("PASS 5/10: Reliable M2/M3 events (look, shot, qfact, vote, downed, revive, chat)\n");

    // 6. Native Spatial Voice (PKT_VOICE) + G.711 mu-law round-trip & rolloff
    std::atomic<int> hostVoiceRx{0}, bVoiceRx{0};
    host.SetVoiceCallback([&](uint8_t pid, const uint8_t* data, size_t len) {
        if (pid == 1 && len == nightlink::kVoiceFrameBytes) {
            int16_t s = nightlink::VoiceEngine::MuLawDecode(data[0]);
            if (std::abs(s - 4096) < 400) hostVoiceRx.fetch_add(1);
        }
    });
    guestB.SetVoiceCallback([&](uint8_t pid, const uint8_t* data, size_t len) {
        if (pid == 1 && len == nightlink::kVoiceFrameBytes) {
            int16_t s = nightlink::VoiceEngine::MuLawDecode(data[0]);
            if (std::abs(s - 4096) < 400) bVoiceRx.fetch_add(1);
        }
    });
    uint8_t frame[nightlink::kVoiceFrameBytes];
    uint8_t encoded = nightlink::VoiceEngine::MuLawEncode(4096);
    std::memset(frame, encoded, sizeof(frame));
    guestA.SendVoice(frame, sizeof(frame));
    bool voiceOk = WaitFor3(2000, [&]() {
        return hostVoiceRx.load() > 0 && bVoiceRx.load() > 0;
    }, host, guestA, guestB, hMsgs, aMsgs, bMsgs);
    float nearGain = nightlink::VoiceEngine::SpatialGain(1.0f);
    float midGain = nightlink::VoiceEngine::SpatialGain(24.0f);
    float farGain = nightlink::VoiceEngine::SpatialGain(60.0f);
    if (!voiceOk || nearGain < 0.99f || midGain <= 0.0f || midGain >= 1.0f || farGain > 0.001f) {
        std::fprintf(stderr, "FAIL: Voice relay/rolloff check failed (h=%d b=%d)\n",
                     hostVoiceRx.load(), bVoiceRx.load());
        return 1;
    }
    std::printf("PASS 6/10: Spatial UDP voice relay & G.711 mu-law fidelity (PKT_VOICE)\n");

    // 7. Milestone 4/5 World & Story Events (npc_hit, heat, device, bd, skip_vote)
    guestA.SendEvent("npc_hit", "0|101|25.0");
    host.SendEvent("heat", "5");
    host.SendEvent("device", "elevator_01|open");
    host.SendEvent("bd", "1|14.50|1");
    host.SendEvent("skip_vote", "1");
    if (!WaitFor3(2500, [&]() {
        return HasExact(hMsgs, "E|1|npc_hit|0|101|25.0") &&
               HasExact(aMsgs, "E|0|heat|5") &&
               HasExact(bMsgs, "E|0|device|elevator_01|open") &&
               HasExact(aMsgs, "E|0|bd|1|14.50|1") &&
               HasExact(bMsgs, "E|0|skip_vote|1");
    }, host, guestA, guestB, hMsgs, aMsgs, bMsgs)) {
        std::fprintf(stderr, "FAIL: M4/M5 story/world events failed\n");
        return 1;
    }
    std::printf("PASS 7/10: M4/M5 story & world events (npc_hit, heat, device, bd, skip_vote)\n");

    // 8. Deterministic C++ Snapshot Interpolation Buffer (midpoint + 350->10 yaw wraparound)
    nightlink::StateData s0{0.0f, 0.0f, 0.0f, 350.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0, 100.0f};
    nightlink::StateData s1{10.0f, 20.0f, 30.0f, 10.0f, 0.0f, 0.0f, 0.0f, 0.0f, 1, 50.0f};
    host.InjectStateSampleForTest(99, 1000, s0);
    host.InjectStateSampleForTest(99, 1100, s1);
    std::string mid = host.InterpolateAtForTest(99, 1050);
    std::string liveInterp = host.GetInterpolatedState(1, 30);
    if (mid.rfind("5.000|10.000|15.000|0.000|", 0) != 0 || liveInterp.empty()) {
        std::fprintf(stderr, "FAIL: Interp buffer mismatch (mid='%s', live='%s')\n",
                     mid.c_str(), liveInterp.c_str());
        return 1;
    }
    std::printf("PASS 8/10: C++ snapshot interpolation buffer (midpoint + shortest-arc yaw wrap)\n");

    // 9. Reliable v1.1.0 Cyberware, Quickhack, Melee, Grenade & Independent Wanted Stars
    guestA.SendEvent("cw", "sandevistan|1");
    guestA.SendEvent("qh", "0|101|Overheat");
    guestA.SendEvent("grenade", "10.0|20.0|30.0|frag");
    guestA.SendEvent("melee", "Items.Preset_Katana_Neon|1|18.0");
    guestA.SendEvent("stars", "3");
    if (!WaitFor3(2500, [&]() {
        return HasExact(bMsgs, "E|1|cw|sandevistan|1") &&
               HasExact(hMsgs, "E|1|qh|0|101|Overheat") &&
               HasExact(bMsgs, "E|1|grenade|10.0|20.0|30.0|frag") &&
               HasExact(hMsgs, "E|1|melee|Items.Preset_Katana_Neon|1|18.0") &&
               HasExact(bMsgs, "E|1|stars|3");
    }, host, guestA, guestB, hMsgs, aMsgs, bMsgs)) {
        std::fprintf(stderr, "FAIL: v1.1.0 combat/cyberware/stars events failed\n");
        return 1;
    }
    std::printf("PASS 9/10: v1.1.0 cyberware, quickhack, melee, grenade & independent stars events\n");

    // 10. Clean Disconnect relay
    guestA.Disconnect();
    if (!WaitFor3(2500, [&]() {
        return HasPrefix(hMsgs, "L|1|") && HasPrefix(bMsgs, "L|1|");
    }, host, guestA, guestB, hMsgs, aMsgs, bMsgs)) {
        std::fprintf(stderr, "FAIL: Disconnect relay failed\n");
        return 1;
    }
    std::printf("PASS 10/10: Clean disconnect relay (GuestA -> Host & GuestB)\n");

    guestB.Disconnect();
    host.Disconnect();
    std::printf("ALL 10/10 %s TESTS PASSED\n", mode);
    return 0;
}
