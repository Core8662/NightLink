import json
import pathlib
import copy

ROOT = pathlib.Path(r'C:\Users\dyerr\.gemini\antigravity\brain\054a498e-44a1-4291-b58e-2c1dd6c24afc\scratch\wkit_work\vanilla')
OUT_DIR = pathlib.Path(r'C:\Users\dyerr\.gemini\antigravity\brain\054a498e-44a1-4291-b58e-2c1dd6c24afc\scratch\wkit_work\mod_raw\nightlink\puppet')
OUT_DIR.mkdir(parents=True, exist_ok=True)


def comp_name(c):
    n = c.get('name', {})
    if isinstance(n, dict):
        return n.get('$value', '')
    return str(n)


def collect_depot_paths(obj, found):
    if isinstance(obj, dict):
        dp = obj.get('DepotPath')
        if isinstance(dp, dict) and dp.get('$value'):
            v = dp['$value']
            if isinstance(v, str) and v and not v.isdigit():
                found.add(v)
        for v in obj.values():
            collect_depot_paths(v, found)
    elif isinstance(obj, list):
        for item in obj:
            collect_depot_paths(item, found)


def is_customizer(c):
    t = c.get('$type', '')
    return 'gameuiCharacterCustomization' in t


def is_donor_anim_ext(c):
    t = c.get('$type', '')
    if t != 'entAnimationSetupExtensionComponent':
        return False
    n = comp_name(c)
    return n in (
        'Gameplay Animation Setup',
        'Character Entity Animation Setup',
        'Special Locomotion Setup',
        'Fear Extension',
    )


def find_max_handle_id(obj):
    best = 0
    if isinstance(obj, dict):
        for k in ('HandleId', 'HandleRefId'):
            v = obj.get(k)
            if isinstance(v, str) and v.isdigit():
                best = max(best, int(v))
        for v in obj.values():
            best = max(best, find_max_handle_id(v))
    elif isinstance(obj, list):
        for item in obj:
            best = max(best, find_max_handle_id(item))
    return best


def remap_handle_ids(obj, mapping, counter):
    if isinstance(obj, dict):
        if 'HandleId' in obj and isinstance(obj['HandleId'], str) and obj['HandleId'].isdigit():
            old_id = obj['HandleId']
            if old_id not in mapping:
                counter[0] += 1
                mapping[old_id] = str(counter[0])
            obj['HandleId'] = mapping[old_id]
        if 'HandleRefId' in obj and isinstance(obj['HandleRefId'], str) and obj['HandleRefId'].isdigit():
            old_id = obj['HandleRefId']
            if old_id in mapping:
                obj['HandleRefId'] = mapping[old_id]
        for v in obj.values():
            remap_handle_ids(v, mapping, counter)
    elif isinstance(obj, list):
        for item in obj:
            remap_handle_ids(item, mapping, counter)


def neutralize_customizer(c):
    """Keep chunk slot intact (preserves all RedPackage HandleRefId/CruidIndex indices)
    while completely disabling the local-player character creator hijack."""
    if 'isEnabled' in c:
        c['isEnabled'] = 0
    # Rename so nothing tries to find the vanilla controller by name
    n = comp_name(c)
    if n:
        c['name'] = {'$type': 'CName', '$storage': 'string', '$value': 'nl_disabled_' + n}
    # Clear common mesh/group/tag hijack fields if present
    for k in ('tag', 'tags', 'groupName', 'appearanceName', 'ownerType', 'manageHead', 'manageBody', 'manageHair'):
        if k in c:
            if isinstance(c[k], list):
                c[k] = []
            elif isinstance(c[k], int):
                c[k] = 0


