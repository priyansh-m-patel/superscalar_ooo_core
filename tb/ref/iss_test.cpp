#include "rv_encode.h"
#include <iostream>
#include <stdexcept>
using namespace rv;
static void check(bool ok, const char *label) {
    if (!ok)
        throw std::runtime_error(label);
}
int main() {
    try {
        struct Case {
            const char *text;
            Word word, expected;
        };
        // Inputs x1=0x80000001, x2=31. Words and answers independent of encode/decode.
        const Case cases[] = {{"add x3,x1,x2", 0x002081b3, 0x80000020},
                              {"sub x3,x1,x2", 0x402081b3, 0x7fffffe2},
                              {"sll x3,x1,x2", 0x002091b3, 0x80000000},
                              {"slt x3,x1,x2", 0x0020a1b3, 1},
                              {"sltu x3,x1,x2", 0x0020b1b3, 0},
                              {"xor x3,x1,x2", 0x0020c1b3, 0x8000001e},
                              {"srl x3,x1,x2", 0x0020d1b3, 1},
                              {"sra x3,x1,x2", 0x4020d1b3, 0xffffffff},
                              {"or x3,x1,x2", 0x0020e1b3, 0x8000001f},
                              {"and x3,x1,x2", 0x0020f1b3, 1},
                              {"mul x3,x1,x2", 0x022081b3, 0x8000001f},
                              {"mulh x3,x1,x2", 0x022091b3, 0xfffffff0},
                              {"mulhsu x3,x1,x2", 0x0220a1b3, 0xfffffff0},
                              {"mulhu x3,x1,x2", 0x0220b1b3, 15},
                              {"addi x3,x1,-1", 0xfff08193, 0x80000000},
                              {"slti x3,x1,-1", 0xfff0a193, 1},
                              {"sltiu x3,x1,-1", 0xfff0b193, 1},
                              {"xori x3,x1,-1", 0xfff0c193, 0x7ffffffe},
                              {"ori x3,x1,-1", 0xfff0e193, 0xffffffff},
                              {"andi x3,x1,-1", 0xfff0f193, 0x80000001},
                              {"slli x3,x1,31", 0x01f09193, 0x80000000},
                              {"srli x3,x1,31", 0x01f0d193, 1},
                              {"srai x3,x1,31", 0x41f0d193, 0xffffffff},
                              {"lui x3,0xabcde", 0xabcde1b7, 0xabcde000},
                              {"auipc x3,1", 0x00001197, 0x1004}};
        for (const auto &c : cases) {
            check(encode(c.text, 4, {}) == c.word, c.text);
            Model m({0x13, c.word}, {});
            m.pc = 4;
            m.regs[1] = 0x80000001;
            m.regs[2] = 31;
            Event e = m.step();
            check(e.rd == 3 && e.value == c.expected && e.next == 8, c.text);
        }
        for (unsigned f : {0u, 1u, 4u, 5u, 6u, 7u}) {
            Model m({0x00208463 | (f << 12)}, {});
            m.regs[1] = 0xffffffff;
            m.regs[2] = 1;
            check(m.step().next == ((f == 1 || f == 4 || f == 7) ? 8u : 4u), "branch predicate");
        }
        Model link({0x004080e7}, {});
        link.regs[1] = 9;
        check(link.step().next == 12 && link.regs[1] == 4, "jalr alias");
        Model jumps({0x008000ef, 0x13, 0xff9ff06f}, {});
        check(jumps.step().next == 8 && jumps.regs[1] == 4 && jumps.step().next == 0, "jal offsets");
        Model mis({0x002000ef}, {});
        check(mis.step().stop == "TARGET_MISALIGNED" && mis.regs[1] == 0, "target fault");
        Model mem({0x001000a3, 0x00100103, 0x00104183, 0x00101123, 0x00201203, 0x00205283, 0x00102223,
                   0x00402303, 0x00102003},
                  {});
        mem.regs[1] = 0xffffff81;
        check(mem.step().data == 0x81 && mem.step().value == 0xffffff81 && mem.step().value == 0x81,
              "byte memory");
        check(mem.step().data == 0xff81 && mem.step().value == 0xffffff81 && mem.step().value == 0xff81,
              "half memory");
        check(mem.step().size == 4 && mem.step().value == 0xffffff81 && mem.step().cause == 4,
              "word memory");
        mem.reset();
        check(!mem.count && !mem.regs[1] && mem.ram[1] == 0x81, "warm reset");
        for (auto w : {0x00102123u, 0x73u, 0x100073u, 0x0220c1b3u, 0x100fu, 0x3073u}) {
            Model m({w}, {});
            check(!m.step().stop.empty() && !m.count && !m.pc, "terminal atomicity");
        }
        Model fence({0x0ff0000f}, {});
        check(fence.step().next == 4 && fence.count == 1, "fence");
        check(encode("beq x1,x2,-4", 4, {}) == 0xfe208ee3, "negative branch immediate");
        check(encode("jal x0,start", 8, {{"start", 0}}) == 0xff9ff06f, "negative J displacement");
        check(encode("sw x1,-4(x2)", 0, {}) == 0xfe112e23, "negative S immediate");
        check(encode("jalr x1,4(x1)", 0, {}) == 0x004080e7, "alias encoding");
        for (const auto *invalid : {"addi x32,x1,1", "slli x3,x1,32", "sw x1,2048(x0)", "jal x1,2",
                                    "mulhi x1,x2,1", "beq x0,x0,missing"}) {
            bool rejected = false;
            try {
                encode(invalid, 0, {});
            } catch (const std::exception &) {
                rejected = true;
            }
            check(rejected, invalid);
        }
        Model untaken({0x00001163}, {});
        check(untaken.step().next == 4 && untaken.count == 1, "untaken misaligned target");
        Model zero({0x00700013, 0x00002003, 0x00000093}, {0x12345678});
        zero.step();
        check(zero.step().load && !zero.regs[0] && !zero.step().value, "x0 effects");
        Model shifts({0x002091b3, 0x4020d1b3}, {});
        shifts.regs[1] = 0x80000001;
        shifts.regs[2] = 32;
        check(shifts.step().value == 0x80000001 && shifts.step().value == 0x80000001, "shift modulo 32");
        Model mixed({0x0220a1b3, 0x0220b1b3}, {});
        mixed.regs[1] = 0x80000000;
        mixed.regs[2] = 0xffffffff;
        check(mixed.step().value == 0x80000000 && mixed.step().value == 0x7fffffff, "mixed product");
        std::cout << "ISS_PASS\n";
    } catch (const std::exception &e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
