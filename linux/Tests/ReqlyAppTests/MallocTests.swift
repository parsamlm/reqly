import Testing

@testable import ReqlyApp

@Suite struct MallocTests {
    /// Reqly caps malloc's arenas only when the environment doesn't: `MALLOC_ARENA_MAX`, or
    /// `glibc.malloc.arena_max` among glibc's tunables, wherever it is in their list.
    @Test func leavesArenasTheEnvironmentSets() {
        #expect(!Malloc.capsArenas([:]))
        #expect(!Malloc.capsArenas(["HOME": "/home/parsa"]))
        #expect(Malloc.capsArenas(["MALLOC_ARENA_MAX": "2"]))
        #expect(Malloc.capsArenas(["GLIBC_TUNABLES": "glibc.malloc.arena_max=2"]))
        #expect(
            Malloc.capsArenas(["GLIBC_TUNABLES": "glibc.malloc.trim_threshold=0:glibc.malloc.arena_max=4"]))
        // Other tunables, and names that only start the same, leave it to Reqly.
        #expect(!Malloc.capsArenas(["GLIBC_TUNABLES": "glibc.malloc.trim_threshold=0"]))
        #expect(!Malloc.capsArenas(["GLIBC_TUNABLES": "glibc.malloc.arena_test=2"]))
        #expect(!Malloc.capsArenas(["GLIBC_TUNABLES": ""]))
    }
}
