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
printf '%s\n' 'Package { name: "probe", ffi: Ffi { symbols: ["probe_files"] } }' >probe/package.blood
cat >probe/main.blood <<'BLOOD'
namespace probe

priv fn divide(d: u64) -> u64 { 10 / d }
priv fn positive(d: u64) -> u64 requires d > 0 { d }
priv fn checked(d: u64) -> u64 ensures { r => r > 0 } { d }

priv fn files(d: u64, nested: u64) -> u64 needs { std.os.Libc } fails { std.os.Errno } {
    let first = std.os.open("/dev/null", 0, 0u32)?
    defer std.os.close_quiet(move first)
    let second = std.os.open("/dev/null", 0, 0u32)?
    defer std.os.close_quiet(move second)
    let v = Vec.with_capacity<u8>(524288)
    v.push(5u8)
    let text = "é"
    let k = match nested {
        0 => 10 / d
        1 => divide(d)
        2 => d - 1
        3 => 1u64 << (64 - d)
        4 => v[1 - d].to_u64()
        5 => { assert d > 0; d }
        6 => positive(d)
        7 => checked(d)
        8 => text[0..1 + d].len()
        _ => 10 % d
    }
    k + v.len()
}

@export("probe_files")
pub fn probe_files(d: u64, nested: u64) -> u64 {
    provide { std.os.Libc } { files(d, nested) ?? 99 }
}
BLOOD
case $(uname -s) in
    Darwin) lib=libprobe.dylib ;;
    Linux) lib=libprobe.so ;;
    *) exit 77 ;;
esac
"$compiler" build probe --emit cdylib -o "$lib"
clang -Wall -Werror -x c - -L. -lprobe -Wl,-rpath,"$work" -o host <<'C'
#include <fcntl.h>
#ifdef __APPLE__
#include <malloc/malloc.h>
static long live(void) {
    malloc_statistics_t stats = {0};
    malloc_zone_statistics(NULL, &stats);
    return stats.size_in_use;
}
#endif
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

extern uint64_t probe_files(uint64_t, uint64_t);
extern int32_t blood_last_trap_code(void);

int main(void) {
    int keep = open("/dev/null", O_RDONLY);
    if (keep < 0 || probe_files(1, 0) != 11) return 1;
    int a = dup(keep), b = dup(keep);
    if (a < 0 || b < 0) return 2;
    close(a);
    close(b);
    int codes[] = {2,2,1,3,4,9,5,6,10,2};
    for (int nested = 0; nested < 10; ++nested) {
        int count = nested < 2 ? 1000 : 32;
        uint64_t expected = probe_files(1, nested);
        if (blood_last_trap_code() || expected == 99) return 6;
#ifdef __APPLE__
        long before = live();
#endif
        printf("case %d: ", nested);
        fflush(stdout);
        for (int i = 0; i < count; ++i) {
            if (probe_files(0, nested) != 0 || blood_last_trap_code() != codes[nested]) return 3;
            if (fcntl(keep, F_GETFD) < 0 || dup(keep) != a || dup(keep) != b) return 4;
            close(a);
            close(b);
            if (probe_files(1, nested) != expected || blood_last_trap_code()) return 5;
        }
#ifdef __APPLE__
        long growth = live() - before;
        printf("live bytes %+ld, ", growth);
        if (growth > 65536) return 7;
#endif
        printf("both descriptors reusable after %d traps\n", count);
    }
    return close(keep);
}
C
./host
