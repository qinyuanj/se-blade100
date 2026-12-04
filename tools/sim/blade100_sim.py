#!/usr/bin/env python3
"""
《百人转刀大比拼》数值与生态轻量仿真实验脚本
用途：为 docs/GameSpec.md 中的关键设计分叉提供可复现的量化对照数据。
依赖：仅使用 Python 3 标准库（math, random, statistics）。
运行：python tools/sim/blade100_sim.py
"""

import math
import random
import statistics


# =============================================================================
# 实验 A：刀具等级成长曲线对比（TTK、跨级换刀比与秒杀阈值）
# =============================================================================
def run_experiment_a():
    print("=" * 78)
    print("实验 A：刀具等级成长曲线对比（攻击 = 最大耐久，基准生命 = 100）")
    print("=" * 78)

    curves = {
        "A0_原指数_10*2^(lv-1)": lambda lv: 10 * (2 ** (lv - 1)),
        "A1_缓指数_10*1.35^(lv-1)": lambda lv: round(10 * (1.35 ** (lv - 1))),
        "A2_推荐分段_10*1.4^(lv-1)_cap10": lambda lv: round(10 * (1.4 ** (min(lv, 10) - 1))),
        "A3_线性_10+15*(lv-1)_cap10": lambda lv: 10 + 15 * (min(lv, 10) - 1),
    }

    levels = [1, 2, 3, 4, 5, 6, 8, 10, 12]
    header = f"{'方案':<32} | " + " | ".join(f"Lv{lv:>2}" for lv in levels)
    print(header)
    print("-" * len(header))
    for name, fn in curves.items():
        vals = " | ".join(f"{fn(lv):>5}" for lv in levels)
        print(f"{name:<32} | {vals}")

    print("\n--- 跨级压制分析（满状态高阶 vs 初始Lv1新人: HP=100, 3刀）---")
    print(f"{'方案':<32} | {'Lv3秒杀新人?':<12} | {'Lv5秒杀新人?':<12} | {'Lv5 1刀换Lv1几刀':<16} | {'Lv10 1刀换Lv5几刀':<16}")
    print("-" * 98)
    for name, fn in curves.items():
        v1, v3, v5, v10 = fn(1), fn(3), fn(5), fn(10)
        s3 = f"需{math.ceil(100/v3)}刀"
        s5 = f"需{math.ceil(100/v5)}刀" + ("(1刀秒)" if v5 >= 100 else "")
        r5_1 = f"{v5 / v1:.1f} 刀"
        r10_5 = f"{v10 / v5:.1f} 刀"
        print(f"{name:<32} | {s3:<12} | {s5:<12} | {r5_1:<16} | {r10_5:<16}")


# =============================================================================
# 实验 B：刀数 / 刀长 / 转速几何覆盖密度与 30Hz 隧穿漏判分析
# =============================================================================
def run_experiment_b():
    print("\n" + "=" * 78)
    print("实验 B：刀阵几何覆盖、30Hz 单帧扫掠隧穿风险与穿隙突进概率")
    print("=" * 78)
    fps = 30.0
    dt = 1.0 / fps
    body_r = 0.6        # 蛋仔角色碰撞半径 (m)
    base_speed = 6.0    # 基准移速 (m/s)

    configs = [
        ("初始态", 3, 3.0, 90),
        ("前期发育", 5, 4.0, 150),
        ("中期强势", 7, 5.5, 210),
        ("推荐上限(Cap)", 8, 7.0, 270),
        ("无上限失控A", 12, 10.0, 360),
        ("无上限失控B", 16, 12.0, 450),
    ]

    print(f"{'配置':<14} | {'刀数':>4} | {'刀长m':>5} | {'转速°/s':>7} | {'刀尖线速m/s':>11} | {'单帧扫弧m':>9} | {'2子步扫弧m':>10} | {'隧穿风险':<10} | {'外圈突进生存率':>13}")
    print("-" * 112)
    for label, n, length, deg_s in configs:
        omega = math.radians(deg_s)
        r_tip = body_r + length  # 对齐 R-012: P_out = pos + dir * (bodyRadius + bladeLength)
        v_tip = omega * r_tip
        step_arc = v_tip * dt
        substep_arc = step_arc / 2.0
        tunnel = "高(必扫掠)" if step_arc >= 2 * body_r else ("中(近阈值)" if step_arc > body_r else "低")

        # 估算从距离 L+body_r 直线以 1.3x 移速突进到本体(2*body_r)不被任何刀扫到的概率
        # 需要穿越径向距离 d = length - body_r，耗时 t_in = d / (base_speed * 1.3)
        # 在 t_in 内刀阵转过角度 omega * t_in；如果 omega * t_in + 角宽度 >= 2*pi/N 则必被扫到
        t_in = max(0.0, (length - body_r)) / (base_speed * 1.3)
        angular_gap = 2 * math.pi / n
        # 角色在平均半径 r_mid 处所占角宽度
        r_mid = max(body_r * 1.5, body_r + length * 0.5)
        body_angle = 2 * math.asin(min(1.0, body_r / r_mid))
        swept = omega * t_in + body_angle
        survive_prob = max(0.0, 1.0 - swept / angular_gap)
        print(f"{label:<14} | {n:>4} | {length:>5.1f} | {deg_s:>7} | {v_tip:>11.2f} | {step_arc:>9.2f} | {substep_arc:>10.2f} | {tunnel:<10} | {survive_prob*100:>12.1f}%")


