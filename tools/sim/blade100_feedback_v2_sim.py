#!/usr/bin/env python3
"""
《百人转刀大比拼》设计师反馈 v2 量化仿真实验脚本
覆盖：
  - 实验 G：刀攻每级 +10 与“各技能上限 = 10”多口径对照（TTK / 敲冰效率 / 400 HP 满配节奏 / 永久商城战力比）
  - 实验 H：30Hz 旋转刀碰刀扫掠隧穿率（1000Hz 真值对照 CLASH_SUBSTEPS=1/2/3/4）与 20m 空间网格 3x3 越界检查
  - 实验 I：高密冰箱刷新策略供需与 370x370 安全区采样成功率仿真
依赖：仅 Python 3 标准库。
运行：python tools/sim/blade100_feedback_v2_sim.py
"""

import math
import random
import statistics


# =============================================================================
# 实验 G：刀攻线性 +10 与“各技能上限 = 10”多口径平衡对比
# =============================================================================
def blade_atk_old(lv):
    return round(10 * (1.4 ** (min(lv, 10) - 1)))


def blade_atk_linear10(lv):
    return 10 + 10 * (lv - 1)


def run_experiment_g():
    print("=" * 94)
    print("实验 G：刀攻每级 +10 叠加『各技能上限 = 10』——TTK、敲冰效率与 400 HP 节奏对照")
    print("=" * 94)

    print("\n--- G1: 单刀攻/耐曲线对比（Lv1 ~ Lv11）---")
    lvs = list(range(1, 12))
    print(f"{'曲线':<24} | " + " | ".join(f"Lv{lv:>2}" for lv in lvs))
    print("-" * 94)
    print(f"{'现行 10*1.4^(lv-1) cap10':<24} | " + " | ".join(f"{blade_atk_old(lv):>4}" for lv in lvs))
    print(f"{'新线性 10+10*(lv-1)':<24} | " + " | ".join(f"{blade_atk_linear10(lv):>4}" for lv in lvs))

    print("\n--- G2: 敲冰效率对比（普通冰 30 HP / 稀有冰 80 HP，ICE_HIT_COOLDOWN = 0.20s）---")
    print(f"{'等级':<5} | {'旧攻':>4} | {'旧普冰(刀/s)':>12} | {'旧稀冰(刀/s)':>12} | {'新攻':>4} | {'新普冰(刀/s)':>12} | {'新稀冰(刀/s)':>12}")
    print("-" * 78)
    ice_cd = 0.20
    for lv in [1, 2, 3, 4, 5, 6, 8, 10, 11]:
        oa = blade_atk_old(lv)
        na = blade_atk_linear10(lv)
        on_hits = math.ceil(30 / oa)
        or_hits = math.ceil(80 / oa)
        nn_hits = math.ceil(30 / na)
        nr_hits = math.ceil(80 / na)
        # 首刀立刻命中，后续每刀最小间隔 max(0.20s, 刀阵扫过间隔)；此处展示理论最快敲冰耗时 (hits-1)*0.20s
        print(
            f"Lv{lv:<3} | {oa:>4} | {on_hits:>2}刀 / {(on_hits-1)*ice_cd:>4.2f}s | "
            f"{or_hits:>2}刀 / {(or_hits-1)*ice_cd:>4.2f}s | {na:>4} | "
            f"{nn_hits:>2}刀 / {(nn_hits-1)*ice_cd:>4.2f}s | {nr_hits:>2}刀 / {(nr_hits-1)*ice_cd:>4.2f}s"
        )

    print("\n--- G3: 本体 TTK 矩阵（HIT_GUARD_DURATION = 0.25s；展示击杀所需命中数 / 理论最短秒数）---")
    hp_targets = [100, 160, 220, 300, 400]
    guard_cd = 0.25
    for label, fn in [("现行指数 10*1.4^(lv-1)", blade_atk_old), ("新线性 10+10*(lv-1)", blade_atk_linear10)]:
        print(f"\n[{label}]")
        header = f"{'攻击者':<8} | {'单刀攻':>6} | " + " | ".join(f"vs {hp}HP" for hp in hp_targets)
        print(header)
        print("-" * len(header))
        for lv in [1, 3, 5, 8, 10, 11]:
            atk = fn(lv)
            cells = []
            for hp in hp_targets:
                hits = math.ceil(hp / atk)
                sec = (hits - 1) * guard_cd
                tag = "秒" if hits == 1 else f"{hits}刀/{sec:.2f}s"
                cells.append(f"{tag:>9}")
            print(f"Lv{lv:<6} | {atk:>6} | " + " | ".join(cells))

    print("\n--- G4: 『各技能上限 = 10』的 4 种口径方案综合对比 ---")
    # 定义综合近战压制力 Power = 刀数 * 单刀攻耐 * (转速/90) * (刀长/3) * (HP/100)
    # 基准零氪出生：Lv1(10), 3刀, 90°/s, 3.0m, 6.0m/s, 100HP => Power = 30
    base_power = 3 * 10 * 1.0 * 1.0 * 1.0
    schemes = [
        # (名称, 满配lv, 满配攻, 满配刀数, 满配转速, 满配刀长, 满配移速, 满配HP, 升级次数口径)
        ("现行基线(各异上限)", 10, 207, 8, 270, 7.0, 13.2, 400, "lv9/cnt5/spd6/len4/mv8/hp10"),
        ("口径A_旧步长硬升10次(0->10)", 11, 110, 13, 390, 13.0, 15.0, 400, "全项最多升10次(危险!)"),
        ("口径B_旧步长统一10级(1->10)", 10, 100, 12, 360, 12.0, 14.1, 370, "全项Lv1~Lv10即升9次(仍越界)"),
        ("口径C_推荐:统一10级+调步长", 10, 100, 10, 270, 7.5, 11.4, 370, "Lv1~10(升9次),步长调优"),
        ("口径D_备选:最多升10次+调步长", 11, 110, 10, 290, 8.0, 12.0, 400, "升10次(0->10),步长调优"),
    ]
    print(
        f"{'方案':<26} | {'满攻':>4} | {'刀数':>4} | {'转速':>5} | {'刀长':>5} | {'移速':>5} | "
        f"{'满HP':>4} | {'2*rOut':>6} | {'3x3网格':<6} | {'满配/新人战力比':>12} | {'满配内战本体刀数':>12}"
    )
    print("-" * 124)
    for name, lv, atk, cnt, spd, length, mv, hp, _ in schemes:
        two_rout = 2.0 * (0.6 + length)
        grid_ok = "安全" if two_rout <= 20.0 else "越界漏判!"
        power = cnt * atk * (spd / 90.0) * (length / 3.0) * (hp / 100.0)
        ratio = power / base_power
        mirror_hits = math.ceil(hp / atk)
        print(
            f"{name:<26} | {atk:>4} | {cnt:>4} | {spd:>4}° | {length:>4.1f}m | {mv:>4.1f} | "
            f"{hp:>4} | {two_rout:>5.1f}m | {grid_ok:<6} | {ratio:>11.1f}x | {mirror_hits:>10}刀"
        )

    print("\n--- G5: 永久商城 (+2 档) 出生优势对比（现行指数 vs 新线性+10 + 口径C/D）---")
    perm_cases = [
        ("现行(永久+2, 指数+旧步长)", 20, 5, 150, 5.0, 160),
        ("口径C(永久+2: Lv3=30, 5刀, 130°, 4.0m, 160HP)", 30, 5, 130, 4.0, 160),
        ("口径D(永久+2: Lv3=30, 5刀, 130°, 4.0m, 160HP)", 30, 5, 130, 4.0, 160),
        ("线性+旧步长(永久+2: Lv3=30, 5刀, 150°, 5.0m, 160HP)", 30, 5, 150, 5.0, 160),
    ]
    for label, atk, cnt, spd, length, hp in perm_cases:
        p = cnt * atk * (spd / 90.0) * (length / 3.0) * (hp / 100.0)
        print(f"  {label:<52} => 战力比 = {p / base_power:>5.1f}x, Lv3秒杀Lv1需 {math.ceil(100/atk)} 刀")


