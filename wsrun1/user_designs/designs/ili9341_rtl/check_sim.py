#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Marcel Jung
# SPDX-License-Identifier: Apache-2.0
"""check_sim.py tb.log: the testbench's reports against board/ili9341_rtl_crc.py; prints the clk counts that
board/ili9341_rtl.py uses (START_REST_CLKS, FRAME_CLKS)."""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "board"))
import ili9341_rtl_crc as tab  # noqa: E402

SHORT_DIV = 16          # ili9341_lcd: short wait = long / 16
N_LONG = N_SHORT = 2    # init waits


def main():
    lines = Path(sys.argv[1]).read_text().splitlines()
    wait_cyc = next(int(s.split()[1]) for s in lines if s.startswith("WAIT_CYC"))
    reps = [tuple(int(v, 16) if i == 2 else int(v) for i, v in enumerate(s.split()[1:]))
            for s in lines if s.startswith("REPORT")]
    long_clk = 1 << (wait_cyc - 1).bit_length()
    ok = "TB PASS" in lines and len(reps) >= 2
    for n, (kind, fr, crc, clk) in enumerate(reps):
        want = (0, 0, tab.CRC_START) if n == 0 else (1, n - 1, tab.CRC_FRAME[n - 1])
        good = (kind, fr, crc) == want
        ok = ok and good
        print("report %d: kind %d frame %d CRC %04x at clk %d: %s" % (n, kind, fr, crc, clk,
                                                                     "OK" if good else "WRONG"))
    if len(reps) >= 2:
        waits = N_LONG * long_clk + N_SHORT * long_clk // SHORT_DIV
        print("START_REST_CLKS = %d" % (reps[0][3] - waits))
        print("FRAME_CLKS = %d" % (reps[1][3] - reps[0][3]))
    print("PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
