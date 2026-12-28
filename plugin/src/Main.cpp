#include <RED4ext/RED4ext.hpp>

#include "NetCore.hpp"
#include "VoiceEngine.hpp"

#include <cstdint>
#include <string>

namespace {

nightlink::NetCore g_net;
nightlink::VoiceEngine g_voice;

std::string ToStdString(const RED4ext::CString& s) {
    const char* p = s.c_str();
    if (!p || s.Length() == 0) return {};
    return std::string(p, s.Length());
}

void ReturnString(void* aOut, const std::string& val) {
    if (aOut) *static_cast<RED4ext::CString*>(aOut) = RED4ext::CString(val);
}

void ReturnBool(void* aOut, bool val) {
    if (aOut) *static_cast<bool*>(aOut) = val;
}

void NightLink_Host(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, void* aOut,
                    const RED4ext::rtti::IType*) {
    int32_t port = nightlink::kDefaultPort;
    RED4ext::CString name;
    RED4ext::GetParameter(aFrame, &port);
    RED4ext::GetParameter(aFrame, &name);
    aFrame->code++;
    if (port <= 0 || port > 65535) { ReturnString(aOut, "error: invalid port"); return; }
    ReturnString(aOut, g_net.Host(static_cast<uint16_t>(port), ToStdString(name)));
}

void NightLink_Join(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, void* aOut,
                    const RED4ext::rtti::IType*) {
    RED4ext::CString ip;
    int32_t port = nightlink::kDefaultPort;
    RED4ext::CString name;
    RED4ext::GetParameter(aFrame, &ip);
    RED4ext::GetParameter(aFrame, &port);
    RED4ext::GetParameter(aFrame, &name);
    aFrame->code++;
    if (port <= 0 || port > 65535) { ReturnString(aOut, "error: invalid port"); return; }
    ReturnString(aOut, g_net.Join(ToStdString(ip), static_cast<uint16_t>(port), ToStdString(name)));
}

void NightLink_HostRelay(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, void* aOut,
                         const RED4ext::rtti::IType*) {
    RED4ext::CString relayIp, roomCode, name;
    int32_t relayPort = nightlink::kDefaultRelayPort;
    RED4ext::GetParameter(aFrame, &relayIp);
    RED4ext::GetParameter(aFrame, &relayPort);
    RED4ext::GetParameter(aFrame, &roomCode);
    RED4ext::GetParameter(aFrame, &name);
    aFrame->code++;
    if (relayPort <= 0 || relayPort > 65535) { ReturnString(aOut, "error: invalid relay port"); return; }
    ReturnString(aOut, g_net.HostViaRelay(ToStdString(relayIp), static_cast<uint16_t>(relayPort),
                                          ToStdString(roomCode), ToStdString(name)));
}

void NightLink_JoinRelay(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, void* aOut,
                         const RED4ext::rtti::IType*) {
    RED4ext::CString relayIp, roomCode, name;
    int32_t relayPort = nightlink::kDefaultRelayPort;
    RED4ext::GetParameter(aFrame, &relayIp);
    RED4ext::GetParameter(aFrame, &relayPort);
    RED4ext::GetParameter(aFrame, &roomCode);
    RED4ext::GetParameter(aFrame, &name);
    aFrame->code++;
    if (relayPort <= 0 || relayPort > 65535) { ReturnString(aOut, "error: invalid relay port"); return; }
    ReturnString(aOut, g_net.JoinViaRelay(ToStdString(relayIp), static_cast<uint16_t>(relayPort),
                                          ToStdString(roomCode), ToStdString(name)));
}

void NightLink_Disconnect(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, void* aOut,
                          const RED4ext::rtti::IType*) {
    aFrame->code++;
    g_net.Disconnect();
    ReturnBool(aOut, true);
}

void NightLink_SendState(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, void* aOut,
                         const RED4ext::rtti::IType*) {
    nightlink::StateData st;
    RED4ext::GetParameter(aFrame, &st.x);
    RED4ext::GetParameter(aFrame, &st.y);
    RED4ext::GetParameter(aFrame, &st.z);
    RED4ext::GetParameter(aFrame, &st.yaw);
    RED4ext::GetParameter(aFrame, &st.pitch);
    RED4ext::GetParameter(aFrame, &st.vx);
    RED4ext::GetParameter(aFrame, &st.vy);
    RED4ext::GetParameter(aFrame, &st.vz);
    RED4ext::GetParameter(aFrame, &st.flags);
    RED4ext::GetParameter(aFrame, &st.hp);
    aFrame->code++;
    ReturnBool(aOut, g_net.SendState(st));
}

void NightLink_SendVehicle(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, void* aOut,
                           const RED4ext::rtti::IType*) {
    RED4ext::CString rec;
    nightlink::VehicleData vd;
    RED4ext::GetParameter(aFrame, &rec);
    RED4ext::GetParameter(aFrame, &vd.x);
    RED4ext::GetParameter(aFrame, &vd.y);
    RED4ext::GetParameter(aFrame, &vd.z);
    RED4ext::GetParameter(aFrame, &vd.rx);
    RED4ext::GetParameter(aFrame, &vd.ry);
    RED4ext::GetParameter(aFrame, &vd.rz);
    RED4ext::GetParameter(aFrame, &vd.rw);
    RED4ext::GetParameter(aFrame, &vd.vx);
    RED4ext::GetParameter(aFrame, &vd.vy);
    RED4ext::GetParameter(aFrame, &vd.vz);
    RED4ext::GetParameter(aFrame, &vd.flags);
    aFrame->code++;
    vd.recordId = ToStdString(rec);
    ReturnBool(aOut, g_net.SendVehicle(vd));
}

void NightLink_SendNpcBatch(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, void* aOut,
                            const RED4ext::rtti::IType*) {
    RED4ext::CString batch;
    RED4ext::GetParameter(aFrame, &batch);
    aFrame->code++;
    ReturnBool(aOut, g_net.SendNpcBatch(ToStdString(batch)));
}

void NightLink_SendEvent(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, void* aOut,
                         const RED4ext::rtti::IType*) {
    RED4ext::CString kind, payload;
    RED4ext::GetParameter(aFrame, &kind);
    RED4ext::GetParameter(aFrame, &payload);
    aFrame->code++;
    ReturnBool(aOut, g_net.SendEvent(ToStdString(kind), ToStdString(payload)));
}

void NightLink_Poll(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, void* aOut,
                    const RED4ext::rtti::IType*) {
    aFrame->code++;
    ReturnString(aOut, g_net.Poll(64));
}

void NightLink_Status(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, void* aOut,
                      const RED4ext::rtti::IType*) {
    aFrame->code++;
    ReturnString(aOut, g_net.GetStatus());
}

void NightLink_NetStats(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, void* aOut,
                        const RED4ext::rtti::IType*) {
    aFrame->code++;
    ReturnString(aOut, g_net.GetNetStats());
}

void NightLink_SetPassword(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, void* aOut,
                           const RED4ext::rtti::IType*) {
    RED4ext::CString password;
    RED4ext::GetParameter(aFrame, &password);
    aFrame->code++;
    g_net.SetRoomPassword(ToStdString(password));
    ReturnBool(aOut, true);
}

void NightLink_VoiceEnable(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, void* aOut,
                           const RED4ext::rtti::IType*) {
    bool enabled = false;
    RED4ext::GetParameter(aFrame, &enabled);
    aFrame->code++;
    ReturnBool(aOut, g_voice.SetEnabled(enabled));
}

void NightLink_VoiceSetPTT(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, void* aOut,
                           const RED4ext::rtti::IType*) {
    bool active = false;
    RED4ext::GetParameter(aFrame, &active);
    aFrame->code++;
    g_voice.SetPTT(active);
    ReturnBool(aOut, true);
}

void NightLink_VoiceSetVolume(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, void* aOut,
                              const RED4ext::rtti::IType*) {
    float vol = 1.0f;
    RED4ext::GetParameter(aFrame, &vol);
    aFrame->code++;
    g_voice.SetVolume(vol);
    ReturnBool(aOut, true);
}

void NightLink_VoiceSetPeerDist(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, void* aOut,
                                const RED4ext::rtti::IType*) {
    int32_t peerId = 0;
    float dist = 0.0f;
    RED4ext::GetParameter(aFrame, &peerId);
    RED4ext::GetParameter(aFrame, &dist);
    aFrame->code++;
    if (peerId >= 0 && peerId <= 255) {
        g_voice.SetPeerDistance(static_cast<uint8_t>(peerId), dist);
    }
    ReturnBool(aOut, true);
}

void NightLink_GetInterpState(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, void* aOut,
                              const RED4ext::rtti::IType*) {
    int32_t peerId = 0;
    int32_t delayMs = 60;
    RED4ext::GetParameter(aFrame, &peerId);
    RED4ext::GetParameter(aFrame, &delayMs);
    aFrame->code++;
    if (peerId < 0 || peerId > 255) {
        ReturnString(aOut, "");
        return;
    }
    uint32_t d = (delayMs < 0) ? 0u : static_cast<uint32_t>(delayMs);
    ReturnString(aOut, g_net.GetInterpolatedState(static_cast<uint8_t>(peerId), d));
}

void NightLink_GetClockMs(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, void* aOut,
                          const RED4ext::rtti::IType*) {
    aFrame->code++;
    int32_t ms = static_cast<int32_t>(g_net.GetClockMs() & 0x7FFFFFFFULL);
    if (aOut) *static_cast<int32_t*>(aOut) = ms;
}

void NightLink_ValidateHit(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, void* aOut,
                           const RED4ext::rtti::IType*) {
    int32_t targetPeerId = 0;
    int32_t rewindMs = 0;
    float hx = 0.0f, hy = 0.0f, hz = 0.0f, maxRadius = 0.90f;
    RED4ext::GetParameter(aFrame, &targetPeerId);
    RED4ext::GetParameter(aFrame, &rewindMs);
    RED4ext::GetParameter(aFrame, &hx);
    RED4ext::GetParameter(aFrame, &hy);
    RED4ext::GetParameter(aFrame, &hz);
    RED4ext::GetParameter(aFrame, &maxRadius);
    aFrame->code++;
    if (targetPeerId < 0 || targetPeerId > 255) {
        ReturnBool(aOut, false);
        return;
    }
    uint32_t rw = (rewindMs < 0) ? 0u : static_cast<uint32_t>(rewindMs);
    ReturnBool(aOut, g_net.ValidateHit(static_cast<uint8_t>(targetPeerId), rw, hx, hy, hz, maxRadius));
}

} // namespace

