# Superscalar Out-of-Order RISC-V Core

## Overview

OOO_Engine is a four-wide, out-of-order RISC-V core written in SystemVerilog. It runs straight-line RV32 programs with integer arithmetic, multiplication, loads and stores. Instructions issue when their operands and execution units are ready, then retire in program order. An independent C++ instruction set simulator (ISS) provides the golden reference for architectural state.

## Features

- Up to four instructions per cycle at fetch, dispatch and retirement.
- A 64-entry reorder buffer (ROB) with six-bit tags for tracking in-flight results.
- Separate integer, multiply and memory reservation stations with 16, 8 and 16 entries, respectively.
- Two integer ALUs, one three-stage multiplier and two load/store issue lanes.
- A common data bus (CDB) with four result lanes by default. With fewer lanes, round-robin arbitration shares bandwidth among producers.
- A 16-entry load queue and a 16-entry store queue with store-to-load forwarding. Stores update RAM at retirement.
- Separate 4 KiB instruction ROM and 16 KiB data RAM in the default configuration, with precise faults for misaligned loads and stores.

## Supported instruction set

| Group | Instructions executed by the RTL |
| --- | --- |
| Register arithmetic and logic | `ADD`, `SUB`, `AND`, `OR`, `XOR` |
| Immediate arithmetic and logic | `ADDI`, `ANDI`, `ORI`, `XORI` |
| Comparisons | `SLT`, `SLTU`, `SLTI`, `SLTIU` |
| Shifts | `SLL`, `SRL`, `SRA`, `SLLI`, `SRLI`, `SRAI` |
| Upper immediates | `LUI`, `AUIPC` |
| Multiplication | `MUL`, `MULH`, `MULHSU`, `MULHU` |
| Loads | `LB`, `LBU`, `LH`, `LHU`, `LW` |
| Stores | `SB`, `SH`, `SW` |

`NOP` is encoded as `ADDI x0,x0,0`. Branches and jumps decode in the RTL, but the integrated core has no branch resolution. The golden ISS executes conditional branches, `JAL` and `JALR`. The directed suite exercises `FENCE` as a no-op. Division, remainder, CSRs and `FENCE.I` are outside the supported instruction set.

## Pipeline structure

| Stage | Role |
| --- | --- |
| 1. Fetch | Register up to four instructions and their PCs from instruction memory. |
| 2. Decode | Translate the instructions into micro-ops. |
| 3. RAT | Rename operands and destinations using ROB tags, then dispatch to the ROB and the relevant queues. |
| 4. RS | Select ready micro-ops from the reservation stations and issue them to execution units. |
| 5. Execution | Compute integer and multiply results or process memory operations through the load/store queue. |
| 6. Arbiter | Grant producers access to the CDB and register their result packets. |
| 7. ROB | Capture completions and retire the ready instructions at the head in program order. |

Dependencies, execution latency and backpressure can extend the time an instruction spends in the pipeline.

## Repository structure

```text
rtl/                     SystemVerilog implementation of the core
├── ooo_top.sv           Top-level module
└── ooo_defines.sv       Shared constants and packed fields
tb/                      SystemVerilog testbenches and verification tools
├── tb_ooo.sv            File-driven testbench for retirement comparison
├── ooo_checks.svh       Assertions and functional coverage
├── ref/                 C++ golden ISS, assembler and random program generator
├── dpi/                 DPI-C interface for lockstep verification
├── probes/              XSim feature checks
├── scripts/             Build, regression and trace comparison scripts
├── tests/
│   ├── directed/        Assembly programs for directed tests
│   └── rv32ui/          Adapter and linker script for upstream ISA tests
└── run.cmd              Windows verification entry point
docs/                    Architecture guide, block diagram and tables
```

Verification runs generate executables, traces, logs and waveforms under `build/verify/`.

## Simulate and verify against the golden ISS

