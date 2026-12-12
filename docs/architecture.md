# OOO_Engine architecture

OOO_Engine is a four-wide, 32-bit RISC-V core written in SystemVerilog. It fetches, decodes and dispatches instructions in program order. Ready instructions can issue ahead of older instructions waiting for operands or execution resources. The reorder buffer (ROB) collects completions by tag and retires instructions in program order.

[ooo_top.sv](../rtl/ooo_top.sv) connects the pipeline and exposes retirement, store write, redirect and fault signals. The default configuration is defined in [ooo_defines.sv](../rtl/ooo_defines.sv).

| Resource | Default |
| --- | --- |
| Fetch, dispatch and retirement | Up to four instructions per cycle at each boundary |
| Architectural register file (ARF) | 32 registers of 32 bits each, with x0 fixed at zero |
| Register alias table (RAT) | One ready bit, ROB tag and value per architectural register |
| ROB | 64 entries with six-bit tags |
| Reservation stations (RS) | 16 integer, 8 multiply and 16 memory entries |
| Execution | Two integer ALUs, one three-stage multiplier and two load/store issue lanes |
| Load/store queue (LSQ) | 16 load entries and 16 store entries |
| Common data bus (CDB) | Four producers and four broadcast lanes |
| Instruction memory | 1,024 words, 4 KiB |
| Data memory | 4,096 words, 16 KiB, with one synchronous read and four masked write ports |

```mermaid
flowchart LR
    F[1. Fetch] --> D[2. Decode] --> R[3. RAT and dispatch]
    R --> S[4. Reservation stations] --> E[5. Execution]
    E --> C[6. CDB arbiter] --> B[7. ROB]
    R -->|Allocate by tag| B
    R -->|Reserve memory slots| L[Load/store queue]
    E <-->|Addresses and load data| L
    L -->|Memory results| C
    C -->|Wake operands| S
    C -->|Update ready mappings| R
    B -->|Retire register writes| A[Architectural register file]
    B -->|Retire store writes| M[Data RAM]
    M -->|Read word| L
```

## 1. Fetch

Reset sets the fetch PC to zero. Lane `i` reads the word at `(PC >> 2) + i` and carries byte address `PC + 4*i`. Fetch advances by 16 bytes when it can accept another bundle. A lane beyond the instruction array is invalid. When lane zero is out of range, the fetch PC holds. A redirect takes priority over the stall input. The top registers each lane's PC, instruction word and valid bit before decode. [fetch_unit.sv](../rtl/fetch_unit.sv)

## 2. Decode

Each lane has a decoder that extracts source and destination registers, builds the immediate, selects an execution unit and operation, and marks the instruction as a load, store or control-flow operation when applicable. The decode stage registers the bundle. A dispatch stall holds both front-end bundles, and reset or redirect clears their valid bits. [decode_stage.sv](../rtl/decode_stage.sv) · [decoder.sv](../rtl/decoder.sv)

## 3. Rename and dispatch

The RAT maps each register to a ready value or to the tag of the instruction producing it. It assigns a consecutive ROB tag to each valid lane and wraps at `ROB_SIZE`. A younger lane that reads a destination written earlier in the same bundle uses the youngest matching older lane's tag. This handles a dependency even before the new mapping is registered. Writes to x0 never update its mapping.

Dispatch is atomic across the valid lanes. `dispatch_fire` requires a valid bundle, at least four free ROB entries, enough slots in each needed reservation station and enough load or store slots. Reset, redirect and a fault at the ROB head block dispatch. On acceptance, the ROB records every valid micro-op, the reservation stations capture scheduled operations, and the LSQ reserves entries for memory operations. The early reservation lets loads detect older stores whose addresses are still unknown.

A normal CDB result updates a pending RAT mapping when its tag matches. If a newly dispatched instruction writes that register on the same edge, the new mapping takes priority. On recovery, the RAT rebuilds its ready values from the architectural register file, including the register writes retiring with the redirect, and resets its allocation tail to the recovered ROB head. [rat.sv](../rtl/rat.sv) · [ooo_top.sv](../rtl/ooo_top.sv)

## 4. Schedule and issue

Each reservation station entry carries the operation, its ROB tag and two operands. An operand holds either a ready value or a producer tag. The RS supplies ready immediate operands where needed. `AUIPC` uses the instruction PC as its first operand and `LUI` uses zero.

The integer, multiply and memory banks each select their oldest eligible entries independently. Age is `(tag - head) & (ROB_SIZE - 1)`, which preserves order across a wrap. Eligibility requires both operands to be ready and an available issue register. A matching normal CDB packet wakes waiting operands, including those in newly dispatched entries. Selection uses the registered ready bits, so an operand woken on one edge can be selected in the next cycle. A blocked integer or multiply lane retains its issue packet until the downstream unit accepts it. [rs.sv](../rtl/rs.sv)

## 5. Execute

Each ALU takes a registered integer issue packet and computes a result combinationally. The top holds the result and tag in a register until the arbiter grants it. The multiplier registers extended operands, the product, and then the requested 32-bit half. It carries the opcode and tag through those stages and holds the pipeline when the final result cannot advance. [alu.sv](../rtl/alu.sv) · [mul.sv](../rtl/mul.sv)

### Load and store execution

