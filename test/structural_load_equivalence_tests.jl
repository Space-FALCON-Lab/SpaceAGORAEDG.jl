# The structural-load root computes the angle-independent parts of the drag area
# once. This pins its result, bit for bit, to the version that recomputed them on
# every evaluation. The frozen copy below must not be edited along with the code.

function _frozen_struct_load_root_alpha(config, env, spacecraft, controlled_panel_links, base_alpha)
    E = SpaceAGORAEDG
    limit = config.structural_load_limit_pa
    q = env.dynamic_pressure
    if !(isfinite(limit) && limit > 0.0 && isfinite(q) && q > 0.0)
        return base_alpha
    end
    min_alpha = E._edg_constraint_min_alpha(config)
    max_alpha = clamp(base_alpha, min_alpha, config.max_alpha_rad)
    temperature = env.temperature
    speed_ratio = max(env.molecular_speed_ratio, eps(Float64))
    if max_alpha == config.max_alpha_rad && q <= limit && isfinite(speed_ratio)
        return max_alpha
    end
    area(alpha) = E._energy_depletion_struct_drag_area(
        spacecraft, temperature, speed_ratio, controlled_panel_links, alpha, config)
    drag_limit = limit * area(config.max_alpha_rad)
    drag_at_max = q * area(max_alpha)
    drag_at_min = q * area(min_alpha)
    if drag_at_max <= drag_limit
        return max_alpha
    elseif drag_at_min > drag_limit
        return min_alpha
    end
    f(alpha) = q * area(alpha) - drag_limit
    alpha = try
        SpaceAGORAEDG.Roots.find_zero(f, (0.0, pi / 2), SpaceAGORAEDG.Roots.Bisection())
    catch
        min_alpha
    end
    return (isfinite(alpha) && 0.0 <= alpha <= max_alpha) ? alpha : 0.0
end

@testset "Structural-load root matches the unhoisted version bit for bit" begin
    # SplitMix64, so the draws are fixed by this file alone.
    state = Ref(0x2026122700000001)
    function next_u64()
        state[] += 0x9e3779b97f4a7c15
        z = state[]
        z = (z ⊻ (z >> 30)) * 0xbf58476d1ce4e5b9
        z = (z ⊻ (z >> 27)) * 0x94d049bb133111eb
        return z ⊻ (z >> 31)
    end
    uniform() = (next_u64() >> 11) * 0x1.0p-53
    pick(c) = c[1 + Int(next_u64() % length(c))]
    logu(lo, hi) = exp(log(lo) + (log(hi) - log(lo)) * uniform())
    outcomes = Dict(:shortcut => 0, :max => 0, :min => 0, :root => 0, :passthrough => 0)
    mismatches = 0
    ncases = 20_000
    for n in 1:ncases
        nlinks = pick(1:6)
        areas = [uniform() < 0.1 ? 0.0 : logu(0.01, 10.0) for _ in 1:nlinks]
        uniform() < 0.05 && (areas[1] = -1.0)
        spacecraft = (
            links=[(ref_area=a,) for a in areas],
            root=(reflection_coefficient=uniform() < 0.2 ? pick((0.0, 1.0)) : uniform(),),
        )
        # Out-of-range indices are ignored; an empty tuple leaves no controlled panel.
        links = Tuple(uniform() < 0.1 ? () : unique([pick(0:(nlinks + 1)) for _ in 1:pick(1:3)]))
        config = (
            min_alpha_rad=pick((0.0, 1e-6, 1e-4, 0.05, 0.3)),
            max_alpha_rad=uniform() < 0.5 ? pi / 2 : 0.4 + uniform() * (pi / 2 - 0.4),
            structural_load_limit_pa=uniform() < 0.05 ? pick((NaN, Inf, 0.0, -1.0)) : logu(0.01, 2.0),
        )
        limit = config.structural_load_limit_pa
        qscale = isfinite(limit) && limit > 0 ? limit : 1.0
        q = uniform() < 0.05 ? pick((NaN, Inf, 0.0, -1.0, qscale, prevfloat(qscale), nextfloat(qscale))) :
            qscale * logu(1e-6, 1e3)
        env = (
            dynamic_pressure=q,
            temperature=100.0 + 200.0 * uniform(),
            molecular_speed_ratio=uniform() < 0.05 ? pick((0.0, 1e-300, eps(), NaN)) : logu(0.5, 40.0),
        )
        base = uniform() < 0.3 ? pick((0.0, config.min_alpha_rad, config.max_alpha_rad, pi / 2)) : uniform() * pi / 2
        new = SpaceAGORAEDG._energy_depletion_struct_load_root_alpha(config, env, spacecraft, links, base)
        old = _frozen_struct_load_root_alpha(config, env, spacecraft, links, base)
        mismatches += !(new === old)
        min_alpha = max(config.min_alpha_rad, 1e-4)
        key = !(isfinite(limit) && limit > 0 && isfinite(q) && q > 0) ? :passthrough :
              (clamp(base, min_alpha, config.max_alpha_rad) == config.max_alpha_rad && q <= limit) ? :shortcut :
              new == clamp(base, min_alpha, config.max_alpha_rad) ? :max :
              new == min_alpha ? :min : :root
        outcomes[key] += 1
    end
    @test mismatches == 0
    # Every branch of the root is reached, so a drift in any of them would show.
    @test all(>(100), values(outcomes))
end
