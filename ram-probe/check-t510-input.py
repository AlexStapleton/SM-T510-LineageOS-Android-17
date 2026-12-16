#!/usr/bin/env python3
"""Run against a staged tree with the sink-checks patch. Optional private traces."""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

supply = Path("drivers/power/supply")
observer = (supply / "t510-input.c").read_text()
charger = (supply / "s2mu005_charger.c").read_text()


def fn(source, name):
    start = source.index("static int " + name + "(")
    return source[start:source.index("\n}", start) + 2] + "\n"


c = r"""
#include <stdio.h>
#include <errno.h>
#include <stdbool.h>
#include <assert.h>
#define min(a,b) ((a)<(b)?(a):(b))
#define SC_CTRL0 14
#define SC_WDT 26
#define SC_BUCK 1
#define SC_MODE 7
struct s2mu005_charger { int revision; bool charging; void *map; bool stop_pending; };
static int fault, calls;
static int regmap_update_bits(void *map, int reg, int mask, int value) {
    (void)map;
    if (!calls++) {
        assert(reg == SC_CTRL0 && mask == 7 && value == 1);
        return fault == 1 ? -EIO : 0;
    }
    assert(calls == 3 && reg == SC_WDT && mask == 3 && value == 1);
    return fault == 4 ? -EIO : 0;
}
static int regmap_read(void *map, int reg, unsigned int *value) {
    (void)map;
    assert(++calls == 2 && reg == SC_CTRL0);
    *value = fault == 3 ? 0x12 : 0x11;
    return fault == 2 ? -EIO : 0;
}
"""
c += fn(observer, "t510_online") + fn(observer, "t510_limit")
c += fn(charger, "t510_budget") + fn(charger, "s2mu005_charge_off")
c += r"""
int main(void) {
    int a,b,d;
    assert(t510_online(0xb6,0xd0,0x12)==1);
    assert(t510_online(0xb4,0xb0,0x12)==1);
    assert(t510_online(0xa0,0xd0,0x10)==1);
    assert(t510_online(0,0x80,0x12)==0);
    assert(t510_online(0xb4,0xd0,4)==0);
    assert(t510_online(0xb4,0x80,0x12)==0);
    assert(t510_online(-5,0xd0,0x12)<0);
    assert(t510_online(0xb4,-5,0x12)<0);
    assert(t510_online(0xb4,0xd0,-5)<0);
    assert(t510_limit(-5)<0 && t510_limit(8)==500000);
    for(int src=-1000;src<=2000000;src+=1000) {
        for(int gadget=0;gadget<=600000;gadget+=50000) {
            for(int dedicated=0;dedicated<2;dedicated++) {
                int ua=t510_budget(src,gadget,dedicated);
                assert(!ua || (ua>=100000 && ua<=src && ua<=1500000 && ua%50000==0));
                assert(dedicated || !ua || (ua<=gadget && gadget<=500000));
            }
        }
    }
    assert(t510_budget(500000,0,true)==500000);
    assert(t510_budget(1500000,500000,false)==500000);
    assert(t510_budget(1500000,0,false)==0);
    for(fault=0;fault<5;fault++) {
        struct s2mu005_charger chg={4,true,NULL,false};
        calls=0;
        int rc=s2mu005_charge_off(&chg);
        assert((rc!=0)==(fault!=0) && !chg.charging);
        assert(chg.stop_pending == (fault!=0));
        assert(calls==(fault==1?1:(fault==2||fault==3)?2:3));
    }
    while (scanf("%d%d%d",&a,&b,&d)==3)
        printf("%d\n", t510_online(a,b,d));
}
"""
with tempfile.TemporaryDirectory() as tmp:
    exe = Path(tmp) / "check"
    subprocess.run(["gcc", "-Wall", "-Werror", "-x", "c", "-", "-o", exe],
                   input=c, text=True, check=True)
    subprocess.run([exe], check=True)
    print("PASS input detection, 52026 budget combinations, stop and four fault paths")
    for path in sys.argv[1:]:
        matches = re.findall(r"charger revision=4 ctrl0=(\w+).*?status0=(\w+) input_status=(\w+)",
                             Path(path).read_text(errors="replace"))
        rows = "".join(f"{int(s,0)} {int(i,0)} {int(ctrl,0)}\n" for ctrl,s,i in matches)
        result = subprocess.check_output([exe], input=rows, text=True).splitlines()
        edges = [x for j,x in enumerate(result) if not j or x != result[j-1]]
        if edges != ["1","0","1"]:
            raise SystemExit(f"Unexpected trace {path}: {edges}")
        print(f"PASS {len(result)} snapshots online -> offline -> online")
