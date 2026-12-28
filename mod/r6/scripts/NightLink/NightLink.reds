// NightLink v1.4.0 - Zero-Steam Direct-IP, Encrypted Relay & Wideband Opus Spatial Voice Co-op (Cyberpunk 2077 2.51).
// Native functions are implemented in red4ext/plugins/NightLink/NightLink.dll using
// RED4ext RTTI global functions (no hardcoded game offsets).

public static native func NightLink_Host(port: Int32, name: String) -> String
public static native func NightLink_Join(ip: String, port: Int32, name: String) -> String
public static native func NightLink_HostRelay(relayIp: String, relayPort: Int32, roomCode: String, name: String) -> String
public static native func NightLink_JoinRelay(relayIp: String, relayPort: Int32, roomCode: String, name: String) -> String
public static native func NightLink_Disconnect() -> Bool
public static native func NightLink_SendState(
  x: Float,
  y: Float,
  z: Float,
  yaw: Float,
  pitch: Float,
  vx: Float,
  vy: Float,
  vz: Float,
  flags: Int32,
  hp: Float
) -> Bool
public static native func NightLink_SendVehicle(
  recordId: String,
  x: Float,
  y: Float,
  z: Float,
  rx: Float,
  ry: Float,
  rz: Float,
  rw: Float,
  vx: Float,
  vy: Float,
  vz: Float,
  flags: Int32
) -> Bool
public static native func NightLink_SendNpcBatch(batch: String) -> Bool
public static native func NightLink_SendEvent(kind: String, payload: String) -> Bool
public static native func NightLink_Poll() -> String
public static native func NightLink_Status() -> String
public static native func NightLink_NetStats() -> String
public static native func NightLink_SetPassword(password: String) -> Bool
public static native func NightLink_VoiceEnable(enabled: Bool) -> Bool
public static native func NightLink_VoiceSetPTT(active: Bool) -> Bool
public static native func NightLink_VoiceSetVolume(vol: Float) -> Bool
public static native func NightLink_VoiceSetPeerDist(peerId: Int32, dist: Float) -> Bool
public static native func NightLink_GetInterpState(peerId: Int32, delayMs: Int32) -> String
public static native func NightLink_GetClockMs() -> Int32
public static native func NightLink_ValidateHit(
  targetPeerId: Int32,
  rewindMs: Int32,
  hx: Float,
  hy: Float,
  hz: Float,
  maxRadius: Float
) -> Bool

public class NightLinkDoorQueue extends ScriptableSystem {
  private let pending: array<String>;

  public static func Get(game: GameInstance) -> ref<NightLinkDoorQueue> {
    return GameInstance.GetScriptableSystemsContainer(game).Get(n"NightLinkDoorQueue") as NightLinkDoorQueue;
  }

  public final func Push(ev: String) -> Void {
    if ArraySize(this.pending) >= 32 {
      ArrayErase(this.pending, 0);
    };
    ArrayPush(this.pending, ev);
  }

  public final func Pop() -> String {
    if ArraySize(this.pending) == 0 {
      return "";
    };
    let first: String = this.pending[0];
    ArrayErase(this.pending, 0);
    return first;
  }
}

public class NightLinkDeviceQueue extends ScriptableSystem {
  private let pending: array<String>;
  public let suppressSync: Bool;

  public static func Get(game: GameInstance) -> ref<NightLinkDeviceQueue> {
    return GameInstance.GetScriptableSystemsContainer(game).Get(n"NightLinkDeviceQueue") as NightLinkDeviceQueue;
  }

  public final func Push(ev: String) -> Void {
    if this.suppressSync {
      return;
    };
    if ArraySize(this.pending) >= 32 {
      ArrayErase(this.pending, 0);
    };
    ArrayPush(this.pending, ev);
  }

  public final func Pop() -> String {
    if ArraySize(this.pending) == 0 {
      return "";
    };
    let first: String = this.pending[0];
    ArrayErase(this.pending, 0);
    return first;
  }
}

public class NightLinkQuickhackQueue extends ScriptableSystem {
  private let pending: array<String>;

  public static func Get(game: GameInstance) -> ref<NightLinkQuickhackQueue> {
    return GameInstance.GetScriptableSystemsContainer(game).Get(n"NightLinkQuickhackQueue") as NightLinkQuickhackQueue;
  }

  public final func Push(ev: String) -> Void {
    if ArraySize(this.pending) >= 24 {
      ArrayErase(this.pending, 0);
    };
    ArrayPush(this.pending, ev);
  }

  public final func Pop() -> String {
    if ArraySize(this.pending) == 0 {
      return "";
    };
    let first: String = this.pending[0];
    ArrayErase(this.pending, 0);
    return first;
  }
}

@wrapMethod(DoorControllerPS)
public final func SetIsOpened(isOpened: Bool) -> Void {
  let before: Bool = this.IsOpen();
  wrappedMethod(isOpened);
  if NotEquals(before, this.IsOpen()) && !this.IsLiftDoor() {
    let q: ref<NightLinkDoorQueue> = NightLinkDoorQueue.Get(this.GetGameInstance());
    if IsDefined(q) {
      let hash: Int32 = NightLinkBridge.ShortHash(PersistentID.ExtractEntityID(this.GetID()));
      q.Push(IntToString(hash) + "|" + (this.IsOpen() ? "1" : "0"));
    };
  };
}

@wrapMethod(ScriptableDeviceComponentPS)
protected func SetDeviceState(state: EDeviceStatus) -> Void {
  let before: EDeviceStatus = this.GetDeviceState();
  wrappedMethod(state);
  if NotEquals(before, state) && !IsDefined(this as DoorControllerPS) {
    let q: ref<NightLinkDeviceQueue> = NightLinkDeviceQueue.Get(this.GetGameInstance());
    if IsDefined(q) && !q.suppressSync {
      let hash: Int32 = NightLinkBridge.ShortHash(PersistentID.ExtractEntityID(this.GetID()));
      if hash > 0 {
        let lift: ref<LiftControllerPS> = this as LiftControllerPS;
        if IsDefined(lift) {
          q.Push("lift|" + IntToString(hash) + "|" + IntToString(lift.GetActiveFloor()));
        } else {
          q.Push("dev|" + IntToString(hash) + "|" + IntToString(EnumInt(state)));
        };
      };
    };
  };
}