# =============================================================================
# 实验 C：移速与生命“叠加 vs 叠乘”对比 + 冰雪球减速公式对比
# =============================================================================
def run_experiment_c():
    print("\n" + "=" * 78)
    print("实验 C：移速/生命 叠加(Additive) vs 叠乘(Multiplicative) 增长对比")
    print("=" * 78)
    print(f"{'拾取次数k':>9} | {'原+30%叠乘':>12} | {'原+30%叠加':>12} | {'推荐+15%叠加(Cap+120%)':>22} | {'推荐HP+30%叠加(Cap+300%)':>24}")
    print("-" * 92)
    for k in [0, 1, 2, 3, 5, 8, 10, 15]:
        mult = 1.3 ** k
        add30 = 1.0 + 0.3 * k
        rec_spd = min(2.2, 1.0 + 0.15 * k)
        rec_hp = min(4.0, 1.0 + 0.30 * k)
        print(f"{k:>9} | {mult:>11.2f}x | {add30:>11.2f}x | {rec_spd:>21.2f}x | {rec_hp:>23.2f}x")

    print("\n--- 冰雪球(-50%移速)结算方式对比（满速加成 +120% 即 2.2x 基础移速时）---")
    base_v = 6.0
    bonus = 1.2
    additive_slow = base_v * (1.0 + bonus - 0.5)
    multiplicative_slow = base_v * (1.0 + bonus) * (1.0 - 0.5)
    print(f"  叠加扣减 Base*(1+bonus-0.5): {additive_slow:.2f} m/s (实际仅减速 {(1 - additive_slow/(base_v*2.2))*100:.1f}%)")
    print(f"  独立乘区 Base*(1+bonus)*0.5: {multiplicative_slow:.2f} m/s (实际精确减速 50.0% -> 推荐)")


# =============================================================================
# 实验 D：刀碰刀耐久结算模型对照（D1 按攻击力互扣 vs D2 按剩余耐久互扣）
# =============================================================================
def simulate_clash(atk_a, n_a, atk_b, n_b, mode="remaining_dur", trials=2000):
    """模拟两组刀阵持续随机对撞直至一方刀数清零，返回 A 胜率与 A 剩余刀数均值。"""
    wins_a = 0
    rem_a_list = []
    rng = random.Random(42)
    for _ in range(trials):
        blades_a = [atk_a] * n_a
        blades_b = [atk_b] * n_b
        while blades_a and blades_b:
            ia = rng.randrange(len(blades_a))
            ib = rng.randrange(len(blades_b))
            da, db = blades_a[ia], blades_b[ib]
            if mode == "attack_stat":
                # D1：按武器攻击力（满耐久值）互扣
                blades_a[ia] -= atk_b
                blades_b[ib] -= atk_a
            elif mode == "remaining_dur":
                # D2：按当前剩余耐久互扣（能量守恒）
                dmg = min(da, db)
                blades_a[ia] -= dmg
                blades_b[ib] -= dmg
            if blades_a[ia] <= 0:
                blades_a.pop(ia)
            if blades_b[ib] <= 0:
                blades_b.pop(ib)
        if blades_a:
            wins_a += 1
            rem_a_list.append(len(blades_a))
    return wins_a / trials, (statistics.mean(rem_a_list) if rem_a_list else 0.0)


