#ifndef OOO_RVTEST_ENV
#define OOO_RVTEST_ENV
#define RVTEST_RV32U
#define RVTEST_RV64U
#define TESTNUM x3
#define RVTEST_CODE_BEGIN .section .text; .balign 4; .global _start; _start:
#define RVTEST_CODE_END
#define RVTEST_DATA_BEGIN .balign 16
#define RVTEST_DATA_END
#define RVTEST_FAIL ebreak
#define RVTEST_PASS li x10,1; .global golden_pass; golden_pass: lw x0,1(x0)
#endif