RED4EXT_C_EXPORT void RED4EXT_CALL RegisterTypes() {}

RED4EXT_C_EXPORT void RED4EXT_CALL PostRegisterTypes() {
    auto rtti = RED4ext::CRTTISystem::Get();
    RED4ext::CBaseFunction::Flags flags = {.isNative = true, .isStatic = true};

    {
        auto f = RED4ext::CGlobalFunction::Create("NightLink_Host", "NightLink_Host", &NightLink_Host);
        f->flags = flags; f->AddParam("Int32", "port"); f->AddParam("String", "name"); f->SetReturnType("String");
        rtti->RegisterFunction(f);
    }
    {
        auto f = RED4ext::CGlobalFunction::Create("NightLink_Join", "NightLink_Join", &NightLink_Join);
        f->flags = flags; f->AddParam("String", "ip"); f->AddParam("Int32", "port"); f->AddParam("String", "name"); f->SetReturnType("String");
        rtti->RegisterFunction(f);
    }
    {
        auto f = RED4ext::CGlobalFunction::Create("NightLink_HostRelay", "NightLink_HostRelay", &NightLink_HostRelay);
        f->flags = flags; f->AddParam("String", "relayIp"); f->AddParam("Int32", "relayPort"); f->AddParam("String", "roomCode"); f->AddParam("String", "name"); f->SetReturnType("String");
        rtti->RegisterFunction(f);
    }
    {
        auto f = RED4ext::CGlobalFunction::Create("NightLink_JoinRelay", "NightLink_JoinRelay", &NightLink_JoinRelay);
        f->flags = flags; f->AddParam("String", "relayIp"); f->AddParam("Int32", "relayPort"); f->AddParam("String", "roomCode"); f->AddParam("String", "name"); f->SetReturnType("String");
        rtti->RegisterFunction(f);
    }
    {
        auto f = RED4ext::CGlobalFunction::Create("NightLink_Disconnect", "NightLink_Disconnect", &NightLink_Disconnect);
        f->flags = flags; f->SetReturnType("Bool");
        rtti->RegisterFunction(f);
    }
    {
        auto f = RED4ext::CGlobalFunction::Create("NightLink_SendState", "NightLink_SendState", &NightLink_SendState);
        f->flags = flags;
        f->AddParam("Float", "x"); f->AddParam("Float", "y"); f->AddParam("Float", "z");
        f->AddParam("Float", "yaw"); f->AddParam("Float", "pitch");
        f->AddParam("Float", "vx"); f->AddParam("Float", "vy"); f->AddParam("Float", "vz");
        f->AddParam("Int32", "flags"); f->AddParam("Float", "hp");
        f->SetReturnType("Bool");
        rtti->RegisterFunction(f);
    }
    {
        auto f = RED4ext::CGlobalFunction::Create("NightLink_SendVehicle", "NightLink_SendVehicle", &NightLink_SendVehicle);
        f->flags = flags;
        f->AddParam("String", "recordId");
        f->AddParam("Float", "x"); f->AddParam("Float", "y"); f->AddParam("Float", "z");
        f->AddParam("Float", "rx"); f->AddParam("Float", "ry"); f->AddParam("Float", "rz"); f->AddParam("Float", "rw");
        f->AddParam("Float", "vx"); f->AddParam("Float", "vy"); f->AddParam("Float", "vz");
        f->AddParam("Int32", "flags");
        f->SetReturnType("Bool");
        rtti->RegisterFunction(f);
    }
    {
        auto f = RED4ext::CGlobalFunction::Create("NightLink_SendNpcBatch", "NightLink_SendNpcBatch", &NightLink_SendNpcBatch);
        f->flags = flags; f->AddParam("String", "batch"); f->SetReturnType("Bool");
        rtti->RegisterFunction(f);
    }
    {
        auto f = RED4ext::CGlobalFunction::Create("NightLink_SendEvent", "NightLink_SendEvent", &NightLink_SendEvent);
        f->flags = flags; f->AddParam("String", "kind"); f->AddParam("String", "payload"); f->SetReturnType("Bool");
        rtti->RegisterFunction(f);
    }
    {
        auto f = RED4ext::CGlobalFunction::Create("NightLink_Poll", "NightLink_Poll", &NightLink_Poll);
        f->flags = flags; f->SetReturnType("String");
        rtti->RegisterFunction(f);
    }
    {
        auto f = RED4ext::CGlobalFunction::Create("NightLink_Status", "NightLink_Status", &NightLink_Status);
        f->flags = flags; f->SetReturnType("String");
        rtti->RegisterFunction(f);
    }
    {
        auto f = RED4ext::CGlobalFunction::Create("NightLink_NetStats", "NightLink_NetStats", &NightLink_NetStats);
        f->flags = flags; f->SetReturnType("String");
        rtti->RegisterFunction(f);
    }
    {
        auto f = RED4ext::CGlobalFunction::Create("NightLink_SetPassword", "NightLink_SetPassword", &NightLink_SetPassword);
        f->flags = flags; f->AddParam("String", "password"); f->SetReturnType("Bool");
        rtti->RegisterFunction(f);
    }
    {
        auto f = RED4ext::CGlobalFunction::Create("NightLink_VoiceEnable", "NightLink_VoiceEnable", &NightLink_VoiceEnable);
        f->flags = flags; f->AddParam("Bool", "enabled"); f->SetReturnType("Bool");
        rtti->RegisterFunction(f);
    }
    {
        auto f = RED4ext::CGlobalFunction::Create("NightLink_VoiceSetPTT", "NightLink_VoiceSetPTT", &NightLink_VoiceSetPTT);
        f->flags = flags; f->AddParam("Bool", "active"); f->SetReturnType("Bool");
        rtti->RegisterFunction(f);
    }
    {
        auto f = RED4ext::CGlobalFunction::Create("NightLink_VoiceSetVolume", "NightLink_VoiceSetVolume", &NightLink_VoiceSetVolume);
        f->flags = flags; f->AddParam("Float", "vol"); f->SetReturnType("Bool");
        rtti->RegisterFunction(f);
    }
    {
        auto f = RED4ext::CGlobalFunction::Create("NightLink_VoiceSetPeerDist", "NightLink_VoiceSetPeerDist", &NightLink_VoiceSetPeerDist);
        f->flags = flags; f->AddParam("Int32", "peerId"); f->AddParam("Float", "dist"); f->SetReturnType("Bool");
        rtti->RegisterFunction(f);
    }
    {
        auto f = RED4ext::CGlobalFunction::Create("NightLink_GetInterpState", "NightLink_GetInterpState", &NightLink_GetInterpState);
        f->flags = flags; f->AddParam("Int32", "peerId"); f->AddParam("Int32", "delayMs"); f->SetReturnType("String");
        rtti->RegisterFunction(f);
    }
    {
        auto f = RED4ext::CGlobalFunction::Create("NightLink_GetClockMs", "NightLink_GetClockMs", &NightLink_GetClockMs);
        f->flags = flags; f->SetReturnType("Int32");
        rtti->RegisterFunction(f);
    }
    {
        auto f = RED4ext::CGlobalFunction::Create("NightLink_ValidateHit", "NightLink_ValidateHit", &NightLink_ValidateHit);
        f->flags = flags;
        f->AddParam("Int32", "targetPeerId"); f->AddParam("Int32", "rewindMs");
        f->AddParam("Float", "hx"); f->AddParam("Float", "hy"); f->AddParam("Float", "hz");
        f->AddParam("Float", "maxRadius");
        f->SetReturnType("Bool");
        rtti->RegisterFunction(f);
    }
}

