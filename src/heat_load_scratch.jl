# Reusable storage for the closed-form heat-load kernel. The kernel runs once per
# spacecraft per control tick, concurrently on many tasks of one process, and
# allocating its trajectory and profiles every call makes the threads wait on
# garbage collection. The run state is owned by the core and cannot carry the
# buffers, so each task keeps its own set in task-local storage. A task runs the
# kernel to completion before it starts another call, so a set is never shared
# or reentered, and it is safe when the scheduler moves the task between threads.
#
# Every buffer has one role, and a kernel function that takes `scratch` writes
# only the buffers of its own role. Results that live in a buffer are valid until
# the next call that writes the same role; `scratch=nothing` returns fresh arrays.

mutable struct _EDGClosedFormTrack
    time::Vector{Float64}
    h::Vector{Float64}
    gamma::Vector{Float64}
    speed::Vector{Float64}
    rho::Vector{Float64}
    temperature::Vector{Float64}
    speed_ratio::Vector{Float64}
end
_EDGClosedFormTrack() = _EDGClosedFormTrack(
    Float64[], Float64[], Float64[], Float64[], Float64[], Float64[], Float64[])

mutable struct _EDGHeatLoadScratch
    track::_EDGClosedFormTrack
    filled::Vector{Float64}   # a constant maximum-angle profile, the raw input of the constraints
    nominal::Vector{Float64}  # the planned profile before the constraints
    high::Vector{Float64}     # the profile after the constraints
    raw::Vector{Float64}      # the bang-bang profile of the costates
    applied::Vector{Float64}  # the profile with the first low-drag interval applied
    qdot::Vector{Float64}     # the heat rate along the track
    lambda_v::Vector{Float64}
    lambda_gamma::Vector{Float64}
    lambda_h::Vector{Float64}
    lambda_switch::Vector{Float64}
end
_EDGHeatLoadScratch() = _EDGHeatLoadScratch(_EDGClosedFormTrack(),
    (Float64[] for _ in 1:10)...)

# The type is the key, so two loaded copies of this file never share a slot.
_edg_heat_load_scratch() = get!(_EDGHeatLoadScratch, task_local_storage(), _EDGHeatLoadScratch)::_EDGHeatLoadScratch

# A buffer of length `n` in the role `field` of `scratch`, or a new array without one.
_edg_buffer(::Nothing, ::Val, n::Int) = Vector{Float64}(undef, n)
_edg_buffer(scratch::_EDGHeatLoadScratch, ::Val{field}, n::Int) where {field} =
    resize!(getfield(scratch, field)::Vector{Float64}, n)

_edg_track(::Nothing) = _EDGClosedFormTrack()
_edg_track(scratch::_EDGHeatLoadScratch) = scratch.track