# =============================================================================
# 实验 H：30Hz 旋转刀碰刀扫掠隧穿蒙特卡洛验证（对照 1000Hz 连续真值）
# =============================================================================
def seg_intersect(ax1, az1, ax2, az2, bx1, bz1, bx2, bz2, eps=1e-9):
    if max(ax1, ax2) + eps < min(bx1, bx2) or max(bx1, bx2) + eps < min(ax1, ax2):
        return False
    if max(az1, az2) + eps < min(bz1, bz2) or max(bz1, bz2) + eps < min(az1, az2):
        return False
    dxb, dzb = bx2 - bx1, bz2 - bz1
    d1 = dxb * (az1 - bz1) - dzb * (ax1 - bx1)
    d2 = dxb * (az2 - bz1) - dzb * (ax2 - bx1)
    if (d1 > eps and d2 > eps) or (d1 < -eps and d2 < -eps):
        return False
    dxa, dza = ax2 - ax1, az2 - az1
    d3 = dxa * (bz1 - az1) - dza * (bx1 - ax1)
    d4 = dxa * (bz2 - az1) - dza * (bx2 - ax1)
    if (d3 > eps and d4 > eps) or (d3 < -eps and d4 < -eps):
        return False
    return True


def blade_endpoints(px, pz, r_in, r_out, ang):
    c, s = math.cos(ang), math.sin(ang)
    return px + c * r_in, pz + s * r_in, px + c * r_out, pz + s * r_out