@wrapMethod(ScriptedPuppet)
protected cb func OnStatusEffectApplied(evt: ref<ApplyStatusEffectEvent>) -> Bool {
  let ret: Bool = wrappedMethod(evt);
  if IsDefined(evt) && IsDefined(evt.staticData) {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if IsDefined(player) && this.GetEntityID() != player.GetEntityID() && evt.instigatorEntityID == player.GetEntityID() {
      let effName: String = TDBID.ToStringDEBUG(evt.staticData.GetID());
      let prog: String = "";
      if StrContains(effName, "Overheat") {
        prog = "Overheat";
      } else if StrContains(effName, "EMPOverload") || StrContains(effName, "ShortCircuit") {
        prog = "ShortCircuit";
      } else if StrContains(effName, "Blind") || StrContains(effName, "RebootOptics") {
        prog = "RebootOptics";
      } else if StrContains(effName, "Contagion") {
        prog = "Contagion";
      };
      if StrLen(prog) > 0 {
        let q: ref<NightLinkQuickhackQueue> = NightLinkQuickhackQueue.Get(this.GetGame());
        if IsDefined(q) {
          let hash: Int32 = NightLinkBridge.ShortHash(this.GetEntityID());
          q.Push(IntToString(hash) + "|" + prog);
        };
      };
    };
  };
  return ret;
}

public class NightLinkBridge {
  private static func Player() -> ref<PlayerPuppet> {
    return GameInstance.GetPlayerSystem(GetGameInstance()).GetLocalPlayerMainGameObject() as PlayerPuppet;
  }

  public static func ShortHash(eid: EntityID) -> Int32 {
    return Cast<Int32>(EntityID.GetHash(eid) % 2147483647u);
  }

  public static func EquipVisualOnPuppet(ent: ref<Entity>, recName: String) -> Bool {
    let obj: ref<GameObject> = ent as GameObject;
    if !IsDefined(obj) || StrLen(recName) == 0 || StrBeginsWith(recName, "<") {
      return false;
    };
    let tdbid: TweakDBID = TDBID.Create(recName);
    let rec: wref<Clothing_Record> = TweakDBInterface.GetClothingRecord(tdbid);
    if !IsDefined(rec) {
      return false;
    };
    let area: gamedataEquipmentArea = rec.EquipArea().Type();
    let slotId: TweakDBID = t"";
    if Equals(area, gamedataEquipmentArea.Head) { slotId = t"AttachmentSlots.Head"; }
    else if Equals(area, gamedataEquipmentArea.Face) { slotId = t"AttachmentSlots.Eyes"; }
    else if Equals(area, gamedataEquipmentArea.OuterChest) { slotId = t"AttachmentSlots.Torso"; }
    else if Equals(area, gamedataEquipmentArea.InnerChest) { slotId = t"AttachmentSlots.Chest"; }
    else if Equals(area, gamedataEquipmentArea.Legs) { slotId = t"AttachmentSlots.Legs"; }
    else if Equals(area, gamedataEquipmentArea.Feet) { slotId = t"AttachmentSlots.Feet"; }
    else if Equals(area, gamedataEquipmentArea.Outfit) { slotId = t"AttachmentSlots.Outfit"; };
    if !TDBID.IsValid(slotId) {
      return false;
    };
    let ts: ref<TransactionSystem> = GameInstance.GetTransactionSystem(obj.GetGame());
    let itemID: ItemID = ItemID.FromTDBID(tdbid);
    if !ts.HasItem(obj, itemID) {
      ts.GiveItem(obj, itemID, 1);
    };
    return ts.AddItemToSlot(obj, slotId, itemID);
  }

  public static func PopDoorEvent() -> String {
    let q: ref<NightLinkDoorQueue> = NightLinkDoorQueue.Get(GetGameInstance());
    return IsDefined(q) ? q.Pop() : "";
  }

  public static func ApplyDoorEvent(doorHash: Int32, opened: Bool) -> Bool {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if !IsDefined(player) || doorHash == 0 {
      return false;
    };
    let game: GameInstance = player.GetGame();
    let ts: ref<TargetingSystem> = GameInstance.GetTargetingSystem(game);
    if !IsDefined(ts) {
      return false;
    };
    let query: TargetSearchQuery;
    query.searchFilter = TSF_All(TSFMV.Obj_Device);
    query.maxDistance = 60.0;
    query.filterObjectByDistance = true;
    let parts: array<TS_TargetPartInfo>;
    ts.GetTargetParts(player, query, parts);
    for part in parts {
      let comp: wref<IComponent> = TS_TargetPartInfo.GetComponent(part);
      if IsDefined(comp) {
        let door: wref<Door> = comp.GetEntity() as Door;
        if IsDefined(door) && NightLinkBridge.ShortHash(door.GetEntityID()) == doorHash {
          let ps: ref<DoorControllerPS> = door.GetDevicePS() as DoorControllerPS;
          if IsDefined(ps) {
            ps.SetIsOpened(opened);
            return true;
          };
        };
      };
    };
    return false;
  }

  public static func TriggerCutsceneSkip() -> Bool {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if !IsDefined(player) {
      return false;
    };
    GameInstance.GetTimeSystem(player.GetGame()).SetTimeDilation(n"nightlink_skip", 4.0, 2.0, n"", n"");
    return true;
  }

  public static func ReadAppearance() -> String {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if !IsDefined(player) {
      return "";
    };
    let gender: String = "F";
    let cc: ref<gameuiICharacterCustomizationSystem> = GameInstance.GetCharacterCustomizationSystem(player.GetGame());
    let state: ref<gameuiICharacterCustomizationState> = IsDefined(cc) ? cc.GetState() : null;
    if IsDefined(state) && state.IsBodyGenderMale() {
      gender = "M";
    };

    let eq: ref<EquipmentSystemPlayerData> = EquipmentSystem.GetData(player);
    let areas: array<gamedataEquipmentArea> = [
      gamedataEquipmentArea.Head,
      gamedataEquipmentArea.Face,
      gamedataEquipmentArea.OuterChest,
      gamedataEquipmentArea.InnerChest,
      gamedataEquipmentArea.Legs,
      gamedataEquipmentArea.Feet,
      gamedataEquipmentArea.Outfit
    ];
    let items: String = "";
    if IsDefined(eq) {
      for area in areas {
        let id: ItemID = eq.GetVisualItemInSlot(area);
        if !ItemID.IsValid(id) {
          id = eq.GetItemInEquipSlot(area, 0);
        };
        if ItemID.IsValid(id) {
          let rec: String = TDBID.ToStringDEBUG(ItemID.GetTDBID(id));
          if StrLen(rec) > 0 && !StrBeginsWith(rec, "<") {
            items += (StrLen(items) > 0 ? "," : "") + rec;
          };
        };
      };
    };
    return gender + "|" + items;
  }