Each load/store issue packet finds its reserved LSQ entry by ROB tag. The LSU adds the base and immediate, checks alignment and derives the byte mask. Store data is shifted into the addressed byte lanes. The load response logic selects the addressed bytes and sign-extends or zero-extends them according to the opcode. Misaligned halfword and word accesses enter the fault path before sending memory requests or result packets. [lsu.sv](../rtl/lsu.sv)

For each waiting load, the LSQ checks older stores in ROB age order. It applies these rules:

| Condition | Action |
| --- | --- |
| An older store has an unresolved address or is faulted | Wait and recheck on a later cycle. |
| A retiring store writes the same RAM word this cycle | Wait for the write, even if the byte masks are disjoint. |
| The youngest overlapping older store covers all requested bytes | Forward from that store, then format the result as a load. |
| The youngest overlapping older store covers only part of the load | Wait for the overlap to clear. The LSQ can then re-evaluate forwarding or read RAM. |
| No older store overlaps | Read the word from RAM and format the response. |

The LSQ selects the oldest eligible candidate for each of the RAM and forwarding paths. It can start one RAM read and complete one forwarded load in the same cycle. The RAM read uses a pending slot to associate the synchronous response with its load. Forwarding uses one store per load. Both issue lanes share a single CDB output. A load sends one normal result, while a store sends its address and aligned data in separate packets. Completed entries stay allocated until their retirement tags arrive. [lsq.sv](../rtl/lsq.sv)

Data RAM is little-endian. With the default depth, address bits `[13:2]` select the RAM word and bits `[1:0]` select byte lanes. The LSQ uses the same word index when checking overlap. Addresses that differ only above bit 13 alias. Reset clears the registered read output and preserves RAM contents. [mem.sv](../rtl/mem.sv)

## 6. Arbitrate and broadcast

The two ALUs, multiplier and LSQ are the four CDB producers. With four lanes, every requesting producer is granted its own lane. With fewer lanes, the arbiter scans from a rotating priority pointer, grants up to the lane count and advances the pointer past the last granted source. A grant accepts the producer's packet into a broadcast register at the rising edge. A producer retains an ungranted result. Unused CDB lanes carry idle packets. [cdb_arbiter.sv](../rtl/cdb_arbiter.sv)

| CDB type `[39:38]` | Meaning | Payload `[31:0]` |
| --- | --- | --- |
| `00` | Idle | Ignored |
| `01` | Normal completion | Integer, multiply or load result |
| `10` | Store address | Effective byte address |
| `11` | Store data | Data shifted into the addressed byte lanes |

Bits `[37:32]` identify the ROB entry. Only normal packets wake RAT and RS operands. The ROB interprets the two store packets as separate readiness events.

## 7. Complete and retire

The ROB records the PC, destination and instruction flags at dispatch. It accepts a normal result by tag for a non-store entry. A store becomes ready after receiving both its address and data. Each cycle the ROB selects the contiguous ready prefix starting at its head, up to four entries. An incomplete or faulted entry blocks retirement of younger instructions.

The ROB registers the retirement signals and frees the selected entries. The ARF and RAM consume the registered write signals on the following edge. Each register write has an enable, destination and value. Each store has an enable, byte address, aligned data and byte mask. Commit ports are applied from oldest to youngest so that the youngest write wins when multiple lanes target the same register or byte. [rob.sv](../rtl/rob.sv) · [arf.sv](../rtl/arf.sv) · [mem.sv](../rtl/mem.sv)

### Faults and redirects

An LSU fault is recorded on the matching ROB entry. Older instructions can retire before the faulting instruction reaches the head. At that point the core asserts `fault_stop` with the faulting PC and cause 4 for a load or 6 for a store. The faulting operation and younger operations have no architectural writes. Reset is required to resume execution.

The ROB has an interface for a resolved control instruction's tag and next PC. It compares that PC with fallthrough at retirement. When they differ, the retiring bundle ends at the redirecting instruction, the front end restarts at the resolved PC and younger work is flushed. The current top ties `branch_valid` low. Conditional branches, `JAL` and `JALR` decode, but remain unresolved in the integrated core. Subsystem benches exercise the redirect path by injecting resolutions. [ooo_top.sv](../rtl/ooo_top.sv) · [tb_writeback.sv](../tb/tb_writeback.sv)

## Example timing and verification

For an independent `ADDI` with no stalls, consecutive rising edges register fetch, register decode, dispatch and rename, register issue, capture the ALU result, register the CDB broadcast and record completion in the ROB. The ROB can select it for retirement on the next edge if it is at the head. The ARF consumes that registered write one edge later. The seven stages describe the datapath. Dependencies, multiplier latency, memory ordering and resource pressure can extend an instruction's time in flight.

The file-driven testbench samples retirement in lane order and compares the RTL's architectural effects with the independent C++ ISS. The runner also compares final registers, RAM and termination status. See the [simulation commands](../README.md#simulate-and-verify-against-the-golden-iss). [tb_ooo.sv](../tb/tb_ooo.sv)

### Retirement trace

The ISS and DUT write one CSV row per retired instruction in program order. The header is `seq,pc,instr,rd,rd_value,store_addr,store_data,store_size,load_addr,next_pc`. Sequence and register numbers are decimal. PCs, instruction words, values and addresses are eight-digit hexadecimal. A hyphen marks fields that do not apply. Store data is right-justified and store size is 1, 2 or 4 bytes. Loads include their effective address even when the destination is x0. The faulting instruction produces no retirement row. The DUT additionally records sequence, cycle, lane and tag in `lanes.csv`.