def detect_substep_exact_like_lua(pxa, pza, r_in, r_out, th0a, dtha, pxb, pzb, th0b, dthb):
    """复刻 common/blade100/combat.lua 中的 detect_blade_substep_hit（u=0, 0.5, 1 + 变号零点割线）"""
    def eval_u(u):
        ax1, az1, ax2, az2 = blade_endpoints(pxa, pza, r_in, r_out, th0a + dtha * u)
        bx1, bz1, bx2, bz2 = blade_endpoints(pxb, pzb, r_in, r_out, th0b + dthb * u)
        dxb, dzb = bx2 - bx1, bz2 - bz1
        dxa, dza = ax2 - ax1, az2 - az1
        d1 = dxb * (az1 - bz1) - dzb * (ax1 - bx1)
        d2 = dxb * (az2 - bz1) - dzb * (ax2 - bx1)
        d3 = dxa * (bz1 - az1) - dza * (bx1 - ax1)
        d4 = dxa * (bz2 - az1) - dza * (bx2 - ax1)
        hit = seg_intersect(ax1, az1, ax2, az2, bx1, bz1, bx2, bz2, 1e-4)
        return hit, (d1, d2, d3, d4)

    h0, ds0 = eval_u(0.0)
    if h0:
        return True
    h1, ds1 = eval_u(1.0)
    if h1:
        return True
    hm, dsm = eval_u(0.5)
    if hm:
        return True

    for idx in range(4):
        for ua, ub, va, vb in ((0.0, 0.5, ds0[idx], dsm[idx]), (0.5, 1.0, dsm[idx], ds1[idx])):
            if va * vb <= 0:
                denom = abs(va) + abs(vb)
                if denom > 1e-12:
                    u1 = ua + (ub - ua) * (abs(va) / denom)
                    hit1, ds_u1 = eval_u(u1)
                    if hit1:
                        return True
                    v1 = ds_u1[idx]
                    lo_u, lo_v, hi_u, hi_v = (u1, v1, ub, vb) if v1 * va > 0 else (ua, va, u1, v1)
                    denom2 = abs(lo_v) + abs(hi_v)
                    if denom2 > 1e-12:
                        u2 = lo_u + (hi_u - lo_u) * (abs(lo_v) / denom2)
                        hit2, _ = eval_u(u2)
                        if hit2:
                            return True
    return False


def detect_ground_truth(pxa, pza, r_in, r_out, th0a, dtha, pxb, pzb, th0b, dthb, samples=64):
    """连续高密采样（相当于 1920Hz）作为是否真实相交的真值基准"""
    for i in range(samples + 1):
        u = i / samples
        ax1, az1, ax2, az2 = blade_endpoints(pxa, pza, r_in, r_out, th0a + dtha * u)
        bx1, bz1, bx2, bz2 = blade_endpoints(pxb, pzb, r_in, r_out, th0b + dthb * u)
        if seg_intersect(ax1, az1, ax2, az2, bx1, bz1, bx2, bz2, 1e-4):
            return True
    return False