  public static func ApplyPuppetAnim(ent: ref<Entity>, speed: Float, crouch: Bool, aiming: Bool, downed: Bool) -> Void {
    let puppet: ref<ScriptedPuppet> = ent as ScriptedPuppet;
    if !IsDefined(puppet) {
      return;
    };
    let st: ref<AnimFeature_NPCState> = new AnimFeature_NPCState();
    if downed {
      st.state = 3;
    } else {
      st.state = aiming ? 2 : (speed > 0.2 ? 1 : 0);
    };
    AnimationControllerComponent.ApplyFeature(puppet, n"NPCState", st);
  }

  public static func PlayHitReaction(ent: ref<Entity>) -> Void {
    let puppet: ref<ScriptedPuppet> = ent as ScriptedPuppet;
    if !IsDefined(puppet) {
      return;
    };
    let feature: ref<AnimFeature_HitReactionsData> = new AnimFeature_HitReactionsData();
    feature.hitIntensity = 1;
    feature.hitSource = 0;
    feature.hitType = 1;
    feature.hitBodyPart = 1;
    AnimationControllerComponent.ApplyFeature(puppet, n"hit", feature);
  }

  public static func ApplyDamagePct(pct: Float) -> Bool {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if !IsDefined(player) || pct <= 0.0 {
      return false;
    };
    let pools: ref<StatPoolsSystem> = GameInstance.GetStatPoolsSystem(player.GetGame());
    let id: StatsObjectID = Cast<StatsObjectID>(player.GetEntityID());
    pools.RequestChangingStatPoolValue(id, gamedataStatPoolType.Health, -pct, null, false, true);
    return true;
  }

  public static func HealToPct(targetPct: Float) -> Bool {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if !IsDefined(player) {
      return false;
    };
    let pools: ref<StatPoolsSystem> = GameInstance.GetStatPoolsSystem(player.GetGame());
    let id: StatsObjectID = Cast<StatsObjectID>(player.GetEntityID());
    let cur: Float = pools.GetStatPoolValue(id, gamedataStatPoolType.Health, true);
    if cur < targetPct {
      pools.RequestChangingStatPoolValue(id, gamedataStatPoolType.Health, targetPct - cur, null, false, true);
    };
    return true;
  }

  public static func GetVehicleState() -> String {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if !IsDefined(player) {
      return "";
    };
    let veh: ref<VehicleObject> = GetMountedVehicle(player);
    if !IsDefined(veh) {
      return "";
    };
    let rec: String = TDBID.ToStringDEBUG(veh.GetRecordID());
    if StrLen(rec) == 0 || StrBeginsWith(rec, "<") {
      return "";
    };
    let pos: Vector4 = veh.GetWorldPosition();
    let q: Quaternion = veh.GetWorldOrientation();
    let vel: Vector4 = veh.GetLinearVelocity();
    let flags: Int32 = 1;
    let vc: ref<VehicleComponent> = veh.GetVehicleComponent();
    if IsDefined(vc) {
      let vcps: ref<vehicleControllerPS> = vc.GetVehicleControllerPS();
      if IsDefined(vcps) && NotEquals(vcps.GetHeadLightMode(), vehicleELightMode.Off) {
        flags += 2;
      };
    };
    if veh.IsDestroyed() {
      flags += 8;
    };
    return rec + "|"
      + FloatToStringPrec(pos.X, 3) + "|" + FloatToStringPrec(pos.Y, 3) + "|" + FloatToStringPrec(pos.Z, 3) + "|"
      + FloatToStringPrec(q.i, 4) + "|" + FloatToStringPrec(q.j, 4) + "|" + FloatToStringPrec(q.k, 4) + "|" + FloatToStringPrec(q.r, 4) + "|"
      + FloatToStringPrec(vel.X, 3) + "|" + FloatToStringPrec(vel.Y, 3) + "|" + FloatToStringPrec(vel.Z, 3) + "|"
      + IntToString(flags);
  }

  public static func ApplyVehicleFlags(vehEnt: ref<Entity>, flags: Int32) -> Void {
    let veh: ref<VehicleObject> = vehEnt as VehicleObject;
    if !IsDefined(veh) {
      return;
    };
    let lightsOn: Bool = ((flags / 2) % 2) == 1;
    let destroyed: Bool = ((flags / 8) % 2) == 1;
    let vc: ref<VehicleComponent> = veh.GetVehicleComponent();
    if IsDefined(vc) {
      let ctrl: ref<vehicleController> = vc.GetVehicleController();
      if IsDefined(ctrl) {
        ctrl.ToggleLights(lightsOn);
      };
      if destroyed && !veh.IsDestroyed() {
        vc.ExplodeVehicle(NightLinkBridge.Player());
      };
    };
  }

  // Scans up to maxCount hostile / boss NPCs within maxDist meters and packs them as:
  // "netId,recordId,x,y,z,yaw,hpPct,flags;..."
  public static func ScanNearbyHostileNPCs(maxCount: Int32, maxDist: Float) -> String {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if !IsDefined(player) || maxCount <= 0 {
      return "";
    };
    let game: GameInstance = player.GetGame();
    let ts: ref<TargetingSystem> = GameInstance.GetTargetingSystem(game);
    let pools: ref<StatPoolsSystem> = GameInstance.GetStatPoolsSystem(game);
    if !IsDefined(ts) {
      return "";
    };

    let query: TargetSearchQuery;
    query.searchFilter = TSF_NPC();
    query.maxDistance = maxDist;
    query.filterObjectByDistance = true;
    let parts: array<TS_TargetPartInfo>;
    ts.GetTargetParts(player, query, parts);

    let out: String = "";
    let count: Int32 = 0;
    let seen: array<EntityID>;
    for part in parts {
      if count >= maxCount {
        break;
      };
      let comp: wref<IComponent> = TS_TargetPartInfo.GetComponent(part);
      if IsDefined(comp) {
        let obj: wref<GameObject> = comp.GetEntity() as GameObject;
        let npc: wref<NPCPuppet> = obj as NPCPuppet;
        if IsDefined(npc) {
          let eid: EntityID = npc.GetEntityID();
          if !ArrayContains(seen, eid) {
            let att: EAIAttitude = GameObject.GetAttitudeTowards(player, npc);
            let isBoss: Bool = npc.IsBoss();
            if Equals(att, EAIAttitude.AIA_Hostile) || isBoss {
              ArrayPush(seen, eid);
              let rec: String = TDBID.ToStringDEBUG(npc.GetRecordID());
              if StrLen(rec) > 0 && !StrBeginsWith(rec, "<") {
                let pos: Vector4 = npc.GetWorldPosition();
                let yaw: Float = npc.GetWorldYaw();
                let hp: Float = pools.GetStatPoolValue(Cast<StatsObjectID>(eid), gamedataStatPoolType.Health, true);
                let flags: Int32 = 0;
                if NPCPuppet.IsInCombat(npc) { flags += 1; };
                if npc.IsDead() { flags += 2; };
                if isBoss { flags += 4; };

                let hashStr: String = IntToString(NightLinkBridge.ShortHash(eid));
                let entry: String = hashStr + "," + rec + ","
                  + FloatToStringPrec(pos.X, 2) + "," + FloatToStringPrec(pos.Y, 2) + "," + FloatToStringPrec(pos.Z, 2) + ","
                  + FloatToStringPrec(yaw, 1) + "," + IntToString(Cast<Int32>(hp)) + "," + IntToString(flags);
                out += (count > 0 ? ";" : "") + entry;
                count += 1;
              };
            };
          };
        };
      };
    };
    return out;
  }