def build_puppet(v_rel: str, donor_rel: str, out_name: str):
    v_path = ROOT / v_rel
    donor_path = ROOT / donor_rel
    v_json = json.loads(v_path.read_text(encoding='utf-8'))
    d_json = json.loads(donor_path.read_text(encoding='utf-8'))

    v_rc = v_json['Data']['RootChunk']
    d_rc = d_json['Data']['RootChunk']

    # Find donor root entAnimatedComponent (humanoid.animgraph) + animation setup extensions
    d_root_anim = None
    d_anim_exts = []
    for c in d_rc['components']:
        if c.get('$type') == 'entAnimatedComponent' and comp_name(c) == 'root':
            d_root_anim = c
        elif is_donor_anim_ext(c):
            d_anim_exts.append(c)

    assert d_root_anim is not None, f"Donor {donor_rel} missing root entAnimatedComponent!"
    print(f"\nBuilding {out_name} from {v_rel} + {donor_rel}")
    print(f"  Donor root graph: {d_root_anim['graph']['DepotPath']['$value']}")
    print(f"  Donor anim exts ({len(d_anim_exts)}):", [comp_name(x) for x in d_anim_exts])

    max_id = find_max_handle_id(v_json)
    counter = [max_id]
    SAFE_ROOT_KEYS = ('graph', 'animations', 'rig', 'animParameters', 'facialSetup')

    # 1. Patch v_rc['components'] (strip customizers completely from components list)
    new_comps = []
    stripped = 0
    replaced_root = False
    replaced_ext_names = {comp_name(x) for x in d_anim_exts}

    for c in v_rc['components']:
        if is_customizer(c):
            stripped += 1
            continue
        t = c.get('$type', '')
        n = comp_name(c)
        if t == 'entAnimatedComponent' and n == 'root':
            patched = copy.deepcopy(c)
            for k in SAFE_ROOT_KEYS:
                if k in d_root_anim:
                    val = copy.deepcopy(d_root_anim[k])
                    remap_handle_ids(val, {}, counter)
                    patched[k] = val
            new_comps.append(patched)
            replaced_root = True
            continue
        if t == 'entAnimationSetupExtensionComponent' and n in replaced_ext_names:
            continue
        if t == 'entAnimationSetupExtensionComponent' and ('TPP Player' in n or 'Player TPP' in n):
            continue
        new_comps.append(c)

    assert replaced_root, f"Base {v_rel} missing root entAnimatedComponent!"

    for ext in d_anim_exts:
        ext_copy = copy.deepcopy(ext)
        remap_handle_ids(ext_copy, {}, counter)
        if 'controlBinding' in ext_copy and isinstance(ext_copy['controlBinding'], dict) and 'HandleRefId' in ext_copy['controlBinding']:
            ext_copy['controlBinding'] = None
        new_comps.append(ext_copy)

    v_rc['components'] = new_comps

    # 2. Patch compiledData.Data.Chunks IN-PLACE (never delete/shift any existing index!)
    if 'compiledData' in v_rc and v_rc['compiledData'] and 'Data' in v_rc['compiledData']:
        d_cd_chunks = d_rc.get('compiledData', {}).get('Data', {}).get('Chunks', [])
        d_cd_root = None
        d_cd_exts = []
        for c in d_cd_chunks:
            if c.get('$type') == 'entAnimatedComponent' and comp_name(c) == 'root':
                d_cd_root = c
            elif is_donor_anim_ext(c):
                d_cd_exts.append(c)

        v_cd_chunks = v_rc['compiledData']['Data'].get('Chunks', [])
        cd_disabled = 0
        for i, c in enumerate(v_cd_chunks):
            if is_customizer(c):
                neutralize_customizer(c)
                cd_disabled += 1
                continue
            t = c.get('$type', '')
            n = comp_name(c)
            if t == 'entAnimatedComponent' and n == 'root' and d_cd_root is not None:
                for k in SAFE_ROOT_KEYS:
                    if k in d_cd_root:
                        val = copy.deepcopy(d_cd_root[k])
                        remap_handle_ids(val, {}, counter)
                        c[k] = val
            elif t == 'entAnimationSetupExtensionComponent' and ('TPP Player' in n or 'Player TPP' in n):
                if 'isEnabled' in c:
                    c['isEnabled'] = 0

        # Append donor anim exts at the END so existing indices never shift
        for ext in d_cd_exts:
            ext_copy = copy.deepcopy(ext)
            remap_handle_ids(ext_copy, {}, counter)
            if 'controlBinding' in ext_copy and isinstance(ext_copy['controlBinding'], dict) and 'HandleRefId' in ext_copy['controlBinding']:
                ext_copy['controlBinding'] = None
            v_cd_chunks.append(ext_copy)

        print(f"  compiledData: kept all {len(v_cd_chunks) - len(d_cd_exts)} base indices, appended {len(d_cd_exts)} donor exts, disabled {cd_disabled} customizers")

    # 3. Merge resolvedDependencies
    existing_deps = set()
    for dep in v_rc.get('resolvedDependencies', []):
        if isinstance(dep, dict):
            val = dep.get('DepotPath', {}).get('$value')
            if isinstance(val, str):
                existing_deps.add(val.lower())

    needed_paths = set()
    for k in SAFE_ROOT_KEYS:
        if k in d_root_anim:
            collect_depot_paths(d_root_anim[k], needed_paths)
    for ext in d_anim_exts:
        collect_depot_paths(ext, needed_paths)

    added_deps = 0
    for dp_val in sorted(needed_paths):
        if dp_val.lower() not in existing_deps:
            v_rc.setdefault('resolvedDependencies', []).append({
                'DepotPath': {
                    '$type': 'ResourcePath',
                    '$storage': 'string',
                    '$value': dp_val,
                },
                'Flags': 'Default',
            })
            existing_deps.add(dp_val.lower())
            added_deps += 1

    print(f"  components: stripped {stripped} customizers, total={len(new_comps)}, added {added_deps} resolvedDependencies")

    out_path = OUT_DIR / out_name
    out_path.write_text(json.dumps(v_json, indent=2), encoding='utf-8')
    print(f"  Wrote {out_path} ({out_path.stat().st_size:,} bytes)")


def main():
    build_puppet(
        'base/characters/entities/player/player_wa_tpp_cutscene.ent.json',
        'base/quest/primary_characters/panam.ent.json',
        'v_female.ent.json',
    )
    build_puppet(
        'base/characters/entities/player/player_ma_tpp_cutscene.ent.json',
        'base/quest/primary_characters/takemura.ent.json',
        'v_male.ent.json',
    )


if __name__ == '__main__':
    main()