Run these commands from the repository root. The batch runner uses MSYS2 UCRT64 g++ in `C:\msys64` and Vivado 2026.1 in `C:\AMDDesignTools\2026.1\Vivado`. Use `-Vivado <path>` for another installation. The [architecture guide](docs/architecture.md#retirement-trace) describes the retirement trace.

```bat
tb\run.cmd slice
tb\run.cmd all
tb\run.cmd pressure -Config default -Seed 0 -Seeds 100
tb\run.cmd pressure -Config two -Seed 0 -Seeds 100
tb\run.cmd pressure -Config small -Seed 0 -Seeds 100
powershell -NoProfile -ExecutionPolicy Bypass -File tb\scripts\audit.ps1
tb\run.cmd replay -Config two -Images build\verify\two\random\19
tb\run.cmd mutation
```

`slice` checks the three-instruction ADDI/ADD example. `all` runs tool probes, independent ISS fixtures, DPI lockstep, unit and subsystem benches, directed programs, control-flow reproducers, one random seed by default and negative comparator checks. Individual suites include `tools`, `iss`, `dpi`, `unit`, `memory`, `recovery` and `closure`. The longer mutation and external ISA suites run separately.

The RTL and ISS run from the same instruction and data images. The runner compares both retirement traces, including PCs and register and memory effects, then checks the final registers, data RAM and stop status. The `dpi` suite also checks retirement in lockstep through DPI-C.

The default configuration uses four CDB lanes. `two` uses two lanes. `small` also sets ROB depth to 16, RS depths to 8/4/8 and LQ/SQ depths to 4/4 using a generated copy of the RTL. Summary and coverage CSV files are in `build/verify/<config>`. Per-test directories contain the shared input images, expected and actual retirements, cycle/lane metadata, architectural state and logs. Failed comparisons trigger waveform replay. The six capacity bins enumerate ROB, INT RS, MUL RS, LSU RS, LQ and SQ in that order. The optional `-CodeCoverage` switch requires an XSim licence supporting xcrg.

Branch, JAL and JALR cases currently report `KNOWN-FAIL` when the ROB stalls on an unresolved control instruction at PC 4. The top-level branch resolution input is tied low. A different failure or an unexpected pass requires review. The ISS executes these instructions independently.

### Standalone programs

Use x0 through x31, base mnemonics, labels, byte displacements and offset(base) operands. End ordinary tests with `lw x0,1(x0)`. The manifest can declare an explicit alignment fault using the PC and instruction as eight-digit hex strings and cause 4 or 6. The ordinary sentinel defaults to 00102003. Each input hex line holds one 32-bit word.

```bat
tb\run.cmd iss
cd build\verify\bin
rv_asm ..\..\..\tb\tests\directed\add.s --out program.hex
iss_ref program.hex --max-insns 3
rv_gen --seed 19 --length 192 --dep-distance 3 --memory-pct 60 --footprint 256 --alias-pct 20 --waw-pct 10 --branch-pct 0 --out-dir .
iss_ref program.hex --data data.hex --manifest test.json
```

The generator uses bounded forward branches. Enable `--branch-pct` for ISS-only control-flow testing. All tools emit their files into the chosen directory. Use separate directories for independent runs.

### Optional upstream ISA validation

From the repository root, install the pinned Windows xPack archive and upstream sources into the ignored build directory once. Then run the ISS against the upstream pass/fail checks.

```bat
powershell -NoProfile -ExecutionPolicy Bypass -File tb\scripts\install_rv32ui.ps1
tb\run.cmd rv32ui
```

The adapter maps code at 0 and data at 0x1000. It skips `fence_i` and `ma_data` because the core has a separate immutable ROM and faults on unaligned data accesses.

## Detailed architecture

See the [architecture guide](docs/architecture.md) for pipeline timing, rename and scheduling, memory ordering, writeback and retirement.

## Future work

- Physical Register File (PRF)
- Branch prediction
- RTL-to-GDS flow
- Tapeout

## References

- MIT OpenCourseWare. [6.004 Computation Structures](https://ocw.mit.edu/courses/6-004-computation-structures-spring-2009/).
- R. M. Tomasulo (1967). [An Efficient Algorithm for Exploiting Multiple Arithmetic Units](https://doi.org/10.1147/rd.111.0025).
- J. E. Smith and G. S. Sohi (1995). [The Microarchitecture of Superscalar Processors](https://doi.org/10.1109/5.476078).
- Onur Mutlu, ETH Zürich. [Digital Design and Computer Architecture video lectures](https://people.inf.ethz.ch/omutlu/lecture-videos.html).
- Onur Mutlu, ETH Zürich (Spring 2019). [Design of Digital Circuits](https://www.youtube.com/playlist?list=PL5Q2soXY2Zi8J58xLKBNFQFHRO3GrXxA9).
- D. W. Anderson, F. J. Sparacio, and R. M. Tomasulo (1967). [The IBM System/360 Model 91: Machine Philosophy and Instruction-Handling](https://doi.org/10.1147/rd.111.0008).

## Author

Priyansh Patel