  public static func SetNpcHealthPct(ent: ref<Entity>, targetPct: Float) -> Void {
    let npc: ref<ScriptedPuppet> = ent as ScriptedPuppet;
    if !IsDefined(npc) {
      return;
    };
    let pools: ref<StatPoolsSystem> = GameInstance.GetStatPoolsSystem(npc.GetGame());
    let id: StatsObjectID = Cast<StatsObjectID>(npc.GetEntityID());
    let cur: Float = pools.GetStatPoolValue(id, gamedataStatPoolType.Health, true);
    let diff: Float = targetPct - cur;
    if AbsF(diff) >= 1.0 {
      pools.RequestChangingStatPoolValue(id, gamedataStatPoolType.Health, diff, null, false, true);
    };
  }

  public static func GetQuestFact(fact: String) -> Int32 {
    return GameInstance.GetQuestsSystem(GetGameInstance()).GetFactStr(fact);
  }

  public static func SetQuestFact(fact: String, val: Int32) -> Bool {
    if StrLen(fact) == 0 {
      return false;
    };
    GameInstance.GetQuestsSystem(GetGameInstance()).SetFactStr(fact, val);
    return true;
  }

  // Authoritative Host-side damage routed from a guest's shot on a mirrored NPC.
  public static func ApplyNpcDamageByHash(netHash: Int32, dmgPct: Float) -> Bool {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if !IsDefined(player) || dmgPct <= 0.0 {
      return false;
    };
    let game: GameInstance = player.GetGame();
    let ts: ref<TargetingSystem> = GameInstance.GetTargetingSystem(game);
    let pools: ref<StatPoolsSystem> = GameInstance.GetStatPoolsSystem(game);
    if !IsDefined(ts) {
      return false;
    };
    let query: TargetSearchQuery;
    query.searchFilter = TSF_NPC();
    query.maxDistance = 120.0;
    query.filterObjectByDistance = true;
    let parts: array<TS_TargetPartInfo>;
    ts.GetTargetParts(player, query, parts);
    for part in parts {
      let comp: wref<IComponent> = TS_TargetPartInfo.GetComponent(part);
      if IsDefined(comp) {
        let obj: wref<GameObject> = comp.GetEntity() as GameObject;
        let npc: wref<NPCPuppet> = obj as NPCPuppet;
        if IsDefined(npc) {
          let h: Int32 = NightLinkBridge.ShortHash(npc.GetEntityID());
          if h == netHash {
            pools.RequestChangingStatPoolValue(Cast<StatsObjectID>(npc.GetEntityID()), gamedataStatPoolType.Health, -dmgPct, player, false, true);
            return true;
          };
        };
      };
    };
    return false;
  }

