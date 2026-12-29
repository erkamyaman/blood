#!/usr/bin/env bash
set -euo pipefail
compiler=$(command -v "${BLOOD:-blood}")
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/probe"
cp -R "$root/std" "$work/std"
cd "$work"
printf '%s\n' 'Workspace { members: ["std", "probe"] }' >workspace.blood
printf '%s\n' 'Package { name: "probe", ffi: Ffi { symbols: ["probe_dispatch", "inject_trap"] } }' >probe/package.blood
cat >probe/main.blood <<'BLOOD'
namespace probe

priv extern service Injection {
    fn raise(kind: u8) = "inject_trap"
}

priv fn simulate(kind: u8) -> u64 needs { std.os.Libc, Injection } fails { std.os.Errno } {
    let fd = std.os.open("/dev/null", 0, 0u32)?
    defer std.os.close_quiet(move fd)
    let v = Vec.with_capacity<u8>(524288)
    v.push(kind)
    Injection.raise(kind)
    v.len()
}

@export("probe_dispatch")
pub fn probe_dispatch(kind: u8) -> u64 {
    provide { std.os.Libc, Injection } { simulate(kind) ?? 99 }
}
BLOOD
"$compiler" build probe --emit staticlib -o probe.a
cat >host.c <<'C'
#include <stdint.h>
#include <stdio.h>
#include <fcntl.h>
#include <unistd.h>
#ifdef __APPLE__
#include <malloc/malloc.h>
static long live(void) {
    malloc_statistics_t stats = {0};
    malloc_zone_statistics(NULL, &stats);
    return stats.size_in_use;
}
#endif

extern uint64_t probe_dispatch(uint8_t);
extern int32_t blood_last_trap_code(void);
extern void __blood_rt_trap(uint8_t, uint64_t);

void inject_trap(uint8_t kind) {
    if (kind) __blood_rt_trap(kind, 0);
}

int main(void) {
    int keep = open("/dev/null", O_RDONLY);
    if (keep < 0 || probe_dispatch(0) != 1) return 1;
    int available = dup(keep);
    if (available < 0) return 2;
    close(available);
    for (int kind = 1; kind <= 21; ++kind) {
        printf("injected %d ", kind);
        fflush(stdout);
#ifdef __APPLE__
        long before = live();
#endif
        for (int i = 0; i < 32; ++i) {
            if (probe_dispatch(kind) || blood_last_trap_code() != kind) return 3;
            if (dup(keep) != available) return 4;
            close(available);
            if (probe_dispatch(0) != 1 || blood_last_trap_code()) return 5;
        }
#ifdef __APPLE__
        if (live() - before > 65536) return 6;
#endif
        puts("passed");
    }
    return close(keep);
}
C
clang -Wall -Werror host.c probe.a -lm -lpthread -o host
./host