def run_experiment_h():
    print("\n" + "=" * 94)
    print("实验 H：30Hz 扫掠隧穿与 CLASH_SUBSTEPS (1/2/3/4) 蒙特卡洛实测（每档 6000 次近距对撞采样）")
    print("=" * 94)
    dt = 1.0 / 30.0
    r_in = 0.6
    rng = random.Random(20261207)
    trials = 6000

    cases = [
        ("现行上限 (7.0m, 270°/s)", 7.0, 270.0),
        ("推荐口径C (7.5m, 270°/s)", 7.5, 270.0),
        ("备选口径D (8.0m, 290°/s)", 8.0, 290.0),
        ("高转速测试 (8.0m, 330°/s)", 8.0, 330.0),
        ("旧步长10级 (12.0m, 360°/s)", 12.0, 360.0),
        ("旧步长10次 (13.0m, 390°/s)", 13.0, 390.0),
    ]

    print(
        f"{'配置':<26} | {'单帧角':>6} | {'刀尖弧':>6} | {'2*rOut':>6} | "
        f"{'真值命中':>6} | {'sub=1漏判':>9} | {'sub=2漏判':>9} | {'sub=3漏判':>9} | {'sub=4漏判':>9}"
    )
    print("-" * 110)

    for label, length, deg_s in cases:
        r_out = r_in + length
        dth = math.radians(deg_s) * dt
        tip_arc = dth * r_out
        gt_hits = 0
        misses = {1: 0, 2: 0, 3: 0, 4: 0}

        for _ in range(trials):
            # 重点采样容易擦尖/反相隧穿的近边界距离 [0.65 * 2rOut, 0.99 * 2rOut]
            dist = rng.uniform(0.65 * 2.0 * r_out, 0.995 * 2.0 * r_out)
            th0a = rng.uniform(0.0, math.tau)
            th0b = rng.uniform(0.0, math.tau)
            # 考虑相对高速旋转（同向与反向对撞最严苛，各占 50%）
            sign_b = 1.0 if rng.random() < 0.5 else -1.0
            gt = detect_ground_truth(0.0, 0.0, r_in, r_out, th0a, dth, dist, 0.0, th0b, dth * sign_b, samples=64)
            if not gt:
                continue
            gt_hits += 1
            for sub in (1, 2, 3, 4):
                frac = 1.0 / sub
                found = False
                for s in range(sub):
                    u0 = s * frac
                    if detect_substep_exact_like_lua(
                        0.0, 0.0, r_in, r_out, th0a + dth * u0, dth * frac,
                        dist, 0.0, th0b + dth * sign_b * u0, dth * sign_b * frac,
                    ):
                        found = True
                        break
                if not found:
                    misses[sub] += 1

        def fmt_miss(sub):
            rate = (misses[sub] / max(1, gt_hits)) * 100.0
            return f"{rate:>6.2f}%"

        print(
            f"{label:<26} | {deg_s * dt:>5.1f}° | {tip_arc:>5.2f}m | {2*r_out:>5.1f}m | "
            f"{gt_hits:>6} | {fmt_miss(1):>9} | {fmt_miss(2):>9} | {fmt_miss(3):>9} | {fmt_miss(4):>9}"
        )