  public static func GetPoliceHeat() -> Int32 {
    let ps: ref<PreventionSystem> = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"PreventionSystem") as PreventionSystem;
    if !IsDefined(ps) {
      return 0;
    };
    return EnumInt(ps.GetHeatStage());
  }

  public static func SetPoliceHeat(stage: Int32) -> Bool {
    let ps: ref<PreventionSystem> = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"PreventionSystem") as PreventionSystem;
    if !IsDefined(ps) {
      return false;
    };
    let clamped: Int32 = Clamp(stage, 0, 5);
    ps.ChangeHeatStage(IntEnum<EPreventionHeatStage>(clamped), "NightLink");
    return true;
  }

  // Returns "1|time|speed|dir" when in a braindance rewindable section, else "".
  public static func GetBraindanceTime() -> String {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if !IsDefined(player) {
      return "";
    };
    let si: ref<SceneSystemInterface> = GameInstance.GetSceneSystem(player.GetGame()).GetScriptInterface();
    if !IsDefined(si) || !si.IsRewindableSectionActive() {
      return "";
    };
    return "1|" + FloatToStringPrec(si.GetRewindableSectionTimeInSec(), 2)
      + "|" + IntToString(EnumInt(si.GetRewindableSectionPlaySpeed()))
      + "|" + IntToString(EnumInt(si.GetRewindableSectionPlayDirection()));
  }

  public static func SetBraindanceState(speed: Int32, direction: Int32) -> Bool {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if !IsDefined(player) {
      return false;
    };
    let si: ref<SceneSystemInterface> = GameInstance.GetSceneSystem(player.GetGame()).GetScriptInterface();
    if !IsDefined(si) || !si.IsRewindableSectionActive() {
      return false;
    };
    let dir: scnPlayDirection = IntEnum<scnPlayDirection>(direction);
    let spd: scnPlaySpeed = IntEnum<scnPlaySpeed>(speed);
    si.SetRewindableSectionPlayDirection(dir);
    si.SetRewindableSectionPlaySpeed(spd);
    let bb: ref<IBlackboard> = GameInstance.GetBlackboardSystem(player.GetGame()).Get(GetAllBlackboardDefs().Braindance);
    if IsDefined(bb) {
      bb.SetVariant(GetAllBlackboardDefs().Braindance.PlaybackSpeed, ToVariant(spd), true);
      bb.SetVariant(GetAllBlackboardDefs().Braindance.PlaybackDirection, ToVariant(dir), true);
    };
    return true;
  }

  // Lightweight session snapshot for co-op save folding / backup log.
  public static func ExportSnapshot() -> String {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if !IsDefined(player) {
      return "";
    };
    let dev: ref<PlayerDevelopmentData> = PlayerDevelopmentSystem.GetData(player);
    let ts: ref<TransactionSystem> = GameInstance.GetTransactionSystem(player.GetGame());
    let lvl: Int32 = IsDefined(dev) ? dev.GetProficiencyLevel(gamedataProficiencyType.Level) : 1;
    let sc: Int32 = IsDefined(dev) ? dev.GetProficiencyLevel(gamedataProficiencyType.StreetCred) : 1;
    let money: Int32 = IsDefined(ts) ? ts.GetItemQuantity(player, MarketSystem.Money()) : 0;
    let eq: ref<EquipmentSystemPlayerData> = EquipmentSystem.GetData(player);
    let weapons: String = "";
    if IsDefined(eq) {
      let i: Int32 = 0;
      while i < 3 {
        let id: ItemID = eq.GetItemInEquipSlot(gamedataEquipmentArea.Weapon, i);
        if ItemID.IsValid(id) {
          let rec: String = TDBID.ToStringDEBUG(ItemID.GetTDBID(id));
          if StrLen(rec) > 0 && !StrBeginsWith(rec, "<") {
            weapons += (StrLen(weapons) > 0 ? "," : "") + rec;
          };
        };
        i += 1;
      };
    };
    return "level=" + IntToString(lvl) + "\nstreetCred=" + IntToString(sc) + "\nmoney=" + IntToString(money) + "\nweapons=" + weapons;
  }

  // --- v1.1.0 Cyberware, Combat, Threat AI, Passenger Seating & Deduplication ---

  public static func IsSandevistanActive() -> Bool {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if !IsDefined(player) { return false; };
    return GameInstance.GetTimeSystem(player.GetGame()).IsTimeDilationActive();
  }

  public static func IsOpticalCamoActive() -> Bool {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if !IsDefined(player) { return false; };
    return StatusEffectSystem.ObjectHasStatusEffect(player, t"BaseStatusEffect.OpticalCamoPlayerBuff");
  }

  public static func GetLocalStaminaPct() -> Float {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if !IsDefined(player) { return 100.0; };
    return GameInstance.GetStatPoolsSystem(player.GetGame()).GetStatPoolValue(Cast<StatsObjectID>(player.GetEntityID()), gamedataStatPoolType.Stamina, true);
  }

  public static func GetGrenadeCount() -> Int32 {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if !IsDefined(player) { return 0; };
    let eq: ref<EquipmentSystemPlayerData> = EquipmentSystem.GetData(player);
    if !IsDefined(eq) { return 0; };
    let id: ItemID = eq.GetItemInEquipSlot(gamedataEquipmentArea.Gadget, 0);
    if !ItemID.IsValid(id) { return 0; };
    return GameInstance.GetTransactionSystem(player.GetGame()).GetItemQuantity(player, id);
  }

  public static func ApplyQuickhackOnNpc(netHash: Int32, program: String) -> Bool {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if !IsDefined(player) || netHash == 0 { return false; };
    let effectId: TweakDBID = t"BaseStatusEffect.Overheat";
    if Equals(program, "ShortCircuit") { effectId = t"BaseStatusEffect.EMPOverload"; }
    else if Equals(program, "RebootOptics") { effectId = t"BaseStatusEffect.Blind"; }
    else if Equals(program, "Contagion") { effectId = t"BaseStatusEffect.ContagionPoison"; };

    let game: GameInstance = player.GetGame();
    let ts: ref<TargetingSystem> = GameInstance.GetTargetingSystem(game);
    if !IsDefined(ts) { return false; };
    let query: TargetSearchQuery;
    query.searchFilter = TSF_NPC();
    query.maxDistance = 120.0;
    query.filterObjectByDistance = true;
    let parts: array<TS_TargetPartInfo>;
    ts.GetTargetParts(player, query, parts);
    for part in parts {
      let comp: wref<IComponent> = TS_TargetPartInfo.GetComponent(part);
      if IsDefined(comp) {
        let npc: wref<NPCPuppet> = comp.GetEntity() as NPCPuppet;
        if IsDefined(npc) && NightLinkBridge.ShortHash(npc.GetEntityID()) == netHash {
          StatusEffectHelper.ApplyStatusEffect(npc, effectId);
          return true;
        };
      };
    };
    return false;
  }

  public static func FeedPuppetThreat(ent: ref<Entity>, radius: Float) -> Void {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    let puppet: ref<GameObject> = ent as GameObject;
    if !IsDefined(player) || !IsDefined(puppet) { return; };
    let game: GameInstance = player.GetGame();
    let ts: ref<TargetingSystem> = GameInstance.GetTargetingSystem(game);
    if !IsDefined(ts) { return; };
    let query: TargetSearchQuery;
    query.searchFilter = TSF_NPC();
    query.maxDistance = radius;
    query.filterObjectByDistance = true;
    let parts: array<TS_TargetPartInfo>;
    ts.GetTargetParts(puppet, query, parts);
    for part in parts {
      let comp: wref<IComponent> = TS_TargetPartInfo.GetComponent(part);
      if IsDefined(comp) {
        let npc: wref<NPCPuppet> = comp.GetEntity() as NPCPuppet;
        if IsDefined(npc) && !npc.IsDead() && Equals(GameObject.GetAttitudeTowards(player, npc), EAIAttitude.AIA_Hostile) {
          let tracker: ref<TargetTrackerComponent> = npc.GetTargetTrackerComponent();
          if IsDefined(tracker) {
            tracker.AddThreat(puppet, true, puppet.GetWorldPosition(), 1.0, 4.0, false);
          };
        };
      };
    };
  }

  public static func HideDuplicateLocalNpc(x: Float, y: Float, z: Float, recName: String, excludeEnt: ref<Entity>) -> Bool {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if !IsDefined(player) { return false; };
    let game: GameInstance = player.GetGame();
    let ts: ref<TargetingSystem> = GameInstance.GetTargetingSystem(game);
    if !IsDefined(ts) { return false; };
    let excludeId: EntityID = IsDefined(excludeEnt) ? excludeEnt.GetEntityID() : EntityID();
    let query: TargetSearchQuery;
    query.searchFilter = TSF_NPC();
    query.maxDistance = 65.0;
    query.filterObjectByDistance = true;
    let parts: array<TS_TargetPartInfo>;
    ts.GetTargetParts(player, query, parts);
    let targetPos: Vector4 = new Vector4(x, y, z, 1.0);
    for part in parts {
      let comp: wref<IComponent> = TS_TargetPartInfo.GetComponent(part);
      if IsDefined(comp) {
        let npc: wref<NPCPuppet> = comp.GetEntity() as NPCPuppet;
        if IsDefined(npc) && npc.GetEntityID() != excludeId {
          if Vector4.Distance(npc.GetWorldPosition(), targetPos) <= 3.0 {
            let rec: String = TDBID.ToStringDEBUG(npc.GetRecordID());
            if Equals(rec, recName) {
              for c in npc.GetComponents() {
                let mc: ref<MeshComponent> = c as MeshComponent;
                if IsDefined(mc) {
                  mc.Toggle(false);
                };
              };
              return true;
            };
          };
        };
      };
    };
    return false;
  }

  public static func MountVehiclePassenger(vehEnt: ref<Entity>) -> Bool {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    let veh: ref<VehicleObject> = vehEnt as VehicleObject;
    if !IsDefined(player) || !IsDefined(veh) { return false; };
    let game: GameInstance = player.GetGame();
    let info: MountingInfo;
    info.parentId = veh.GetEntityID();
    info.childId = player.GetEntityID();
    info.slotId.id = n"seat_front_right";
    let data: ref<MountEventData> = new MountEventData();
    data.isInstant = true;
    data.slotName = n"seat_front_right";
    data.mountParentEntityId = veh.GetEntityID();
    data.entryAnimName = n"forcedTransition";
    let req: ref<MountingRequest> = new MountingRequest();
    req.lowLevelMountingInfo = info;
    req.mountData = data;
    GameInstance.GetMountingFacility(game).Mount(req);
    return true;
  }

  public static func UnmountVehiclePassenger() -> Bool {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if !IsDefined(player) { return false; };
    let game: GameInstance = player.GetGame();
    let info: MountingInfo;
    info.childId = player.GetEntityID();
    let req: ref<UnmountingRequest> = new UnmountingRequest();
    req.lowLevelMountingInfo = info;
    let data: ref<MountEventData> = new MountEventData();
    data.isInstant = true;
    req.mountData = data;
    GameInstance.GetMountingFacility(game).Unmount(req);
    return true;
  }

  public static func PopDeviceEvent() -> String {
    let q: ref<NightLinkDeviceQueue> = NightLinkDeviceQueue.Get(GetGameInstance());
    return IsDefined(q) ? q.Pop() : "";
  }

  public static func ApplyDeviceState(devHash: Int32, stateInt: Int32) -> Bool {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if !IsDefined(player) || devHash == 0 { return false; };
    let game: GameInstance = player.GetGame();
    let ts: ref<TargetingSystem> = GameInstance.GetTargetingSystem(game);
    if !IsDefined(ts) { return false; };
    let query: TargetSearchQuery;
    query.searchFilter = TSF_All(TSFMV.Obj_Device);
    query.maxDistance = 60.0;
    query.filterObjectByDistance = true;
    let parts: array<TS_TargetPartInfo>;
    ts.GetTargetParts(player, query, parts);
    let q: ref<NightLinkDeviceQueue> = NightLinkDeviceQueue.Get(game);
    for part in parts {
      let comp: wref<IComponent> = TS_TargetPartInfo.GetComponent(part);
      if IsDefined(comp) {
        let dev: wref<Device> = comp.GetEntity() as Device;
        if IsDefined(dev) && NightLinkBridge.ShortHash(dev.GetEntityID()) == devHash {
          let ps: ref<ScriptableDeviceComponentPS> = dev.GetDevicePS() as ScriptableDeviceComponentPS;
          if IsDefined(ps) {
            if IsDefined(q) { q.suppressSync = true; };
            ps.SetDeviceState(IntEnum<EDeviceStatus>(stateInt));
            if IsDefined(q) { q.suppressSync = false; };
            return true;
          };
        };
      };
    };
    return false;
  }

  public static func PopQuickhackEvent() -> String {
    let q: ref<NightLinkQuickhackQueue> = NightLinkQuickhackQueue.Get(GetGameInstance());
    return IsDefined(q) ? q.Pop() : "";
  }

  public static func RestoreSnapshotEddies(targetEddies: Int32) -> Bool {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if !IsDefined(player) || targetEddies < 0 { return false; };
    let ts: ref<TransactionSystem> = GameInstance.GetTransactionSystem(player.GetGame());
    let cur: Int32 = ts.GetItemQuantity(player, MarketSystem.Money());
    if targetEddies > cur {
      ts.GiveItem(player, MarketSystem.Money(), targetEddies - cur);
    };
    return true;
  }

  // M2 Hot-loop transform helpers (TeleportationFacility moves DynamicEntity NPCs/vehicles reliably)
  public static func ApplyEntityTransform(ent: ref<Entity>, x: Float, y: Float, z: Float, yaw: Float) -> Bool {
    let obj: ref<GameObject> = ent as GameObject;
    if !IsDefined(obj) { return false; };
    let ea: EulerAngles;
    ea.Roll = 0.0;
    ea.Pitch = 0.0;
    ea.Yaw = yaw;
    GameInstance.GetTeleportationFacility(obj.GetGame()).Teleport(obj, new Vector4(x, y, z, 1.0), ea);
    return true;
  }

  public static func ApplyVehicleTransformQuat(
    ent: ref<Entity>,
    x: Float, y: Float, z: Float,
    rx: Float, ry: Float, rz: Float, rw: Float
  ) -> Bool {
    let obj: ref<GameObject> = ent as GameObject;
    if !IsDefined(obj) { return false; };
    let q: Quaternion;
    q.i = rx;
    q.j = ry;
    q.k = rz;
    q.r = rw;
    let ea: EulerAngles = Quaternion.ToEulerAngles(q);
    GameInstance.GetTeleportationFacility(obj.GetGame()).Teleport(obj, new Vector4(x, y, z, 1.0), ea);
    return true;
  }

  // M3 Dual weapon-slot reader ("rightRec|leftRec")
  public static func ReadDualWeapons() -> String {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if !IsDefined(player) { return "|"; };
    let ts: ref<TransactionSystem> = GameInstance.GetTransactionSystem(player.GetGame());
    let rightRec: String = "";
    let leftRec: String = "";
    let rItem: ref<ItemObject> = ts.GetItemInSlot(player, t"AttachmentSlots.WeaponRight");
    if IsDefined(rItem) {
      rightRec = TDBID.ToStringDEBUG(ItemID.GetTDBID(rItem.GetItemID()));
    };
    let lItem: ref<ItemObject> = ts.GetItemInSlot(player, t"AttachmentSlots.WeaponLeft");
    if IsDefined(lItem) {
      leftRec = TDBID.ToStringDEBUG(ItemID.GetTDBID(lItem.GetItemID()));
    };
    return rightRec + "|" + leftRec;
  }

  // M3 Pop engine-native DamageSystem / DamagePipelineFinalized hit claim
  public static func PopHitEvent() -> String {
    let q: ref<NightLinkHitQueue> = NightLinkHitQueue.Get(GetGameInstance());
    return IsDefined(q) ? q.Pop() : "";
  }

  // M3 PvP Time-Dilation override: never freeze remote players in PvP lobbies
  public static func EnforcePvpNoDilation(pvpActive: Bool) -> String {
    if !pvpActive { return ""; };
    let game: GameInstance = GetGameInstance();
    let ts: ref<TimeSystem> = GameInstance.GetTimeSystem(game);
    if !IsDefined(ts) { return ""; };
    if ts.IsTimeDilationActive(n"sandevistan") {
      ts.UnsetTimeDilation(n"sandevistan");
      return "sandevistan";
    };
    if ts.IsTimeDilationActive(n"kerenzikov") {
      ts.UnsetTimeDilation(n"kerenzikov");
      return "kerenzikov";
    };
    if ts.IsTimeDilationActive(n"focusMode") {
      ts.UnsetTimeDilation(n"focusMode");
      return "focusMode";
    };
    return "";
  }

  // M4 Scene Tier reader (Tier 1 free-roam .. Tier 5 full cutscene)
  public static func GetSceneTier() -> Int32 {
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if !IsDefined(player) { return 1; };
    let bb: ref<IBlackboard> = player.GetPlayerStateMachineBlackboard();
    if !IsDefined(bb) { return 1; };
    let tier: Int32 = bb.GetInt(GetAllBlackboardDefs().PlayerStateMachine.SceneTier);
    if tier < 1 { return 1; };
    if tier > 5 { return 5; };
    return tier;
  }

  // M4 Read-only tracked quest ID for join-time save divergence fingerprint
  public static func GetTrackedQuestId() -> String {
    let jm: ref<JournalManager> = GameInstance.GetJournalManager(GetGameInstance());
    if !IsDefined(jm) { return ""; };
    let entry: wref<JournalEntry> = jm.GetTrackedEntry();
    if !IsDefined(entry) { return ""; };
    return entry.GetId();
  }
}

