#include "../src/NetCore.hpp"
#include "../src/VoiceEngine.hpp"

#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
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
    std::printf("=== NightLink v1.4.0 Test Suite [%s, port %u] ===\n", mode, port);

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
    std::printf("PASS 1/14: Handshake & PeerJoin relay (HostV, GuestA, GuestB)\n");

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
    std::printf("PASS 2/14: Player state sync relay (GuestA -> Host & GuestB)\n");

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
    std::printf("PASS 3/14: Vehicle state sync (Host -> A/B, GuestA -> Host/B)\n");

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
    std::printf("PASS 4/14: Batched NPC & Boss HP sync (PKT_NPC_BATCH)\n");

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
    std::printf("PASS 5/14: Reliable M2/M3 events (look, shot, qfact, vote, downed, revive, chat)\n");

    // 6. Native Spatial Voice (PKT_VOICE) + Opus wideband relay & spatial rolloff
    std::atomic<int> hostVoiceRx{0}, bVoiceRx{0};
    nightlink::VoiceEngine txVoice;
    host.SetVoiceCallback([&](uint8_t pid, const uint8_t* data, size_t len) {
        if (pid == 1 && len > 2 && data[0] == 0 && data[1] == 0) hostVoiceRx.fetch_add(1);
    });
    guestB.SetVoiceCallback([&](uint8_t pid, const uint8_t* data, size_t len) {
        if (pid == 1 && len > 2 && data[0] == 0 && data[1] == 0) bVoiceRx.fetch_add(1);
    });
    int16_t sine320[nightlink::kVoiceFrameSamples]{};
    for (size_t i = 0; i < nightlink::kVoiceFrameSamples; ++i) {
        sine320[i] = static_cast<int16_t>(8000.0 * std::sin(2.0 * 3.1415926535 * 440.0 * static_cast<double>(i) / 16000.0));
    }
    std::vector<uint8_t> opusPkt;
    if (!txVoice.EncodePcmForTest(sine320, opusPkt) || opusPkt.size() <= 2) {
        std::fprintf(stderr, "FAIL: Opus encode failed in Test 6\n");
        return 1;
    }
    guestA.SendVoice(opusPkt.data(), opusPkt.size());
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
    std::printf("PASS 6/18: Spatial UDP Opus voice relay & rolloff (PKT_VOICE, %zu B)\n", opusPkt.size());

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
    std::printf("PASS 7/14: M4/M5 story & world events (npc_hit, heat, device, bd, skip_vote)\n");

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
    std::printf("PASS 8/14: C++ snapshot interpolation buffer (midpoint + shortest-arc yaw wrap)\n");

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
    std::printf("PASS 9/14: v1.1.0 cyberware, quickhack, melee, grenade & independent stars events\n");

    // 10. Reliable v1.2.0 Prop Break, Teleport Bring, Debug Heal & Device Sync
    guestA.SendEvent("prop_break", "exp|12345|10.50|-20.25|18.00|1");
    host.SendEvent("tp_bring", "1|-120.0|215.5|18.0|90.0");
    host.SendEvent("dbg_heal", "1");
    host.SendEvent("device", "dev|98765|1");
    if (!WaitFor3(2500, [&]() {
        return HasExact(hMsgs, "E|1|prop_break|exp|12345|10.50|-20.25|18.00|1") &&
               HasExact(bMsgs, "E|1|prop_break|exp|12345|10.50|-20.25|18.00|1") &&
               HasExact(aMsgs, "E|0|tp_bring|1|-120.0|215.5|18.0|90.0") &&
               HasExact(aMsgs, "E|0|dbg_heal|1") &&
               HasExact(bMsgs, "E|0|device|dev|98765|1");
    }, host, guestA, guestB, hMsgs, aMsgs, bMsgs)) {
        std::fprintf(stderr, "FAIL: v1.2.0 prop_break/tp_bring/dbg_heal/device events failed\n");
        return 1;
    }
    std::printf("PASS 10/14: Reliable v1.2.0 events (prop_break, tp_bring, dbg_heal, device)\n");

    // 11. Network Telemetry & Out-of-Order Interpolation Resilience
    std::string statsStr = host.GetNetStats();
    nightlink::StateData oooOld{1.0f, 1.0f, 1.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0, 100.0f};
    nightlink::StateData oooNew{20.0f, 0.0f, 0.0f, 90.0f, 0.0f, 2.0f, 0.0f, 0.0f, 0, 100.0f};
    host.InjectStateSampleForTest(88, 2000, oooNew);
    host.InjectStateSampleForTest(88, 1900, oooOld); // out-of-order timestamp clamped safely
    std::string oooRes = host.InterpolateAtForTest(88, 2050);
    if (statsStr.empty() || statsStr.find('|') == std::string::npos || oooRes.empty()) {
        std::fprintf(stderr, "FAIL: Telemetry/out-of-order check failed (stats='%s', ooo='%s')\n",
                     statsStr.c_str(), oooRes.c_str());
        return 1;
    }
    std::printf("PASS 11/14: Network telemetry (%s) & out-of-order state resilience\n", statsStr.c_str());

    // 12. Clean Disconnect relay
    guestA.Disconnect();
    if (!WaitFor3(2500, [&]() {
        return HasPrefix(hMsgs, "L|1|") && HasPrefix(bMsgs, "L|1|");
    }, host, guestA, guestB, hMsgs, aMsgs, bMsgs)) {
        std::fprintf(stderr, "FAIL: Disconnect relay failed\n");
        return 1;
    }
    std::printf("PASS 12/14: Clean disconnect relay (GuestA -> Host & GuestB)\n");

    guestB.Disconnect();
    host.Disconnect();

    // 13. Room Password / PIN Rejection & Acceptance
    {
        uint16_t pPort = useRelay ? port : static_cast<uint16_t>(port + 1);
        nightlink::NetCore pHost, pBad, pGood;
        std::vector<std::string> phm, pbm, pgm;
        pHost.SetRoomPassword("2077");
        pBad.SetRoomPassword("0000");
        pGood.SetRoomPassword("2077");

        std::string phr = useRelay
            ? pHost.HostViaRelay("127.0.0.1", pPort, "LOCK77", "LockHost")
            : pHost.Host(pPort, "LockHost");
        if (phr != "ok") {
            std::fprintf(stderr, "FAIL: Password host start failed: %s\n", phr.c_str());
            return 1;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(useRelay ? 120 : 20));

        if (useRelay) pBad.JoinViaRelay("127.0.0.1", pPort, "LOCK77", "Intruder");
        else pBad.Join("127.0.0.1", pPort, "Intruder");

        bool rejected = WaitFor3(2500, [&]() {
            return HasExact(pbm, "L|0|bad_password");
        }, pHost, pBad, pGood, phm, pbm, pgm);
        if (!rejected) {
            std::fprintf(stderr, "FAIL: Wrong password was not rejected (badStatus=%s)\n",
                         pBad.GetStatus().c_str());
            return 1;
        }

        if (useRelay) pGood.JoinViaRelay("127.0.0.1", pPort, "LOCK77", "Authorized");
        else pGood.Join("127.0.0.1", pPort, "Authorized");

        bool accepted = WaitFor3(3500, [&]() {
            return HasExact(phm, "J|1|Authorized") && HasExact(pgm, "J|0|LockHost");
        }, pHost, pBad, pGood, phm, pbm, pgm);
        if (!accepted) {
            std::fprintf(stderr, "FAIL: Correct password was not accepted (goodStatus=%s)\n",
                         pGood.GetStatus().c_str());
            return 1;
        }
        pBad.Disconnect();
        pGood.Disconnect();
        pHost.Disconnect();
    }
    std::printf("PASS 13/14: Room password/PIN rejection & acceptance\n");

    // 14. 8-Player Simultaneous Stress Test (Host + 7 Clients)
    {
        uint16_t sPort = useRelay ? port : static_cast<uint16_t>(port + 2);
        nightlink::NetCore sHost;
        std::vector<std::unique_ptr<nightlink::NetCore>> clients;
        std::vector<std::string> shMsgs;
        std::vector<std::vector<std::string>> scMsgs(7);

        std::string shr = useRelay
            ? sHost.HostViaRelay("127.0.0.1", sPort, "SQUAD8", "SquadLead")
            : sHost.Host(sPort, "SquadLead");
        if (shr != "ok") {
            std::fprintf(stderr, "FAIL: 8-player stress host start failed: %s\n", shr.c_str());
            return 1;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(useRelay ? 120 : 20));

        for (int i = 0; i < 7; ++i) {
            auto c = std::make_unique<nightlink::NetCore>();
            std::string cname = "Merc" + std::to_string(i + 1);
            std::string cr = useRelay
                ? c->JoinViaRelay("127.0.0.1", sPort, "SQUAD8", cname)
                : c->Join("127.0.0.1", sPort, cname);
            if (cr != "ok") {
                std::fprintf(stderr, "FAIL: 8-player client %d join failed: %s\n", i + 1, cr.c_str());
                return 1;
            }
            clients.push_back(std::move(c));
            std::this_thread::sleep_for(std::chrono::milliseconds(30));
        }

        auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(5000);
        bool allJoined = false;
        while (std::chrono::steady_clock::now() < deadline) {
            DrainInto(sHost, shMsgs);
            int joinedCount = 0;
            for (int i = 0; i < 7; ++i) {
                DrainInto(*clients[i], scMsgs[i]);
                if (HasExact(scMsgs[i], "J|0|SquadLead")) joinedCount++;
            }
            if (joinedCount == 7 && sHost.GetStatus().find("|7|") != std::string::npos) {
                allJoined = true;
                break;
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(15));
        }
        if (!allJoined) {
            std::fprintf(stderr, "FAIL: 8-player stress join timed out (host=%s)\n", sHost.GetStatus().c_str());
            return 1;
        }

        for (int i = 0; i < 7; ++i) {
            nightlink::StateData st{static_cast<float>(i * 10), 5.0f, 18.0f, 45.0f, 0.0f, 1.0f, 0.0f, 0.0f, 0, 100.0f};
            clients[i]->SendState(st);
        }
        sHost.SendEvent("chat", "squad8_ready");

        deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(3000);
        bool broadcastOk = false;
        while (std::chrono::steady_clock::now() < deadline) {
            DrainInto(sHost, shMsgs);
            int gotChat = 0;
            for (int i = 0; i < 7; ++i) {
                DrainInto(*clients[i], scMsgs[i]);
                if (HasExact(scMsgs[i], "E|0|chat|squad8_ready")) gotChat++;
            }
            if (gotChat == 7) {
                broadcastOk = true;
                break;
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(15));
        }
        for (auto& c : clients) c->Disconnect();
        sHost.Disconnect();
        if (!broadcastOk) {
            std::fprintf(stderr, "FAIL: 8-player stress broadcast failed\n");
            return 1;
        }
    }
    std::printf("PASS 14/18: 8-player simultaneous stress test (Host + 7 clients)\n");

    // 15. NLK1 v6 AEAD Tamper Rejection (ciphertext & header AAD bit-flips)
    {
        uint16_t cPort = useRelay ? port : static_cast<uint16_t>(port + 3);
        nightlink::NetCore cHost, cGuest;
        std::vector<std::string> chm, cgm, cbm;
        if (useRelay) {
            cHost.HostViaRelay("127.0.0.1", cPort, "SEC77", "SecHost");
            std::this_thread::sleep_for(std::chrono::milliseconds(80));
            cGuest.JoinViaRelay("127.0.0.1", cPort, "SEC77", "SecGuest");
        } else {
            cHost.Host(cPort, "SecHost");
            cGuest.Join("127.0.0.1", cPort, "SecGuest");
        }
        if (!WaitFor3(3000, [&]() { return HasExact(chm, "J|1|SecGuest") && HasExact(cgm, "J|0|SecHost"); },
                      cHost, cGuest, cGuest, chm, cgm, cbm)) {
            std::fprintf(stderr, "FAIL: Security test handshake failed\n");
            return 1;
        }
        // Send an encrypted state packet from Host so Guest captures a genuine wire envelope
        nightlink::StateData hs{10.0f, 20.0f, 30.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0, 100.0f};
        cHost.SendState(hs);
        std::this_thread::sleep_for(std::chrono::milliseconds(30));
        auto wire = cHost.GetLastTxPacketForTest();
        if (wire.size() < 40 || wire[4] != static_cast<uint8_t>(nightlink::PacketType::Encrypted)) {
            std::fprintf(stderr, "FAIL: Captured wire packet is not NLK1 v6 Encrypted (len=%zu, type=%d)\n",
                         wire.size(), wire.size() > 4 ? wire[4] : -1);
            return 1;
        }
        uint64_t tBefore = cGuest.GetTamperDrops();
        // Flip ciphertext byte on a fresh counter so it reaches AEAD verification (not replay filter)
        auto badCt = wire;
        uint64_t freshCtCounter = 10000ULL;
        for (int i = 0; i < 8; ++i) badCt[10 + i] = static_cast<uint8_t>((freshCtCounter >> (i * 8)) & 0xFF);
        badCt.back() ^= 0xFF;
        cGuest.InjectRawPacketForTest(badCt.data(), badCt.size(), "127.0.0.1", cPort);
        // Flip AAD header byte (seq/counterLo32) on another fresh counter
        auto badAad = wire;
        uint64_t freshAadCounter = 10001ULL;
        for (int i = 0; i < 8; ++i) badAad[10 + i] = static_cast<uint8_t>((freshAadCounter >> (i * 8)) & 0xFF);
        badAad[6] ^= 0x01;
        cGuest.InjectRawPacketForTest(badAad.data(), badAad.size(), "127.0.0.1", cPort);
        // Also inject forged plaintext State packet (must be rejected in v6!)
        std::vector<uint8_t> forgedPlain{'N', 'L', 'K', '1', static_cast<uint8_t>(nightlink::PacketType::State), 0, 9, 0, 0, 0, 0, 0};
        forgedPlain.resize(51, 0);
        cGuest.InjectRawPacketForTest(forgedPlain.data(), forgedPlain.size(), "127.0.0.1", cPort);
        if (cGuest.GetTamperDrops() < tBefore + 3) {
            std::fprintf(stderr, "FAIL: Tamper/plaintext drops insufficient (before=%llu after=%llu)\n",
                         static_cast<unsigned long long>(tBefore),
                         static_cast<unsigned long long>(cGuest.GetTamperDrops()));
            return 1;
        }
        std::printf("PASS 15/18: NLK1 v6 AEAD tamper & plaintext rejection (drops=%llu)\n",
                    static_cast<unsigned long long>(cGuest.GetTamperDrops()));

        // 16. 64-bit Sliding Replay Window Duplicate Rejection
        uint64_t rBefore = cGuest.GetReplayDrops();
        // Replay exact captured wire packet (already processed via UDP)
        cGuest.InjectRawPacketForTest(wire.data(), wire.size(), "127.0.0.1", cPort);
        if (cGuest.GetReplayDrops() <= rBefore) {
            std::fprintf(stderr, "FAIL: Replay window did not drop duplicate envelope\n");
            return 1;
        }
        // Unit-test sliding window edge cases directly
        nightlink::ReplayWindow rw;
        rw.Accept(100);
        if (rw.WouldAccept(100) || rw.WouldAccept(36) || !rw.WouldAccept(37) || !rw.WouldAccept(101)) {
            std::fprintf(stderr, "FAIL: ReplayWindow edge-case check failed\n");
            return 1;
        }
        std::printf("PASS 16/18: 64-bit sliding anti-replay window (drops=%llu)\n",
                    static_cast<unsigned long long>(cGuest.GetReplayDrops()));

        cGuest.Disconnect();
        cHost.Disconnect();
    }

    // 17. 200 ms Peer-Transform Rewind Capsule Hit Validation
    {
        nightlink::NetCore rv;
        nightlink::StateData a{0.0f, 0.0f, 10.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0, 100.0f};
        nightlink::StateData b{20.0f, 0.0f, 10.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0, 100.0f};
        rv.InjectStateSampleForTest(1, 1000, a);
        rv.InjectStateSampleForTest(1, 1200, b);
        // At t=1100 (midpoint), peer is at (10, 0, 10)
        bool hitOk = rv.ValidateHitAtForTest(1, 1100, 10.2f, 0.1f, 11.2f, 0.6f);
        bool missOk = !rv.ValidateHitAtForTest(1, 1100, 12.0f, 0.0f, 11.2f, 0.6f);
        bool staleMiss = !rv.ValidateHitAtForTest(1, 1100, 20.0f, 0.0f, 11.2f, 0.6f);
        if (!hitOk || !missOk || !staleMiss) {
            std::fprintf(stderr, "FAIL: Rewind hit validation failed (hit=%d miss=%d staleMiss=%d)\n",
                         hitOk, missOk, staleMiss);
            return 1;
        }
        std::printf("PASS 17/18: 200 ms capsule lag-compensation rewind validation\n");
    }

    // 18. Opus 16 kHz Wideband Encode/Decode + Simulated 5% Loss PLC
    {
        nightlink::VoiceEngine ve;
        int totalFrames = 40;
        int dropped = 0;
        int plcUsed = 0;
        int decodedOk = 0;
        for (int f = 0; f < totalFrames; ++f) {
            int16_t pcm[nightlink::kVoiceFrameSamples]{};
            for (size_t i = 0; i < nightlink::kVoiceFrameSamples; ++i) {
                double t = static_cast<double>(f * nightlink::kVoiceFrameSamples + i) / 16000.0;
                pcm[i] = static_cast<int16_t>(10000.0 * std::sin(2.0 * 3.1415926535 * 300.0 * t));
            }
            std::vector<uint8_t> pkt;
            if (!ve.EncodePcmForTest(pcm, pkt)) {
                std::fprintf(stderr, "FAIL: Opus encode failed at frame %d\n", f);
                return 1;
            }
            // Simulate 5% packet loss (drop frames 10 and 30)
            if (f == 10 || f == 30) {
                dropped++;
                continue;
            }
            std::vector<int16_t> out;
            bool usedPlc = false;
            if (!ve.DecodePacketForTest(7, pkt.data(), pkt.size(), out, usedPlc) ||
                out.size() != nightlink::kVoiceFrameSamples) {
                std::fprintf(stderr, "FAIL: Opus decode failed at frame %d\n", f);
                return 1;
            }
            if (usedPlc) plcUsed++;
            decodedOk++;
        }
        // Also verify standalone PLC synthesis returns valid 320 samples
        std::vector<int16_t> plcOut;
        if (!ve.DecodePlcForTest(7, plcOut) || plcOut.size() != nightlink::kVoiceFrameSamples) {
            std::fprintf(stderr, "FAIL: Opus PLC synthesis failed\n");
            return 1;
        }
        if (decodedOk != totalFrames - dropped || plcUsed < dropped) {
            std::fprintf(stderr, "FAIL: Opus loss recovery check failed (decoded=%d plc=%d dropped=%d)\n",
                         decodedOk, plcUsed, dropped);
            return 1;
        }
        std::printf("PASS 18/18: Opus 16 kHz wideband + 5%% loss FEC/PLC (%d/%d frames, %d recovered)\n",
                    decodedOk, totalFrames, plcUsed);
    }

    std::printf("ALL 18/18 %s TESTS PASSED\n", mode);
    return 0;
}
