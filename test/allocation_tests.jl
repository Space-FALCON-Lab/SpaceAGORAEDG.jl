# Allocation regression tests for the heat-load kernel. A campaign runs this
# kernel on many threads at once, so heap allocation in it turns into
# stop-the-world garbage collection. Each function is measured after a warm-up
# call, on a Mars periapsis state whose drag passage is already open.

function _alloc_case(; heat_load_limit_j_cm2, max_energy_submodes=(:heat_rate, :structural_load, :heat_load))
    c = _edg_test_context(; heat_load_limit_j_cm2, max_energy_submodes)
    c.state.selected_mode[1] = :max_energy_depletion
    sc = c.u.sc[1]
    return (; c, pos=SVector{3, Float64}(sc.pos), vel=SVector{3, Float64}(sc.vel), mass=Float64(sc.mass))
end

# Runs `run(prepare())` once to warm up, records `record(result)`, then reports
# the bytes of one more call and the median wall time of `samples` calls.
# `prepare` builds the argument outside the measurement, for calls that mutate it.
function _alloc_measure(run, record=identity; prepare=() -> nothing, samples=1)
    result = record(run(prepare()))
    argument = prepare()
    bytes = @allocated run(argument)
    seconds = sort([(argument = prepare(); @elapsed run(argument)) for _ in 1:samples])[cld(samples, 2)]
    return (; result, bytes, seconds)
end

# The kernel results and their cost for one case. The kernel functions are
# called with the prediction context and spacecraft the core projects for a
# decision, so they run inside `probe`.
function _alloc_kernel_runs(a; samples=1)
    c = a.c
    config, links = c.config, c.config.controlled_panel_links
    kernel(name) = getglobal(SpaceAGORAEDG, name)
    scratch = SpaceAGORAEDG._edg_heat_load_scratch()
    # Tracks and profiles live in the scratch buffers; the recorded results are copies.
    snapshot(track) = map(copy, (track.time, track.h, track.gamma, track.speed,
        track.rho, track.temperature, track.speed_ratio))
    runs = Dict{Symbol, Any}()
    probe(c.p, c.spacecraft) do p, spacecraft
        env = S._edg_targeting_prediction_environment(p, a.pos, a.vel, 0.0)
        coeffs = kernel(:_edg_heat_load_coefficients)(config, p, spacecraft, env)
        runs[:closed_form_trajectory] = _alloc_measure(snapshot; samples) do _
            kernel(:_edg_closed_form_heat_load_trajectory)(config, p, spacecraft,
                a.pos, a.vel, a.mass, 0.0, env; scratch)
        end
        runs[:profile_for_k] = _alloc_measure(r -> (snapshot(r[1]), copy(r[2]), copy(r[3])); samples) do _
            kernel(:_edg_heat_load_profile_for_k)(config, p, spacecraft,
                a.pos, a.vel, a.mass, 0.0, env, coeffs, 2.0, links, true, true)
        end
        runs[:solve_switches] = _alloc_measure(; samples) do _
            kernel(:_edg_solve_heat_load_switches)(config, p, spacecraft,
                a.pos, a.vel, a.mass, env, 0.0, 0.0; heat_rate_control=true, structural_control=true)
        end
        runs[:security_required] = _alloc_measure(; samples) do _
            kernel(:_edg_heat_load_security_required)(config, p, spacecraft,
                a.pos, a.vel, a.mass, env, 0.0, 0.0)
        end
    end
    runs[:control_decision] = _alloc_measure(d -> (d[1].command.alpha_command, d[1].diagnostics, state_values(d[2]));
            prepare=() -> deepcopy(c.state), samples) do state
        (S.control_decision!(state, config, links, c.u, c.p, 0.0, 1), state)
    end
    return runs
end

# Each bound is about 1% of what the function allocated before the kernel reused
# its buffers. What is left comes mostly from the core: `planet_constants` builds
# its named tuple, about 5 KB, on every call, and the kernel asks for it several
# times per call.
const _ALLOCATION_BOUNDS_BYTES = Dict(
    # Bytes per call for a limit that the switch solve brackets, and for one that it does not.
    30.0 => (closed_form_trajectory=50_000, profile_for_k=200_000, security_required=150_000,
             solve_switches=30_000_000, control_decision=30_000_000),
    1e-4 => (closed_form_trajectory=50_000, profile_for_k=200_000, security_required=150_000,
             solve_switches=1_000_000, control_decision=1_000_000),
)

@testset "Heat-load kernel allocation" begin
    for (limit, bounds) in _ALLOCATION_BOUNDS_BYTES
        runs = _alloc_kernel_runs(_alloc_case(heat_load_limit_j_cm2=limit))
        for (name, bound) in pairs(bounds)
            @test runs[name].bytes < bound
            @test !isempty(runs[name].result)
        end
    end
end