// M3 Engine-native hit claim queue (fed by DamagePipelineFinalized hook)
public class NightLinkHitQueue extends ScriptableSystem {
  private let pending: array<String>;

  public static func Get(game: GameInstance) -> ref<NightLinkHitQueue> {
    return GameInstance.GetScriptableSystemsContainer(game).Get(n"NightLinkHitQueue") as NightLinkHitQueue;
  }

  public final func Push(ev: String) -> Void {
    if ArraySize(this.pending) >= 32 {
      ArrayErase(this.pending, 0);
    };
    ArrayPush(this.pending, ev);
  }

  public final func Pop() -> String {
    if ArraySize(this.pending) == 0 {
      return "";
    };
    let first: String = this.pending[0];
    ArrayErase(this.pending, 0);
    return first;
  }
}

// Strip ImmortalTarget from UI damage copies on NightLink puppets/NPC mirrors so vanilla hitmarkers & digits show
@wrapMethod(DamageSystem)
public final func ConvertHitDataToDamageInfo(hitEvent: ref<gameHitEvent>) -> array<DamageInfo> {
  let infos: array<DamageInfo> = wrappedMethod(hitEvent);
  if !IsDefined(hitEvent) || !IsDefined(hitEvent.target) {
    return infos;
  };
  let des: ref<DynamicEntitySystem> = GameInstance.GetDynamicEntitySystem();
  let eid: EntityID = hitEvent.target.GetEntityID();
  if !des.IsTagged(eid, n"nightlink_puppet") && !des.IsTagged(eid, n"nightlink_npc") {
    return infos;
  };
  let i: Int32 = 0;
  while i < ArraySize(infos) {
    let data: ref<DamageInfoUserData> = infos[i].userData;
    if IsDefined(data) {
      let flags: array<SHitFlag> = data.flags;
      let j: Int32 = ArraySize(flags) - 1;
      while j >= 0 {
        if Equals(flags[j].flag, hitFlag.ImmortalTarget) {
          ArrayErase(flags, j);
        };
        j -= 1;
      };
      data.flags = flags;
    };
    i += 1;
  };
  return infos;
}