# =============================================================================
# 实验 I：高密冰箱刷新密度与 370x370 安全区采样成功率 / 供需仿真
# =============================================================================
def simulate_dense_ice(num_players, target_nodes, min_block_dist, refill_ratio, duration_s=120, seed=777):
    rng = random.Random(seed)
    half = 185.0  # 安全区 [-185, 185]^2
    speed = 7.0
    min_b_sq = min_block_dist * min_block_dist
    min_p_sq = 64.0  # 8m 防贴脸

    players = [
        {"x": rng.uniform(-175, 175), "z": rng.uniform(-175, 175), "gains": 0, "gains_30s": 0, "cd": 0}
        for _ in range(num_players)
    ]

    nodes = []

    def try_spawn_one():
        for _ in range(32):
            cx = rng.uniform(-half, half)
            cz = rng.uniform(-half, half)
            ok = True
            for p in players:
                if (p["x"] - cx) ** 2 + (p["z"] - cz) ** 2 < min_p_sq:
                    ok = False
                    break
            if not ok:
                continue
            for nx, nz in nodes:
                if (nx - cx) ** 2 + (nz - cz) ** 2 < min_b_sq:
                    ok = False
                    break
            if ok:
                nodes.append((cx, cz))
                return True
        return False

    init_fail = 0
    for _ in range(target_nodes):
        if not try_spawn_one():
            init_fail += 1

    refill_attempts = 0
    refill_fails = 0
    nearest_dists = []

    for t in range(1, duration_s + 1):
        claimed = set()
        for p in players:
            if p["cd"] > 0:
                p["cd"] -= 1
                continue
            best_i = -1
            best_d2 = 1e18
            px, pz = p["x"], p["z"]
            for i, (nx, nz) in enumerate(nodes):
                if i in claimed:
                    continue
                d2 = (nx - px) ** 2 + (nz - pz) ** 2
                if d2 < best_d2:
                    best_d2 = d2
                    best_i = i
            if best_i == -1:
                continue
            d = math.sqrt(best_d2)
            if t % 10 == 0:
                nearest_dists.append(d)
            nx, nz = nodes[best_i]
            if d <= speed:
                p["x"], p["z"] = nx, nz
                claimed.add(best_i)
                p["gains"] += 1
                if t <= 30:
                    p["gains_30s"] += 1
                p["cd"] = 1
            else:
                p["x"] += (nx - px) / d * speed
                p["z"] += (nz - pz) / d * speed

        if claimed:
            nodes = [n for i, n in enumerate(nodes) if i not in claimed]

        if t % 2 == 0 and len(nodes) < target_nodes:
            deficit = target_nodes - len(nodes)
            quota = min(deficit, max(2, math.ceil(deficit * refill_ratio)))
            for _ in range(quota):
                refill_attempts += 1
                if not try_spawn_one():
                    refill_fails += 1

    gpm = statistics.mean(p["gains"] for p in players) / (duration_s / 60.0)
    avg_interval = duration_s / max(0.01, statistics.mean(p["gains"] for p in players))
    avg_near = statistics.mean(nearest_dists) if nearest_dists else 0.0
    fail_pct = (refill_fails / max(1, refill_attempts)) * 100.0
    starved = sum(1 for p in players if p["gains_30s"] == 0) / num_players * 100.0
    return gpm, avg_interval, avg_near, starved, fail_pct, init_fail


def run_experiment_i():
    print("\n" + "=" * 94)
    print("实验 I：高密冰箱刷新策略（370×370 安全区，含间距碰撞采样失败率与玩家找冰距离）")
    print("=" * 94)
    print(
        f"{'策略':<30} | {'人数':>4} | {'目标数':>6} | {'间距':>4} | "
        f"{'均距最近冰':>9} | {'人均/分':>7} | {'间隔s':>6} | {'30s零获':>7} | {'采样失败':>8}"
    )
    print("-" * 106)
    configs = [
        ("现行 clamp(55+1.6P,70,220)", lambda p: min(220, max(70, round(55 + 1.6 * p))), 6.0, 0.35),
        ("提密A clamp(90+2.4P,110,330)", lambda p: min(330, max(110, round(90 + 2.4 * p))), 4.5, 0.45),
        ("提密B clamp(110+2.8P,140,390)", lambda p: min(390, max(140, round(110 + 2.8 * p))), 4.5, 0.45),
        ("过密C clamp(140+3.5P,180,490)", lambda p: min(490, max(180, round(140 + 3.5 * p))), 4.0, 0.50),
    ]
    for name, fn, dist, ratio in configs:
        for p in [10, 30, 100]:
            cap = fn(p)
            gpm, interval, avg_near, starved, fail_pct, _ = simulate_dense_ice(p, cap, dist, ratio)
            print(
                f"{name:<30} | {p:>4} | {cap:>6} | {dist:>3.1f}m | "
                f"{avg_near:>8.1f}m | {gpm:>7.2f} | {interval:>5.1f}s | {starved:>6.1f}% | {fail_pct:>7.2f}%"
            )


if __name__ == "__main__":
    run_experiment_g()
    run_experiment_h()
    run_experiment_i()