RED4EXT_C_EXPORT bool RED4EXT_CALL Main(RED4ext::v1::PluginHandle aHandle,
                                        RED4ext::v1::EMainReason aReason,
                                        const RED4ext::v1::Sdk* aSdk) {
    RED4EXT_UNUSED_PARAMETER(aHandle);
    RED4EXT_UNUSED_PARAMETER(aSdk);
    switch (aReason) {
    case RED4ext::v1::EMainReason::Load: {
        g_voice.SetCaptureCallback([](const uint8_t* mulaw, size_t len) {
            g_net.SendVoice(mulaw, len);
        });
        g_net.SetVoiceCallback([](uint8_t peerId, const uint8_t* mulaw, size_t len) {
            g_voice.PushRemoteAudio(peerId, mulaw, len);
        });
        auto rtti = RED4ext::CRTTISystem::Get();
        rtti->AddRegisterCallback(RegisterTypes);
        rtti->AddPostRegisterCallback(PostRegisterTypes);
        break;
    }
    case RED4ext::v1::EMainReason::Unload:
        g_voice.SetEnabled(false);
        g_net.Disconnect();
        break;
    }
    return true;
}

RED4EXT_C_EXPORT void RED4EXT_CALL Query(RED4ext::v1::PluginInfo* aInfo) {
    aInfo->name = L"NightLink";
    aInfo->author = L"NightLink Contributors";
    aInfo->version = RED4EXT_V1_SEMVER(1, 4, 0);
    aInfo->runtime = RED4EXT_V1_RUNTIME_VERSION_LATEST;
    aInfo->sdk = RED4EXT_V1_SDK_VERSION_CURRENT;
}

RED4EXT_C_EXPORT uint32_t RED4EXT_CALL Supports() {
    return RED4EXT_API_VERSION_1;
}