// Engine-native hit capture on NightLink puppets & NPC mirrors (fires even on immortal targets)
@wrapMethod(NPCPuppet)
protected func DamagePipelineFinalized(evt: ref<gameHitEvent>) -> Void {
  wrappedMethod(evt);
  if !IsDefined(evt) || !IsDefined(evt.attackData) {
    return;
  };
  let player: ref<PlayerPuppet> = NightLinkBridge.Player();
  if !IsDefined(player) {
    return;
  };
  let inst: wref<GameObject> = evt.attackData.GetInstigator();
  if !IsDefined(inst) || inst.GetEntityID() != player.GetEntityID() {
    return;
  };
  let des: ref<DynamicEntitySystem> = GameInstance.GetDynamicEntitySystem();
  let targetId: EntityID = this.GetEntityID();
  if !des.IsTagged(targetId, n"nightlink_puppet") && !des.IsTagged(targetId, n"nightlink_npc") {
    return;
  };

  let isHead: Bool = false;
  if ArraySize(evt.hitRepresentationResult.hitShapes) > 0 {
    let shapeData: ref<HitShapeUserDataBase> = DamageSystemHelper.GetHitShapeUserDataBase(evt.hitRepresentationResult.hitShapes[0]);
    if IsDefined(shapeData) {
      isHead = HitShapeUserDataBase.IsHitReactionZoneHead(shapeData);
    };
  };

  let totalDmg: Float = 0.0;
  if IsDefined(evt.attackComputed) {
    let vals: array<Float> = evt.attackComputed.GetAttackValues();
    let i: Int32 = 0;
    while i < ArraySize(vals) {
      if vals[i] > 0.0 {
        totalDmg += vals[i];
      };
      i += 1;
    };
  };

  // Scale raw engine damage into bounded PvP % (4%..45%), honoring 1.6x headshot bonus
  let dmgPct: Float = totalDmg * 0.18;
  if dmgPct < 4.0 { dmgPct = 4.0; };
  if dmgPct > 32.0 { dmgPct = 32.0; };
  if isHead { dmgPct = dmgPct * 1.6; };
  if dmgPct > 48.0 { dmgPct = 48.0; };

  let hp: Vector4 = evt.hitPosition;
  let weaponRec: String = "";
  let weap: wref<WeaponObject> = evt.attackData.GetWeapon();
  if IsDefined(weap) {
    weaponRec = TDBID.ToStringDEBUG(ItemID.GetTDBID(weap.GetItemID()));
  };

  let q: ref<NightLinkHitQueue> = NightLinkHitQueue.Get(this.GetGame());
  if IsDefined(q) {
    let hash: Int32 = NightLinkBridge.ShortHash(targetId);
    q.Push(
      IntToString(hash) + "|"
      + FloatToStringPrec(dmgPct, 1) + "|"
      + (isHead ? "1" : "0") + "|"
      + FloatToStringPrec(hp.X, 2) + "|"
      + FloatToStringPrec(hp.Y, 2) + "|"
      + FloatToStringPrec(hp.Z, 2) + "|"
      + weaponRec
    );
  };
}

public class NightLinkPropQueue extends ScriptableSystem {
  private let pending: array<String>;
  public let suppressSync: Bool;

  public static func Get(game: GameInstance) -> ref<NightLinkPropQueue> {
    return GameInstance.GetScriptableSystemsContainer(game).Get(n"NightLinkPropQueue") as NightLinkPropQueue;
  }