def run_experiment_d():
    print("\n" + "=" * 78)
    print("实验 D：刀碰刀耐久结算模型对比（D1 按攻击力互扣 vs D2 按剩余耐久守恒互扣）")
    print("=" * 78)
    scenarios = [
        ("同级均势: A(40攻x4) vs B(40攻x4)", 40, 4, 40, 4),
        ("非整除跨级(B总池更高): A(54攻x4,总216) vs B(38攻x6,总228)", 54, 4, 38, 6),
        ("残血测试: A(80攻,仅剩1耐久x1) vs B(80攻满血x1)", 80, 1, 80, 1),
        ("群殴boss(B总池略低): A(80攻x5,总400) vs B(27攻x14,总378)", 80, 5, 27, 14),
    ]
    for title, aa, na, ab, nb in scenarios:
        if "残血测试" in title:
            # 直接展示确定性结果
            print(f"\n[{title}]")
            print("  D1(按攻击力互扣): A(1耐/80攻) 撞 B(80耐/80攻) -> 同归于尽！(1耐久换掉80耐久，严重反直觉)")
            print("  D2(按剩余耐久互扣): A(1耐) 撞 B(80耐) -> A碎裂，B剩79耐久。(完全守恒，公平可预期)")
            continue
        w1, r1 = simulate_clash(aa, na, ab, nb, "attack_stat")
        w2, r2 = simulate_clash(aa, na, ab, nb, "remaining_dur")
        print(f"\n[{title}] (总耐久池 A={aa*na} vs B={ab*nb})")
        print(f"  D1(按攻击力互扣)  : A胜率={w1*100:5.1f}%, 胜场均余刀数={r1:.2f}")
        print(f"  D2(按剩余耐久互扣): A胜率={w2*100:5.1f}%, 胜场均余刀数={r2:.2f}")


# =============================================================================
# 实验 E：10 / 20 / 50 / 100 人在线时的冰封刷新密度与供需平衡仿真
# =============================================================================
def simulate_map_economy(num_players, target_nodes, duration_s=120, seed=123):
    """
    400x400 地图上的轻量多智能体采集仿真（步长 1.0s）：
    - 每个玩家以 6.5 m/s 向最近冰封移动，到达后需 1.5s 击破获得 1 次成长。
    - 冰封被击破后，按刷怪器周期补充至 target_nodes（每 2s 最多补充缺口的 35% 或至少 2 个）。
    返回：人均每分钟吃冰封数、平均找冰封耗时、前 30s 零收获新人比例。
    """
    rng = random.Random(seed)
    map_size = 400.0
    speed = 6.5

    players = [
        {"x": rng.uniform(20, 380), "y": rng.uniform(20, 380), "gains": 0, "gains_30s": 0, "travel_ticks": 0, "break_cd": 0}
        for _ in range(num_players)
    ]
    nodes = [(rng.uniform(15, 385), rng.uniform(15, 385)) for _ in range(target_nodes)]

    for t in range(1, duration_s + 1):
        # 玩家移动与采集
        claimed = set()
        for p in players:
            if p["break_cd"] > 0:
                p["break_cd"] -= 1
                continue
            if not nodes:
                p["travel_ticks"] += 1
                continue
            # 找最近冰封
            best_i = -1
            best_d2 = 1e18
            px, py = p["x"], p["y"]
            for i, (nx, ny) in enumerate(nodes):
                if i in claimed:
                    continue
                d2 = (nx - px) ** 2 + (ny - py) ** 2
                if d2 < best_d2:
                    best_d2 = d2
                    best_i = i
            if best_i == -1:
                p["travel_ticks"] += 1
                continue
            nx, ny = nodes[best_i]
            d = math.sqrt(best_d2)
            if d <= speed:
                p["x"], p["y"] = nx, ny
                claimed.add(best_i)
                p["gains"] += 1
                if t <= 30:
                    p["gains_30s"] += 1
                p["break_cd"] = 1  # 约1~2秒破冰动作
            else:
                p["x"] += (nx - px) / d * speed
                p["y"] += (ny - py) / d * speed
                p["travel_ticks"] += 1

        # 移除被击破冰封
        if claimed:
            nodes = [n for i, n in enumerate(nodes) if i not in claimed]

        # 每 2 秒按缺口动态补充
        if t % 2 == 0 and len(nodes) < target_nodes:
            deficit = target_nodes - len(nodes)
            spawn_cnt = min(deficit, max(2, math.ceil(deficit * 0.35)))
            for _ in range(spawn_cnt):
                nodes.append((rng.uniform(15, 385), rng.uniform(15, 385)))

    gpm = statistics.mean(p["gains"] for p in players) / (duration_s / 60.0)
    avg_interval = duration_s / max(0.01, statistics.mean(p["gains"] for p in players))
    starved_30s = sum(1 for p in players if p["gains_30s"] == 0) / num_players * 100.0
    return gpm, avg_interval, starved_30s


