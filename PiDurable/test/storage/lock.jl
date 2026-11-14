@testset "store lock" begin
    dir = mktempdir()
    h = open_harness(dir)
    @test_throws StoreLockedError open_harness(dir)
    close!(h)
    h2 = open_harness(dir)
    close!(h2)

    # stale lock is removed
    lock = joinpath(dir, ".lock")
    mkpath(lock)
    write(joinpath(lock, "pid"), "99999999")
    h3 = open_harness(dir)
    close!(h3)
end