  public final func Push(ev: String) -> Void {
    if this.suppressSync {
      return;
    };
    if ArraySize(this.pending) >= 48 {
      ArrayErase(this.pending, 0);
    };
    ArrayPush(this.pending, ev);
  }

  public final func Pop() -> String {
    if ArraySize(this.pending) == 0 {
      return "";
    };
    let first: String = this.pending[0];
    ArrayErase(this.pending, 0);
    return first;
  }
}

public class NightLinkPropBridge {
  public static func PopPropEvent() -> String {
    let q: ref<NightLinkPropQueue> = NightLinkPropQueue.Get(GetGameInstance());
    return IsDefined(q) ? q.Pop() : "";
  }

  public static func SetSuppress(val: Bool) -> Void {
    let q: ref<NightLinkPropQueue> = NightLinkPropQueue.Get(GetGameInstance());
    if IsDefined(q) {
      q.suppressSync = val;
    };
  }

  // Fallback spatial match within 2.5m when EntityID hash differs across saves/sectors
  public static func TriggerNearestProp(kind: Int32, x: Float, y: Float, z: Float, level: Uint32) -> Bool {
    let gi: GameInstance = GetGameInstance();
    let player: ref<PlayerPuppet> = NightLinkBridge.Player();
    if !IsDefined(player) { return false; };

    let targetPos: Vector4 = new Vector4(x, y, z, 1.0);
    if Vector4.Distance(player.GetWorldPosition(), targetPos) > 60.0 { return false; };

    let query: TargetSearchQuery;
    query.searchFilter = TSF_All(TSFMV.Obj_Device);
    query.maxDistance = 60.0;
    query.includeSecondaryTargets = true;
    query.ignoreInstigator = true;

    let parts: array<TS_TargetPartInfo>;
    GameInstance.GetTargetingSystem(gi).GetTargetParts(player, query, parts);

    let bestObj: ref<GameObject> = null;
    let bestDist: Float = 2.5;
    for part in parts {
      let comp: wref<IComponent> = TS_TargetPartInfo.GetComponent(part);
      if IsDefined(comp) {
        let cand: ref<GameObject> = comp.GetEntity() as GameObject;
        if IsDefined(cand) {
          let d: Float = Vector4.Distance(cand.GetWorldPosition(), targetPos);
          if d < bestDist {
            if kind == 1 && IsDefined(cand as ExplosiveDevice) {
              bestDist = d;
              bestObj = cand;
            } else if kind == 2 && IsDefined(cand.FindComponentByName(n"destruction") as PhysicalDestructionComponent) {
              bestDist = d;
              bestObj = cand;
            };
          };
        };
      };
    };

    if !IsDefined(bestObj) { return false; };

    NightLinkPropBridge.SetSuppress(true);
    if kind == 1 {
      (bestObj as ExplosiveDevice).StartExplosionPipeline(player);
    } else {
      let evt: ref<PhysicalDestructionEvent> = new PhysicalDestructionEvent();
      evt.levelOfDestruction = Cast<Uint8>(level);
      bestObj.QueueEvent(evt);
    };
    NightLinkPropBridge.SetSuppress(false);
    return true;
  }
}

@wrapMethod(ExplosiveDevice)
protected func StartExplosionPipeline(instigator: ref<GameObject>, opt additionalDelays: Float) -> Void {
  let q: ref<NightLinkPropQueue> = NightLinkPropQueue.Get(this.GetGame());
  if IsDefined(q) && !q.suppressSync {
    let pos: Vector4 = this.GetWorldPosition();
    let hash: Uint32 = EntityID.GetHash(this.GetEntityID());
    q.Push("1|" + ToString(hash) + "|" + FloatToStringPrec(pos.X, 2) + "|" + FloatToStringPrec(pos.Y, 2) + "|" + FloatToStringPrec(pos.Z, 2) + "|0");
  };
  wrappedMethod(instigator, additionalDelays);
}

@wrapMethod(GameObject)
protected cb func OnHit(evt: ref<gameHitEvent>) -> Bool {
  let ret: Bool = wrappedMethod(evt);
  let q: ref<NightLinkPropQueue> = NightLinkPropQueue.Get(this.GetGame());
  if IsDefined(q) && !q.suppressSync && IsDefined(evt) {
    let pdc: ref<PhysicalDestructionComponent> = this.FindComponentByName(n"destruction") as PhysicalDestructionComponent;
    if IsDefined(pdc) && !IsDefined(this as ExplosiveDevice) {
      let pos: Vector4 = this.GetWorldPosition();
      let hash: Uint32 = EntityID.GetHash(this.GetEntityID());
      q.Push("2|" + ToString(hash) + "|" + FloatToStringPrec(pos.X, 2) + "|" + FloatToStringPrec(pos.Y, 2) + "|" + FloatToStringPrec(pos.Z, 2) + "|1");
    };
  };
  return ret;
}

@wrapMethod(NPCPuppet)
protected cb func OnGameAttached() -> Bool {
  let ret: Bool = wrappedMethod();
  let recStr: String = TDBID.ToStringDEBUG(this.GetRecordID());
  if StrBeginsWith(recStr, "Character.NightLink") {
    let ai: ref<IComponent> = this.FindComponentByName(n"AIComponent");
    if IsDefined(ai) {
      ai.Toggle(false);
    };
    let movePol: ref<IComponent> = this.FindComponentByName(n"movePoliciesComponent");
    if IsDefined(movePol) {
      movePol.Toggle(false);
    };
    let moveComp: ref<IComponent> = this.FindComponentByName(n"moveComponent");
    if IsDefined(moveComp) {
      moveComp.Toggle(false);
    };
    let senses: ref<IComponent> = this.FindComponentByName(n"SenseComponent");
    if IsDefined(senses) {
      senses.Toggle(false);
    };
    let tracker: ref<IComponent> = this.FindComponentByName(n"TargetTracker");
    if IsDefined(tracker) {
      tracker.Toggle(false);
    };
    let hitReact: ref<IComponent> = this.FindComponentByName(n"HitReactionComponent");
    if IsDefined(hitReact) {
      hitReact.Toggle(false);
    };
    let reactMgr: ref<IComponent> = this.FindComponentByName(n"ReactionManager");
    if IsDefined(reactMgr) {
      reactMgr.Toggle(false);
    };
    let stimB: ref<IComponent> = this.FindComponentByName(n"StimBroadcasterComponent");
    if IsDefined(stimB) {
      stimB.Toggle(false);
    };
    let att: ref<AttitudeAgent> = this.GetAttitudeAgent();
    if IsDefined(att) {
      att.SetAttitudeGroup(n"neutral");
    };
  };
  return ret;
}
