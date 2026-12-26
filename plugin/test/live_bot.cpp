#include "NetCore.hpp"

#include <chrono>
#include <cmath>
#include <cstdlib>
#include <iostream>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

namespace {

constexpr float kPi = 3.14159265f;

std::vector<std::string> Split(const std::string& s, char delim) {
    std::vector<std::string> out;
    std::string cur;
    for (char c : s) {
        if (c == delim) {
            out.push_back(cur);
            cur.clear();
        } else {
            cur.push_back(c);
        }
    }
    out.push_back(cur);
    return out;
}

bool IsConnected(const std::string& status) {
    // "role|connected|localId|peerCount|pingMs|lastError"
    auto parts = Split(status, '|');
    return parts.size() >= 2 && parts[1] == "1";
}

} // namespace

int main(int argc, char** argv) {
    std::string ip = (argc > 1) ? argv[1] : "127.0.0.1";
    int port = (argc > 2) ? std::atoi(argv[2]) : nightlink::kDefaultPort;
    int durationSec = (argc > 3) ? std::atoi(argv[3]) : 45;
    std::string mode = (argc > 4) ? argv[4] : "orbit";
    if (port <= 0 || port > 65535) port = nightlink::kDefaultPort;
    if (durationSec <= 0) durationSec = 45;

    std::cout << "[NightBot_V] Connecting to " << ip << ":" << port
              << " mode=" << mode << " for " << durationSec << "s..." << std::endl;

    nightlink::NetCore net;
    std::string err = net.Join(ip, static_cast<uint16_t>(port), "NightBot_V");
    if (!err.empty() && err != "ok") {
        std::cout << "[NightBot_V] Join returned: " << err << std::endl;
    }

    auto startWait = std::chrono::steady_clock::now();
    bool connected = false;
    while (true) {
        std::string msgs = net.Poll(64);
        std::string status = net.GetStatus();
        if (IsConnected(status)) {
            connected = true;
            std::cout << "[NightBot_V] Connected! Status: " << status << std::endl;
            break;
        }
        auto elapsed = std::chrono::duration_cast<std::chrono::seconds>(
            std::chrono::steady_clock::now() - startWait).count();
        if (elapsed >= 10) {
            std::cout << "[NightBot_V] TIMEOUT: Could not connect to host at " << ip << ":" << port
                      << " within 10s (last status: " << status << ")." << std::endl;
            std::cout << "[NightBot_V] Make sure you clicked 'Host Game' on port " << port
                      << " in the NightLink CET overlay." << std::endl;
            net.Disconnect();
            return 1;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(33));
    }

    net.SendEvent("look", "F|Items.Q005_Johnny_Shirt,Items.Q005_Johnny_Pants,Items.Q005_Johnny_Shoes");
    if (mode == "pvp") {
        net.SendEvent("weapon", "Items.Preset_Nue_Default");
        net.SendEvent("chat", "NightBot_V joined [PvP Demo]: watch out, choom!");
    } else {
        net.SendEvent("chat", "NightBot_V joined! Orbiting 3m around you for " + std::to_string(durationSec) + "s.");
    }

    bool gotHostPos = false;
    float hx = 0.0f, hy = 0.0f, hz = 0.0f, hyaw = 0.0f;
    float initFx = 0.0f, initFy = 1.0f;
    std::chrono::steady_clock::time_point firstPosAt;
    uint64_t stateSent = 0;
    uint64_t msgsRecv = 0;
    int lastChatMark = 0;
    float angle = 0.0f;
    bool angleInit = false;
    // PvP demo state machine
    bool pvpHacked = false;
    bool pvpHostDowned = false;
    bool pvpWalkIn = false;
    bool pvpRevived = false;
    int64_t pvpLastShotMs = -1000;
    int64_t pvpDownAtMs = 0;
    int64_t pvpReviveAtMs = 0;
    constexpr float kFrontDist = 2.2f;
    constexpr float kPvpDist = 2.5f;
    constexpr float kReviveDist = 1.4f;
    constexpr float kRadius = 2.5f;
    constexpr float kOmega = 0.8f;
    constexpr float kDt = 0.033f;

    auto loopStart = std::chrono::steady_clock::now();
    while (connected) {
        auto elapsedMs = std::chrono::duration_cast<std::chrono::milliseconds>(
            std::chrono::steady_clock::now() - loopStart).count();
        int elapsedSec = static_cast<int>(elapsedMs / 1000);
        if (elapsedSec >= durationSec) {
            break;
        }

        std::string batch = net.Poll(64);
        if (!batch.empty()) {
            std::istringstream iss(batch);
            std::string line;
            while (std::getline(iss, line)) {
                if (line.empty()) continue;
                msgsRecv++;
                if (line.rfind("S|0|", 0) == 0) {
                    auto p = Split(line, '|');
                    if (p.size() >= 6) {
                        hx = std::strtof(p[2].c_str(), nullptr);
                        hy = std::strtof(p[3].c_str(), nullptr);
                        hz = std::strtof(p[4].c_str(), nullptr);
                        hyaw = std::strtof(p[5].c_str(), nullptr);
                        if (!gotHostPos) {
                            gotHostPos = true;
                            firstPosAt = std::chrono::steady_clock::now();
                            float fwdRad = hyaw * kPi / 180.0f;
                            initFx = -std::sin(fwdRad);
                            initFy = std::cos(fwdRad);
                            std::cout << "[NightBot_V] First host position received: ("
                                      << hx << ", " << hy << ", " << hz << ") yaw=" << hyaw << std::endl;
                        }
                    }
                } else if (line == "E|0|downed|1") {
                    if (!pvpHostDowned) {
                        pvpHostDowned = true;
                        std::cout << "[NightBot_V] Host entered DOWNED state!" << std::endl;
                    }
                } else if (line.rfind("L|0|", 0) == 0) {
                    std::cout << "[NightBot_V] Host disconnected." << std::endl;
                    connected = false;
                    break;
                }
            }
        }

        if (gotHostPos) {
            auto sinceFirstMs = std::chrono::duration_cast<std::chrono::milliseconds>(
                std::chrono::steady_clock::now() - firstPosAt).count();
            float fx = initFx;
            float fy = initFy;

            nightlink::StateData st;
            int flags = 0;

            if (mode == "pvp") {
                float dist = kPvpDist;
                float speed = 0.0f;
                float zOff = 0.0f;

                if (sinceFirstMs < 2500) {
                    // 0 - 2.5s: Spawn in front, weapon drawn & aiming
                    flags = 4 | 8;
                } else if (sinceFirstMs < 4500) {
                    // 2.5 - 4.5s: Upload Overheat quickhack while aiming
                    flags = 4 | 8;
                    if (!pvpHacked) {
                        pvpHacked = true;
                        net.SendEvent("qh", "0|0|Overheat");
                        net.SendEvent("chat", "Uploading Overheat quickhack!");
                        std::cout << "[NightBot_V] t=" << (sinceFirstMs / 1000.0f) << "s: Uploaded Overheat quickhack!" << std::endl;
                    }
                } else if (sinceFirstMs < 7500 && !pvpHostDowned) {
                    // 4.5 - 7.5s: Aim & fire rapid 40%-damage Nue shots until host hits DOWNED
                    flags = 4 | 8 | 16;
                    if (sinceFirstMs - pvpLastShotMs >= 600) {
                        pvpLastShotMs = sinceFirstMs;
                        net.SendEvent("shot", "Items.Preset_Nue_Default|0|40.0");
                        std::cout << "[NightBot_V] t=" << (sinceFirstMs / 1000.0f) << "s: Fired Nue shot (40% dmg)!" << std::endl;
                    }
                } else if (!pvpWalkIn) {
                    // Lock transition timestamp when down or after volley
                    pvpWalkIn = true;
                    pvpDownAtMs = sinceFirstMs;
                    net.SendEvent("chat", "Reloading, then sliding in to revive you!");
                    std::cout << "[NightBot_V] t=" << (sinceFirstMs / 1000.0f) << "s: Phase -> Reload / Slide / Crouch / Revive / Jump!" << std::endl;
                }

                if (pvpWalkIn) {
                    int64_t t = sinceFirstMs - pvpDownAtMs;
                    if (t < 2000) {
                        // 0 - 2.0s: Reload animation right in front of you
                        flags = 8 | 64;
                        dist = kPvpDist;
                    } else if (t < 3500) {
                        // 2.0 - 3.5s: Slide right up to 1.4m
                        float f = static_cast<float>(t - 2000) / 1500.0f;
                        dist = kPvpDist - (kPvpDist - kReviveDist) * f;
                        speed = 3.2f;
                        flags = 128; // sliding
                    } else if (t < 6000) {
                        // 3.5 - 6.0s: Crouch to revive
                        dist = kReviveDist;
                        flags = 1; // crouch
                        if (!pvpRevived && t >= 4500) {
                            pvpRevived = true;
                            pvpReviveAtMs = sinceFirstMs;
                            net.SendEvent("revive", "0");
                            net.SendEvent("chat", "Revived! Back on your feet.");
                            std::cout << "[NightBot_V] t=" << (sinceFirstMs / 1000.0f) << "s: Sent REVIVE to host!" << std::endl;
                        }
                    } else if (t < 7500) {
                        // 6.0 - 7.5s: Celebration jump!
                        dist = kReviveDist;
                        float jf = static_cast<float>(t - 6000) / 1500.0f;
                        zOff = 4.0f * jf * (1.0f - jf) * 1.1f; // parabolic arc peaking at +1.1m
                        flags = 256; // jumping
                    } else {
                        break;
                    }
                }

                st.x = hx + fx * dist;
                st.y = hy + fy * dist;
                st.z = hz + zOff;
                st.vx = -fx * speed;
                st.vy = -fy * speed;
                st.vz = 0.0f;
                st.yaw = std::atan2(-(hx - st.x), hy - st.y) * 180.0f / kPi;
                st.pitch = 0.0f;
                st.hp = 100.0f;
                st.flags = flags;
                net.SendState(st);
                stateSent++;
            } else {
                if (sinceFirstMs < 1000) {
                    // First 1 second: stand 2.2m directly in front of the player, facing them
                    st.x = hx + fx * kFrontDist;
                    st.y = hy + fy * kFrontDist;
                    st.z = hz;
                    st.vx = 0.0f;
                    st.vy = 0.0f;
                    st.vz = 0.0f;
                    st.yaw = std::atan2(-(hx - st.x), hy - st.y) * 180.0f / kPi;
                } else {
                    if (!angleInit) {
                        angle = std::atan2(fy, fx);
                        angleInit = true;
                    }
                    angle += kOmega * kDt;
                    st.x = hx + std::cos(angle) * kRadius;
                    st.y = hy + std::sin(angle) * kRadius;
                    st.z = hz;
                    st.vx = -std::sin(angle) * kRadius * kOmega;
                    st.vy = std::cos(angle) * kRadius * kOmega;
                    st.vz = 0.0f;
                    // Face direction of travel (Cyberpunk world yaw: 0 = +Y North)
                    st.yaw = std::atan2(-st.vx, st.vy) * 180.0f / kPi;
                }
                st.pitch = 0.0f;
                st.hp = 100.0f;
                // Briefly toggle crouch (bit 0) and aiming (bit 2) around each 10s mark.
                int mod10 = elapsedSec % 10;
                if (elapsedSec > 0 && mod10 == 0) {
                    flags |= 1; // crouch
                } else if (elapsedSec > 0 && mod10 == 1) {
                    flags |= 4; // aiming
                }
                st.flags = flags;
                net.SendState(st);
                stateSent++;
            }
        }

        if (mode != "pvp" && elapsedSec >= lastChatMark + 10) {
            lastChatMark = elapsedSec;
            net.SendEvent("chat", "NightBot_V status: orbiting smoothly!");
            std::cout << "[NightBot_V] t=" << elapsedSec << "s stateSent=" << stateSent
                      << " msgsRecv=" << msgsRecv << std::endl;
        }

        std::this_thread::sleep_for(std::chrono::milliseconds(33));
    }

    net.SendEvent("chat", "NightBot_V test complete. Disconnecting!");
    net.Disconnect();
    std::cout << "[NightBot_V] Clean disconnect. Total stateSent=" << stateSent
              << " msgsRecv=" << msgsRecv << std::endl;
    return 0;
}
