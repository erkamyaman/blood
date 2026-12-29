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

priv fn files(d: u64, nested: u64) -> u64 needs { std.os.Libc } fails { std.os.Errno } {
    let first = std.os.open("/dev/null", 0, 0u32)?
    defer std.os.close_quiet(move first)
    let second = std.os.open("/dev/null", 0, 0u32)?
    defer std.os.close_quiet(move second)
    if nested == 0 { 10 / d } else { divide(d) }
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
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

extern uint64_t probe_files(uint64_t, uint64_t);
extern int32_t blood_last_trap_code(void);

int main(void) {
    int keep = open("/dev/null", O_RDONLY);
    if (keep < 0 || probe_files(1, 0) != 10) return 1;
    int a = dup(keep), b = dup(keep);
    if (a < 0 || b < 0) return 2;
    close(a);
    close(b);
    for (int nested = 0; nested <= 1; ++nested) {
        for (int i = 0; i < 1000; ++i) {
            if (probe_files(0, nested) != 0 || blood_last_trap_code() != 2) return 3;
            if (fcntl(keep, F_GETFD) < 0 || dup(keep) != a || dup(keep) != b) return 4;
            close(a);
            close(b);
            if (probe_files(1, nested) != 10 || blood_last_trap_code()) return 5;
        }
        printf("nested=%d: both descriptors reusable after 1000 traps\n", nested);
    }
    return close(keep);
}
C
./host
