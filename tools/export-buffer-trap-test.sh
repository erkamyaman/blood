#!/usr/bin/env bash
set -euo pipefail

if [[ $(uname -s) != Darwin ]]; then
    echo 'This test uses Darwin malloc zone statistics.' >&2
    exit 77
fi
compiler=$(command -v "${BLOOD:-blood}")
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/probe"
cp -R "$root/std" "$work/std"
cd "$work"
printf '%s\n' 'Workspace { members: ["std", "probe"] }' >workspace.blood
printf '%s\n' 'Package { name: "probe", ffi: Ffi { symbols: ["probe_buffers"] } }' >probe/package.blood
cat >probe/main.blood <<'BLOOD'
namespace probe

priv fn divide(d: u64) -> u64 { 10 / d }

@export("probe_buffers")
pub fn probe_buffers(n: u64, d: u64, nested: u64) -> u64 {
    let a = Vec.with_capacity<u8>(n)
    let b = Vec.with_capacity<u32>(n / 4)
    a.push(1u8)
    b.push(2u32)
    let k = if nested == 0 { 10 / d } else { divide(d) }
    a.len() + b.len() + k
}
BLOOD
"$compiler" build probe --emit cdylib -o libprobe.dylib
clang -Wall -Werror -x c - -L. -lprobe -Wl,-rpath,@loader_path -o host <<'C'
#include <malloc/malloc.h>
#include <stdint.h>
#include <stdio.h>

extern uint64_t probe_buffers(uint64_t, uint64_t, uint64_t);
extern int32_t blood_last_trap_code(void);

static long live(void) {
    malloc_statistics_t stats = {0};
    malloc_zone_statistics(NULL, &stats);
    return stats.size_in_use;
}

int main(void) {
    for (int nested = 0; nested <= 1; ++nested) {
        for (int i = 0; i < 4; ++i)
            if (probe_buffers(524288, 1, nested) != 12) return 2;
        long before = live();
        for (int i = 0; i < 32; ++i) {
            if (probe_buffers(524288, 0, nested) || blood_last_trap_code() != 2) return 3;
            if (probe_buffers(524288, 1, nested) != 12 || blood_last_trap_code()) return 4;
        }
        long growth = live() - before;
        printf("nested=%d live byte change=%+ld\n", nested, growth);
        if (growth > 65536) return 1;
    }
}
C
./host