def run_experiment_e():
    print("\n" + "=" * 78)
    print("实验 E：400×400 地图不同在线人数下的冰封刷新策略供需仿真（时长 120s）")
    print("=" * 78)
    print(f"{'策略':<26} | {'人数':>4} | {'目标冰封数':>10} | {'人均每分钟破冰':>14} | {'均隔几秒吃1个':>13} | {'30s零收获率':>11}")
    print("-" * 92)
    for strat_name, cap_fn in [
        ("固定上限(80)", lambda p: 80),
        ("动态推荐_clamp(55+1.6*P)", lambda p: min(220, max(70, round(55 + 1.6 * p)))),
    ]:
        for p in [10, 20, 50, 100]:
            cap = cap_fn(p)
            gpm, interval, starved = simulate_map_economy(p, cap)
            print(f"{strat_name:<26} | {p:>4} | {cap:>10} | {gpm:>14.2f} | {interval:>12.1f}s | {starved:>10.1f}%")


# =============================================================================
# 实验 F：复活惩罚曲线与金豆永久加成对新人/付费玩家战力比的影响
# =============================================================================
def run_experiment_f():
    print("\n" + "=" * 78)
    print("实验 F：复活时间公式边界分析 & 金豆永久加成战力倍数对照")
    print("=" * 78)

    print("--- F1: 原公式 T = clamp(8 + respawns*2 - item*5, 1, 60) 在不同已复活次数下的等待秒数 ---")
    respawns_list = [0, 1, 3, 5, 10, 15, 20, 26, 30]
    header = f"{'减复活道具数':<14} | " + " | ".join(f"复{r:>2}次" for r in respawns_list)
    print(header)
    print("-" * len(header))
    for items in [0, 1, 2, 4, 6, 10, 12]:
        vals = " | ".join(f"{max(1, min(60, 8 + r * 2 - items * 5)):>4}s" for r in respawns_list)
        print(f"{items:<14} | {vals}")

    print("\n--- F2: 永久加成(道具1~6)在不同上限档位下，满氪出生 vs 零氪出生的有效战力比 ---")
    print("  定义有效近战压制力 Power = 刀数 * 单刀攻耐 * (转速/90) * (刀长/3) * (HP/100)")
    # 基准零氪出生：Lv1(10), 3刀, 90°/s, 3m, 100HP => Power = 3 * 10 * 1 * 1 * 1 = 30
    base_power = 3 * 10 * 1.0 * 1.0 * 1.0
    tiers = [
        ("保守档(永久上限各+2档, A2曲线)", 3, 5, 150, 5.0, 160, lambda lv: round(10 * (1.4 ** (lv - 1)))),
        ("中庸档(永久上限各+3档, A2曲线)", 4, 6, 180, 6.0, 190, lambda lv: round(10 * (1.4 ** (lv - 1)))),
        ("激进档(永久=局内满配, A2曲线)", 10, 8, 270, 7.0, 400, lambda lv: round(10 * (1.4 ** (lv - 1)))),
        ("原提纲无上限(各买5次, A0原指数)", 6, 8, 240, 8.0, 371, lambda lv: 10 * (2 ** (lv - 1))),
    ]
    print(f"{'永久加成档位':<34} | {'单刀攻耐':>8} | {'刀数':>4} | {'HP':>5} | {'综合战力比':>10}")
    print("-" * 74)
    for label, lv, cnt, spd, length, hp, fn in tiers:
        atk = fn(lv)
        power = cnt * atk * (spd / 90.0) * (length / 3.0) * (hp / 100.0)
        ratio = power / base_power
        print(f"{label:<34} | {atk:>8} | {cnt:>4} | {hp:>5} | {ratio:>9.1f}x")


if __name__ == "__main__":
    run_experiment_a()
    run_experiment_b()
    run_experiment_c()
    run_experiment_d()
    run_experiment_e()
    run_experiment_f()
