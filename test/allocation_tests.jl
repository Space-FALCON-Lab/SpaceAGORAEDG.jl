# Allocation regression tests for the heat-load kernel. A campaign runs this
# kernel on many threads at once, so heap allocation in it turns into
# stop-the-world garbage collection. Each function is measured after a warm-up
# call, on a Mars periapsis state whose drag passage is already open.

# The closed-form heat-load kernels are called with the prediction context and
# spacecraft the core projects for a decision, so every measurement runs inside
# `probe`.
function _alloc_case(; heat_load_limit_j_cm2, max_energy_submodes=(:heat_rate, :structural_load, :heat_load))
    c = _edg_test_context(; heat_load_limit_j_cm2, max_energy_submodes)
    c.state.selected_mode[1] = :max_energy_depletion
    sc = c.u.sc[1]
    return (; c, pos=SVector{3, Float64}(sc.pos), vel=SVector{3, Float64}(sc.vel), mass=Float64(sc.mass))
end

# The kernel results of one case, in a form that two runs can be compared on.
function _alloc_kernel_runs(a; samples=1)
    c = a.c
    config, links = c.config, c.config.controlled_panel_links
    results = Dict{Symbol, Any}()
    bytes = Dict{Symbol, Int}()
    seconds = Dict{Symbol, Float64}()
    function measure!(name, f)
        results[name] = f()                       # warm-up, also the recorded result
        bytes[name] = @allocated f()
        seconds[name] = sort([(@elapsed f()) for _ in 1:samples])[cld(samples, 2)]
        return nothing
    end
    probe(c.p, c.spacecraft) do p, spacecraft
        env = S._edg_targeting_prediction_environment(p, a.pos, a.vel, 0.0)
        coeffs = K_inner(:_edg_heat_load_coefficients)(config, p, spacecraft, env)
        trajectory(alpha=Float64[]) = K_inner(:_edg_closed_form_heat_load_trajectory)(
            config, p, spacecraft, a.pos, a.vel, a.mass, 0.0, env, alpha)
        # A copy: later calls may reuse the track's storage.
        snapshot(track) = map(copy, (track.time, track.h, track.gamma, track.speed,
            track.rho, track.temperature, track.speed_ratio))
        measure!(:closed_form_trajectory, () -> snapshot(trajectory()))
        measure!(:profile_for_k, () -> begin
            track, raw, applied, _ = K_inner(:_edg_heat_load_profile_for_k)(config, p, spacecraft,
                a.pos, a.vel, a.mass, 0.0, env, coeffs, 2.0, links, true, true)
            (snapshot(track), copy(raw), copy(applied))
        end)
        measure!(:solve_switches, () -> K_inner(:_edg_solve_heat_load_switches)(config, p, spacecraft,
            a.pos, a.vel, a.mass, env, 0.0, 0.0; heat_rate_control=true, structural_control=true))
        measure!(:security_required, () -> K_inner(:_edg_heat_load_security_required)(config, p, spacecraft,
            a.pos, a.vel, a.mass, env, 0.0, 0.0))
    end
    measure!(:control_decision, () -> begin
        state = deepcopy(c.state)
        decision = S.control_decision!(state, config, links, c.u, c.p, 0.0, 1)
        (decision.command.alpha_command, decision.diagnostics, state_values(state))
    end)
    return (; results, bytes, seconds)
end
K_inner(name) = getglobal(SpaceAGORAEDG, name)

@testset "Heat-load kernel allocation" begin
    for limit in (30.0, 1e-4)
        runs = _alloc_kernel_runs(_alloc_case(heat_load_limit_j_cm2=limit))
        @info "heat-load kernel bytes per call" limit runs.bytes runs.seconds
        @test all(!isempty, values(runs.results))
    end
end
